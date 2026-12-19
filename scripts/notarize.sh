#!/bin/bash
# Notarizes and staples the DMG made by make-dmg.sh.
#
# Once, store your Apple credentials (asks for an app-specific password):
#   xcrun notarytool store-credentials glance-notary --apple-id <you> --team-id <TEAMID>
source "$(dirname "$0")/common.sh"
PROFILE="${NOTARY_PROFILE:-glance-notary}"
VERSION="$(plutil -extract CFBundleShortVersionString raw "$BUILD/Glance.app/Contents/Info.plist")"
DMG="$BUILD/Glance-$VERSION.dmg"
xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
spctl --assess --type open --context context:primary-signature --verbose "$DMG"
