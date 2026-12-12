#!/bin/bash
# Verify the actual mounted payload, not just the app prior to imaging.
set -euo pipefail
if [[ $# != 2 && ( $# != 3 || "$3" != --before-notarization ) ]]; then
    echo "Usage: $0 rehearse|test|stable /absolute/path/to/image.dmg [--before-notarization]" >&2
    exit 2
fi
source "$(dirname "$0")/distribution-common.sh"
configure_channel "$1"
image="$2"
[[ "$image" == /* && "$image" == */"$image_name" && -f "$image" && ! -L "$image" ]] || fail "Expected absolute path to $image_name"
check_signature "$image"
gatekeeper=false
if [[ "$channel" != rehearse && $# == 2 ]]; then
    gatekeeper=true
    xcrun stapler validate "$image"
    spctl --assess --type open --context context:primary-signature --verbose=4 "$image"
fi
mount=$(mktemp -d /tmp/Typeee-verify.XXXXXXXX)
cleanup() {
    if [[ "$mounted" == true ]]; then hdiutil detach "$mount" >&2; fi
    rmdir "$mount" 2>/dev/null || true
}
mounted=false
trap cleanup EXIT
for attempt in 1 2 3; do
    echo "Mounting read-only image for verification (attempt $attempt)" >&2
    if hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount" "$image" >&2; then
        mounted=true
        break
    fi
    if [[ "$attempt" == 3 ]]; then fail "hdiutil attach failed"; fi
    sleep "$((attempt * 3))"
done
[[ -d "$mount/Typeee.app" && ! -L "$mount/Typeee.app" ]] || fail "App missing from DMG"
[[ "$(readlink "$mount/Applications")" == /Applications ]] || fail "Missing Applications link"
verify_app "$mount/Typeee.app"
if [[ "$gatekeeper" == true ]]; then
    spctl --assess --type execute --verbose=4 "$mount/Typeee.app"
    echo "Gatekeeper accepted $channel $VERSION ($BUILD)"
else
    echo "Verified $channel $VERSION ($BUILD) payload only. Not approved for release."
fi

