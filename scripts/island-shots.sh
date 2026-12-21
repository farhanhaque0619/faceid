#!/bin/bash
# Pictures of every island state and of its movements, in build/island or the given folder.
# With "close" as the second argument, only the pages up close.
source "$(dirname "$0")/common.sh"
OUT="$BUILD/island-tool"
compile_core "$(uname -m)" "$OUT" -O
find "$ROOT/Glance" -name '*.swift' ! -name Main.swift -print0 | xargs -0 swiftc "${APP_FLAGS[@]}" -Onone -j "$JOBS" \
  -target "$(uname -m)-apple-macos$DEPLOYMENT_TARGET" -sdk "$SDK" -I "$OUT" "$OUT/libGlanceCore.a" -o "$OUT/island-shots" "$ROOT/Tools/IslandShots.swift"
"$OUT/island-shots" "${1:-$BUILD/island}" "${@:2}"
