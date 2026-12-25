#!/bin/bash
set -euo pipefail
umask 077
: "${IMAGE:?Set IMAGE to the planned disk image name}"
: "${ASC_KEY_P8_BASE64:?Set ASC_KEY_P8_BASE64 in macos-release}"
: "${TYPEEE_NOTARY_KEY_ID:?Set ASC_KEY_ID in macos-release}"
keydir=$(mktemp -d "$RUNNER_TEMP/typeee-notary.XXXXXXXX")
trap 'rm -rf "$keydir"' EXIT
export TYPEEE_NOTARY_KEY="$keydir/key.p8"
printf '%s' "$ASC_KEY_P8_BASE64" | base64 -D > "$TYPEEE_NOTARY_KEY"
unset ASC_KEY_P8_BASE64
bash scripts/notarize.sh "$CHANNEL" "$RUNNER_TEMP/$IMAGE"
