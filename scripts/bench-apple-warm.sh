#!/bin/sh
# Prototype: compare ways to keep Apple's on-device model warm. Uses the shipping prompt and synthetic text.
# Quit Typeee and anything else that uses Apple Intelligence first; other users keep the model warm.
# Examples: scripts/bench-apple-warm.sh --quick
#           scripts/bench-apple-warm.sh --phases strategies --rounds 5 --keep 5,10,20
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/typeee-warm.XXXXXX")
trap 'rm -rf "$work"' EXIT
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx26.0 -strict-concurrency=complete \
    -module-cache-path "$work/modules" -parse-as-library \
    Sources/TypeeeCore/Provider*.swift Sources/TypeeeCore/Vocabulary.swift Sources/TypeeeCore/BedrockKey.swift \
    scripts/bench-apple-warm.swift -o "$work/bench"
"$work/bench" "$@"
