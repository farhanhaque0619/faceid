#!/bin/bash
# Redraws Glance/Resources/AppIcon.icns from Tools/MakeIcon.swift.
source "$(dirname "$0")/common.sh"
mkdir -p "$BUILD/icon"
swiftc -sdk "$SDK" -o "$BUILD/icon/make" "$ROOT/Tools/MakeIcon.swift"
"$BUILD/icon/make" "$BUILD/icon/AppIcon.iconset"
iconutil -c icns -o "$ROOT/Glance/Resources/AppIcon.icns" "$BUILD/icon/AppIcon.iconset"
