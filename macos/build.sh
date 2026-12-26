#!/bin/sh
# Builds dist/APIBalancePet.app (universal when both toolchains are available),
# optionally a DMG, and SHA256SUMS.txt. Run on macOS with Xcode command line tools.
set -eu
cd "$(dirname "$0")"

VERSION=4.0.1
OUT=dist
APP="$OUT/APIBalancePet.app"
NAME=APIBalancePet

rm -rf "$APP" "$OUT/.stage"
mkdir -p "$OUT/.stage" "$APP/Contents/MacOS" "$APP/Contents/Resources"

swift build -c release
cp ".build/release/$NAME" "$APP/Contents/MacOS/$NAME"

cp AppBundle/Info.plist "$APP/Contents/Info.plist"
cp AppBundle/pet.icns "$APP/Contents/Resources/pet.icns"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion 14.0" "$APP/Contents/Info.plist"
codesign --force --options runtime --deep --sign "$(sh signing-identity.sh)" "$APP"

ZIP="$OUT/$NAME-$VERSION-macOS-$(uname -m).zip"
rm -f "$ZIP"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

if [ "${1:-}" = "--dmg" ]; then
  DMG="$OUT/$NAME-v$VERSION-macOS-$(uname -m).dmg"
  STAGE="$OUT/.stage/dmg"
  mkdir -p "$STAGE"
  /usr/bin/ditto "$APP" "$STAGE/$NAME.app"
  ln -s /Applications "$STAGE/Applications"
  cp ../LICENSE "$STAGE/LICENSE.txt" 2>/dev/null || cp LICENSE "$STAGE/LICENSE.txt"
  /usr/bin/hdiutil create -volname "$NAME" -srcfolder "$STAGE" -fs HFS+ -ov -format UDZO "$DMG" >/dev/null
  rm -rf "$STAGE"
fi

(cd "$OUT" && shasum -a 256 $(ls | grep -E "\.(zip|dmg)$") > SHA256SUMS.txt)
rm -rf "$OUT/.stage"
echo "Built:"; ls -1 "$OUT"
