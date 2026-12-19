#!/bin/bash
# Renders every screen with sample data to build/snapshots, or to the given folder.
source "$(dirname "$0")/common.sh"
OUT="$BUILD/check"
[[ -f "$OUT/libGlanceCore.a" && -z "$(find "$CORE_SOURCES" -newer "$OUT/libGlanceCore.a" -name '*.swift')" ]] || compile_core "$(uname -m)" "$OUT" -O
find "$ROOT/Glance" -name '*.swift' ! -name Main.swift -print0 | xargs -0 swiftc "${APP_FLAGS[@]}" -Onone \
  -target "$(uname -m)-apple-macos$DEPLOYMENT_TARGET" -sdk "$SDK" -I "$OUT" "$OUT/libGlanceCore.a" -o "$BUILD/check/snapshots" "$ROOT/Tools/Snapshots.swift"
"$BUILD/check/snapshots" "${1:-$BUILD/snapshots}" "$ROOT/Glance/Resources/AppIcon.icns"
