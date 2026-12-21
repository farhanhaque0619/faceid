#!/bin/bash
# Builds build/Glance.app without Xcode.
#
#   ./scripts/build-app.sh                 release build for this Mac
#   ARCHS="arm64 x86_64" ./scripts/build-app.sh   universal build
#
# Environment:
#   SIGN_IDENTITY     "Developer ID Application: …"; default "-" (ad-hoc, local use only)
#   SIGN_KEYCHAIN     keychain that holds a self-signed identity, see make-keys.sh
#   PROVISIONING_PROFILE  Developer ID profile, needed for the Keychain key store
#   BUNDLE_ID, VERSION, BUILD_NUMBER
#   UPDATE_FEED, UPDATE_KEY   without both, the app has no updates and never connects
source "$(dirname "$0")/common.sh"
ARCHS="${ARCHS:-$(uname -m)}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
BUNDLE_ID="${BUNDLE_ID:-dev.glance.mac}"
VERSION="${VERSION:-$(project_version)}"
BUILD_NUMBER="${BUILD_NUMBER:-$VERSION}"
UPDATE_FEED="${UPDATE_FEED:-}"
UPDATE_KEY="${UPDATE_KEY:-}"
APP="$BUILD/Glance.app"
WORK="$BUILD/release"
mkdir -p "$WORK"

build_arch() {
  local arch="$1" out="$WORK/$1"
  mkdir -p "$out"
  compile_core "$arch" "$out" -O
  find "$ROOT/Glance" -name '*.swift' -print0 | xargs -0 swiftc "${APP_FLAGS[@]}" -O -whole-module-optimization \
    -target "$arch-apple-macos$DEPLOYMENT_TARGET" -sdk "$SDK" -I "$out" "$out/libGlanceCore.a" \
    -Xlinker -dead_strip -o "$out/Glance"
}

compile_model() {
  local source="$ROOT/Glance/Resources/Models/ArcFace.mlpackage" out="$WORK/ArcFace.mlmodelc"
  [[ -d "$out" && -z "$(find "$source" -newer "$out" -type f)" ]] && return
  swiftc -swift-version 6 -sdk "$SDK" -target "$(uname -m)-apple-macos$DEPLOYMENT_TARGET" -o "$WORK/compile-model" "$ROOT/Tools/CompileModel.swift"
  "$WORK/compile-model" "$source" "$out"
}

pids=()
for arch in $ARCHS; do build_arch "$arch" & pids+=($!); done
compile_model & pids+=($!)
for pid in "${pids[@]}"; do wait "$pid"; done

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
binaries=(); for arch in $ARCHS; do binaries+=("$WORK/$arch/Glance"); done
lipo -create "${binaries[@]}" -output "$APP/Contents/MacOS/Glance"
strip -x "$APP/Contents/MacOS/Glance"
cp -R "$WORK/ArcFace.mlmodelc" "$ROOT/Glance/Resources/Headphones" "$APP/Contents/Resources/"
cp "$ROOT/Glance/Resources/AppIcon.icns" "$ROOT/LICENSE" "$ROOT/THIRD-PARTY-NOTICES.md" "$APP/Contents/Resources/"
sed -e 's|\$(EXECUTABLE_NAME)|Glance|' -e "s|\$(PRODUCT_BUNDLE_IDENTIFIER)|$BUNDLE_ID|" -e "s|\$(MARKETING_VERSION)|$VERSION|" \
  -e "s|\$(CURRENT_PROJECT_VERSION)|$BUILD_NUMBER|" -e "s|\$(MACOSX_DEPLOYMENT_TARGET)|$DEPLOYMENT_TARGET|" \
  -e "s|\$(GLANCE_UPDATE_FEED)|$UPDATE_FEED|" -e "s|\$(GLANCE_UPDATE_KEY)|$UPDATE_KEY|" "$ROOT/Glance/Info.plist" > "$APP/Contents/Info.plist"
plutil -lint -s "$APP/Contents/Info.plist"

# The Keychain store needs an entitlement that only a provisioning profile can
# grant. Without one, the app protects its key with the Secure Enclave instead.
ENTITLEMENTS="$ROOT/Glance/Glance-adhoc.entitlements"
if [[ "$SIGN_IDENTITY" != "-" && -n "${PROVISIONING_PROFILE:-}" ]]; then
  cp "$PROVISIONING_PROFILE" "$APP/Contents/embedded.provisionprofile"
  team="$(security cms -D -i "$PROVISIONING_PROFILE" | plutil -extract TeamIdentifier.0 raw -)"
  ENTITLEMENTS="$WORK/Glance.entitlements"
  sed -e "s|\$(AppIdentifierPrefix)|$team.|" -e "s|\$(PRODUCT_BUNDLE_IDENTIFIER)|$BUNDLE_ID|" "$ROOT/Glance/Glance.entitlements" > "$ENTITLEMENTS"
fi
# Apple's timestamps are only of use with a Developer ID.
# The media helper is loaded by another program, so it is a file of its own.
signing=(--timestamp); [[ "$SIGN_IDENTITY" != "-" && -z "${SIGN_KEYCHAIN:-}" ]] || signing=(--timestamp=none)
[[ -z "${SIGN_KEYCHAIN:-}" ]] || signing+=(--keychain "$SIGN_KEYCHAIN")
"$ROOT/scripts/build-media-helper.sh" "$APP/Contents/Frameworks/libGlanceMedia.dylib" "${signing[@]}" --sign "$SIGN_IDENTITY"
codesign --force --options runtime "${signing[@]}" --entitlements "$ENTITLEMENTS" --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/Glance"), version $VERSION)"
