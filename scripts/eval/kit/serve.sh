#!/bin/sh
# Start a single, loopback-only test server. Supply an existing text GGUF.
set -eu
: "${1:?Usage: sh serve.sh /path/to/model.gguf [plain|lookup|diagnostic]}"
if ! test -f "$1"; then echo 'GGUF file not found' >&2; exit 2; fi
weights=$1
mode=${2:-plain}
test "$#" -le 2 || exit 2
set -- -m "$weights" --alias typeee --host 127.0.0.1 --port "${TYPEEE_PORT:-8080}" \
  --no-webui --no-slots -ngl all -fa on -np 1 -c "${TYPEEE_CTX:-4096}" \
  --jinja --cache-prompt --cache-ram 128 --ctx-checkpoints 4 \
  --temp 0 --repeat-penalty 1 --presence-penalty 0 --frequency-penalty 0 \
  --sleep-idle-seconds "${TYPEEE_IDLE:-180}"
case "$mode" in
  plain) set -- "$@" --reasoning off --chat-template-kwargs '{"enable_thinking":false}' ;;
  lookup) set -- "$@" --reasoning off --chat-template-kwargs '{"enable_thinking":false}' \
          --spec-type ngram-simple --spec-ngram-simple-size-n 4 --spec-ngram-simple-size-m 8 --spec-draft-n-max 8 ;;
  diagnostic) set -- "$@" --reasoning auto ;;
  *) echo 'Expected plain, lookup or diagnostic' >&2; exit 2 ;;
esac
# Optional auth is read from LLAMA_API_KEY by llama-server, not placed in argv.
exec llama-server "$@"
