#!/bin/bash
# Sourced by the distribution scripts. No credentials, downloads or network checks here.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
readonly PRODUCT_ID=io.wozi.typeee-mac TEAM=FG3A7SZ6XU
# v2's own Sparkle key. v1 embeds a different one. Never change it once v2 has shipped.
readonly PUBLIC_KEY='TvI3UFiE7cRWVLIHl1MeveuaTrmoskCCw1nPCgeTayk='
readonly SITE=https://github.com/wozi-io/Typeee
# The Pages custom domain can redirect to the v1 site. Never share v1's appcast.
readonly FEED_BASE=https://raw.githubusercontent.com/wozi-io/Typeee/gh-pages/v2
readonly V1_LAST_BUILD=18
fail() { echo "Typeee distribution: $*" >&2; exit 1; }
plist() { plutil -extract "$2" raw -o - "$1"; }
VERSION=$(plist Resources/Info.plist CFBundleShortVersionString)
BUILD=$(plist Resources/Info.plist CFBundleVersion)
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Invalid marketing version"
[[ "$BUILD" =~ ^[1-9][0-9]{0,8}$ ]] && (( BUILD > V1_LAST_BUILD )) || fail "Build must be newer than v1"
[[ "$(plist Resources/Info.plist LSMinimumSystemVersion)" == 26.0 ]] || fail "Expected macOS 26.0"

configure_channel() {
    channel=$1
    bundle_id=$PRODUCT_ID
    automatic=true
    feed="$FEED_BASE/appcast.xml"
    update_channel=stable
    tag="v$VERSION"
    image_name=
    case "$channel" in
        stable) ;;
        test|rehearse)
            tag="$tag-beta.$BUILD"
            update_channel=test
            feed="$FEED_BASE/test/appcast.xml"
            if [[ "$channel" == rehearse ]]; then
                bundle_id="$PRODUCT_ID.rehearsal"
                automatic=false
                image_name=Typeee-Rehearsal.dmg
            fi ;;
        *) fail "Unknown channel" ;;
    esac
    # The download's file name tells people which release they have.
    image_name=${image_name:-Typeee-${tag#v}.dmg}
}

# Limit signing to a valid Developer ID Application identity on v1's team.
select_identity() {
    local matches count
    matches=$(security find-identity -v -p codesigning |
        awk -v team="($TEAM)\"" -v sha="${TYPEEE_SIGNING_SHA1:-}" \
            '/"Developer ID Application: / && index($0,team) && (!sha || $2 == sha) {print $2}')
    count=$(printf '%s\n' "$matches" | awk 'NF {n++} END {print n+0}')
    [[ "$count" -gt 0 ]] || fail "No valid Developer ID Application identity with its private key for $TEAM"
    [[ "$count" == 1 ]] || fail "Multiple Developer ID identities for $TEAM. Set TYPEEE_SIGNING_SHA1."
    [[ "$matches" =~ ^[0-9A-Fa-f]{40}$ ]] || fail "Invalid signing identity"
    identity=$matches
}

# Sign nested code inside out. Reuse this exact inventory when verifying.
nested_code() {
    local framework="$1/Contents/Frameworks/Sparkle.framework"
    local base="$framework/Versions/B"
    printf '%s\n' "$base/Autoupdate" "$base/Updater.app" "$framework" "$1"
}

check_signature() {
    local details
    codesign --verify --strict "$1"
    details=$(codesign --display --verbose=4 "$1" 2>&1)
    if [[ "$channel" == rehearse ]]; then
        grep -q '^Signature=adhoc' <<<"$details" || fail "Expected ad hoc signature in rehearsal"
    else
        grep -Fxq "TeamIdentifier=$TEAM" <<<"$details" || fail "Unexpected team for $1"
        grep -q '^Authority=Developer ID Application: ' <<<"$details" || fail "Wrong identity for $1"
        grep -q '^Timestamp=' <<<"$details" || fail "Missing secure timestamp on $1"
    fi
    if [[ "$1" != *.dmg && ( "$channel" != rehearse || "$1" != */Typeee.app ) ]]; then
        grep -Eq '^CodeDirectory .*[(,]runtime[,)]' <<<"$details" || fail "Hardened Runtime missing from $1"
    fi
}

verify_app() {
    local app=$1 info="$1/Contents/Info.plist" binary="$1/Contents/MacOS/Typeee" item
    codesign --verify --deep --strict "$app"
    while IFS= read -r item; do check_signature "$item"; done < <(nested_code "$app")
    [[ "$(plist "$info" CFBundleIdentifier)" == "$bundle_id" ]] || fail "Unexpected app ID"
    [[ "$(plist "$info" CFBundleExecutable)" == Typeee ]] || fail "Incorrect executable"
    local sdk="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
    [[ "$(plist "$sdk/Resources/Info.plist" CFBundleShortVersionString)" == 2.10.1 ]] || fail "Unexpected Sparkle version"
    [[ ! -e "$sdk/XPCServices" ]] || fail "Unexpected XPC services in unsandboxed app"
    [[ -s "$app/Contents/Resources/Sparkle-LICENSE.txt" ]] || fail "Missing Sparkle notices"
    # The built-in model's runtime downloads during setup. It must never grow the app.
    [[ ! -e "$app/Contents/Helpers" ]] || fail "Unexpected helpers in the app bundle"
    [[ "$(plist "$info" CFBundleVersion)" == "$BUILD" ]] || fail "Unexpected build"
    [[ "$(plist "$info" CFBundleShortVersionString)" == "$VERSION" ]] || fail "Unexpected version"
    [[ "$(plist "$info" LSMinimumSystemVersion)" == 26.0 ]] || fail "Unexpected deployment target"
    [[ "$(plist "$info" SUFeedURL)" == "$feed" ]] || fail "Incorrect update feed"
    [[ "$(plist "$info" TypeeeUpdateChannel)" == "$update_channel" ]] || fail "Wrong channel"
    [[ "$(plist "$info" SUPublicEDKey)" == "$PUBLIC_KEY" ]] || fail "Wrong Sparkle public key"
    [[ "$(plist "$info" SUEnableAutomaticChecks)" == "$automatic" ]] || fail "Wrong automatic checks setting"
    [[ "$(plist "$info" SUEnableSystemProfiling)" == false && "$(plist "$info" SUSendProfileInfo)" == false ]] || fail "Sparkle profiling enabled"
    [[ "$(plist "$info" SUAllowsAutomaticUpdates)" == false ]] || fail "Unexpected automatic installation"
    [[ "$(plist "$info" SUAutomaticallyUpdate)" == false ]] || fail "Unexpected automatic download"
    [[ "$(plist "$info" SUDefaultsDomain)" == "$bundle_id.v2.updates" ]] || fail "Unexpected Sparkle defaults domain"
    [[ "$(lipo -archs "$binary")" == arm64 ]] || fail "Expected Apple silicon executable"
    otool -L "$binary" | grep -F '@rpath/Sparkle.framework/Versions/B/Sparkle' >/dev/null || fail "Missing Sparkle linkage"
    otool -l "$binary" | grep -F 'path @executable_path/../Frameworks ' >/dev/null || fail "Missing Frameworks runpath"
    if LC_ALL=C grep -aF 'Typeee-Local' "$binary" >/dev/null; then
        fail "Development log directory found in executable"
    fi
    LC_ALL=C grep -aF 'activity.private.jsonl' "$binary" >/dev/null || fail "Missing opt-in debug log"
}

