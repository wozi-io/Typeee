#!/bin/sh
# Run every candidate through Typeee's production path, one after another, on this Mac.
# Writes docs/local-model/runs/<date>-<label>.{txt,jsonl}. See docs/local-model/testing-plan.md.
set -u
cd "$(dirname "$0")/../.."
date=$(date +%Y%m%d)
out=docs/local-model/runs
mkdir -p "$out"
models="$HOME/Library/Application Support/Typeee/Models"
hf="$HOME/.cache/huggingface/hub"
repeat=${REPEAT:-3}
build=$(mktemp -d "${TMPDIR:-/tmp}/typeee-sweep.XXXXXX")
trap 'rm -rf "$build"' EXIT
export TYPEEE_EVAL_BIN="$build/eval"
git rev-parse --short HEAD > "$out/$date-commit.txt"; git status --short >> "$out/$date-commit.txt"
lookup="--spec-type ngram-simple --spec-ngram-simple-size-n 4 --spec-ngram-simple-size-m 8 --spec-draft-n-max 8"
run() {  # label, extra server flags, harness args...
    label=$1; extra=$2; shift 2
    [ -e "$out/$date-$label.jsonl" ] && { echo "skip $label (exists)"; return; }
    echo "== $label"
    TYPEEE_LLAMA_EXTRA="$extra" sh scripts/eval-local.sh "$@" --repeat "$repeat" --label "$label" \
        --out "$out/$date-$label.jsonl" > "$out/$date-$label.txt" 2>&1
    tail -12 "$out/$date-$label.txt"
}
run qwen35-4b-q4km "" --local "$models/Qwen3.5-4B-Q4_K_M.gguf"
run qwen35-4b-q4km-lookup "$lookup" --local "$models/Qwen3.5-4B-Q4_K_M.gguf"
run qwen35-2b-q4km "" --local "$models/Qwen3.5-2B-Q4_K_M.gguf"
e4b=$(ls "$hf"/models--unsloth--gemma-4-E4B-it-qat-GGUF/snapshots/*/gemma-4-E4B-it-qat-UD-Q4_K_XL.gguf)
run gemma4-e4b-qat "--swa-full" --local "$e4b"
run gemma4-e4b-qat-lookup "--swa-full $lookup" --local "$e4b"
run gemma4-12b-qat "--swa-full" --local "$(ls "$hf"/models--unsloth--gemma-4-12B-it-qat-GGUF/snapshots/*/gemma-4-12B-it-qat-UD-Q4_K_XL.gguf)"
run apple-fm "" --apple
