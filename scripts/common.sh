# Shared build settings. Sourced by the other scripts.
#
# Everything is compiled with swiftc directly, so the app builds and its tests
# run with only the Command Line Tools installed. With Xcode, open
# Glance.xcodeproj instead.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/build"
DEPLOYMENT_TARGET="15.0"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
# From the macOS 27 SDK on, SwiftUI's @State is a macro whose compiler plug-in
# comes only with Xcode. Without Xcode, build against the newest older SDK.
DEVELOPER_DIR_IN_USE="$(xcode-select -p)"
if [[ "$DEVELOPER_DIR_IN_USE" == */CommandLineTools ]]; then
  older="$(ls -d "$DEVELOPER_DIR_IN_USE"/SDKs/MacOSX26.*.sdk 2>/dev/null | sort -V | tail -1)"
  [[ -z "$older" ]] || SDK="$older"
fi
CORE_SOURCES="$ROOT/Packages/GlanceCore/Sources/GlanceCore"
# Keep in step with the app target's settings in Glance.xcodeproj.
APP_FLAGS=(-swift-version 6 -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault
  -parse-as-library -module-name Glance)

# For builds that aren't optimized as a whole, which would otherwise use one core.
JOBS="$(sysctl -n hw.perflevel0.logicalcpu 2>/dev/null || sysctl -n hw.ncpu)"

# compile_core <arch> <output dir> <extra swiftc flags...>
compile_core() {
  local arch="$1" out="$2"; shift 2
  mkdir -p "$out"
  # Nothing to do if this folder already has it, built from the same files the same way.
  if [[ -f "$out/libGlanceCore.a" && "$(cat "$out/core-flags" 2>/dev/null)" == "$arch $SDK $*" && -z "$(find "$CORE_SOURCES" -newer "$out/libGlanceCore.a")" ]]; then return 0; fi
  rm -f "$out/core-flags"
  swiftc -swift-version 6 -target "$arch-apple-macos$DEPLOYMENT_TARGET" -sdk "$SDK" \
    -parse-as-library -module-name GlanceCore -whole-module-optimization "$@" \
    -emit-module -emit-module-path "$out/GlanceCore.swiftmodule" \
    -emit-library -static -o "$out/libGlanceCore.a" "$CORE_SOURCES"/*.swift
  echo "$arch $SDK $*" > "$out/core-flags"
}

# signing_identity <keychain>: the fingerprint of the certificate made by make-keys.sh
signing_identity() { security find-identity -p codesigning "$1" | awk '/Glance Self-Signed/ { print $2; exit }'; }

project_version() { sed -n 's/.*MARKETING_VERSION = \(.*\);/\1/p' "$ROOT/Glance.xcodeproj/project.pbxproj" | head -1; }
