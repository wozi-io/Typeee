#!/bin/bash
# The signing key is imported only on the short-lived GitHub-hosted runner.
set -euo pipefail
umask 077
: "${IMAGE:?Set IMAGE to the planned disk image name}"
[[ "$RUNNER_OS" == macOS && "$RUNNER_ARCH" == ARM64 ]] || exit 1
: "${DEVELOPER_ID_P12_BASE64:?Set DEVELOPER_ID_P12_BASE64 in macos-release}"
: "${DEVELOPER_ID_PASSWORD:?Set DEVELOPER_ID_PASSWORD in macos-release}"
dir=$(mktemp -d "$RUNNER_TEMP/typeee.XXXXXXXX")
kc="$dir/build.keychain-db"
password=$(openssl rand -hex 32)
original=()
while IFS= read -r item; do original+=("$item"); done < <(security list-keychains -d user | sed 's/^[[:space:]]*"//;s/"$//')
cleanup() {
    security list-keychains -d user -s "${original[@]}" || true
    security delete-keychain "$kc" >/dev/null 2>&1 || true
    rm -rf "$dir"
}
trap cleanup EXIT
printf '%s' "$DEVELOPER_ID_P12_BASE64" | base64 -D > "$dir/signing.p12"
unset DEVELOPER_ID_P12_BASE64
security create-keychain -p "$password" "$kc"
security set-keychain-settings -lut 3600 "$kc"
security unlock-keychain -p "$password" "$kc"
security import "$dir/signing.p12" -P "$DEVELOPER_ID_PASSWORD" -k "$kc" -T /usr/bin/codesign >/dev/null
unset DEVELOPER_ID_PASSWORD
rm "$dir/signing.p12"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$kc" >/dev/null
security list-keychains -d user -s "$kc" "${original[@]}"
unset password
image=$(bash scripts/build-distribution.sh "$CHANNEL")
[[ -f "$image" && "$image" == "$PWD"/.build/distribution/*/"$IMAGE" ]]
cp "$image" "$RUNNER_TEMP/$IMAGE"
