#!/bin/bash
# Checks the Dynamic Island in a running process: clicks, permissions, hangs and idle cost.
# Shows the island in the real notch for about half a minute. Changes no level.
source "$(dirname "$0")/common.sh"
OUT="$BUILD/island-tool"
compile_core "$(uname -m)" "$OUT" -O
find "$ROOT/Glance" -name '*.swift' ! -name Main.swift -print0 | xargs -0 swiftc "${APP_FLAGS[@]}" -O -whole-module-optimization \
  -target "$(uname -m)-apple-macos$DEPLOYMENT_TARGET" -sdk "$SDK" -I "$OUT" "$OUT/libGlanceCore.a" -o "$OUT/island-check" "$ROOT/Tools/IslandCheck.swift"
"$OUT/island-check" "$@"
