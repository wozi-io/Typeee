#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/../distribution-common.sh"
configure_channel "$1"
dir=$2
bash scripts/verify-distribution.sh "$channel" "$dir/$image_name"
digest=$(shasum -a 256 "$dir/$image_name" | awk '{print $1}')
/usr/bin/python3 -IB scripts/verify-appcast.py "$dir/appcast.xml" "$dir/$image_name" \
    "$dir/notes.html" "$channel" "$VERSION" "$BUILD" "$SITE/" "$PUBLIC_KEY" "$digest"
