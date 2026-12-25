#!/bin/sh
# Evaluate the built-in model, Apple Foundation Models or any OpenAI-compatible server with
# Typeee's production prompt, request and reply guards. See docs/local-model/testing-plan.md.
#
#   sh scripts/eval-local.sh --local                          # the built-in model, as the app runs it
#   sh scripts/eval-local.sh --local /path/to/other.gguf      # same server settings, another model
#   sh scripts/eval-local.sh --apple
#   sh scripts/eval-local.sh --url http://127.0.0.1:8711/v1 --model typeee-local
# Options: --suite all|typeee|kit  --repeat N  --out new.jsonl  --ids kit:10,typeee:03  --verbose
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/typeee-eval.XXXXXX")
trap 'rm -rf "$work"' EXIT
helper=$(bash scripts/fetch-llama-helper.sh)
# A sweep sets TYPEEE_EVAL_BIN so every model runs the same build, even while sources change.
binary=${TYPEEE_EVAL_BIN:-$work/eval}
if [ ! -x "$binary" ]; then
    xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx26.0 -strict-concurrency=complete \
        -module-cache-path "$work/modules" -parse-as-library \
        Sources/TypeeeCore/Provider*.swift Sources/TypeeeCore/LocalModel*.swift Sources/TypeeeCore/Vocabulary.swift \
        Sources/TypeeeCore/BedrockKey.swift scripts/eval/typeee-cases.swift scripts/eval-local.swift -o "$binary"
fi
# Set TYPEEE_LLAMA_SERVER= (empty) to use the runtime that setup installs, as the app does.
TYPEEE_LLAMA_SERVER="${TYPEEE_LLAMA_SERVER-$helper/llama-server}" "$binary" "$@"
