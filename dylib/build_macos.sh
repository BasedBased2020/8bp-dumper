#!/bin/bash
# Build OffsetDump.mm as an arm64 iOS dylib using Xcode's iphoneos SDK.
# Needs macOS + Xcode command-line tools. No Theos required.
set -euo pipefail
cd "$(dirname "$0")"

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
echo "Using SDK: $SDK"

xcrun --sdk iphoneos clang++ \
  -arch arm64 \
  -miphoneos-version-min=15.0 \
  -fobjc-arc \
  -O2 \
  -isysroot "$SDK" \
  -dynamiclib \
  OffsetDump.mm \
  -framework Foundation \
  -framework UIKit \
  -install_name @executable_path/Frameworks/EightBallOffsetDump.dylib \
  -o EightBallOffsetDump.dylib

# Ad-hoc signature lets the linker output be handled by a signing tool later.
codesign --force --sign - EightBallOffsetDump.dylib

echo "Wrote $(pwd)/EightBallOffsetDump.dylib"
file EightBallOffsetDump.dylib
