#!/bin/bash
# Build the v8.6.3 probe: R4F captured visible-ball calibration of Cocos/UIKit frame coordinates, opt-in on-table identity trajectories plus default-off experimental forecast beside R3 spin/English, R2 power and retained v7 aim.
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
  Probe.mm \
  AimSolveOverlay.mm \
  TableAnalysisOverlay.mm \
  -framework Foundation \
  -framework UIKit \
  -framework CoreGraphics \
  -install_name @executable_path/Frameworks/EightBallOffsetDump.dylib \
  -o EightBallOffsetDump.dylib

# Ad-hoc signature lets the linker output be handled by a signing tool later.
codesign --force --sign - EightBallOffsetDump.dylib

echo "Wrote $(pwd)/EightBallOffsetDump.dylib"
file EightBallOffsetDump.dylib

# The game's existing LC_LOAD_DYLIB looks for Frameworks/libloader.framework/libloader
# and imports one symbol, _b0. Build a small replacement with the same install name
# and export so the unwanted third-party loader is never loaded.
xcrun --sdk iphoneos clang \
  -arch arm64 \
  -miphoneos-version-min=15.0 \
  -O2 \
  -isysroot "$SDK" \
  -dynamiclib \
  libloader_shim.c \
  -Wl,-exported_symbol,_b0 \
  -install_name @executable_path/Frameworks/libloader.framework/libloader \
  -o libloader

codesign --force --sign - libloader

echo "Wrote $(pwd)/libloader (clean replacement for the bundled third-party loader)"
file libloader
