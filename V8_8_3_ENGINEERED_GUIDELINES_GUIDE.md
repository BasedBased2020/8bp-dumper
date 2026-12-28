# v8.8.3 Engineered Guidelines — potted-ball readiness, live-only paint and matched rest markers

Product identity: `EightBallDynamicProbe-v8.8.3-EngineeredGuidelines`. Probe version `8.8.3`, event schema `14`. This is an unsigned iOS arm64 candidate built from the supplied 56.36.1 binary. It was not installed, signed for a device, or run on a device here. The UIKit renderer changes were compiled by Xcode CI but have not been exercised on a device.

The one default-off, read-only `Engineered Guidelines` switch, game-write protections, and underlying fitted ball/cushion rollout are unchanged. **Forecast accuracy is not fixed.** This release fixes a readiness bug after potting, renderer retention, and endpoint-marker semantics. It does not make the fitted physics exact.

## 1. Guidelines disappearing after shots and pots

**Cause proved from raw traces.** The v8.8.2 aim gate required the raw `transitionalCount` to be zero. A potted ball can remain sampled in raw state `4` outside the playing rectangle indefinitely. It is not a forecast body, but every such retained sample kept `transitionalCount` positive, so the gate never reopened after a pot even while the toggle stayed on and aim was valid.

**Fix.** `IsFullyOutsidePlayingArea` classifies a sampled ball as clear only when its entire circle is strictly beyond the playing rectangle. It fails conservatively for non-finite values or invalid geometry. Raw `transitionalCount` still counts every non-stable sample. The new `inPlayTransitionalCount` is the subset not provably clear of the playing rectangle, and `GuidelineTableIsSettledForAim` gates on that subset. Potted samples still never become forecast bodies or obstacles. Straddling balls and in-play transitions still block. Geometry refreshes reclassify retained transitional samples without requiring a new ingest. `inPlayTransitionalCount` is emitted in both summary and status telemetry.

**Replay evidence.** Recompiling the scratch audit against the edited production headers gave:

| Trace | Aim-gate rows valid / gate | Ready rows | Hidden rows | Restores | Invalid candidates while gated |
|---|---:|---:|---:|---:|---:|
| T1 `130928Z` | 3,766 / 3,766 | 7,672 | 5,319 | 3 | 0 |
| T2 `131433Z` | 457 / 457 | 1,013 | 899 | 2 | 0 |
| T3 `131520Z` | 1,195 / 1,195 | 3,088 | 1,935 | 5 | 0 |

Before the fix T2 had 231 valid gate rows and one restore; T3 had 642 valid rows and three restores. T2 now restores at raw sample `s1131`, `t24.0141`, after the shot/pot with `transitions=1 tracked=15 paths=15`. T3 restores after pots at `s2134`, `t42.8283`, `transitions=3 tracked=13` and at `s2961`, `t56.6032`, `transitions=4 tracked=12`. These are raw-trace policy replays, not device observations of the new bitmap. T4 has no raw trace retained; its prior derived lifecycle data is not presented as a rerun.

## 2. Frozen lines and persistence after leaving the match

Two independent retention paths were addressed.

- **Retained stationary trails.** The analyzer deliberately keeps the last trail as history after a ball stops. The renderer painted every on-table trail with two or more points, without checking whether the ball was still moving. Those old line segments could survive after the shot. `GuidelineShouldPaintObservedTrail` now admits only a currently moving on-table ball with a bounded, non-reset trail. Stopped history stays available to analysis and telemetry but is not a paintable frame.
- **Copied frame lifetime.** Clearing only a forecast struct does not erase pixels already in a view's backing store. The map view now requires live game mode 5 or 7. A disabled or non-live update drops every copied analysis, forecast and guideline struct, clears the flags, hides the view and requests redraw. Every `drawRect` begins with an explicit `CGContextClearRect` before any eligibility return. A main-run-loop timer checks the age since the last enabled live-mode sampling update; after more than 0.5 seconds without an update it drops the copied inputs, hides the view and requests redraw. A new live sample is required to paint again.

This is a rendering-lifetime fix, not a claim that every observed freeze has been reproduced on a device. Local tests exercise the pure paint-eligibility predicates. Xcode CI establishes that the Objective-C++ UIKit changes compile and link; runtime redraw and timer behavior still need device verification.

## 3. Terminal circles and actual final positions

The producer already ended each path at its own last point, and the old renderer also drew the terminal marker at `p.end`. The new code makes that relationship explicit and narrows what a circle means:

- `GuidelineTerminalRestMarker` returns a position only for a finite complete resting or stopping path whose last point equals its end bit-for-bit, with bounded point count. Guide rendering uses that returned last point for both the stroke end and circle.
- Pocket candidates, bounded time-limit exits and unresolved rail exits get no rest circle. A capture/pocket-zone position is not an on-table final resting position. Pocket legality rings remain separate.
- Already-resting balls have a one-point resting path and keep their marker at that point.

Across the three raw traces, the audit counted **84,633 candidate paths**, of which **82,923** ended in a terminal rest outcome. All 84,633 had `lastPoint == path.end` exactly; zero endpoint mismatches, maximum absolute delta zero. The other 1,710 were primarily pocket outcomes and are no longer given rest circles. These counts verify internal marker/path agreement, **not** agreement with the game's eventual resting ball.

**Why circles can still look away from the real finish.** The fitted predictor can stop a simulated ball early, late, or somewhere the native game does not. Held-out T4 remains the concrete counterexample: the native game potted ball 3 at about 4.57 s, while the fitted rollout predicted an on-table stop at about 5.144713 s with endpoint `(+85.9878, +47.0603)`. It also predicted false pocket outcomes for balls 6 and 10. Moving a circle onto the model's own final point does not correct that physical prediction error. The historical endpoint error measurements are unchanged.

## Native-physics status

Exact native prediction is not integrated. Native analysis now locates `GameManager simulateShot:time:` at image-relative implementation `0x100742ef8`; its body sets up simulation timing rather than being a usable standalone exact predictor. No native solver has been extracted, replayed against held-out shots, or substituted for the fitted rollout. There is no evidence for a 100% forecast claim.

## Tests and packaging

All seven strict local host suites passed, **5,295 checks** total: aim geometry 102, power control 166, spin control 118, table analysis 556, trajectory prediction 2,581, trajectory surface 159, Engineered Guidelines 1,613. The last suite grew from 787 to 1,613 checks with:

- potted outside / straddling / in-play transition classification, mixed raw versus in-play counts, and geometry-change reclassification;
- moving-only observed-trail paint eligibility and count bounds;
- 80 positive aim/power rollouts checking marker eligibility and exact coordinate equality, plus negative cases for pocket, timeout, unresolved and a deliberately perturbed endpoint.

The build, artifact and unsigned IPA checksums are recorded below once CI and packaging complete.

### CI and artifact

Source commit `c6d4167c6afd3e23c715e59db111780101acbfa8` built successfully in [GitHub Actions run 52327143839](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52327143839), job `161836506880`. The macOS job passed all seven host suites with the same counts above, then compiled and uploaded the arm64 iOS dylib. Its log records Xcode `16.4`, build `16F6`, and iPhoneOS SDK `18.5`.

- Artifact `EightBallDynamicProbeV8_8_3_EngineeredGuidelines`, ID `18063946538`: `143,738` bytes, SHA-256 `c4950619095984fc0dad0db030cfddd740ef4b02ecfe8a326e66fc0a17d68584`.
- CI-built `EightBallOffsetDump.dylib`: `431,808` bytes, SHA-256 `c1fa16809c1e2dc2c7d82c560f8c1a51323d98ba3c6b1ca9b4c9d8ffe8482659`, CRC-32 `11758ebb`. It is arm64 Mach-O with minimum iOS `15.0` and SDK `18.5`.
- The CI-built `libloader` is retained as build evidence (`51,440` bytes, SHA-256 `94fe8ead493c7615df16c3c5ea7160ef9b715e434a43382414e5c6779ba38940`), not embedded. Packaging preserves the verified base loader.

### Unsigned IPA

[Download the unsigned v8.8.3 IPA](C:/Users/User/Documents/deepseek-harness/Clean%20Work/8bp_build/patched/8BallPool_56.36.1_DynamicProbeV8_8_3_EngineeredGuidelines_UNSIGNED.ipa).

| Field | Verified value |
|---|---|
| File | `8BallPool_56.36.1_DynamicProbeV8_8_3_EngineeredGuidelines_UNSIGNED.ipa` |
| Size | `100,448,570` bytes |
| SHA-256 | `d9d6ba3208853313b111aaf703b66bad8a331fc0505eb9f3450a93b8dc44f0af` |
| Signing | unsigned; not installed or run here |
| Archive checks | ZIP CRC test ok; all 3,542 entries read back |
| Entries changed | exactly one: `Payload/pool.app/Frameworks/EightBallOffsetDump.dylib` |
| Unchanged entries | 3,541, byte-identical to the verified v8.5 unsigned packaging base |
| Embedded dylib | CI dylib above, `431,808` bytes, CRC-32 `11758ebb` |
| Embedded libloader | base loader preserved; `7,206,800` bytes, SHA-256 `6ae6fd2077143790bfcceacf4d6245964f48fc75607520302af753a5f1246365` |

The packaging manifest is [the v8.8.3 package manifest](C:/Users/User/Documents/deepseek-harness/Clean%20Work/8bp_build/artifact_v8_8_3_engineered_guidelines/package_manifest.json). It records the successful run, artifact digest, every inspected archive field and the exact replacement hashes. The earlier v8.8.2 IPA and artifact were not overwritten.
