#!/bin/bash
# Package a local development build without changing a v1 installation.
set -euo pipefail
cd "$(dirname "$0")/.."
usage() { echo "Usage: $0 [debug|release] [--diagnostics|--no-diagnostics]" >&2; exit 2; }
configuration=debug
case "${1:-}" in debug|release) configuration="$1"; shift ;; esac
[ "$#" -le 1 ] || usage
# Local development builds include diagnostics even when optimized.
case "${1:-}" in
    ""|--diagnostics) swift build -c "$configuration" --product Typeee -Xswiftc -DTYPEEE_LOCAL_DIAGNOSTICS ;;
    --no-diagnostics) swift build -c "$configuration" --product Typeee ;;
    *) usage ;;
esac
bin="$(swift build -c "$configuration" --show-bin-path)"
destination="$PWD/.build/Typeee.app"
staging="$(mktemp -d "$PWD/.build/Typeee-local.XXXXXX")"
app="$staging/Typeee.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin/Typeee" "$app/Contents/MacOS/Typeee"
install -m 644 Resources/Info.plist "$app/Contents/Info.plist"
install -m 644 Resources/*.pdf Resources/AppIcon.icns "$app/Contents/Resources/"
# Use the same Apple Development identity on successive builds when available.
# If the requested identity is missing, fail without touching the current copy.
codesign --force --sign "${TYPEEE_LOCAL_SIGN_IDENTITY:--}" --timestamp=none "$app"
codesign --verify --strict "$app"
# Keep LaunchServices pointed at one location and never overwrite running code in place.
swift -e '
import Foundation
let source = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = URL(fileURLWithPath: CommandLine.arguments[2])
let fm = FileManager.default
if fm.fileExists(atPath: destination.path) {
    _ = try fm.replaceItemAt(destination, withItemAt: source)
} else {
    try fm.moveItem(at: source, to: destination)
}
' "$app" "$destination"
rmdir "$staging"
codesign --verify --strict "$destination"
printf '%s\n' "$destination"

