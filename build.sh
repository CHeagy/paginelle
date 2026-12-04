#!/bin/bash
# Builds PDF Editor.app into ./dist
set -euo pipefail
cd "$(dirname "$0")"

APP="dist/PDF Editor.app"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

echo "==> Compiling"
swift build -c release --product PDFEditor
BIN="$(swift build -c release --show-bin-path)/PDFEditor"

echo "==> Rendering app icon"
"$BIN" --render-icon "$BUILD_DIR" >/dev/null
iconutil -c icns "$BUILD_DIR/AppIcon.iconset" -o "$BUILD_DIR/AppIcon.icns"

echo "==> Assembling bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PDFEditor"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp "$BUILD_DIR/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> Signing (ad-hoc)"
codesign --force --sign - --timestamp=none "$APP" 2>/dev/null

echo "==> Built $APP"
