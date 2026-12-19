#!/bin/bash
# Runs synthetic 3D heads, printed photos and phone screens through the real
# Vision + Core ML + liveness code. Optional argument: a folder for sample images.
source "$(dirname "$0")/common.sh"
# ARCH=x86_64 checks the Intel code, through Rosetta on Apple silicon.
ARCH="${ARCH:-$(uname -m)}"
OUT="$BUILD/pipeline/$ARCH"
compile_core "$ARCH" "$OUT" -O
swiftc -O "${APP_FLAGS[@]}" -target "$ARCH-apple-macos$DEPLOYMENT_TARGET" -sdk "$SDK" -I "$OUT" -L "$OUT" -lGlanceCore \
  "$ROOT"/Glance/Recognition/Face{Detector,Aligner,Embedder,Pipeline}.swift "$ROOT/Tools/SyntheticHead.swift" "$ROOT/Tools/PipelineCheck.swift" -o "$OUT/pipeline-check"
"$OUT/pipeline-check" "$ROOT/Glance/Resources/Models/ArcFace.mlpackage" "$@"
