#!/bin/bash
# Builds and runs the GlanceCore unit tests (Swift Testing).
source "$(dirname "$0")/common.sh"
# The Command Line Tools ship Swift Testing for Apple silicon only, so ARCH=x86_64 needs Xcode.
ARCH="${ARCH:-$(uname -m)}"
OUT="$BUILD/tests/$ARCH"
DEVELOPER="$(xcode-select -p)"
if [[ -d "$DEVELOPER/Platforms/MacOSX.platform" ]]; then
  FRAMEWORKS="$DEVELOPER/Platforms/MacOSX.platform/Developer/Library/Frameworks"
  LIBRARIES="$DEVELOPER/Platforms/MacOSX.platform/Developer/usr/lib"
  PLUGINS="$DEVELOPER/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host/plugins/testing"
else
  FRAMEWORKS="$DEVELOPER/Library/Developer/Frameworks"
  LIBRARIES="$DEVELOPER/Library/Developer/usr/lib"
  PLUGINS="$DEVELOPER/usr/lib/swift/host/plugins/testing"
fi

compile_core "$ARCH" "$OUT" -O -enable-testing
cat > "$OUT/Runner.swift" <<'SWIFT'
import Testing
@main struct Runner { static func main() async { await Testing.__swiftPMEntryPoint() as Never } }
SWIFT
swiftc -swift-version 6 -target "$ARCH-apple-macos$DEPLOYMENT_TARGET" -sdk "$SDK" -parse-as-library \
  -module-name GlanceCoreTests -I "$OUT" -L "$OUT" -lGlanceCore -F "$FRAMEWORKS" -framework Testing \
  -plugin-path "$PLUGINS" -Xlinker -rpath -Xlinker "$FRAMEWORKS" -Xlinker -rpath -Xlinker "$LIBRARIES" \
  -o "$OUT/GlanceCoreTests" "$ROOT"/Packages/GlanceCore/Tests/GlanceCoreTests/*.swift "$OUT/Runner.swift"
"$OUT/GlanceCoreTests" "$@"
