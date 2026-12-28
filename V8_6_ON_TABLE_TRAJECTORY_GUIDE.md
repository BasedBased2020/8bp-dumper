# v8.6.1 R4D - on-table frame-coordinate correction (candidate)

This revision keeps the v8.6 R4C on-table drawing and corrects the coordinate
space used to place it. It is an **unsigned, CI-built candidate**. It has not
been installed or checked on a device in this revision.

Version: `8.6.1`

Product: `EightBallDynamicProbe-v8.6.1-R4DFrameCoordinateConversion`

Event schema: `10` (unchanged)

Prediction model, coefficients, gates, horizon, colours, and stroke styles are
unchanged from v8.6.0.

## Visible controls and rules

- **On-table observed trails** is the first opt-in switch. It defaults off.
  Enabling it starts the existing R4 analyzer and draws its recent observed
  motion.
- **Experimental trajectory forecast** remains a separate default-off switch.
  It requires the first switch. Turning it on does not change the prediction
  model.
- Observed trails and forecast paths use the same identity-locked stroke.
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
| 9-15 | Stripes | Corresponding solid's colour: 9->1, 10->2, 11->3, 12->4, 13->5, 14->6, 15->7 | dashed |

The solid set is one connected line. Each stripe uses a dashed line with a
7-point dash and 5-point gap. The rule lives in
[`dylib/TrajectorySurface.h`](dylib/TrajectorySurface.h), and the CoreGraphics
stroke consumes its result. An invalid ball number draws nothing.

Observed input is the analyzer's bounded, gap-aware trail for each ball number:
on-table tracks with 2-24 points. Forecast input is a valid, forecast-enabled
R4B trajectory for the same number with 2-128 points. A single-point path has
no line to stroke. CoreGraphics owns the final clip.

## What v8.6.0 got wrong

One supplied device screenshot prompted this revision. No log, device model,
build hash, or message text accompanied it. The screenshot contains all 16
identity strokes, so the transparent UIKit overlay and the colour/style rules
were drawing. They were not on the balls. Every short tick and both long solid
trails were displaced toward the upper left and compressed. Small gaps from
short stripe dashes were expected; they were not missing paths.

Colour-component measurements on the 2796x1290 original screenshot gave 13
short trails with a usable current ball centre. Regressing rendered tick centre
against actual ball centre in original pixels gave:

```
rendered_x = 0.776651 * ball_x + 5.709
rendered_y = 0.777078 * ball_y + 97.120
```

RMS residuals were 2.67 px horizontally and 5.53 px vertically, with a maximum
of 6.2 px and 16.7 px respectively (the noisier estimate was the dark solid-7
tick). In UIKit points that is approximately
`rendered = 0.7767 * ball + (1.9, 32.4)`. Ball centres were estimated from
colour-distance boxes, about +/-2-5 px, so these are empirical coefficients,
not engine constants. Neither long solid trail was used in the fit.

The mismatch is in the projection coordinate chain, not in the sampled
trajectory positions or colours. Disassembly of 56.36.1 explains the missing
step: `CCNode convertToWindowSpace:` reaches
`CCDirector convertToUI:`, whose result is computed from the game view's
`bounds` size. That is the Cocos render surface's coordinate space. On this
viewport-scaled device it is not UIKit window points. v8.6.0 passed those
points straight to the overlay as if they were window points.

## Runtime projection in v8.6.1

Physics coordinates are not changed. For every enabled processed sample the
overlay reads sampled ball objects (at most 16) to recover the game's visual
layout. These offsets are named constants in
[`dylib/TableAnalysisOverlay.mm`](dylib/TableAnalysisOverlay.mm):

| Evidence | Location relative to object |
|---|---|
| `Ball` -> attached visual ball (`mVisualBall`) | `+0x18`, pointer |
| `Ball` -> rendered origin X, Y | `+0x08`, `+0x10`, binary64 pair |
| Cocos visual node -> parent (`_parent`) | `+0x2e0`, pointer |
| Cocos visual node -> `_position` X, Y | `+0x298`, `+0x2a0`, binary64 pair |

For an attached node with finite origin and position, the horizontal and
vertical visual scales come from sampled balls whose raw physics coordinate is
nonzero:

```
scaleX = (visualPositionX - originX) / rawPositionX
scaleY = (visualPositionY - originY) / rawPositionY
```

The first finite attached ball supplies the shared origin anchor; other
candidates must agree on that origin. A scale with magnitude at most `1e-9`
is rejected. The code assumes neither screen-up equals physics-up nor equal
axis scales.

The coordinate chain is now:

1. Read parent-space samples: origin, origin plus one horizontal scale, origin
   plus one vertical scale.
2. Call the existing `_parent` Cocos `convertToWindowSpace:` for each sample.
   Treat its result as points in `CCDirector.openGLView.bounds`, the render
   surface.
3. Resolve `[CCDirector sharedDirector]` and `[director openGLView]`. Ask
   UIKit to convert each surface point to game-window base coordinates with
   `[surfaceView convertPoint:point toView:nil]`. This applies the actual
   surface bounds-to-window geometry, including any offset or scale.
4. Convert game-window base points to the overlay with the existing
   `[gR4MapView convertPoint:fromView:nil]`.
5. `SurfaceProjectionBuilder` computes the affine map from raw physics
   `(0,0)`, `(1,0)`, `(0,1)` to those final overlay points. It rejects
   non-finite values and singular maps. Coordinates may be flipped, scaled
   differently per axis, or translated.

The implementation only calls existing Objective-C getters and UIKit view
conversion. It patches no method and makes no explicit game-memory store.
Cocos transform getters may refresh engine-owned caches as a side effect; no
write-watchpoint claim is made about those internal caches. The metadata's
`writesGameMemory:NO` describes the overlay's own no-game-state-writes policy.

Projection fails closed. Any missing attached visual, missing usable axis
sample, missing overlay or game surface view, non-finite conversion, or
degenerate map clears the active projection; no path is stroked from stale
coefficients. Failed refresh never replaces a previous valid projection with
a partial one. The renderer also requires a valid snapshot and table geometry
and aborts the whole path before stroking if any point fails final mapping.

Refresh runs on each enabled sample even when the forecast switch is off. The
existing UIKit notification throttle still determines when the view is
invalidated; no frame-time or dropped-frame claim is made.

## Telemetry and status

`r4_projection_changed` is emitted when validity or the problem mask changes.
It carries `valid`, `problems`, `problemNames`, the four layout offsets, the
conversion method name, and the six affine coefficients when valid. v8.6.1
also adds these fields when the surface view is found:

- `surfaceViewClass`
- `surfaceBounds`
- `surfaceFrameInItsWindow`

These identify the coordinate conversion that actually ran. The alpha
projection event is additive; event schema remains `10`.

Problem bits now name missing attached visual, missing X scale, missing Y
scale, failed conversion, degenerate projection, or missing game surface view
(bit 5, `game_surface_view_unavailable`). `r4_status_changed` continues to
report `projectionValid` and `projectionProblems` and the R4 panel never calls
an unavailable projection visible on the table.

Generic session metadata advertises R4 on-table projection and the v8.6.1
product identity. R4B capability and default-off experimental forecast are
unchanged.

## Build and artifact evidence

All six pure host suites passed locally on Windows with strict `g++`: 3,639
checks, including 116 for stroke identity and the affine builder. GitHub
Actions run
[52292030658](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52292030658)
completed successfully for code commit
`b619c400443c01e84bf3261fabe8e92cca1367a1`. Its macOS runner repeated the six
suites and compiled the arm64 dylib with Xcode 16.4 / iPhoneOS SDK 18.5.
Pure tests cover stroke identity and the affine builder; the Objective-C/UIKit
coordinate chain has no host-runnable test and is exercised only by the
device and by the macOS compile in this revision.

The CI artifact `EightBallDynamicProbeV8_6_1_R4D` is 126,208 bytes, SHA-256
`c5238967642a3fb7b63462c90e51aa514941e5ac2cf988e393d24704c0267513`.
It contains:

- `EightBallOffsetDump.dylib`: 397,152 bytes, Mach-O arm64 file type 6,
  SHA-256 `b30240aa72f4865a4f1d320337e5381ca419d720687edd645be311ade71d6790`.
  The product identity, new conversion event text, and
  `game_surface_view_unavailable` are present in the binary.
- `libloader`: 51,440 bytes, SHA-256
  `94fe8ead493c7615df16c3c5ea7160ef9b715e434a43382414e5c6779ba38940`.
  It is retained as build evidence and is not embedded in the IPA.

### Unsigned IPA

`8BallPool_56.36.1_DynamicProbeV8_6_1_R4DFrameCoordinateConversion_UNSIGNED.ipa`
is 100,431,524 bytes, SHA-256
`ab4bb0c2487ceaa670443d62579911680416631fe887d4607daede663c124317`.
It is **unsigned**. It was packaged from the unsigned v8.5 IPA by replacing
only `Payload/pool.app/Frameworks/EightBallOffsetDump.dylib` with the exact
downloaded v8.6.1 CI dylib.

The packaging script read back all 3,542 entries, passed the archive CRC test,
and verified all 3,541 non-dylib entries byte-for-byte against the source.
Archive metadata changed only for the target. The source's existing
7,206,800-byte embedded `libloader` is preserved with SHA-256
`6ae6fd2077143790bfcceacf4d6245964f48fc75607520302af753a5f1246365`.
The ignored packaging manifest is `artifact_v8_6_1_r4d/package_manifest.json`.

### Previous v8.6.0 artifacts

The v8.6.0 R4C dylib (SHA-256
`563e0a270e7959ad58885f6b03c9718ad2d55d9e72b2fb756c3baaf9a5812076`)
and unsigned IPA (SHA-256
`3b89dd400f613f97f9a7bb6c2b825fa314be4f100eaa7ef23312fae9f8ef84ea`)
remain historical artifacts. They are not the corrected build.

## Pending validation

**v8.6.1 has not been run on a real device or game frame.** The new UIKit
coordinate conversion, resulting alignment, rendering, and performance are
unconfirmed. CI success proves compilation and packaging only. The supplied
screenshot documents the v8.6.0 misalignment; it is not a validation of this
revision. A new screenshot and the new `r4_projection_changed` fields are
needed to confirm that paths now sit on the balls. The forecast remains
experimental and uncalibrated.
