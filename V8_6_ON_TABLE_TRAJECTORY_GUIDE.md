# v8.6.2 R4E - live UIKit game-surface lookup (candidate)

This revision keeps the v8.6.1 coordinate-conversion intent and replaces the
game-surface lookup that failed on the device. It is an **unsigned, CI-built
candidate**. It has not been installed or checked on a device in this revision.

Version: `8.6.2`

Product: `EightBallDynamicProbe-v8.6.2-R4EUiKitSurfaceDiscovery`

Event schema: `10` (unchanged)

Prediction model, coefficients, gates, horizon, colours, and stroke styles are
unchanged from v8.6.0. R4 remains read-only and opt-in.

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

## What v8.6.1 demonstrated on the device

The operator supplied three files from the v8.6.1 run on 2026-12-28:
`8bp_trace_20261228_121540Z_b126ae30_001.bin` (42,678,096 bytes, SHA-256
`7bd1ed19b9ac061585f8f4bdfa8844806fe10ff1748445af031b2722d164b066`),
`8bp_v8_events_20261228_121540Z.jsonl` (335,160 bytes, SHA-256
`65102b04d395cb4470b6e31ca3af23e5109366f5cb0d03dda3e4c634e972d3d0`), and
`session (14).json` (1,903 bytes, SHA-256
`9f955c541304a3b35b9b812b25e77a70b91b991516d225582e74f26adda4c023`).
They are read-only external inputs. The raw binary records were not parsed in
this analysis; the event log and session metadata were.

The session metadata identifies
`EightBallDynamicProbe-v8.6.1-R4DFrameCoordinateConversion`, version `8.6.1`,
schema `10`, 60 Hz, and an installed 932x430-point overlay. The JSONL contains
131 events: one `session_configured`, one `r4_session_configured`, one
`overlay_installed`, eight `r4_enabled_changed`, 24 `r4_status_changed`, four
`r4_geometry_observed`, four `r4_projection_changed`, eight
`r4_forecast_config_changed`, 66 `r4_summary`, 12 `r4_forecast_summary`, and
two `master_changed`. The schema has no render/draw event.

All four projection events (seq 7, 58, 85, 98) have the same decisive values:

```json
{
  "event": "r4_projection_changed",
  "valid": false,
  "problems": 32,
  "problemNames": ["game_surface_view_unavailable"],
  "conversion": "existing_CCNode_convertToWindowSpace_surface_bounds_then_UIKit_surface_to_game_window_to_overlay"
}
```

No event carries `surfaceViewClass`, `surfaceBounds`, or
`surfaceFrameInItsWindow`. The sole problem bit is 5, value 32. Therefore the
refresh stopped at the `!gR4MapView || !surfaceView` guard before any of the
three basis samples was converted. No matrix or affine degeneracy caused this.

The overlay had been installed before R4 was enabled. The first status with a
snapshot reports `snapshotValid:true`, `geometryValid:true`,
`observedBallCount:16`, `trackedBallCount:16`, `acceptedSnapshots:1`,
`movingBallCount:0`, `projectionValid:false`, and `projectionProblems:32`.
Later statuses report 15-16 observed/tracked balls and 13-14 moving balls;
snapshots continue to be accepted, geometry stays valid, and the only warning
names are ordinary `ball_outside_playing_area`. The analyzer therefore kept
producing valid sampled state, but the renderer never received a valid
projection and correctly drew nothing. These logs do not establish on-device
visual alignment; they establish why v8.6.1 could not draw.

## Why the v8.6.1 lookup was wrong

Static decoding of the supplied 56.36.1 arm64 game binary's Objective-C
metadata gives these exact superclasses:

| Class | Superclass | Relevance |
|---|---|---|
| `CCDirector` | `NSObject` | Engine director |
| `CCGLView` | `NSObject` | Legacy Cocos surface wrapper; not a UIKit view |
| `EAGLView` | `CCGLView` | Legacy subclass; still not a UIKit view |
| `CCGLView_MCPlatform` | `UIView` | Platform render view that participates in UIKit geometry |

`+[CCDirector sharedDirector]` allocates and initializes the receiver and
stores it in a static slot. `-[CCDirector openGLView]` simply returns the
pointer at director offset `0x200`. v8.6.1 called that legacy accessor and
required `[surface isKindOfClass:[UIView class]]`. The binary's wrapper class
does not satisfy that predicate. Also, calling `+sharedDirector` can lazily
create a blank base instance when the running game has not populated that
legacy slot, so the returned pointer need not be the game's live render view.

The v8.6.1 log does not record which of class lookup, director lookup, raw view
nil, or type rejection produced the nil result. The class hierarchy above is
static binary evidence, not a runtime trace of the pointer. It is sufficient
to reject the old assumption that `openGLView` itself is the UIKit view.

## Runtime projection in v8.6.2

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
   Its result is in the Cocos render surface's bounds coordinates. On the
   viewport-scaled device this is not UIKit window space; the v8.6.0 screenshot
   measured a compression of about 0.7767 toward the upper left.
3. Find the live game render view through UIKit. Enumerate the windows of the
   application's connected `UIWindowScene`s, skipping the probe's own overlay
   window. Recursively inspect each `window.subviews` tree (depth at most 64,
   at most 4,096 visited views, at most 64 matches). Accept views that are
   kind-of the runtime class `CCGLView_MCPlatform`. Keep the largest visible
   candidate by bounds area; if none is visible, keep the largest candidate.
4. If an overlay and a game surface exist, ask UIKit to convert each
   render-surface point to game-window base coordinates with
   `[surfaceView convertPoint:point toView:nil]`. The receiver is the actual
   `UIView`, so this applies its real bounds, center, transform, and window
   placement.
5. Convert game-window base points to the overlay with the existing
   `[gR4MapView convertPoint:fromView:nil]`.
6. `SurfaceProjectionBuilder` computes the affine map from raw physics
   `(0,0)`, `(1,0)`, `(0,1)` to those final overlay points. It rejects
   non-finite values and singular maps. Coordinates may be flipped, scaled
   differently per axis, or translated.

v8.6.2 does not call `+[CCDirector sharedDirector]` or `-[CCDirector
openGLView]`. It only reads the live UIKit hierarchy and calls existing view
conversion methods and the existing parent `convertToWindowSpace:`. It patches
no method and makes no explicit game-memory store. Cocos transform getters may
refresh engine-owned caches as a side effect; no write-watchpoint claim is
made about those internal caches. The metadata's `writesGameMemory:NO`
describes the overlay's own no-game-state-writes policy.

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
conversion method name, and the six affine coefficients when valid. v8.6.2
adds these diagnostic fields on every projection state change, including
failure:

- `surfaceLookup`: the enumeration and selection method.
- `platformViewClassFound`: whether `NSClassFromString(@"CCGLView_MCPlatform")`
  resolved at runtime.
- `scannedWindowCount`: distinct connected-scene windows inspected.
- `surfaceCandidateCount`: number of matching views found.
- `surfaceCandidates`: up to 64 strings, each naming the candidate's class,
  `bounds`, `frameInWindow`, `hidden`, `alpha`, and window class.

When a surface was found it also records `surfaceSelection`
(`largest_visible` or `largest_fallback`), `surfaceViewClass`, `surfaceBounds`,
`surfaceFrameInItsWindow`, `surfaceWindowClass`, and
`surfaceContentScaleFactor`. `surfaceBounds` is the view's bounds coordinate
space; `surfaceFrameInItsWindow` is the same rectangle converted to window
base coordinates. These fields are additive; event schema remains `10`.

If a future run reports problem 32 again, `platformViewClassFound` and
`surfaceCandidateCount` distinguish an unresolved class from an empty window
tree. Candidate descriptions show what the live hierarchy contained. The
first successful event's bounds/frame and affine coefficients are the evidence
needed to check the coordinate mapping and alignment on device.

Problem bits retain their meanings: missing attached visual, missing X scale,
missing Y scale, failed conversion, degenerate projection, or missing game
surface view (bit 5, `game_surface_view_unavailable`). `r4_status_changed`
continues to report `projectionValid` and `projectionProblems`; the renderer
never draws from an unavailable projection.

Generic session metadata advertises R4 on-table projection and the v8.6.2
product identity. R4B capability and default-off experimental forecast are
unchanged.

## Build and artifact evidence

All six pure host suites passed locally on Windows with strict `g++`: 3,639
checks, including 116 for stroke identity and the affine builder. GitHub
Actions run
[52294816431](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52294816431)
completed successfully on code head
`ade681a2644e214dad49f8b987595c75a01922e8`: all six strict host suites passed
again (102 + 166 + 118 + 556 + 2,581 + 116 checks, zero failures), followed
by the arm64 iOS dylib build with Xcode `16.4 (16F6)`, iPhoneOS SDK `18.5`,
minimum iOS `15.0`. An earlier dispatch of `6f31956` failed to compile a
diagnostic field; `ade681a` keeps the selected view separately from its
string descriptions and removes the deprecated application-windows getter.
The successful run's compile log has no warnings or errors.

The downloaded workflow artifact is `EightBallDynamicProbeV8_6_2_R4E`
(artifact ID `18049263028`, zip 128,588 bytes, SHA-256
`3b1bf97c0e1e7103958be1946c743c461b9c1a353a67ca69caea26f449c55ffe`). Its
overlay dylib is **397,376 bytes**, SHA-256
`cd2b14dc2c557a014c73d69fcd082a48ffa195d2d771f342e5a0bd7fe0556635`.
Mach-O header inspection reports file type `DYLIB`, CPU `ARM64`, subtype `0`,
minimum OS `15.0`; the binary contains the v8.6.2 product identity and the
new lookup/diagnostic strings, and not the v8.6.1 identity. The same artifact
also contains a clean arm64 loader shim (51,440 bytes, SHA-256
`94fe8ead493c7615df16c3c5ea7160ef9b715e434a43382414e5c6779ba38940`); it
is retained as build evidence and not embedded in the IPA.

Local artifact copies and the ignored packaging manifest are under
`C:\Users\User\Documents\deepseek-harness\Clean Work\8bp_build\artifact_v8_6_2_r4e\`.
Pure tests cover stroke identity and the affine builder; the
Objective-C/UIKit window traversal and coordinate chain have no
host-runnable test and are exercised only by the macOS compile and, after the
operator installs it, the device.

### Unsigned IPA

The **unsigned IPA** is
`C:\Users\User\Documents\deepseek-harness\Clean Work\8bp_build\patched\8BallPool_56.36.1_DynamicProbeV8_6_2_R4EUiKitSurfaceDiscovery_UNSIGNED.ipa`.
It is **100,434,093 bytes**, SHA-256
`2738cf1684bc8659f2d17b1adaffcccac308b4cc2cf85f27dcaf9f78e66be6e6`.
It is not signed for a device.

The packaging base was the verified v8.5.0 unsigned IPA (SHA-256
`4ffcb10e02da86e2be00e6c32f5971fdf1e344c2919f0f207bfbb8a3256f4d52`), used
only as a container. Only
`Payload/pool.app/Frameworks/EightBallOffsetDump.dylib` was replaced, with
the exact CI artifact dylib above. The zip CRC test passed; all **3,542**
entries were read back, and **3,541** entries are byte-for-byte unchanged.
The existing embedded loader (7,206,800 bytes, SHA-256
`6ae6fd2077143790bfcceacf4d6245964f48fc75607520302af753a5f1246365`) was
preserved as in prior releases. The package manifest is
`artifact_v8_6_2_r4e/package_manifest.json`. Archive validation does not
establish device execution or rendering.

### Historical builds

v8.6.1 R4D's compiled artifact and unsigned IPA remain historical, unmodified
evidence of the failed lookup. The original v8.6.0 remains misaligned. Neither
is corrected in place.

## Validation still required

**v8.6.2 has not been run on a real device or game frame.** CI success proves
compilation, and packaging readback proves archive integrity only. The
supplied v8.6.1 logs establish its projection failure, not the new surface
selection or alignment. A signed install of v8.6.2 needs a screenshot with
observed trails on the balls and the new `r4_projection_changed` fields
(preferably a valid event with coefficients plus the UIKit candidate
diagnostics). The forecast remains experimental and uncalibrated.
