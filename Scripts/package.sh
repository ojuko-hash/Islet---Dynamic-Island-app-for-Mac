#!/bin/bash
# Packages Islet for sharing: a universal (Apple Silicon + Intel) Islet.app inside
# dist/Islet-<version>.dmg, plus dist/Islet-<version>-source.zip.
#
#   ./Scripts/package.sh
#
# Optional, for apps that open without the "can't be verified" prompt (needs a paid Apple
# Developer account):
#   SIGN_ID="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=islet ./Scripts/package.sh
# where NOTARY_PROFILE was created once with:
#   xcrun notarytool store-credentials islet --apple-id you@example.com --team-id TEAMID
set -euo pipefail
cd "$(dirname "$0")/.."
. Scripts/sdk.sh

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
SIGN_ID="${SIGN_ID:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
DIST=dist
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

# Each gets its own folder: Swift's newer build system would put both in the same place.
build() { swift build -c release --triple "$1-apple-macosx14.0" --scratch-path ".build/package-$1" "${@:2}"; }
echo "→ Building for Apple Silicon and Intel"
build arm64 & ARM=$!
build x86_64 & INTEL=$!
wait $ARM; wait $INTEL

APP="$STAGE/dmg/Islet.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create \
  "$(build arm64 --show-bin-path)/Islet" \
  "$(build x86_64 --show-bin-path)/Islet" \
  -output "$APP/Contents/MacOS/Islet"
cp Resources/Info.plist "$APP/Contents/Info.plist"

if [ ! -f Resources/AppIcon.icns ]; then
  swift Scripts/make_icon.swift "$STAGE/AppIcon.iconset"
  iconutil -c icns "$STAGE/AppIcon.iconset" -o Resources/AppIcon.icns
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

echo "→ Building the media helper (universal)"
clang -dynamiclib -fobjc-arc -O2 -mmacosx-version-min=14.0 -arch arm64 -arch x86_64 \
  -framework Foundation Helper/IsletMediaHelper.m -o "$APP/Contents/Resources/IsletMediaHelper.dylib"

echo "→ Signing ($([ "$SIGN_ID" = "-" ] && echo "ad-hoc" || echo "$SIGN_ID"))"
if [ "$SIGN_ID" = "-" ]; then
  codesign --force --sign - "$APP/Contents/Resources/IsletMediaHelper.dylib"
  codesign --force --sign - "$APP"
else
  codesign --force --timestamp --options runtime --sign "$SIGN_ID" "$APP/Contents/Resources/IsletMediaHelper.dylib"
  codesign --force --timestamp --options runtime --entitlements Packaging/Islet.entitlements --sign "$SIGN_ID" "$APP"
fi
codesign --verify --deep --strict "$APP"

echo "→ Making the disk image"
ln -s /Applications "$STAGE/dmg/Applications"
cp "Packaging/READ ME FIRST.txt" "$STAGE/dmg/"
mkdir -p "$DIST"
DMG="$DIST/Islet-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -quiet -volname "Islet $VERSION" -srcfolder "$STAGE/dmg" -fs HFS+ -format UDZO -ov "$DMG"

if [ "$SIGN_ID" != "-" ]; then
  codesign --force --timestamp --sign "$SIGN_ID" "$DMG"
  if [ -n "$NOTARY_PROFILE" ]; then
    echo "→ Notarizing (this can take a few minutes)"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
  fi
fi

echo "→ Zipping the source"
SRC="$DIST/Islet-$VERSION-source.zip"
rm -f "$SRC"
zip -qr "$SRC" Package.swift build.sh README.md LICENSE Sources Helper Resources Scripts Packaging -x "*.DS_Store"

echo
echo "✓ $DMG ($(du -h "$DMG" | cut -f1 | xargs))"
echo "✓ $SRC ($(du -h "$SRC" | cut -f1 | xargs))"
