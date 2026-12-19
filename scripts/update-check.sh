#!/bin/bash
# Runs the updater and its installer against good, damaged, forged and outdated
# versions of a stand-in app. Uses throwaway keys and no network.
source "$(dirname "$0")/common.sh"
ARCH="$(uname -m)"
OUT="$BUILD/update-check"
STAGE="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$STAGE"' EXIT

compile_core "$ARCH" "$OUT" -O
find "$ROOT/Glance" -name '*.swift' ! -name Main.swift -print0 | xargs -0 swiftc "${APP_FLAGS[@]}" -Onone \
  -target "$ARCH-apple-macos$DEPLOYMENT_TARGET" -sdk "$SDK" -I "$OUT" "$OUT/libGlanceCore.a" -o "$OUT/update-check" "$ROOT/Tools/UpdateCheck.swift" &
compile=$!

# Two certificates with the same name. Only the first one is "ours".
for owner in ours theirs; do GLANCE_KEYS="$STAGE/$owner" "$ROOT/scripts/make-keys.sh" > /dev/null; done
sign() {
  local keychain="$STAGE/$1/signing.keychain-db"
  codesign --force --options runtime --timestamp=none --keychain "$keychain" --sign "$(signing_identity "$keychain")" "$2" 2>/dev/null
}
cat > "$STAGE/main.swift" <<'SWIFT'
import Foundation
let folder = Bundle.main.bundleURL.deletingLastPathComponent()
try Data().write(to: folder.appending(path: "started"))
SWIFT
swiftc -target "$ARCH-apple-macos$DEPLOYMENT_TARGET" -sdk "$SDK" -o "$STAGE/main" "$STAGE/main.swift"

# make <folder> <version> <bundle id> <ours|theirs|adhoc|unsigned>
make() {
  local app="$STAGE/$1/Glance.app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp "$STAGE/main" "$app/Contents/MacOS/Glance"
  echo "version $2" > "$app/Contents/Resources/note.txt"
  plutil -create xml1 "$app/Contents/Info.plist"
  for pair in "CFBundleIdentifier=$3" "CFBundleShortVersionString=$2" CFBundleExecutable=Glance CFBundlePackageType=APPL LSUIElement=1; do
    plutil -insert "${pair%%=*}" -string "${pair#*=}" "$app/Contents/Info.plist"
  done
  case "$4" in
    adhoc) codesign --force --sign - "$app" 2>/dev/null ;;
    unsigned) codesign --remove-signature "$app/Contents/MacOS/Glance" ;;
    *) sign "$4" "$app" ;;
  esac
}
pack() { ditto -c -k "$STAGE/$1" "$STAGE/$1.zip"; }

ID=dev.glance.updatetest
make installed 1.0.0 $ID ours
make adhoc-installed 1.0.0 $ID adhoc
make reopen 1.0.0 dev.glance.reopentest ours
make good 1.1.0 $ID ours; pack good
make old 0.9.0 $ID ours; pack old
make other-id 1.1.0 dev.other.app ours; pack other-id
make other-certificate 1.1.0 $ID theirs; pack other-certificate
make adhoc 1.1.0 $ID adhoc; pack adhoc
make unsigned 1.1.0 $ID unsigned; pack unsigned
make tampered 1.1.0 $ID ours; echo changed > "$STAGE/tampered/Glance.app/Contents/Resources/note.txt"; pack tampered
make extra 1.1.0 $ID ours; echo hello > "$STAGE/extra/README.txt"; pack extra
mkdir "$STAGE/link"; ln -s "$STAGE/good/Glance.app" "$STAGE/link/Glance.app"; pack link

wait "$compile"
"$OUT/update-check" "$STAGE"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$STAGE/reopen/Glance.app" 2>/dev/null || true
