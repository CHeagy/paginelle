#!/bin/bash
# Builds Paginelle.app into ./dist
set -euo pipefail
cd "$(dirname "$0")"

APP="dist/Paginelle.app"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

echo "==> Compiling"
swift build -c release --product PDFEditor
BIN="$(swift build -c release --show-bin-path)/PDFEditor"

echo "==> Making app icon"
# Resources/AppIcon.png is the 1024 x 1024 icon; macOS wants it at each size.
SET="$BUILD_DIR/AppIcon.iconset"
mkdir -p "$SET"
for size in 16 32 128 256 512; do
    sips -z $size $size Resources/AppIcon.png --out "$SET/icon_${size}x${size}.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) Resources/AppIcon.png --out "$SET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o "$BUILD_DIR/AppIcon.icns"

echo "==> Assembling bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Paginelle"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp "$BUILD_DIR/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# The accent colour (the icon's ribbon blue) for standard controls.
xcrun actool Resources/Assets.xcassets --compile "$APP/Contents/Resources" --platform macosx \
    --minimum-deployment-target 14.0 --accent-color AccentColor \
    --output-partial-info-plist "$BUILD_DIR/assets.plist" >/dev/null
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> Signing (ad-hoc)"
codesign --force --sign - --timestamp=none "$APP" 2>/dev/null

echo "==> Built $APP"
