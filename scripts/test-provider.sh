#!/bin/sh
# Exercise the shipping provider transport without real text, credentials or external services.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/typeee-provider.XXXXXX")
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 6 -target arm64-apple-macosx26.0 -strict-concurrency=complete \
    -module-cache-path "$work/modules" -parse-as-library \
    Sources/TypeeeCore/Provider*.swift Sources/TypeeeCore/Vocabulary.swift Sources/TypeeeCore/BedrockKey.swift \
    scripts/test-provider.swift -o "$work/client"
python3 -I -B -S scripts/test-provider.py "$work/client"
