#!/bin/bash
# build-media-helper.sh <output.dylib> [signing options for codesign...]
# The system's Perl runs as arm64e on Apple silicon, and only loads libraries made for that.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$1"; shift
mkdir -p "$(dirname "$OUT")"
xcrun clang -fobjc-arc -O2 -Wall -Werror -arch arm64e -arch x86_64 -mmacosx-version-min=15.0 -dynamiclib -install_name "@rpath/$(basename "$OUT")" \
  -framework Foundation -framework ImageIO -framework CoreGraphics -o "$OUT" "$ROOT/MediaHelper/MediaHelper.m"
[[ $# -gt 0 ]] || set -- --sign -
codesign --force "$@" "$OUT" 2>/dev/null
