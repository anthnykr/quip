#!/bin/bash
set -eu
cd "$(dirname "$0")"
app=build/Quip.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
blood build quip --emit staticlib --emit-header build/quip.h -o build/quip.a
cp Info.plist "$app/Contents/"
bash models/prepare.sh
mkdir -p build/Quip.iconset
for size in 16 32 128 256 512; do
  sips -Z "$size" Quip.png --out "build/Quip.iconset/icon_${size}x${size}.png" >/dev/null
  sips -Z "$((size * 2))" Quip.png --out "build/Quip.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns build/Quip.iconset -o "$app/Contents/Resources/Quip.icns"
clang -Ibuild -fobjc-arc -Wall -mmacosx-version-min=15.0 native/*.m build/quip.a \
  -framework AppKit -framework Carbon -framework Security -framework ServiceManagement \
  -framework UniformTypeIdentifiers -framework CoreML -framework Vision -framework CoreVideo \
  -framework ImageIO -framework CoreGraphics -framework Foundation -o "$app/Contents/MacOS/Quip"
codesign --force --sign "${SIGN_IDENTITY:--}" --entitlements Quip.entitlements "$app"
