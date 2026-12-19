#!/bin/bash
# Packs build/Glance.app into build/Glance-<version>.dmg with an Applications shortcut.
source "$(dirname "$0")/common.sh"
APP="$BUILD/Glance.app"
[[ -d "$APP" ]] || { echo "Run scripts/build-app.sh first." >&2; exit 1; }
VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
DMG="$BUILD/Glance-$VERSION.dmg"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Glance.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "Glance" -srcfolder "$STAGE" -format ULFO -fs APFS "$DMG"
if [[ -n "${SIGN_IDENTITY:-}" && "$SIGN_IDENTITY" != "-" ]]; then codesign --timestamp --sign "$SIGN_IDENTITY" "$DMG"; fi
hdiutil verify -quiet "$DMG"
echo "$DMG"
shasum -a 256 "$DMG"
