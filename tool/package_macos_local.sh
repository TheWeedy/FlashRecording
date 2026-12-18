#!/bin/bash
# Local Apple Silicon build, ad hoc signed. Run flutter pub get first.
set -euo pipefail
cd "$(dirname "$0")/.."
flutter build macos --config-only --release --no-pub
xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner -configuration Release -derivedDataPath "$PWD/build/macos" -destination 'platform=macOS,arch=arm64' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES MACOSX_DEPLOYMENT_TARGET=14.0 CODE_SIGNING_ALLOWED=NO -quiet build
d=build/matrixfix
rm -rf "$d/image/recordmytime.app"
mkdir -p "$d/image"
app="$d/image/recordmytime.app"
ditto build/macos/Build/Products/Release/recordmytime.app "$app"
widget="$app/Contents/PlugIns/MatrixWidget.appex"
for framework in "$app"/Contents/Frameworks/*.framework; do
  codesign --force --sign - "$framework"
done
for bundle in "$app" "$widget"; do
  codesign -fs - --entitlements macos/MatrixCache/Cache.entitlements "$bundle/Contents/XPCServices/MatrixCache.xpc"
done
codesign -fs - --entitlements macos/MatrixWidget/Widget.entitlements "$widget"
codesign -fs - --entitlements macos/Runner/Release.entitlements "$app"
codesign --verify --strict --verbose=2 "$widget"
codesign --verify --deep --strict --verbose=2 "$app"
ln -sfn /Applications "$d/image/Applications"
hdiutil create -ov -volname 'RecordMyTime' -srcfolder "$d/image" -format UDZO "$d/RecordMyTime-macOS-arm64.dmg"
hdiutil verify "$d/RecordMyTime-macOS-arm64.dmg"
