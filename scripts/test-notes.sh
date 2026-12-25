#!/bin/sh
# Opt-in live check of Typeee's Accessibility code against Apple Notes. It makes two throwaway
# notes in a folder of its own and deletes them afterwards. Writes never use the clipboard or
# the keyboard, unless `--paste` asks for Typeee's real paste, which saves the clipboard and
# restores it after each write. `--whole` rechecks the whole note on every read, as Typeee did
# before local checks. Unlock the screen first. The first run asks for Accessibility and for
# control of Notes. `sh scripts/test-notes.sh --apps` lists how each running app answers instead.
# Sign with TYPEEE_LOCAL_SIGN_IDENTITY to keep the permission across rebuilds. Without one, an ad
# hoc rebuild looks like a new app to macOS, so set TYPEEE_PROBE_REUSE=1 to run the last build.
set -eu
cd "$(dirname "$0")/.."
out="$PWD/.build/notes-probe"
app="$out/TypeeeNotesProbe.app"
work=$(mktemp -d "${TMPDIR:-/tmp}/typeee-notes.XXXXXX")
trap 'rm -rf "$work"' EXIT

build() {
    mkdir -p "$app/Contents/MacOS"
    cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>io.wozi.typeee.notes-probe</string>
    <key>CFBundleName</key><string>TypeeeNotesProbe</string>
    <key>CFBundleExecutable</key><string>TypeeeNotesProbe</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
    <key>NSAppleEventsUsageDescription</key><string>The probe makes and deletes its own test notes.</string>
</dict></plist>
PLIST
    # The app's diagnostics import TypeeeCore, so build it as a module first.
    xcrun swiftc -swift-version 6 -target arm64-apple-macosx26.0 -parse-as-library \
        -module-cache-path "$work/modules" -emit-library -static -emit-module -module-name TypeeeCore \
        -emit-module-path "$work/TypeeeCore.swiftmodule" Sources/TypeeeCore/*.swift -o "$work/libTypeeeCore.a"
    xcrun swiftc -swift-version 6 -target arm64-apple-macosx26.0 -strict-concurrency=complete -DTYPEEE_LOCAL_DIAGNOSTICS \
        -module-cache-path "$work/modules" -parse-as-library -I "$work" -L "$work" -lTypeeeCore \
        Sources/Typeee/AccessibilityAccess.swift Sources/Typeee/AccessibilityEditor.swift \
        Sources/Typeee/PasteboardLease.swift Sources/Typeee/PasteAction.swift Sources/Typeee/PasteShortcut.swift \
        Sources/Typeee/ReplacementLog.swift scripts/test-notes.swift -o "$app/Contents/MacOS/TypeeeNotesProbe"
    codesign --force --sign "${TYPEEE_LOCAL_SIGN_IDENTITY:--}" --timestamp=none "$app"
}

if [ "${TYPEEE_PROBE_REUSE:-}" = 1 ] && [ -x "$app/Contents/MacOS/TypeeeNotesProbe" ]; then
    echo "INFO  Running the last probe build, so its Accessibility permission still applies"
else
    build
fi
log="$work/probe.log"
: > "$log"
# Launch through LaunchServices, so macOS asks about the probe itself, not this shell.
open -W -n --stdout "$log" --stderr "$log" "$app" --args "$@"
cat "$log"
# open -W waits for termination but doesn't forward the probe's exit status.
if grep -q '^STOP ' "$log"; then exit 2; fi
grep -q '^RESULT PASS' "$log"
