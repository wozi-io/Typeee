#!/bin/bash
# Run once after uploading the asset and again with the XML after updating Pages.
set -euo pipefail
if [[ $# != 2 && $# != 3 ]]; then
    echo "Usage: $0 stable|test /absolute/path/to/Typeee.dmg [/absolute/path/to/appcast.xml]" >&2
    exit 2
fi
source "$(dirname "$0")/distribution-common.sh"
configure_channel "$1"
case "$channel" in
    stable) tag="v$VERSION" ;;
    test) tag="v$VERSION-beta.$BUILD" ;;
    *) fail "Only stable and test releases have public downloads" ;;
esac
image=$2
bash scripts/verify-distribution.sh "$channel" "$image"
if [[ $# == 3 ]]; then
    [[ "$3" == /* && "$3" == */appcast.xml && -s "$3" && -f "$3" && ! -L "$3" ]] || fail "Expected absolute path to appcast.xml"
fi
work=$(mktemp -d /tmp/Typeee-download.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
verify_download() {
    local url=$1 file=$2 status
    # Ignore credentials, cookies and options in the user's .curlrc.
    status=$(curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --max-redirs 8 --connect-timeout 15 --max-time 300 --max-filesize "$(stat -f %z "$file")" \
        --output "$work/download" --write-out '%{http_code}' "$url") || fail "Download failed for $url"
    [[ "$status" == 200 ]] || fail "HTTP $status for $url"
    cmp -s "$file" "$work/download" || fail "Content mismatch for $url"
    echo "Verified $url (SHA-256 $(shasum -a 256 < "$file" | awk '{print $1}'))"
}
releases=https://github.com/wozi-io/Typeee/releases
verify_download "$releases/download/$tag/Typeee.dmg" "$image"
if [[ "$channel" == stable ]]; then
    verify_download "$releases/latest/download/Typeee.dmg" "$image"
fi
if [[ $# == 3 ]]; then
    verify_download "$feed" "$3"
fi

