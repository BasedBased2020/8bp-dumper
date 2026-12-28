# v8.7.0 Engineered Guidelines (unsigned candidate)

v8.7.0 adds a read-only Aim panel section titled `ENGINEERED GUIDELINES - READ ONLY` with one switch, labelled exactly `Engineered Guidelines`. The switch is off by default and independent of Master Enable. When on, it arms the existing observed identity trails, the live motion forecast, all-ball pre-shot predicted paths, and ball-coloured predicted endpoint markers. There is no second forecast toggle in the UI. The old `EightBallR4SetPredictionEnabled` entry point remains as a compatibility spelling and now calls the same enable function.

This is an **unsigned source candidate**. The workspace can host-compile and replay the pure C++ model. The iOS compile is a separate GitHub Actions step. The new overlay has not been installed, exercised, timed or screenshotted on a device here. The previous v8.6.3 R4F calibration is the device-proven baseline; this revision changes neither that calibration nor the game-write guards.

- Version: `8.7.0`
- Product: `EightBallDynamicProbe-v8.7.0-EngineeredGuidelines`
- Event schema: `11` (new pre-shot summary fields)
- CI run [52306316303](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52306316303) succeeded on source head `78a8fab50d7f02da31fec36d7786514e97de12c6`: all seven suites passed, and Xcode built the arm64 dylib. The unsigned IPA is packaged and verified below.

## One switch, four kinds of drawing

| State while the switch is on | Observed trails | Live forecast | Pre-shot paths | Endpoint markers |
| --- | --- | --- | --- | --- |
| Off | Cleared | Cleared | Cleared | Cleared |
| No valid snapshot, geometry, projection or on-table input | Not drawn | Cleared or withheld | Cleared | Not drawn |
| Normal-game cue held at rest; aiming and power are held | Existing observed trails | Cleared (no rolling ball) | All on-table balls | One per on-table ball |
| Balls moving | Recent observed trail points | Existing short-horizon rollout where valid | Cleared | One per moving live-forecast path |
| Cue released, input invalid, switch off or runtime reset | No stale path retained | Cleared | Cleared | Cleared |

Enabling the only switch sets the internal forecast permission too. Disabling clears the analyzer, forecast, projection and pre-shot model. The model executes no shots, stores nothing in game memory and has no entitlement to input or game state beyond the existing sampler. Master Enable still governs only the write-capable arms.

### Exact marker policy

The pre-shot stage draws a non-resting path only when it has at least two finite points. Every valid on-table path, including an untouched ball whose one-point path is its initial resting position, gets an endpoint marker. Markers use the same existing ball palette and calibrated projection as the lines:

| Ball | Predicted path | Endpoint marker |
| --- | --- | --- |
| Cue 0 | Warm-white, solid | Filled warm-white circle |
| Solids 1-8 | Identity colour, solid; 8 is near-black | Filled identity-colour circle |
| Stripes 9-15 | Identity colour, dashed | Outline-only identity-colour ring, no fill and no white core |

The endpoint rings are 4.2 UIKit points in radius with a 1.9-point stroke. Filled endpoint circles are 3.1 points in radius. Both use full opacity. These are screen-space marker sizes, not claimed game-object diameters. Projection is still `SurfaceStrokeForBall` palette plus `SurfaceProjection.Map`; R4F calibration is unchanged.

## Pre-shot input and lifecycle

`EngineeredGuidelines.h` is pure C++11. `PredictEngineeredGuidelines` takes an `Analysis` snapshot plus `aimRadians` and `power`. It reads no clock, allocates nothing, performs no Objective-C or UIKit calls, and does not modify its input. The same state and inputs produce byte-identical output. A failed call zeroes paths and counters and returns `valid:false`, not a previous prediction.

The overlay calls it from `TableAnalysisOverlay.mm` only when the current record is normal game mode (`gameMode == 7`), cue aim is active (`cue.aimEnabled != 0`), power is held (`cue.powerMode == 1`), the snapshot and geometry are valid, there is no outside-playing-area warning, tracked balls exist, and the analyzer reports neither moving balls nor state-2/4 transitions. Its inputs are the currently sampled `guideAimAngle` and `cue.power`. The first eligible record runs a rollout; every sixth processed record refreshes it with a fresh aim/power reading while eligibility persists. This is a record counter, not a claimed 60 Hz or frame-time measurement. Any ineligible record clears the pre-shot view immediately.

That means these are **predicted paths from the current held aim and power**, not a recording of a stroke that has already happened. They may update while the player moves the cue or holds a different power. A short release can reach a different power or timing than the preceding stationary sample; that changes launch speed and is not corrected by extrapolating the release.

The pure API rejects rather than guesses on invalid snapshots, missing geometry, the analyzer's outside warning, moving tracks, missing cue, non-finite aim/power or track fields, aim outside the closed interval `[0, 2*pi]`, and power outside `[0,1]`. Problem bits are the existing `kForecastProblemSnapshot`, `Geometry`, `Unsettled` and `Input` bits. In particular, if practice-mode history leaves the analyzer's tracks stale and still marked moving, normal-game prediction is withheld. The off-device replay includes two such refusals.

## Rollout and coefficients

The rollout adapts the existing R4B trajectory integrator to start from a stationary table plus a launched cue. Every on-table identity begins with a resting path at its sampled position. With zero launch speed the result is complete immediately: all on-table balls are resting and no line is drawn. Otherwise the cue launches along `(cos(aim), sin(aim))`; subsequent transitions are integrated until every path stops, enters the pocket-capture circle, an unresolved mouth state is reached, or the time limit expires.

| Quantity | v8.7.0 value | Meaning |
| --- | --- | --- |
| Launch speed | `min(663.06 * (1 - sqrt(1 - power)), 663.06)` for `0 <= power <= 1` | Native coordinate units per second; zero at zero power; affine offset 0. |
| Sliding deceleration | `193.0` | Units/s^2 while the contact point slips. |
| Rolling deceleration | `10.9` | Units/s^2 after the sliding-to-rolling transition. |
| Spin transfer | `2.5` | Solid-sphere coupling used by the integrator. |
| Initial cue surface speed | `0.0` | No fitted kick, side-spin launch boost or throw model is added. |
| Ball-ball restitution | `0.97` | Equal-mass normal impulse; overlapping bodies are position-corrected. |
| Cushion normal restitution | `0.79` | Normal velocity retained at a rail. |
| Cushion tangent retention | `0.84` | Tangential velocity retained at a rail. |
| Cushion spin normal retention | `0.35` | Normal spin component scaling (substep is `1/2400` s). |
| Cushion spin tangent retention | `0.95` | Tangential spin component scaling. |
| Pocket capture radius | `8.5` | Native units from the pocket-centre candidate. |
| Horizon | `15.0` s, at most `36,000` substeps | A still-moving path at the horizon is a `time_limit`, not a completed stop. |

Simulation substeps are `1/2400` s. A sliding path records points at `1/60` s and a rolling path at `0.125` s, plus collision, stop, pocket and terminal events. Paths are capped at 128 points; a longer path sets `pointsTruncated` and its final point replaces the last stored point. The final point of a stopped, pocket, unresolved or resting path is set to the exact terminal position and time, including when that terminal lands close to the last cadence sample. `endX/endY` is that terminal point. An endpoint can therefore sit on a rail, at a capture circle or at the horizon when the modelled motion is unresolved.

The fitted restitution is a compromise, not a measured universal constant. At the other defaults, mean endpoint error on this same offline sample was about 53.9 units at restitution 0.85 and about 60.6 at 0.97; 0.97 substantially reduced median error (about 47.9 to 40.4) and slow-shot errors, while 0.98, 0.99 and 1.0 were worse on the aggregate. Sliding and rolling deceleration were kept close to measured deceleration (about 191-193 and 10.88 units/s^2 respectively); cushion and spin sweeps did not produce a clearly better justified combination. These are fitted empirical coefficients, not a claim that the game runs this integrator.

### Outcome vocabulary

Final predicted paths use `resting` (not moving at launch or untouched), `stop` (came to rest in the model), `pocket_candidate` (entered the capture circle), `time_limit` (still unresolved at 15 s) or `rail_unresolved` (mouth state not decided). `launched` is an internal moving-state value, not a final terminal outcome. `pocket_candidate` is a geometric candidate, not a pot guarantee or probability. The `scope` field describes path complexity (direct, rail, ball contact and so on); it is not a confidence score.

## Offline evidence and its limits

The calibration target is the ten pre-shot candidates extracted from the three previously supplied raw 56.36.1 traces (the same raw material used for earlier R4 work). This was an **in-sample fit and replay**, not a held-out dataset or an independent device trial. The evaluator fed sampled raw records through the production host `Analyzer`, invoked `PredictEngineeredGuidelines` at the selected pre-release record, then compared the model to later raw records. It did not run the Objective-C++ overlay, UIKit drawing, refresh cadence, marker geometry or the power/aim release gate.

Ground truth for an endpoint is the last raw position of that ball number at or before the first record at/after release where all state-1 balls report zero velocity. Non-state-1 balls at that time are treated as off-table/potted. A ball counts as actually moved when it is off-table or its raw position changed by more than 0.15 native units. Endpoint error is Euclidean distance in native game coordinates between the predicted endpoint and that final raw position. It is compared only for balls that actually moved and remain on-table. These are coordinate units, not screenshot pixels or millimetres.

| Shot label | Pre-shot record | Result | Predicted moving paths / raw movers | False-moving paths | Endpoints compared | Mean error | Median error | Max error |
| --- | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| T1S2-break | 4643 | Accepted; cue pot candidate matched an off-table outcome | 1 / 1 | 0 | 0 | n/a | n/a | n/a |
| T1S3-break | 5915 | Accepted | 16 / 10 | 6 | 10 | 66.67 | 26.07 | 185.82 |
| T1S4-slow | 6565 | Accepted | 2 / 2 | 0 | 2 | 2.53 | 4.50 | 4.50 |
| T1S5-slow | 7686 | Accepted | 2 / 2 | 0 | 2 | 3.14 | 4.14 | 4.14 |
| T2S1-break | 749 | Accepted | 16 / 16 | 0 | 15 | 72.04 | 59.29 | 204.55 |
| T3S1-break | 833 | Accepted | 16 / 10 | 6 | 10 | 71.36 | 62.39 | 194.94 |
| T3S2-short | 1309 | Accepted; cue pot candidate matched an off-table outcome | 1 / 1 | 0 | 0 | n/a | n/a | n/a |
| T3S3-break | 1758 | Accepted | 13 / 11 | 2 | 8 | 46.91 | 41.44 | 135.78 |

Across the eight accepted starts, every one produced 16 on-table paths and completed within the horizon without timeout. Summing motion classifications: raw movers `53`, predicted movers `67`, predicted movers that truly moved `53`, predicted movers that did not move beyond the threshold `14`. Thus all raw movers were at least flagged as moving in this sample, but the model also predicted motion for 14 balls that ended essentially at rest. Motion flagging is far easier than path accuracy.

For the **47 endpoint comparisons from six accepted starts**, mean error was `60.586`, median `40.356`, 90th percentile `155.534`, maximum `204.550` native units. The upper median is reported for even-sized subsets in the per-shot table. The playing rectangle is 254 by 127 native units, so these errors are substantial. The two short roll shots each had only two movers and errors near 2.5-4.5 units, but that is four endpoints total and not evidence of general sub-ball precision. Break and multi-ball-collision starts produced tens to hundreds of units of endpoint error. Small early differences in a cluster amplify through later rail and ball contacts; deterministic output does not make a chaotic endpoint accurate.

Pocket classification was also only partial: nine paths were labelled `pocket_candidate`. Five balls were actually off-table at ground truth, of which two had a matching candidate. The other seven candidate labels ended on-table at ground truth, and three actually off-table balls were not labelled pocket candidates. These are raw counts on ten selected starts, not a calibrated probability of potting.

Two candidates failed closed with problem mask `4` (`kForecastProblemUnsettled`) and zero paths: T1S1 came from practice mode 12 with stale analyzer tracks, and by T1S6 the analyzer still carried stale moving tracks from that history. The replay printed their analysis state but did not bypass it. The overlay's normal-game aiming gate would not have opened for the practice-mode record; a lingering stale analyzer track can still withhold a normal-game view until its state is valid. This is a real limitation of the integrated feature, not a prediction to hide.

Reproduce the host-only backtest by compiling `8bp_build/r4_research/eg_backtest.cpp` with the production include directory and the current `EngineeredGuidelines.h`, then running it on the prepared `eg_inputs` directory. The evaluator and raw traces stay outside the source tree; final output was retained in the ignored scratch as `eg_final_metrics.txt`.

## Telemetry and diagnostics

The R4 session metadata now advertises `EngineeredGuidelines`, exact `predictionControlLabel`, `predictionControlIndependent:false`, `predictionArmedWhenGuidelinesEnabled:true`, default-off status, the launch formula, coefficients, refresh interval, input policy, outcomes and marker policy. The generic v7 session event advertises the single `engineered_guidelines_read_only` runtime feature and exact UI label. Product identity is v8.7.0 / schema 11.

Every existing R4 summary carries these pre-shot fields: `guidelinesEnabled`, `Valid`, `Completed`, `TimedOut`, `Problems`, `SampleNo`, `AimRadians`, `Power`, `LaunchSpeed`, `OnTableCount`, `PathCount`, `MovingPathCount`, `RestingCount`, `CompletedPathCount`, `PocketCandidateCount`, `UnresolvedCount`, `SimulatedSeconds`, `Steps`, `Paths`, and `QualitativeScope`. The `guidelinesPaths` array stores each present path with `number`, `outcome`, `scope`, `pocketIndex`, `ballContacts`, `railContacts`, `predictedSeconds`, `endX`, `endY`, `pointCount`, `pointsTruncated` and `markerStyle`. A new `r4_guidelines_summary` with `summaryKind:"preshot_onset"` is emitted when a valid pre-shot prediction becomes available; the existing `r4_forecast_summary` remains motion-onset telemetry. No points array is added to JSONL.

The panel status line reports OFF/WAITING/HOLD/READY/AIM/LIVE. `AIM` includes the current pre-shot path and candidate counts when valid. Invalid input clears the display, and the status distinguishes withholding from a valid prediction. Text framing and ring sizes compile in the same overlay translation unit; there is no claim here that the new appearance has been seen on a device.

## Verification, build and packaging

Local Windows host verification with `g++ -std=c++11 -O2 -Wall -Wextra -Werror`: the new `dylib/tests/engineered_guidelines_test.cpp` passes **456 checks**. It covers launch monotonicity and clamping, marker policy for cue/solids/stripes and invalid numbers, zero-power resting paths for every observed ball, rolling stop and terminal consistency, equal-mass contact awakens an object while another ball stays resting, angle direction, exact determinism and input immutability, and rejection/clearing for every bad-input class. The existing six suites still pass on the same host: aim `102`, power `166`, spin `118`, table analysis `556`, trajectory prediction `2581`, surface `159`. Total: **4,138 checks, zero failures** in seven suites.

These host tests do not compile Objective-C++ or link UIKit. The workflow runs the same seven strict host steps, then `dylib/build_macos.sh` on macOS with Xcode's iOS SDK, then uploads the dylib artifact.

[GitHub Actions run 52306316303](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52306316303) completed `success` on `main` head `78a8fab50d7f02da31fec36d7786514e97de12c6` at `2026-12-28T13:37:20Z`. The job log records Xcode `16.4`, build `16F6`, iPhoneOS SDK `18.5`, the same strict host-test totals (`102`, `166`, `118`, `556`, `2581`, `159`, new `456`), and both output binaries as `Mach-O 64-bit dynamically linked shared library arm64`. The downloaded artifact `EightBallDynamicProbeV8_7_0_EngineeredGuidelines.zip` (artifact ID `18054233683`, 137,089 bytes, SHA-256 `4dd3fa01f6f3bfc6767f911c734330112d6beec401131d882cca4b3b6f609004`) contains:

- `EightBallOffsetDump.dylib`: **414,272 bytes**, SHA-256 `3216e34168eab548ca20d96c279a57312bd43c4240841dd6034900e4c7f98816`. Its Mach-O CPU type is ARM64, and the binary contains the v8.7.0 product identity and `Engineered Guidelines` label.
- CI-built clean `libloader`: 51,440 bytes, SHA-256 `94fe8ead493c7615df16c3c5ea7160ef9b715e434a43382414e5c6779ba38940`. As in the prior packaging policy, it is build evidence and is **not embedded** in the IPA.

The unsigned IPA is `8bp_build/patched/8BallPool_56.36.1_DynamicProbeV8_7_0_EngineeredGuidelines_UNSIGNED.ipa`: **100,441,780 bytes**, SHA-256 `a0a9ff450e826e279362939500b366f7c5c66a5c5049e61b358a4a6726c9df3c`. The packer verified the base SHA-256 `4ffcb10e02da86e2be00e6c32f5971fdf1e344c2919f0f207bfbb8a3256f4d52`, rewrote only `Payload/pool.app/Frameworks/EightBallOffsetDump.dylib`, and then read every archive entry back. All **3,542 entries** pass CRC; **3,541 are byte-identical** to the base, the replacement embedded dylib is byte-identical to the CI artifact above, and the original bundled loader bytes are preserved. The packaging manifest is in ignored scratch at `8bp_build/artifact_v8_7_0_engineered_guidelines/package_manifest.json`. This establishes archive integrity and provenance only. It does not sign, install, launch, time or visually verify the overlay; that device check remains open.
