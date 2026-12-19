#!/bin/bash
# Prepare one local feed. Both channels require a signed, notarized, stapled DMG.
set -euo pipefail
if [[ $# != 4 || ( $1 != stable && $1 != test ) ]]; then
    echo "Usage: $0 stable|test /absolute/path/to/Typeee-VERSION.dmg /absolute/path/to/notes.html /absolute/output/directory" >&2
    exit 2
fi
source "$(dirname "$0")/distribution-common.sh"
configure_channel "$1"
image=$2
notes=$3
output=$4
[[ $image == /*/"$image_name" && -f $image && ! -L $image ]] || fail "Expected absolute path to $image_name"
[[ $notes == /*.html && -s $notes && -f $notes && ! -L $notes ]] || fail "Expected nonempty HTML notes"
[[ $output == /* && -d $output && ! -L $output ]] || fail "Expected absolute path to output directory"
[[ -z "$(ls -A "$output")" ]] || fail "Output directory must be empty"

sdk="${TYPEEE_SPARKLE_DIR:-$ROOT/.build/distribution/Sparkle-2.10.1}"
tool="$sdk/bin/generate_appcast"
[[ $tool == /* && -x $tool ]] || fail "Prepare the Sparkle 2.10.1 SDK first"
# Only send the signing key to the pinned release tool.
tool_hash=cdc53c1da293c5f89648929678df2072f72a9f18d91744a06fcb8cc0e12a3219
digest() { shasum -a 256 "$1" | awk '{print $1}'; }
[[ $(digest "$tool") == "$tool_hash" ]] || fail "Unexpected Sparkle generator"

# The threshold is the first v2 build. Preserve the prompt for all v1 users.
options=(--major-version 19 --maximum-deltas 0 --embed-release-notes --link "$SITE/")
if [[ $channel == test ]]; then
    options+=(--channel test)
fi
case "${TYPEEE_SPARKLE_KEY_STDIN:-0}" in
    0) ;; # Sparkle uses its existing ed25519 Keychain entry.
    1) options+=(--ed-key-file -) ;;
    *) fail "TYPEEE_SPARKLE_KEY_STDIN must be 0 or 1" ;;
esac
url="https://github.com/wozi-io/Typeee/releases/download/$tag/"
hash=$(digest "$image")
bash scripts/verify-distribution.sh "$channel" "$image" </dev/null

# Keep old feeds, additional archives and stale release notes out of Sparkle's input.
stage=$(mktemp -d "$output/.appcast.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/archive"
cp "$image" "$stage/archive/$image_name"
# Sparkle embeds the notes whose name matches the archive.
cp "$notes" "$stage/archive/${image_name%.dmg}.html"
[[ $(digest "$stage/archive/$image_name") == "$hash" ]] || fail "DMG changed during verification"
# Sparkle treats a file named "-" as a key file even in stdin mode.
(cd "$stage" && "$tool" "${options[@]}" --download-url-prefix "$url" -o "$stage/appcast.xml" "$stage/archive")
/usr/bin/python3 -IB scripts/verify-appcast.py "$stage/appcast.xml" "$image" "$notes" \
    "$channel" "$VERSION" "$BUILD" "$SITE/" "$PUBLIC_KEY" "$hash"
ln "$stage/appcast.xml" "$output/appcast.xml"
printf 'Prepared %s/appcast.xml for %s\nEnclosure %s\nSHA-256 %s\n' "$output" "$feed" "$url$image_name" "$hash"
