#!/bin/sh
# Measure how fast the local model is on this Mac, as the app runs it: production prompt, request,
# stream parser and server flags. See docs/local-model/benchmark.md.
#
#   sh scripts/bench-local.sh --quick                         # about 90 seconds, for a first look
#   sh scripts/bench-local.sh --out /tmp/new                  # full run, writes /tmp/new.json and .jsonl
#   sh scripts/bench-local.sh --out /tmp/new --baseline docs/local-model/runs/<baseline>.json
# Options: --model qwen3.5-4b|qwen3.5-2b
# Extra server flags to try: TYPEEE_LLAMA_EXTRA="--flag value"
#
# Waits for the Mac to cool down first. Uses the runtime and model that setup installed, and never
# downloads anything. A separate home folder keeps its server apart from a running Typeee. Keep the lid
# open, and don't use Typeee's local model during a run: both share the GPU. Overlapping fixes are
# flagged and left out of the results.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/typeee-bench.XXXXXX")
trap 'rm -rf "$work"' EXIT
binary=${TYPEEE_BENCH_BIN:-$work/bench}
if [ ! -x "$binary" ]; then
    xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx26.0 -strict-concurrency=complete \
        -module-cache-path "$work/modules" -parse-as-library \
        Sources/TypeeeCore/Provider*.swift Sources/TypeeeCore/LocalModel*.swift Sources/TypeeeCore/Vocabulary.swift \
        Sources/TypeeeCore/BedrockKey.swift scripts/eval/typeee-cases.swift scripts/bench-local.swift -o "$binary"
fi
mkdir -p "$work/home"
TYPEEE_BENCH_STORE="$HOME/Library/Application Support/Typeee" CFFIXED_USER_HOME="$work/home" \
    caffeinate -i "$binary" "$@"
