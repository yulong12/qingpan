#!/bin/sh
set -eu
cd "$(dirname "$0")"
app=build/QingPan.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
xcrun swiftc -swift-version 5 -parse-as-library -O -target "$(uname -m)-apple-macosx14.0" ../ios/Drive/Library.swift QingPan.swift -o "$app/Contents/MacOS/QingPan"
mkdir -p build/AppIcon.iconset
for n in 16 32 128 256 512; do
  sips -z "$n" "$n" ../ios/Drive/Assets.xcassets/AppIcon.appiconset/Icon.png --out "build/AppIcon.iconset/icon_${n}x${n}.png" >/dev/null
  double=$((n*2))
  sips -z "$double" "$double" ../ios/Drive/Assets.xcassets/AppIcon.appiconset/Icon.png --out "build/AppIcon.iconset/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns build/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
ditto -c -k --keepParent "$app" build/QingPan-macOS.zip
