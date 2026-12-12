#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/../distribution-common.sh"
configure_channel "$1"
dir=$2
bash scripts/verify-distribution.sh "$channel" "$dir/Typeee.dmg"
digest=$(shasum -a 256 "$dir/Typeee.dmg" | awk '{print $1}')
/usr/bin/python3 -IB scripts/verify-appcast.py "$dir/appcast.xml" "$dir/Typeee.dmg" \
    "$dir/notes.html" "$channel" "$VERSION" "$BUILD" "$SITE/" "$PUBLIC_KEY" "$digest"
