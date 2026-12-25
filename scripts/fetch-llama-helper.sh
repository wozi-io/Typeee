#!/bin/bash
# Fetch the pinned llama.cpp server for development and evaluations. The app never bundles it:
# setup downloads the same archive (LocalRuntime.pinned) so the app stays small.
#
#   bash scripts/fetch-llama-helper.sh               # prints .build/llama-helper
#
# Keep these values in step with LocalRuntime.pinned, then rerun the local eval
# (docs/local-model/testing-plan.md).
set -euo pipefail
cd "$(dirname "$0")/.."
tag=b11146
asset="llama-$tag-bin-macos-arm64.tar.gz"
sha256=1ad3f9eff80edb9dbef4259ad564d1720612ef7eea48fa4afed0e54f5f3d5711
files=(llama-server libllama-server-impl.dylib libllama-common.0.dylib libmtmd.0.dylib libllama.0.dylib
       libggml.0.dylib libggml-base.0.dylib libggml-cpu.0.dylib libggml-blas.0.dylib libggml-metal.0.dylib
       libggml-rpc.0.dylib LICENSE)
helper="$PWD/.build/llama-helper"

if [[ "$(cat "$helper/.tag" 2>/dev/null)" != "$tag" ]]; then
    work=$(mktemp -d "${TMPDIR:-/tmp}/typeee-llama.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    curl -fsSL --proto '=https' --retry 3 -o "$work/$asset" \
        "https://github.com/ggml-org/llama.cpp/releases/download/$tag/$asset"
    echo "$sha256  $work/$asset" | shasum -a 256 -c --quiet
    mkdir "$work/x"
    tar -xzf "$work/$asset" -C "$work/x"
    rm -rf "$helper.new"
    mkdir -p "$helper.new"
    for file in "${files[@]}"; do
        # The archive links versioned names to real files. Copy the files themselves.
        cp -L "$work/x/llama-$tag/$file" "$helper.new/$file"
    done
    xattr -cr "$helper.new"
    echo "$tag" > "$helper.new/.tag"
    rm -rf "$helper"
    mv "$helper.new" "$helper"
fi

printf '%s\n' "$helper"
