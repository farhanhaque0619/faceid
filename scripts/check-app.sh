#!/bin/bash
# Type-checks the app target. Faster than a full build.
source "$(dirname "$0")/common.sh"
OUT="$BUILD/check"
[[ -f "$OUT/libGlanceCore.a" && -z "$(find "$CORE_SOURCES" -newer "$OUT/libGlanceCore.a" -name '*.swift')" ]] || compile_core "$(uname -m)" "$OUT" -O
find "$ROOT/Glance" -name '*.swift' -print0 | xargs -0 swiftc -typecheck "${APP_FLAGS[@]}" -target "$(uname -m)-apple-macos$DEPLOYMENT_TARGET" -sdk "$SDK" -I "$OUT"
