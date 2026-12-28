#!/bin/bash
# Build v8.9.0 NATIVE FORECAST EXPERIMENTAL: compiles the in-process bridge for live moving-ball forecasts and keeps the fitted pre-shot engine. NOT yet device-tested. Prior v8.8.3 notes follow.
# Build v8.8.3 Engineered Guidelines: the same one opt-in read-only switch shows the current forecast for local Player One's live cue interval, including ordinary aiming with powerMode zero and the slider pull. A zero sampled power gets an explicitly labelled aim-only preview; positive sampled power uses that measured value in the rollout. Potted state-4 balls wholly outside the rails no longer hold the aim gate; live transitions still do. Retained stopped-ball trails are never painted, each draw starts with an explicit clear, live-mode exit drops copied frames, and a watchdog withdraws the overlay without fresh samples. Rest circles use the exact final path point for completed on-table stops only. Measured cushion physics, R3 spin/English, R2 power, retained v7 aim, R4F calibration and all game-write protections are unchanged; forecast accuracy is still approximate.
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
  NativeForecastBridge.mm \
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
