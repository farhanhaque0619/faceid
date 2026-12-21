#!/bin/bash
# Checks Now Playing with two silent stand-in players. For about half a minute macOS sees
# them as media apps, so the play key may go to them meanwhile. Don't run it while listening
# to something.
source "$(dirname "$0")/common.sh"
OUT="$BUILD/island-tool" ARCH="$(uname -m)"
STAGE="$(cd "$(mktemp -d)" && pwd -P)"
finish() { pkill -f "$STAGE/Player" 2>/dev/null || true; rm -rf "${STAGE:?}"; }
trap finish EXIT
compile_core "$ARCH" "$OUT" -O
find "$ROOT/Glance" -name '*.swift' ! -name Main.swift -print0 | xargs -0 swiftc "${APP_FLAGS[@]}" -Onone \
  -target "$ARCH-apple-macos$DEPLOYMENT_TARGET" -sdk "$SDK" -I "$OUT" "$OUT/libGlanceCore.a" -o "$OUT/media-check" "$ROOT/Tools/MediaCheck.swift" &
compile=$!
"$ROOT/scripts/build-media-helper.sh" "$STAGE/libGlanceMedia.dylib"
swiftc -swift-version 6 -default-isolation MainActor -parse-as-library -target "$ARCH-apple-macos$DEPLOYMENT_TARGET" -sdk "$SDK" -o "$STAGE/player" "$ROOT/Tools/StandInPlayer.swift"
for name in A B; do
  app="$STAGE/Player $name.app"
  mkdir -p "$app/Contents/MacOS"
  cp "$STAGE/player" "$app/Contents/MacOS/Player"
  plutil -create xml1 "$app/Contents/Info.plist"
  for pair in "CFBundleIdentifier=dev.glance.standin.$name" "CFBundleName=Player $name" CFBundleExecutable=Player CFBundlePackageType=APPL LSUIElement=1; do
    plutil -insert "${pair%%=*}" -string "${pair#*=}" "$app/Contents/Info.plist"
  done
  codesign --force --sign - "$app" 2>/dev/null
done
wait "$compile"
for name in A B; do open -g "$STAGE/Player $name.app"; done
for _ in $(seq 100); do [[ -f "$STAGE/Player A.log" && -f "$STAGE/Player B.log" ]] && break; sleep 0.1; done
"$OUT/media-check" "$STAGE"
