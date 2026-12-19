#!/bin/bash
# Compiles and runs Tools/SignUpdate.swift. Used by make-keys.sh and release.sh.
source "$(dirname "$0")/common.sh"
OUT="$BUILD/check" TOOL="$BUILD/check/sign-update"
if [[ ! -x "$TOOL" || -n "$(find "$CORE_SOURCES" "$ROOT/Tools/SignUpdate.swift" -newer "$TOOL" -name '*.swift')" ]]; then
  [[ -f "$OUT/libGlanceCore.a" && -z "$(find "$CORE_SOURCES" -newer "$OUT/libGlanceCore.a" -name '*.swift')" ]] || compile_core "$(uname -m)" "$OUT" -O
  swiftc -swift-version 6 -parse-as-library -target "$(uname -m)-apple-macos$DEPLOYMENT_TARGET" -sdk "$SDK" -I "$OUT" "$OUT/libGlanceCore.a" -o "$TOOL" "$ROOT/Tools/SignUpdate.swift"
fi
"$TOOL" "$@"
