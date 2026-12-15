#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
staging="$(mktemp -d "$PWD/build/integration.XXXXXX")"
cleanup() {
    pkill -f "^$fixture/Contents/MacOS/ClearMenu$" 2>/dev/null || true
    defaults delete local.clearmenu.integration visibility-v2 2>/dev/null || true
    rm -rf "$staging"
}
trap cleanup EXIT
app="$staging/ClearMenuTest.app"
fixture="$staging/MenuBarFixture.app"
for bundle in "$app" "$fixture"; do
    mkdir -p "$bundle/Contents/MacOS"
    cp native/Info.plist "$bundle/Contents/Info.plist"
done
plutil -replace CFBundleIdentifier -string local.clearmenu.integration "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string local.clearmenu.fixture "$fixture/Contents/Info.plist"
mkdir -p "$app/Contents/Resources/Web"
cp -R ui/dist/. "$app/Contents/Resources/Web/"

cat > "$staging/fixture.swift" <<'SWIFT'
import AppKit
let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
statusItem.button?.title = "CM"
application.run()
SWIFT
xcrun swiftc "$staging/fixture.swift" -o "$fixture/Contents/MacOS/ClearMenu"
xcrun clang -fobjc-arc -Wall -Wextra -c native/MenuBarBridge.m -o "$staging/MenuBarBridge.o"
xcrun swiftc -warnings-as-errors -swift-version 6 -D CLEARMENU_TEST -import-objc-header native/MenuBarBridge.h \
    native/main.swift native/LiveActivityMonitor.swift native/NativeMenuBar.swift "$staging/MenuBarBridge.o" -o "$app/Contents/MacOS/ClearMenu"
codesign --force --sign - "$fixture"
codesign --force --sign - "$app"
defaults delete local.clearmenu.integration visibility-v2 2>/dev/null || true
open -n -g -a "$fixture"
status=0
open -n -W --stdout "$staging/stdout" --stderr "$staging/stderr" -a "$app" || status=$?
cat "$staging/stdout" "$staging/stderr"
if [[ "$status" -ne 0 ]]; then exit "$status"; fi
grep -q '^PASS: native integration complete$' "$staging/stdout"
