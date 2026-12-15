#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

npm_command=(npm)
if [[ -n "${CLEARMENU_NPM_CLI:-}" ]]; then
    npm_command=(node "$CLEARMENU_NPM_CLI")
fi
"${npm_command[@]}" --prefix ui ci --no-audit --no-fund
"${npm_command[@]}" --prefix ui run build

app="build/ClearMenu.app"
staging="$(mktemp -d)"
signing_keychain=""
cleanup() {
    if [[ -n "$signing_keychain" ]]; then security lock-keychain "$signing_keychain" || true; fi
    rm -rf "$staging"
}
trap cleanup EXIT
bundle="$staging/ClearMenu.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources/Web"
cp native/Info.plist "$bundle/Contents/"
cp -R ui/dist/. "$bundle/Contents/Resources/Web/"
iconset="$staging/ClearMenu.iconset"
mkdir -p "$iconset"
sips -s format png ui/src/assets/clearmenu.svg --out "$staging/logo.png" >/dev/null
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$staging/logo.png" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$staging/logo.png" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$bundle/Contents/Resources/ClearMenu.icns"
sparkle="build/sparkle"
mkdir -p "$sparkle" "$bundle/Contents/Frameworks"
archive="$sparkle/Sparkle-2.11.0.tar.xz"
if [[ ! -f "$archive" ]]; then
    curl -fLsS --retry 3 https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-2.11.0.tar.xz -o "$archive"
fi
echo "34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e  $archive" | shasum -a 256 -c -
tar xf "$archive" -C "$sparkle" Sparkle.framework bin LICENSE
framework="$bundle/Contents/Frameworks/Sparkle.framework"
ditto "$sparkle/Sparkle.framework" "$framework"
cp "$sparkle/LICENSE" "$bundle/Contents/Resources/Sparkle-LICENSE"
xcrun clang -fobjc-arc -Wall -Wextra -c native/MenuBarBridge.m -o "$staging/MenuBarBridge.o"
xcrun swiftc -F "$sparkle" -Xlinker -rpath -Xlinker @executable_path/../Frameworks -warnings-as-errors -swift-version 6 -O -import-objc-header native/MenuBarBridge.h \
    native/main.swift native/LiveActivityMonitor.swift native/NativeMenuBar.swift "$staging/MenuBarBridge.o" -o "$bundle/Contents/MacOS/ClearMenu"
identity_dir="${CLEARMENU_SIGNING_DIR:-$HOME/Library/Application Support/ClearMenu/Signing}"
if [[ -n "${CLEARMENU_DEVELOPER_ID:-}" ]]; then
    sign=(codesign --force --sign "$CLEARMENU_DEVELOPER_ID" --options runtime --timestamp)
    version="$framework/Versions/B"
    for component in "$version"/XPCServices/*.xpc "$version/Autoupdate" "$version/Updater.app" "$framework" "$bundle"; do
        "${sign[@]}" "$component"
    done
elif [[ -s "$identity_dir/identity.sha1" && -e "$identity_dir/ClearMenu.keychain-db" ]]; then
    signing_keychain="$identity_dir/ClearMenu.keychain-db"
    security unlock-keychain -p "$(cat "$identity_dir/keychain-password")" "$signing_keychain"
    identity="$(cat "$identity_dir/identity.sha1")"
    requirement="identifier \"local.clearmenu\" and certificate leaf = H\"$identity\""
    codesign --force --keychain "$signing_keychain" --sign "$identity" --identifier local.clearmenu \
        -r="designated => $requirement" "$bundle"
    codesign --verify --strict -R="$requirement" "$bundle"
else
    codesign --force --sign - --identifier local.clearmenu "$bundle"
fi
codesign --verify --deep --strict "$bundle"
mkdir -p build
rm -rf "$app"
mv "$bundle" "$app"
codesign --verify --deep --strict "$app"
printf '%s\n' "$PWD/$app"
