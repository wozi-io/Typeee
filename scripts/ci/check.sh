#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
bash scripts/test-notarize.sh
bash scripts/test-verify-download.sh
/usr/bin/python3 -B scripts/test-appcast.py
/usr/bin/python3 -B -m unittest discover -s scripts/ci -p 'test_*.py'
# Same unsigned rehearsal and release-mode integration tests used on a release Mac.
bash scripts/build-distribution.sh rehearse
sdk="$PWD/.build/distribution/Sparkle-2.10.1"
TYPEEE_RENDER_UI=1 swift test --scratch-path .build/distribution/test-updater \
    --no-parallel -Xswiftc -warnings-as-errors -Xswiftc -DTYPEEE_DISTRIBUTION \
    -Xswiftc -F -Xswiftc "$sdk" -Xlinker -F -Xlinker "$sdk" -Xlinker -rpath -Xlinker "$sdk"
