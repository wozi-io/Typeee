#!/bin/bash
# Fetch the SDK and matching CLI tools only for distribution builds.
set -euo pipefail
cd "$(dirname "$0")/.."
version=2.10.1
sha256=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
dir="$PWD/.build/distribution"
mkdir -p "$dir"
archive="$dir/Sparkle-$version.tar.xz"
stage=$(mktemp -d "$dir/sdk.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
if [[ ! -f "$archive" ]]; then
    curl -q --fail --location --proto '=https' --proto-redir '=https' --retry 2 \
        -o "$stage/sdk.tar.xz" "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz"
    echo "$sha256  $stage/sdk.tar.xz" | shasum -a 256 -c - >&2
    mv "$stage/sdk.tar.xz" "$archive"
fi
echo "$sha256  $archive" | shasum -a 256 -c - >&2
# Extract from the verified archive each time, including for offline rebuilds.
mkdir "$stage/SDK"
tar -xf "$archive" -C "$stage/SDK"
test -f "$stage/SDK/Sparkle.framework/Sparkle"
test -x "$stage/SDK/bin/generate_appcast"
codesign --verify --deep --strict "$stage/SDK/Sparkle.framework"
destination="$dir/Sparkle-$version"
if [[ -e "$destination" ]]; then mv "$destination" "$stage/old"; fi
mv "$stage/SDK" "$destination"
printf '%s\n' "$destination"

