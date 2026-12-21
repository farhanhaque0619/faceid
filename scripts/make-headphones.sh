#!/bin/bash
# Makes Glance/Resources/Headphones from the four videos in the given folder:
# airpods-pro.mp4, airpods.mp4, airpods-max.mp4 and beats-studio.mp4.
source "$(dirname "$0")/common.sh"
[[ -d "${1:-}" ]] || { echo "Give the folder with the videos." >&2; exit 1; }
OUT="$BUILD/check"
swiftc -O -swift-version 6 -parse-as-library -target "$(uname -m)-apple-macos$DEPLOYMENT_TARGET" -sdk "$SDK" -o "$OUT/make-headphones" "$ROOT/Tools/MakeHeadphones.swift"
"$OUT/make-headphones" "$1" "$ROOT/Glance/Resources/Headphones"
