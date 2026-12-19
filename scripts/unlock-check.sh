#!/bin/bash
# Runs the unlock coordinator against a simulated Mac: wrong passwords, Touch ID
# at awkward moments, forged messages, fast user switching. Types nothing.
source "$(dirname "$0")/common.sh"
ARCH="$(uname -m)"
OUT="$BUILD/unlock-check"
compile_core "$ARCH" "$OUT" -O -enable-testing
find "$ROOT/Glance" -name '*.swift' ! -name Main.swift -print0 | xargs -0 swiftc "${APP_FLAGS[@]}" -Onone \
  -target "$ARCH-apple-macos$DEPLOYMENT_TARGET" -sdk "$SDK" -I "$OUT" "$OUT/libGlanceCore.a" -o "$OUT/unlock-check" "$ROOT/Tools/UnlockCheck.swift"
"$OUT/unlock-check"
