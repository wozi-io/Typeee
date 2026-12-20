#!/bin/sh
# Run a llama-server preset for evaluating Typeee's local correction on Apple Silicon.
# The app manages its own bundled server (see LocalModelRuntime). This script is for evals only.
#
# Usage:
#   sh scripts/local-model.sh [preset] [--port PORT] [--lookup] [--ctx N] [--server PATH]
#
# Presets:
#   qwen3.5-4b   Qwen3.5-4B Q4_K_M (2.74 GB)   Typeee's built-in default for 16 GB Macs
#   qwen3.5-2b   Qwen3.5-2B Q4_K_M (1.28 GB)   8 GB candidate, not shipped
#   qwen3.5-9b   Qwen3.5-9B Q4_K_M (5.68 GB)   quality challenger
#   gemma4-e4b   Gemma 4 E4B QAT UD-Q4_K_XL (4.22 GB)
#   gemma4-12b   Gemma 4 12B QAT UD-Q4_K_XL (6.7 GB)
#
# Files already verified into ~/Library/Application Support/Typeee/Models are used directly.
# Otherwise llama-server fetches the pinned Hugging Face file into its own cache.
#
# Plain greedy decoding is the default. --lookup adds ngram prompt lookup, which stays an
# experiment until parity and the p95 bar in docs/local-model/testing-plan.md pass.
set -eu

server=${TYPEEE_LLAMA_SERVER:-}
preset=qwen3.5-4b
case "${1:-}" in -*|"") ;; *) preset=$1; shift ;; esac
port=8711
lookup=0
ctx=8192
while [ $# -gt 0 ]; do
    case "$1" in
        --port) port=$2; shift 2 ;;
        --lookup) lookup=1; shift ;;
        --ctx) ctx=$2; shift 2 ;;
        --server) server=$2; shift 2 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done
if [ -z "$server" ]; then
    if [ -x .build/llama-helper/llama-server ]; then server=.build/llama-helper/llama-server
    else server=$(command -v llama-server || true)
    fi
fi
[ -n "$server" ] && [ -x "$server" ] || { echo "llama-server not found. Run scripts/fetch-llama-helper.sh" >&2; exit 1; }

models="$HOME/Library/Application Support/Typeee/Models"
extra=""
case "$preset" in
    qwen3.5-4b) file=Qwen3.5-4B-Q4_K_M.gguf; hf=unsloth/Qwen3.5-4B-GGUF:Q4_K_M ;;
    qwen3.5-2b) file=Qwen3.5-2B-Q4_K_M.gguf; hf=unsloth/Qwen3.5-2B-GGUF:Q4_K_M ;;
    qwen3.5-9b) file=Qwen3.5-9B-Q4_K_M.gguf; hf=unsloth/Qwen3.5-9B-GGUF:Q4_K_M ;;
    gemma4-e4b) file=gemma-4-E4B-it-qat-UD-Q4_K_XL.gguf; hf=unsloth/gemma-4-E4B-it-qat-GGUF:UD-Q4_K_XL; extra=--swa-full ;;
    gemma4-12b) file=gemma-4-12B-it-qat-UD-Q4_K_XL.gguf; hf=unsloth/gemma-4-12B-it-qat-GGUF:UD-Q4_K_XL; extra=--swa-full ;;
    *) echo "Unknown preset: $preset" >&2; exit 2 ;;
esac
if [ -f "$models/$file" ]; then set -- -m "$models/$file"; else set -- -hf "$hf"; fi

set -- "$@" --alias typeee-local --no-mmproj --host 127.0.0.1 --port "$port" \
    --no-webui --no-slots -ngl all -fa on -np 1 -c "$ctx" --jinja \
    --cache-prompt --cache-ram 128 --ctx-checkpoints 4 --sleep-idle-seconds 300 \
    --reasoning off \
    --temp 0 --repeat-penalty 1 --presence-penalty 0 --frequency-penalty 0
[ -z "$extra" ] || set -- "$@" "$extra"
if [ "$lookup" -eq 1 ]; then
    set -- "$@" --spec-type ngram-simple --spec-ngram-simple-size-n 4 --spec-ngram-simple-size-m 8 --spec-draft-n-max 8
fi

echo "Preset $preset on http://127.0.0.1:$port/v1 (model typeee-local, lookup $lookup, ctx $ctx)" >&2
exec "$server" "$@"
