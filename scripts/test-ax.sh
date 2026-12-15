#!/bin/sh
# Opt-in local smoke test. Uses only a disposable synthetic AppKit text view.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/typeee-ax.XXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/TypeeeAXFixture.app"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>io.wozi.typeee.ax-fixture</string>
    <key>CFBundleExecutable</key><string>TypeeeAXFixture</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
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
    Sources/Typeee/ReplacementLog.swift scripts/test-ax.swift -o "$work/runner"
cp "$work/runner" "$app/Contents/MacOS/TypeeeAXFixture"
codesign --force --sign - --timestamp=none "$app"
TMPDIR="$work/" "$work/runner" "$app"
