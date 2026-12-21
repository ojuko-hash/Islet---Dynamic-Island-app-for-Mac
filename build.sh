#!/bin/bash
# Builds Islet.app into ./build. Usage: ./build.sh [--install] [--run]
set -euo pipefail
cd "$(dirname "$0")"
. Scripts/sdk.sh

swift build -c release

APP=build/Islet.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Islet "$APP/Contents/MacOS/Islet"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Now-playing helper (runs inside /usr/bin/perl; see Helper/IsletMediaHelper.m)
clang -dynamiclib -fobjc-arc -O2 -mmacosx-version-min=14.0 -framework Foundation \
  Helper/IsletMediaHelper.m -o "$APP/Contents/Resources/IsletMediaHelper.dylib"
codesign --force --sign - "$APP/Contents/Resources/IsletMediaHelper.dylib"

if [ ! -f Resources/AppIcon.icns ]; then
  TMP=$(mktemp -d)
  swift Scripts/make_icon.swift "$TMP/AppIcon.iconset"
  iconutil -c icns "$TMP/AppIcon.iconset" -o Resources/AppIcon.icns
  rm -rf "$TMP"
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

codesign --force --sign - "$APP"
echo "✓ Built $APP"

for arg in "$@"; do
  case "$arg" in
    --install)
      pkill -x Islet 2>/dev/null || true
      rm -rf /Applications/Islet.app
      cp -R "$APP" /Applications/
      APP=/Applications/Islet.app
      echo "✓ Installed to /Applications"
      ;;
    --run)
      pkill -x Islet 2>/dev/null || true
      sleep 0.3
      open "$APP"
      ;;
  esac
done
