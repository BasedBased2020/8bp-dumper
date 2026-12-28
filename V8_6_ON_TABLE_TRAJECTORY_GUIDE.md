# v8.6.0 R4C — on-table trajectory rendering

This build draws the existing R4 observed trails and the optional R4B
experimental forecast on the rendered game table. The floating top-left map is
removed. The overlay is transparent, full-screen, display-only, and sits behind
the existing control panel. It adds no rings, numbers, arrows, background, or
fixed calibration rectangle.

Version: `8.6.0`

Product: `EightBallDynamicProbe-v8.6.0-R4COnTableTrajectories`

Event schema: `10`

## Visible controls and rules

- **On-table observed trails** is the first opt-in switch. It defaults off.
  Enabling it starts the existing R4 analyzer and draws its recent observed
  motion.
- **Experimental trajectory forecast** remains a separate default-off switch.
  It requires the first switch. Turning it on does not change any prediction
  model, coefficient, gate, or horizon.
- Observed trails and forecast paths use the same identity-locked stroke.
  An observed trail is not restyled or hidden merely because the forecast is
  off. With the forecast on, both are visible together.
- No shots are executed and no probabilities are reported.

## Stroke by ball identity

These are display colours for the trajectory line, not replacement ball art.
All strokes have alpha 1.0, antialiasing, width 2.5 UIKit points, and round
caps and joins.

| Ball number | Identity | Stroke colour | Line |
|---|---|---|---|
| 0 | Cue | `#F4F4EC` warm white | solid |
| 1 | Solid 1 | `#F2C94C` yellow | solid |
| 2 | Solid 2 | `#3478E5` blue | solid |
| 3 | Solid 3 | `#E5484D` red | solid |
| 4 | Solid 4 | `#9652D1` purple | solid |
| 5 | Solid 5 | `#F08B32` orange | solid |
| 6 | Solid 6 | `#2FA35B` green | solid |
| 7 | Solid 7 | `#9A3344` dark red | solid |
| 8 | Eight | `#121820` near-black | solid |
| 9–15 | Stripes | Corresponding solid's colour: 9→1, 10→2, 11→3, 12→4, 13→5, 14→6, 15→7 | dashed |

The solid set is one connected line. Each stripe uses a dashed line with a
7-point dash and 5-point gap. The rule lives in
[`dylib/TrajectorySurface.h`](dylib/TrajectorySurface.h), and the CoreGraphics
stroke consumes its result. An invalid ball number draws nothing.

The observed input is the analyzer's bounded, gap-aware trail for each ball
number: on-table tracks with 2–24 points. The forecast input is a valid,
forecast-enabled R4B trajectory for the same number with 2–128 points. A
single-point path has no line to stroke. The renderer clips neither a path to
the playing rectangle nor a path to the screen; CoreGraphics owns the final
clip.

## Runtime projection

Physics coordinates are not changed. For every enabled processed sample, the
overlay reads sampled ball objects (at most 16) to find the game's already
rendered visual layout. The following offsets were recovered from the
56.36.1 arm64 binary and are named constants in
[`dylib/TableAnalysisOverlay.mm`](dylib/TableAnalysisOverlay.mm):

| Evidence | Location relative to object |
|---|---|
| `Ball` → attached visual ball (`mVisualBall`) | `+0x18`, pointer |
| `Ball` → rendered origin X, Y | `+0x08`, `+0x10`, binary64 pair |
| Cocos visual node → parent (`_parent`) | `+0x2e0`, pointer |
| Cocos visual node → `_position` X, Y | `+0x298`, `+0x2a0`, binary64 pair |

For an attached node with finite origin and position, the horizontal and
vertical visual scales are derived from sampled balls whose raw physics
coordinate is nonzero:

```
scaleX = (visualPositionX - originX) / rawPositionX
scaleY = (visualPositionY - originY) / rawPositionY
```

The first finite attached ball supplies the shared origin anchor; other
candidates must agree on that origin. A scale with magnitude at most `1e-9`
is rejected. The code does not assume screen-up equals physics-up or that the
axes have equal scale.

Three parent-space points — the origin, origin plus one horizontal scale,
and origin plus one vertical scale — are converted with the existing
`_parent` Cocos `convertToWindowSpace:` method. The resulting window points
are converted into the full-screen overlay with
`convertPoint:fromView:nil`. `SurfaceProjectionBuilder` then computes the
affine map from raw physics `(0,0)`, `(1,0)`, `(0,1)` to those points. It
rejects non-finite values and a singular map. Coordinates may be flipped,
scaled differently per axis, or include translation.

Projection fails closed. Any missing attached visual, missing usable axis
sample, conversion failure, or degenerate map clears the active projection;
no path is stroked from stale coefficients. Failed refresh never replaces a
previous valid projection with a partially built one. The renderer also
requires a valid snapshot and table geometry and aborts the whole path before
stroking if any point fails the final finite mapping.

Refresh runs on each enabled sample even when the forecast switch is off.
The existing UIKit notification throttle still determines when the view is
invalidated; no frame-time or dropped-frame claim is made.

### Read boundary

R4 adds no explicit store to game memory. Reading the visual layout and calling
the game's existing Objective-C conversion methods are part of projection.
Those Cocos transform getters may refresh engine-owned cached transforms as a
side effect. No write-watchpoint or other runtime instrumentation was used to
prove that internal caches remain untouched. The metadata's
`writesGameMemory:NO` continues to describe the overlay's own policy: it adds no
game-state writes. The new code does not patch a method, change a ball,
modify a shot value, or install a game callback. Existing R2/R3 guarded write
features are separate and untouched.

## Telemetry and status

`r4_projection_changed` is emitted when the validity/problem state changes.
It carries `valid`, `problems`, `problemNames`, the four offsets, and the
conversion method name. When valid it also carries the six affine
coefficients `xx`, `xy`, `tx`, `yx`, `yy`, `ty`.

Problem bits name a missing attached visual, missing X-axis scale, missing
Y-axis scale, failed conversion, or degenerate projection. The operator can
use the coefficients and the reported failure name to diagnose an alignment
issue on a real device.

`r4_status_changed` now includes `projectionValid` and `projectionProblems`,
and its status key changes when projection availability or its problem mask
changes. The R4 panel reports on-table drawing, forecast-off drawing, idle
forecast, unavailable projection, or forecast computed but not projectable.
An unavailable projection is never described as visible on the table.

The generic session metadata now advertises R4B and R4C, including
`r4c_on_table_projection`. `r4Prediction` is true as a capability flag;
`r4PredictionExperimental` is true and `r4PredictionEnabledByDefault` is
false. The R4 enable/configure events report the on-table projection mode and
the full-screen identity-stroke policy. The stale R4A-only wording in generic
session metadata is replaced. Event schema is bumped to 10; probe version is
8.6.0. R4B's own event and forecast-summary shapes otherwise remain intact.

## Verification

The pure style and affine-projection helper has a new strict host suite in
[`dylib/tests/trajectory_surface_test.cpp`](dylib/tests/trajectory_surface_test.cpp),
with 116 checks covering every identity and colour, solid versus dashed
style, null and invalid input, anisotropic flipped maps, rotation, shear,
degenerate and non-finite maps, and failed conversion output.

All six pure host suites pass with `g++ -std=c++11 -O2 -Wall -Wextra -Werror`:

| Suite | Checks |
|---|---:|
| aim geometry | 102 |
| guarded power | 166 |
| guarded spin | 118 |
| table analysis | 556 |
| trajectory forecast | 2,581 |
| trajectory surface | 116 |
| **Total** | **3,639** |

GitHub Actions run
[52288868256](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52288868256)
completed successfully on code commit
`7267a71fd23d63366fe9afc7d7a91c5a8c8b50de`. Its macOS runner repeated all six
strict suites with the same counts, then compiled the iOS dylib with Xcode
16.4 / iPhoneOS SDK 18.5. The `file` check reported a Mach-O 64-bit arm64
dynamically linked shared library. CI job log step 10 contains the compile and
step 9 contains `116 checks, 0 failures`.

The downloaded artifact `EightBallDynamicProbeV8_6_R4C` is 125,699 bytes,
SHA-256
`9191d18650a935c385865d3d0d07f54989239e6c426e0ccfeb16def7449da0a0`.
It contains:

- `EightBallOffsetDump.dylib`: 396,896 bytes, SHA-256
  `563e0a270e7959ad58885f6b03c9718ad2d55d9e72b2fb756c3baaf9a5812076`.
  Its Mach-O header is arm64, subtype 0, file type 6. The binary contains the
  v8.6 product identity, overlay accessibility label, `r4_projection_changed`,
  `r4c_on_table_projection`, and the on-table control strings.
- `libloader`: 51,440 bytes, SHA-256
  `94fe8ead493c7615df16c3c5ea7160ef9b715e434a43382414e5c6779ba38940`.
  It is build output, not embedded in the unsigned IPA.

### Unsigned IPA

`8BallPool_56.36.1_DynamicProbeV8_6_0_R4COnTableTrajectories_UNSIGNED.ipa`
is 100,430,916 bytes, SHA-256
`3b89dd400f613f97f9a7bb6c2b825fa314be4f100eaa7ef23312fae9f8ef84ea`.
It is **unsigned**. It was packaged from the unsigned v8.5 IPA by replacing
only `Payload/pool.app/Frameworks/EightBallOffsetDump.dylib` with the exact
downloaded CI dylib.

The packaging script read back all 3,542 entries, passed the archive CRC test,
and verified all 3,541 non-dylib entries byte-for-byte against the source.
Archive metadata changed only for the target. The source's existing
7,206,800-byte embedded `libloader` is preserved with SHA-256
`6ae6fd2077143790bfcceacf4d6245964f48fc75607520302af753a5f1246365`.

## Pending validation

**The new projected strokes have not been run on a real device or game frame.**
There is no on-device screenshot, alignment measurement, projection-validity
log, device model, signed-binary hash, or operator smoke report for v8.6.
Static offsets, the pure affine math, strict host tests, the arm64 compile,
and packaging integrity are verified here. Visible alignment on the real
table, UIKit/CoreGraphics rendering of the transparent overlay, the parent
conversion path at runtime, and device performance remain on-device gates.
The forecast is still experimental and uncalibrated.
