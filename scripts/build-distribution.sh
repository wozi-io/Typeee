#!/bin/bash
# Local DMG only. Never submits to Apple or changes the installed app.
set -euo pipefail
[[ $# -eq 1 ]] || { echo "Usage: $0 rehearse|test|stable" >&2; exit 2; }
source "$(dirname "$0")/distribution-common.sh"
configure_channel "$1"
if [[ "$channel" == rehearse ]]; then
    identity=-
    timing=--timestamp=none
else
    select_identity
    timing=--timestamp
    previous=${TYPEEE_PREVIOUS_BUILD:?Set TYPEEE_PREVIOUS_BUILD to the highest build already distributed, including tests}
    [[ "$previous" =~ ^[1-9][0-9]{0,8}$ ]] && (( BUILD > previous )) || fail "Increase CFBundleVersion past $previous"
fi
mkdir -p "$ROOT/.build/distribution"
lock="$ROOT/.build/distribution/.building"
mkdir "$lock" 2>/dev/null || fail "A distribution build is already running ($lock)"
cleanup() {
    if [[ -n "${stage:-}" ]]; then rm -rf "$stage"; fi
    rmdir "$lock"
}
stage=
trap cleanup EXIT
sdk=$(bash scripts/prepare-sparkle.sh)
work=$(mktemp -d "$ROOT/.build/distribution/$channel-$VERSION-$BUILD.XXXXXXXX")
stage="$work/stage"
app="$stage/image/Typeee.app"
mkdir -p "$app/Contents/"{Resources,MacOS,Frameworks}
# Isolate the target from local dev builds, including cached -D flags.
args=(-c release --arch arm64 --scratch-path "$ROOT/.build/distribution/swift"
      -Xswiftc -warnings-as-errors -Xswiftc -DTYPEEE_DISTRIBUTION
      -Xswiftc -F -Xswiftc "$sdk" -Xlinker -F -Xlinker "$sdk"
      -Xlinker -rpath -Xlinker '@executable_path/../Frameworks')
if [[ "$channel" == rehearse ]]; then args+=(-Xswiftc -DTYPEEE_REHEARSAL); fi
swift build "${args[@]}" --product Typeee >&2
bin=$(swift build "${args[@]}" --show-bin-path)
install -m 755 "$bin/Typeee" "$app/Contents/MacOS/Typeee"
install -m 644 Resources/*.pdf Resources/AppIcon.icns "$app/Contents/Resources/"
install -m 644 LICENSE "$app/Contents/Resources/Typeee-LICENSE.txt"
install -m 644 "$sdk/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
info="$app/Contents/Info.plist"
install -m 644 Resources/Info.plist "$info"
plutil -replace CFBundleIdentifier -string "$bundle_id" "$info"
plutil -insert SUFeedURL -string "$feed" "$info"
plutil -insert TypeeeUpdateChannel -string "$update_channel" "$info"
plutil -insert SUPublicEDKey -string "$PUBLIC_KEY" "$info"
plutil -insert SUEnableAutomaticChecks -bool "$automatic" "$info"
plutil -insert SUEnableSystemProfiling -bool false "$info"
plutil -insert SUSendProfileInfo -bool false "$info"
plutil -insert SUAllowsAutomaticUpdates -bool false "$info"
plutil -insert SUAutomaticallyUpdate -bool false "$info"
plutil -insert SUDefaultsDomain -string "$bundle_id.v2.updates" "$info"
plutil -lint "$info" >&2

framework="$app/Contents/Frameworks/Sparkle.framework"
ditto --noqtn "$sdk/Sparkle.framework" "$framework"
# Unsandboxed apps use Sparkle's built-in installer, without XPC services.
for name in Headers PrivateHeaders Modules XPCServices; do
    rm -rf "$framework/$name" "$framework/Versions/B/$name"
done
while IFS= read -r item; do
    if [[ "$channel" == rehearse && "$item" == "$app" ]]; then
        # Ad hoc signatures have no Team ID for runtime library validation.
        # Keep this exception out of every Developer ID build and helper.
        codesign --force --sign - --timestamp=none "$app"
    else
        codesign --force --sign "$identity" --options runtime "$timing" "$item"
    fi
done < <(nested_code "$app")
verify_app "$app"
if [[ "$channel" == rehearse ]]; then
    "$app/Contents/MacOS/Typeee" --smoke-updater >&2
fi
ln -s /Applications "$stage/image/Applications"
image="$work/$image_name"
# Spotlight and Disk Arbitration can briefly hold new volumes on hosted Macs.
# Build a new file on every attempt, never overwrite an existing release DMG.
# hdiutil can also report success for an image whose block table points past its
# data, which no Mac can mount, so check each new image before keeping it.
for attempt in 1 2 3; do
    echo "Creating disk image (attempt $attempt)" >&2
    part="$stage/attempt-$attempt.dmg"
    if hdiutil create -volname Typeee -fs HFS+ -srcfolder "$stage/image" -format UDZO "$part" >&2; then
        if hdiutil verify -quiet "$part" >&2; then
            mv "$part" "$image"
            break
        fi
        echo "Disk image attempt $attempt didn't verify" >&2
    fi
    if [[ "$attempt" == 3 ]]; then fail "hdiutil create failed"; fi
    sleep "$((attempt * 3))"
done
echo "Signing disk image" >&2
codesign --sign "$identity" "$timing" --identifier "$bundle_id.dmg" "$image"
bash scripts/verify-distribution.sh "$channel" "$image" --before-notarization >&2
printf '%s\n' "$image"

