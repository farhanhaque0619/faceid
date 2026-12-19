#!/bin/bash
# Builds a release that installed copies can update to. The version comes from
# MARKETING_VERSION in the Xcode project.
#
#   ./scripts/release.sh                      build into build/releases/<version>
#   ./scripts/release.sh --publish notes.md   build, then put it on GitHub
#
# Needs the keys from scripts/make-keys.sh, and gh for --publish.
source "$(dirname "$0")/common.sh"
source "$ROOT/Packaging/release.conf"
KEYS="${GLANCE_KEYS:-$HOME/Library/Application Support/Glance Release Keys}"
KEYCHAIN="$KEYS/signing.keychain-db"
VERSION="$(project_version)"
OUT="$BUILD/releases/$VERSION"
DOWNLOADS="https://github.com/$RELEASES_REPO/releases"
if [[ "${1:-}" == --publish ]]; then
  [[ -f "${2:-}" ]] || { echo "Give a file with the release notes." >&2; exit 1; }
  ! gh release view "v$VERSION" -R "$RELEASES_REPO" > /dev/null 2>&1 || { echo "$VERSION is out already. Raise MARKETING_VERSION." >&2; exit 1; }
fi

[[ "$("$ROOT/scripts/sign-update.sh" public-key "$KEYS/update-key")" == "$UPDATE_KEY" ]] ||
  { echo "The update key in $KEYS isn't the one in Packaging/release.conf. Existing copies would refuse this release." >&2; exit 1; }
/usr/bin/security -i <<< "unlock-keychain -p $(cat "$KEYS/signing-password") \"$KEYCHAIN\""

SIGN_IDENTITY="$(signing_identity "$KEYCHAIN")" SIGN_KEYCHAIN="$KEYCHAIN" ARCHS="${ARCHS:-arm64 x86_64}" VERSION="$VERSION" \
  UPDATE_FEED="$DOWNLOADS/latest/download/update.json" UPDATE_KEY="$UPDATE_KEY" "$ROOT/scripts/build-app.sh"
"$ROOT/scripts/make-dmg.sh"

mkdir -p "$OUT"
# The name stays the same, so one link always leads to the newest version.
mv "$BUILD/Glance-$VERSION.dmg" "$OUT/Glance.dmg"
rm -f "$OUT/Glance-$VERSION.zip"
ditto -c -k --keepParent "$BUILD/Glance.app" "$OUT/Glance-$VERSION.zip"
"$ROOT/scripts/sign-update.sh" sign "$KEYS/update-key" "$OUT/Glance-$VERSION.zip" dev.glance.mac "$VERSION" "$DEPLOYMENT_TARGET" \
  "$DOWNLOADS/download/v$VERSION/Glance-$VERSION.zip" "$DOWNLOADS/latest" > "$OUT/update.json"
ls -l "$OUT"

if [[ "${1:-}" == --publish ]]; then
  gh release create "v$VERSION" -R "$RELEASES_REPO" --title "Glance $VERSION" --notes-file "$2" --latest \
    "$OUT/Glance.dmg" "$OUT/Glance-$VERSION.zip" "$OUT/update.json"
fi
