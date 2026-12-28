# v8.5.0 — R4B experimental trajectory forecast

**Status: the v8.5.0 forecast passed strict host tests, compiled and linked for arm64 iOS in GitHub Actions run [52281332919](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52281332919), and was packaged into a verified unsigned IPA. The operator reports signing and installing it externally and seeing the experimental forecast render only while Live table map was enabled, with dashed paths visually following the balls in their initial try. The operator then supplied six raw/event/session capture files from two device sessions. They are retained byte-identically outside git and independently audited below: raw layout and timestamps agree with the events, nine motion-onset forecast summaries report generated and completed paths, and the logs show map-only, clearing and re-enable behavior. This is runtime telemetry from the supplied build, not measured trajectory accuracy, frame-time performance or signed-binary attestation. A metadata-only defect was also found: generic R4A labels still say prediction is absent although the R4-specific configuration and events describe R4B.** The separately recorded v8.4.0 R4A live-map smoke remains the prior version's evidence; see the [v8.4 R4 guide](V8_4_TABLE_ANALYSIS_GUIDE.md). R4B does not inherit that smoke result.

This release keeps the guarded v7 aim, R2 power, R3 spin/English and R4A observed map. It adds a default-off, read-only forecast beside the map. The forecast is a deterministic simplified physics preview, not a calibrated probability, an ownership/turn calculation or a shot executor.

## Identity

| Item | v8.5.0 R4B |
|---|---|
| Probe version / session file version | `8.5.0` |
| Shared product label | `EightBallDynamicProbe-v8.5.0-R4BTrajectoryForecast` |
| Event schema | `9` |
| Session `mode` and `session.json` `controlMode` | `automatic_direct_pot_aim_guarded_r2_power_guarded_r3_spin_and_opt_in_read_only_r4_table_map_and_experimental_trajectory_forecast` |
| Raw record layout | unchanged: magic `8BPTRC04`; header reports format version `1`, 72-byte header, 3,944-byte records; no new raw fields |
| Display version | `v8.5.0` |

`dylib/ProbeIdentity.h` is the single version/product/schema source. Schema 9 is an additive R4 diagnostics change on top of schema 8. The supplied device events and the second session's JSON identify this product, version `8.5.0` and schema `9`; their generic R4A labels are stale, as detailed under device telemetry below. The raw header version is `1`, independent of the trailing `04` in the magic.

## Controls and freshness

The existing panel title remains `8BP AIM/POWER/SPIN`. Its R4 section is now `R4 TABLE MAP + FORECAST - READ ONLY`. Below `Live table map` is `Trajectory forecast (experimental)`, with accessibility identifier `r4.forecast.toggle`. The hint says solid trails are observed, dashed bright paths are experimental forecasts rather than calibrated probabilities, and neither feature executes a shot.

- **Launch default:** both `Live table map` and `Trajectory forecast (experimental)` are off. Master and all R1–R3 arms remain off as before.
- **Independent opt-ins:** the map switch still requires nothing else. Master, arm and dry-run state are independent of R4. The forecast switch is a separate preference, but forecasts execute only while the table map is enabled. Arming the forecast with the map off produces no forecast until the map is on.
- **Retention:** turning the map off clears tracks and forecast but does not erase the forecast preference. Turning the map back on can resume forecasting. A new session configuration resets both opt-ins to off.
- **Invalid or unsettled input:** an invalid snapshot or geometry, a stable reading outside the playing area, or no moving input clears the forecast and associated UI immediately. A stable reading outside the playing rectangle withholds the preview; ordinary raw state-2/4 sink and rail animations are ignored rather than treated as failures or obstacles.
- **Cadence:** the map still follows enabled samples. A forecast is computed on the first moving sample after an idle/cleared interval and then every six enabled samples (normally 10 Hz at the 60 Hz sampling cadence), from that sample's analysis. Between refreshes the map can be newer than the displayed forecast; `forecastSampleNo` identifies its source. Turning the forecast or map off clears it rather than showing a stale path.
- **Display:** only valid forecasts with paths are drawn, as dashed bright identity-coloured curves in the same top-down physics coordinates as the observed map, with a terminal marker/capture halo. They are not projected onto the game view and no trajectory point is written to game memory.

The Objective-C++ work now compiles and links in the actual arm64 iOS build recorded below. That checks syntax, Objective-C++ types and linkage. The operator reports that the forecast rendered in the installed build and obeyed the map gate. That is an unmeasured visual report; detailed layout, lifecycle, toggle/clearing behavior and main-thread cost of a refresh remain unmeasured.

## Pure model

`dylib/TrajectoryPrediction.h` is header-only C++11 in namespace `eightball_r4`, included by the R4 overlay. It allocates nothing, performs no I/O or wall-clock calls, reads no game memory and has no write path. Its input is an `Analysis` produced by `TableAnalysis.h`; its output is a fixed-size `TrajectoryForecast` with at most 16 paths and 128 sampled vertices per path.

Only stable, sampled-on-table tracks become bodies. Raw state 1 supplies positions, sampled velocities, radius and surface spin velocity; the analyzer converts stable raw spin to surface velocity `(-radius * spinY, radius * spinX)`. Raw states 2 and 4 never become forecast bodies or obstacles. Stationary state-1 balls are still collision obstacles and can be awakened by a modelled hit, at which point they gain a path. Identity is the sampled ball number only; there is no inferred ownership or potted state.

### Input gates

`PredictTrajectories(analysis, nullptr)` is ignored. Output is zeroed before evaluation, including every rejected call, so an earlier path cannot survive.

| `forecastProblems` bit | Value | Meaning |
|---|---:|---|
| snapshot | 1 | analysis snapshot is not valid |
| geometry | 2 | geometry invalid or fails the pure table geometry checks |
| unsettled | 4 | valid snapshot still warns of a stable ball outside the playing area |
| input | 8 | an available track has non-finite data, radius outside the accepted range, speed above the plausible cap, or its centre/radius is outside the playing rectangle |

A physical reading inconsistent with the model rejects the whole forecast (`valid=false`), rather than dropping that ball and continuing. Transitional counts by themselves are not a rejection: ignored animations are simply absent from stable tracks.

### Motion, contact and stopping rules

Production uses a `1/2400 s` substep and a maximum of `15 s` / `36000` steps. Integer/continuous stopping times are numerical estimates, not exact game timings.

| Rule | Production value |
|---|---|
| sliding deceleration along the slip direction | `193.0 units/s²` |
| rolling deceleration opposite velocity | `10.9 units/s²` |
| spin/surface-velocity transfer while sliding | `2.5` (solid-sphere torque ratio) |
| slip speed below which sliding becomes rolling | `0.15 units/s` |
| equal-mass ball-ball normal restitution | `0.85` |
| cushion normal restitution | `0.79` |
| cushion tangential velocity retention | `0.84` |
| cushion spin retention, normal / tangent | `0.35` / `0.95` |
| pocket capture radius around each fitted pocket centre | `8.5 units` |

Sliding acceleration opposes `v - s`; sliding speed drops at 193 while surface velocity spins up toward it, and the body enters rolling when slip is at most 0.15. Rolling decelerates opposite velocity until rest. Backspin can reverse travel while the surface catches up. Ball-ball contacts are equal-mass hard-disk impulses with positional correction; ball-ball impulses leave surface spin unchanged, after which slide/roll rules apply. Cushion normal/tangential velocity and spin are damped by the table above. The coefficients marked as estimates were chosen from the first trace; this is a simplified model, not a recovered replica of the game's physics solver.

Capture is tested every substep before the cushion response, because pocket centres lie beyond the playing rectangle. A modelled moving body entering an 8.5-unit circle ends as a pocket candidate at that pocket index. Cushion openings are allowed only along a heading whose closest approach can enter a capture circle; a ball that enters a mouth but recedes without capture ends as rail-unresolved instead of being given an invented path outside the table. A resting body is never silently removed by the capture check. Rails reflect/damp velocity and spin according to the table.

Path vertices are sampled while sliding at `1/60 s` and while rolling at `0.125 s` (also at model events). They are capped at 128; a full path is marked `pointsTruncated` and its last vertex is replaced by the current endpoint. These samples are for drawing/interpolation; the simulation itself still uses the fine substep.

### Outputs

Each `ForecastTrajectory` has `number`, `hasPath`, `outcome`, `scope`, `pocketIndex` (`-1` unless captured), `ballContacts`, `railContacts`, `predictedSeconds`, `end`, `pointCount`, `pointsTruncated`, and arrays of up to 128 `(x,y)` vertices and vertex timestamps. `ballContacts` counts impulse applications in substeps, **not distinct physical collisions**; repeated contact chatter is possible in a tightly packed synthetic cascade and can inflate this diagnostic.

| Outcome | Value | Meaning |
|---|---:|---|
| `not_moving` | 0 | enum value for no motion; such a ball has no path |
| `stop` | 1 | rolling model speed reached rest |
| `pocket_candidate` | 2 | moving model body entered a pocket capture radius |
| `time_limit` | 3 | path still moving when the step budget was reached |
| `rail_unresolved` | 4 | model entered a rail mouth but neither captured nor validly returned to play |
| `unknown` | — | name fallback for an out-of-range numeric value |

`forecast.valid` means the input passed the pure gates. `forecast.completed` means no modelled body was still moving at exit and no path was rail-unresolved. `timedOut` is true when any modelled body remained in motion at the step limit. `pathCount` counts initially moving bodies plus stationary bodies awakened by model contacts. `completedPathCount` counts `stop` and `pocket_candidate`; `unresolvedCount` counts `rail_unresolved`. `inputMovingCount`, `steps` and `simulatedSeconds` expose how much the preview drew from sampling and how far it integrated.

| Scope | Value | Descriptive class |
|---|---:|---|
| none | 0 | no path |
| direct | 1 | no modelled ball or rail contact |
| rail | 2 | at least one modelled cushion contact, no ball contact or unresolved ending |
| ball_contact | 3 | at least one modelled ball contact (possibly also cushions) |
| unresolved | 4 | rail-unresolved ending |

Scope uses precedence `unresolved > any ball contact > any rail contact > direct`. It describes model interaction complexity only. It is not a confidence score, calibrated probability, expected pot percentage or prediction that the game will award a turn.

## Overlay integration and schema 9 telemetry

`TableAnalysisOverlay.mm` calls the production predictor without a horizon override. The installed UI uses the default 15-second horizon. Only the pure host time-limit fixture compiles the header with `EIGHTBALL_FORECAST_MAX_SECONDS=4.0` to reach the guard quickly; the offline evaluator was rebuilt without any override.

Forecast data uses the existing shared append-only R4 event sink. No second log, new raw `.bin` format or game-memory write is introduced. Events retain the shared `seq`, `event`, `product` and `sessionIdHex` envelope. `ProbeIdentity.h` now places `8.5.0`, the new product and schema `9` in the existing session header/configuration paths.

| Event | When | Forecast-related content |
|---|---|---|
| `r4_session_configured` | R4 session setup | metadata: feature/mode, both opt-ins default off, forecast needs the map, refresh every six samples, read-only/no-shot/no-probability flags, outcomes, limits and all coefficients above |
| `r4_forecast_config_changed` | forecast preference actually changes | `enabled`, `enabledByDefault:false`, `requiresTableMapEnabled:true`, `executesShots:false`, `writesGameMemory:false`, `probabilities:false` |
| `r4_forecast_summary` | first valid forecast after an idle or cleared interval (`motion_onset`) | `summaryKind`, sample and analyzer counters/status, plus the forecast summary and paths below |
| `r4_summary` | periodic accepted-sample summary and the final summary when disabling the map | existing R4 analysis fields plus `forecastEnabled`, `forecastValid`, `forecastCompleted`, `forecastTimedOut`, `forecastProblems`, `forecastSampleNo`, `forecastInputMovingCount`, `forecastPathCount`, `forecastCompletedPathCount`, `forecastPocketCandidateCount`, `forecastUnresolvedCount`, `forecastSimulatedSeconds`, `forecastSteps`, `forecastPaths`, `forecastQualitativeScope` |
| `r4_enabled_changed` | map enabled/disabled | adds `forecastEnabled` preference; disabling clears runtime state after any final summary |
| `r4_status_changed` | existing map status transitions | adds `forecastEnabled`, `forecastValid`, `forecastPathCount`, `forecastPocketCandidateCount` |

`forecastQualitativeScope` is the fixed descriptive string `descriptive model complexity only; no calibrated probability`. The configuration records the calibrated-probability policy as `predictionProbabilities:false` and calibration as `one_56.36.1_device_trace_offline_only; experimental_short_horizon_not_calibrated_probabilities`.

Each `forecastPaths` entry is emitted only for `hasPath` and contains:

- `number` (0–15), `outcome` (string name above), `scope` (numeric class above), `pocketIndex` (-1 or pocket index);
- `ballContacts`, `railContacts` (model event counters, with the impulse-count caveat);
- `predictedSeconds`, `endX`, `endY` (model time and endpoint for its outcome);
- `pointCount`, `pointsTruncated` (storage metadata only).

Per-vertex forecast arrays and timestamps are held in fixed memory for drawing. They are not logged. Analytic arrays contain counts/status/endpoints, not new room geometry or inferred ownership. A cleared forecast reports zero/`false` values; a final disabled summary can preserve the last forecast as historical data identified by `forecastSampleNo`, not as live output.

## Verified host tests and arm64 build

Executed locally on Windows with `g++ -std=c++11 -O2 -Wall -Wextra -Werror -I dylib`; output binaries were kept outside the repository in the ignored research folder. These are host compiler results, not Xcode/iOS results.

| Suite | Checks | Result |
|---|---:|---|
| aim geometry | 102 | passed |
| R2 guarded power | 166 | passed |
| R3 guarded spin/English | 118 | passed |
| R4 table analysis | 556 | passed |
| R4B trajectory prediction (new) | 2581 | passed |

The new suite covers model constants/names/null output, deterministic stationary forecasts, invalid snapshot/geometry/warnings/non-finite inputs and stale-output clearing, state-2/4 exclusion, analytic rolling stop, sliding/spin-up, backspin reversal, cushion rebound, pocket candidate/miss classification, equal-mass head-on transfer, awakened targets, a three-ball cascade, and horizon/vertex-budget handling. The three-ball near-touching synthetic cascade also exposes repeated impulse chatter noted above; its final positions remain separated and the deterministic regression passes.

GitHub Actions reran all five suites on macOS with `xcrun --sdk macosx clang++ -std=c++11 -Wall -Wextra -Werror` (the new trajectory suite also uses `-O2`). The observed outputs were 102, 166, 118, 556 and 2,581 passed checks respectively. The downloaded CI job logs are retained under the ignored `8bp_build/artifact_v8_5_0_r4b/logs/build/` evidence folder.

## Actual arm64 CI build and unsigned IPA

The v8.5 workflow was dispatched on `main` at head `a7bbe76d482b36be53f38783c49f3048e85d045e`, run ID `52281332919`, attempt 1. It completed with conclusion `success` on 2026-12-28 at 11:03:52 UTC. All steps passed: checkout, toolchain report, all five host suites, arm64 compile, artifact upload and job completion.

- The runner reported Xcode `16.4` build `16F6` and iPhoneOS SDK `18.5`.
- The compile step's log reports both outputs as `Mach-O 64-bit dynamically linked shared library arm64`. The build script compiled the Objective-C++ overlay sources with `-arch arm64 -miphoneos-version-min=15.0 -fobjc-arc -O2`, linked Foundation, UIKit and CoreGraphics, then applied ad-hoc signatures with `codesign --sign -`. Ad-hoc signing is a build step, not signing with an Apple developer identity for installation.
- Artifact `EightBallDynamicProbeV8_5_R4B`, artifact ID `18043407627`, was uploaded successfully and downloaded with authentication. The downloaded ZIP is 127,753 bytes; its SHA-256 `927863d1f67616855c950b9995d9f766ea8f295fe632565111e8df00363e1874` matches both GitHub's artifact digest and the CI upload log. The archive CRC test passed and it contains exactly `EightBallOffsetDump.dylib` and `libloader`.
- The extracted `EightBallOffsetDump.dylib` is 397,424 bytes, SHA-256 `ac6aa8f6d8a47a09cfaeda0e7dc73f13d113cc37cfa2aad29a0ede853759f5e2`. Independent Mach-O parsing confirms little-endian 64-bit `CPU_TYPE_ARM64`, subtype 0, file type `MH_DYLIB`, minimum iOS 15.0, install name `@executable_path/Frameworks/EightBallOffsetDump.dylib`, a code-signature load command and the same seven system dependencies as the v8.4 dylib.
- Static symbol and string inspection of that dylib finds the new `EightBallR4IsPredictionEnabled` / `EightBallR4SetPredictionEnabled` exports, the `_forecast` and `_forecastEnabled` map-view properties, product identity `EightBallDynamicProbe-v8.5.0-R4BTrajectoryForecast`, `r4.forecast.toggle`, `r4_forecast_summary`, the experimental switch label and `rail_unresolved`. This shows the R4B integration was linked into the artifact; it does not show that any drawing or handler works at runtime.
- The CI-built `libloader` is 51,440 bytes, SHA-256 `94fe8ead493c7615df16c3c5ea7160ef9b715e434a43382414e5c6779ba38940`, byte-identical to the clean shim in the v8.4 CI artifact. It was inspected, but **not embedded** in this IPA.

The unsigned IPA is `8bp_build/patched/8BallPool_56.36.1_DynamicProbeV8_5_0_R4BTrajectoryForecast_UNSIGNED.ipa`: **100,433,273 bytes**, SHA-256 `4ffcb10e02da86e2be00e6c32f5971fdf1e344c2919f0f207bfbb8a3256f4d52`. It was built from the pinned v8.4 unsigned IPA (`4644dbc34a4af96d101e1bc2125a8fedb0281037140956d34faa60debc626495`) by replacing only `Payload/pool.app/Frameworks/EightBallOffsetDump.dylib` with the exact downloaded CI dylib. The script re-read all 3,542 entries, verified their bytes against the source except for the replacement, passed the archive CRC test, and confirmed that only the target's archive metadata changed. The other 3,541 entries and their packaging metadata are preserved.

This follows the v8.4 packaging policy: the base archive's existing 7,206,800-byte `libloader.framework/libloader` (SHA-256 `6ae6fd2077143790bfcceacf4d6245964f48fc75607520302af753a5f1246365`) remains embedded and unchanged. The CI-built 51,440-byte clean replacement is not in the unsigned IPA. The packaging manifest is retained at `8bp_build/artifact_v8_5_0_r4b/package_manifest.json`. **The packaged IPA is unsigned for installation. The operator reports signing and installing it externally with their usual tooling; the signed artifact's hash was not supplied or retained here.**

## Operator-reported initial device smoke

After the build above was packaged, the operator reported that they installed the v8.5.0 R4B build and tried it on a device:

- the build launches and the forecast works;
- the forecast draws only when `Live table map` is on, matching the intended gating;
- in their initial try the bright dashed forecast paths visually followed the balls' paths.

This was the first positive runtime report for v8.5.0 R4B. The initial report alone was **operator-reported, unmeasured visual feedback**, not a raw capture or a calibrated accuracy result. It supplied no screenshot/video, device model, iOS version, signed IPA/build hash, raw `.bin`, JSONL events or frame-time measurement. The operator later supplied the capture files audited next. Visual attribution still comes from the operator: logs contain forecast summaries, not rendered pixels. Paths looking right in the initial try do not establish accuracy for hard collisions or a pot probability.

## Operator-supplied device telemetry

The operator supplied six files from `Telegram Desktop`. They were copied without modification to the ignored folder `8bp_build/device_v8_5_0_20261228_111952Z/`, retaining the original name `session (12).json`. The source originals were not edited. These are user-supplied runtime files, not artifacts published by CI; the audit does not cryptographically identify the installed signed binary.

| File | Bytes | SHA-256 |
|---|---:|---|
| `8bp_trace_20261228_111952Z_d8a5b0f4_001.bin` | 67,107,232 | `fae16c736ae85575fb2e512205934745fc0ebbd6c8698855f25bc173e0116393` |
| `8bp_trace_20261228_111952Z_d8a5b0f4_002.bin` | 3,522,064 | `c374ab7f8518ee29a7675f291a42b31cbd5660bf3155fbf46bbc066ab61143f6` |
| `8bp_v8_events_20261228_111952Z.jsonl` | 422,651 | `12acd96905feb70e4596f974c021f1507d7b56f008805e467727a047a0e5c614` |
| `8bp_trace_20261228_112517Z_7910b99f_001.bin` | 20,662,688 | `24eb6e9922c45a463944cfa7e7c886f8e0476285b16b32611c3359e3ed60e080` |
| `8bp_v8_events_20261228_112517Z.jsonl` | 144,116 | `6eb752a6301c0cfd8886322d8ba2826fb5561a85b5234799b68c8b029e36dc0d` |
| `session (12).json` | 1,753 | `95dbb3dcb79b8754f04a2c593f10e1c8c91681b0677909f94bace474715c224f` |

`8bp_build/r4_research/audit_v850_capture.py` independently reads the raw headers/record prefixes and parses every JSONL line. Its result is `8bp_build/device_v8_5_0_20261228_111952Z/telemetry_audit.json` (57,778 bytes; SHA-256 `39cc90864fe53ff9dae2c5e1f6ba9063bbdc33530e5f0c9bfca7b0f350b3f8aa`). Both ignored. No host source, dylib or IPA was rebuilt or changed for this audit.

### Two sessions and raw records

| Property | Session A | Session B |
|---|---|---|
| Capture stamp / session ID | `20261228_111952Z` / `88172ca2d8a5b0f4` | `20261228_112517Z` / `3c36cbd37910b99f` |
| Supplied raw chunks | `001` (17,015 records) and `002` (893) | `001` (5,239 records) |
| Supplied event log | 119 events, 422,651 bytes | 63 events, 144,116 bytes |
| Supplied session JSON | none | `session (12).json` matches this session only |
| Raw records, one-based sample numbers | 17,908; `1..17908`, all unique/contiguous | 5,239; `1..5239`, all unique/contiguous |
| First–last record wall clock, UTC (2026-12-28) | `11:19:52.770`–`11:24:57.646` | `11:25:17.270`–`11:26:50.141` |
| First–last sampled monotonic span | 304.947 s | 92.871 s |
| Raw median / mean sample interval | 16.666 / 17.029 ms | 16.667 / 17.730 ms |
| Longest raw sample interval | 1,776.730 ms, ending at sample 2 | 1,646.081 ms, ending at sample 2 |

Every chunk has magic `8BPTRC04`, header version `1`, 72 header bytes, 3,944 record bytes, nominal `60` Hz and the matching session ID. The fixed header accounts for all 72 bytes; all three reserved values are zero, and the payload is an exact whole number of records with zero remainder. Chunk `002` of A starts at sample `17016`, immediately after `001` ends at `17015`; both share the same raw header. The audit unpacked and checked timestamps, sample number, ball count and address/count fields in the record prefix; it did not reinterpret the remaining raw payload as new telemetry. Raw capture covers far more than the map-enabled intervals, including startup/unsettled states.

Cadence is not continuously 60 Hz. Across all adjacent records A has 61 intervals over 33.4 ms, 40 over 50 ms and 16 over 100 ms; B has 58, 29 and 18 respectively. Both have one interval over 1 s, at sample 2 during initial capture. None is non-positive. Later intervals can also be late, for example A's 38.284 ms gap ending at sample 13372 and 45.906 ms at 13820. These are raw wall/monotonic spacing observations, not frame-time or predictor CPU-cost measurements. R4's own enabled summaries report `rejectedSnapshots:0` and `flightGaps:0`; those counters are not a promise that raw sampling never stalled.

### Identity, integrity and control chronology

Both event files are valid UTF-8 JSONL with LF endings, a final newline and contiguous `seq` from `1`. Every event in both files has the shared product `EightBallDynamicProbe-v8.5.0-R4BTrajectoryForecast` and the session's matching `sessionIdHex`. Every event carrying both `sampleNo` and `monotonicNs` matches the raw record at that sample exactly: **104/104 in A and 38/38 in B**. All raw sample references, including `forecastSampleNo` and geometry samples, exist and are within the session's records. The nine motion-onset records have `forecastSampleNo == sampleNo`. Session B's JSON reports `8.5.0`, schema `9`, format version `1`, nominal 60 Hz, trace prefix `8bp_trace_20261228_112517Z`, event log `8bp_v8_events_20261228_112517Z.jsonl`, matching session ID and `defaultAllWritesDisabled:true`. No session JSON was supplied for A; its raw header and all 119 events agree on its ID.

Event counts are: A — `session_configured` 1, `r4_session_configured` 1, `overlay_installed` 1, `r4_forecast_config_changed` 5, `r4_enabled_changed` 3, `r4_status_changed` 6, `r4_geometry_observed` 2, `r4_summary` 93, `r4_forecast_summary` 7. B — `session_configured` 1, `r4_session_configured` 1, `overlay_installed` 1, `r4_enabled_changed` 9, `r4_status_changed` 12, `r4_geometry_observed` 5, `r4_forecast_config_changed` 3, `master_changed` 2, `r4_summary` 27, `r4_forecast_summary` 2.

The R4-specific configuration in both files describes `r4a_read_only_table_analysis_with_r4b_experimental_trajectory_forecast`, `prediction:true`, both opt-ins `false` by default, `predictionRefreshEveryEnabledSamples:6`, `predictionRequiresTableMapEnabled:true`, `requiresMasterSwitch:false`, `predictionExecutesShots:false`, `predictionWritesGameMemory:false` and `predictionProbabilities:false`. Those are reported configuration flags. The captures contain no R1–R3 trial records; B's two `master_changed` events have `powerGuardWasEngaged:false` and `spinGuardWasEngaged:false`. That is consistent with read-only operation but not a memory-access trace.

- **A: map-only first, forecast later.** Forecast preference is changed `true` at seq4 while the map is still off, then `false` at seq5. Map `true` is seq6. During seq10–31 periodic summaries report valid geometry/snapshot and as many as **7 moving balls**, `forecastEnabled:false`, `forecastValid:false` and `pathCount:0`. Forecast preference becomes `true` at seq32 with map still on. The first valid forecast summary is seq35; none of the earlier map-only samples is a forecast attempt.
- **A: clearing and retention.** Forecast is changed to `false` at seq56 while the map stays on; enabled periodic summaries from seq57 through seq75 report `forecastEnabled:false`, `pathCount:0`. Map is disabled at seq77. Forecast preference is set `true` at seq78 while the map is still off; no forecast summary/status runs until map is enabled again at seq79. Seq80 starts with sample 0, geometry/snapshot invalid, forecast invalid/path0; seq83 reports sample13820, valid geometry/snapshot, one moving ball and a valid one-path forecast. Re-enable accepted-snapshot counters restart, so `acceptedSnapshots` must not be summed across toggles as a record total.
- **A: clearing when motion stops or a warning arrives.** All 17 valid enabled summaries have one moving ball and one completed path. All 34 invalid enabled summaries have zero moving balls and zero paths. Seq48 is a separate transition at sample10444: snapshot/geometry valid, one moving ball, `warnings:4`, `warningNames:["ball_outside_playing_area"]`, `forecastEnabled:true`, `forecastValid:false`, `pathCount:0`. It is followed by a fresh valid motion-onset forecast at sample10546. This shows observed clearing around stop/warning transitions, not a pixel recording of each clear.
- **B: map-only/invalid exploration, then Master off.** Map preference toggles at seq4, 11, 12, 17, 19, 24, 26, 31, 32. Forecast preference is `true` at seq8, `false` at seq9, and stays off until seq37. Master is enabled at seq18 and disabled at seq25. Before the final map enable at seq32, statuses report invalid snapshots with `ball_number_out_of_range_or_non_integral`; periodic/summary rows there are not successful maps or forecasts. From seq32 the map is valid; at seq37 forecast is enabled while Master is already off. Both motion forecasts and all nine valid periodic forecast summaries occur after seq37. Thus forecasts demonstrably ran without Master on; this capture does **not** contain a valid forecast while Master was on.

### What the forecast code actually reported

`r4_summary` with `forecastEnabled:true` occurs **51 times in A (17 valid, 34 invalid)** and **22 times in B (9 valid, 13 invalid)**. Every invalid enabled summary has `movingBallCount:0` and no forecast path. Every valid enabled summary has `forecastCompleted:true`, `forecastTimedOut:false`, `problems:0`, `unresolved:0`, `completedPathCount == pathCount`, valid snapshot and geometry, `warnings:0`, and a positive moving-ball count. A's 17 valid summaries consistently report one path/completed path/moving ball (five carry one pocket candidate). B's valid periodic rows report paths/completed paths/moving balls `10/10/10`, `7/7/7`, `5/5/5` twice, `2/2/2`, then after the second motion `5/5/4` twice, `4/4/4`, `3/3/3`; candidates occur only in the `10`-path and `4`-path rows. These are successive model outputs, not independent trials.

The nine `r4_forecast_summary` records are the detailed motion-onset outputs. All nine have input moving count `1`, `forecastCompleted:true`, `forecastTimedOut:false`, `problems:0`, `unresolved:0`, no truncated points, and every path completed. A forecast has one path per sampled moving ball; a ball can be woken by a modeled collision, so path count is not always the same as the current moving-ball count.

| Session, seq, forecast source sample | Paths completed | Scope of paths | Model outcomes | Ball / rail contact counts | Simulated seconds |
|---|---:|---|---|---:|---:|
| A, 35, 9272 | 1/1 | rail | stop | 0 / 1 | 5.878333 |
| A, 40, 9792 | 1/1 | rail | pocket_candidate | 0 / 1 | 3.561250 |
| A, 46, 10400 | 1/1 | direct | pocket_candidate | 0 / 0 | 0.732917 |
| A, 50, 10546 | 1/1 | rail | pocket_candidate | 0 / 2 | 3.824167 |
| A, 82, 13820 | 1/1 | rail | stop | 0 / 1 | 2.177500 |
| A, 91, 14667 | 1/1 | rail | stop | 0 / 2 | 5.631250 |
| A, 96, 15205 | 1/1 | rail | stop | 0 / 3 | 5.902083 |
| B, 39, 2777 | 16/16 | ball_contact (all 16) | 15 stop, 1 pocket_candidate | 76 / 12 | 6.842917 |
| B, 47, 3556 | 11/11 | ball_contact (all 11) | 10 stop, 1 pocket_candidate | 26 / 10 | 4.698750 |

A's seven records are all direct/rail cases with zero modeled ball contacts, consistent with the operator's reported initial try on simple paths. B's two records are collision cases: the 16-path forecast reports 76 modeled ball contacts and the 11-path one reports 26. A path ending in `pocket_candidate` is a geometric crossing of the model's capture circle, not an observed pot, probability or award of a turn. The counts establish that the supplied device build returned multi-path predictions, including ball-contact predictions, and that integration reached the prediction-completion path. They do **not** establish the rendered dashed curves or the accuracy of those collision outcomes. In particular, no raw-position-to-forecast-vertex score was computed for these captures; vertices are not in the events. The offline score against the older v8.4 trace below remains the quantitative accuracy evidence and still shows large contact-case error.

### Known metadata defect in the shipped build

Functional events are R4B, but two older descriptive surfaces were left at R4A:

- In both `session_configured` events (`seq:1`), **`r4Prediction:false`** and `runtimeFeatures` lists only `v7_1_automatic_aim`, `r2_guarded_configurable_power`, `r3_guarded_configurable_spin`, `r4a_read_only_table_analysis`. The generic `r4RenderPolicy` also has no forecast wording, whereas the R4-specific `renderPolicy` records `solid_observed_trails_dashed_identity_forecast`. The generic fields conflict with the same session's R4-specific `prediction:true` event. The generic `mode` string and product/schema were updated; this field/list were not.
- The supplied `session (12).json` has correct product/version/schema/mode but its `tableAnalysis` string still reads that R4A “has no prediction” and shows only observed motion. R4B adds opt-in prediction on top of that map.

Source confirms hard-coded stale text rather than failed execution: `dylib/AimSolveOverlay.mm:912-917` emits the R4A-only list and `r4Prediction:@NO`; `dylib/Probe.mm:548` writes the old `tableAnalysis` description. The dedicated `r4_session_configured` at `dylib/TableAnalysisOverlay.mm:749-804` advertises R4B and `prediction:@YES`; the forecast summaries and runtime transitions above come from the shipped build. This is a **diagnostic-label defect in v8.5.0**, with no evidence it affects drawing or control. The package/CI artifact hashes above are unchanged; no binary was rebuilt with a metadata correction.

## Offline replay against the saved device trace

This is scoring of the final pure header against already captured data, not runtime validation. The only raw input for this offline score is the older v8.4-era practice trace `8bp_build/r4_test_evidence/device_20261228_101514Z/8bp_trace_20261228_101514Z_5bb2c5c3_001.bin` (65,801,768 bytes; SHA-256 `4387b489d5b178edc3f0907887b5079a382a75f7934622355a12c7f4a3e4c686`) and its extracted `r4_motion.csv` (6,462,576 bytes; SHA-256 `8e177fa8e1be97d9145d38fcea5a1b556717bf1062ddce96c448153e1d87b509`). That older device run did not have R4B. The newer operator-supplied captures above contain forecast summaries but no forecast vertices, so they were not scored against positions here.

The ignored host evaluator replays CSV samples through the production analyzer to each chosen start, installs the same fitted device geometry constants, and calls `PredictTrajectories` with no compile-time override. It scores only observed raw state-1 balls; state-2/4 animation positions are not physical predictions or ground truth. Positions at sparse forecast vertices are linearly interpolated offline by time. Once a path's terminal event time is passed, its endpoint is used. These are offline scoring conventions, not production interpolation or a runtime claim. Errors below are Euclidean in table coordinate units; the fitted playing rectangle is about `254 × 127` units. The scorecard prints maxima to two decimals and medians to three; treat the last hundredth as display rounding.

The final default-built evaluator was exercised from **17 start records**, all overlapping snapshots from the same one trace. They are not 17 independent shots. Records `13558,13560,13565,13570,13575,13577` are pre-rack-impact starts; `13579` is after the break; `14887,14890,14895,14900,14905,14910` are a second motion interval; `15611,15614,15640,15643` are a third interval. No start was selected on the basis of its error. Reproduction: run `python 8bp_build\r4_research\r4_final_metrics.py` from `Clean Work` and compare with `8bp_build/r4_test_evidence/final_forecast_metrics_v850.txt` (16,077 bytes; SHA-256 `667bc6399b4bcd301d80564ea7791b541b61a9fe87b9e008d68dff8eab9159be`). The evaluator is not part of the shipped probe.

### Coverage and outcome evidence

Every one of the 17 forecasts reported `valid=1, complete=1, timedOut=0, problems=0, unresolved=0`, with all predicted paths completed (`stop` or `pocket_candidate`). Simulated durations ranged from 2.621667 s to 6.138750 s and 6,292–14,733 steps, all within the tested 15 s default. Six pre-impact starts, the post-impact start and the third interval's early starts had 16 predicted paths; the second interval had five paths for its first two starts and six for the last four; the third interval had two paths at every start (`0` and `9`).

At the six pre-impact snapshots every stable ball was initially or subsequently assigned a path. At `14887` and `14890` only five paths appeared (`0,6,8,10,13`): the model missed the later activation of ball `9`; the last four second-interval starts include that ball in six paths. In the third interval both the cue and ball `9` were predicted at `15611/15614`; the model predicted a cue/ball-9 contact and then ball 9's capture. At `15640/15643` it predicted direct capture of ball 9 without contact. These are model outcomes, not just labels read from later observations.

### Pre-impact starts: short-lived accuracy

Maximum positional error over all observed stable state-1 balls. Every path was predicted; n is 16 at the first four horizons and 15 at 2/3/5 s (the filtered sink animation is not a scored ball). These are the six fastest-decaying cases in the sampled set and demonstrate why the preview cannot be treated as an aiming oracle.

| Start | .1 s | .3 s | .5 s | 1 s | 2 s | 3 s | 5 s |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 13558 | 0.03 | 0.05 | 20.10 | 44.64 | 85.98 | 119.53 | 142.67 |
| 13560 | 0.04 | 0.66 | 21.03 | 57.04 | 81.81 | 119.77 | 147.20 |
| 13565 | 0.06 | 11.68 | 25.65 | 56.98 | 96.43 | 133.59 | 153.35 |
| 13570 | 0.08 | 22.78 | 32.40 | 56.78 | 99.46 | 136.44 | 153.42 |
| 13575 | 3.68 | 20.53 | 35.59 | 55.33 | 92.07 | 131.96 | 149.11 |
| 13577 | 8.93 | 24.94 | 40.36 | 55.58 | 89.22 | 130.87 | 147.19 |

At 0.1 s the first four starts report maxima of only 0.03–0.08 units, but 13575/13577 already show multi-unit divergence (3.68/8.93). By 0.5 s every pre-impact forecast has a ball more than 20 units from its observed position. The single fitted sliding/rolling model and initial restitution estimates do not propagate the break through the rack accurately; a one-dimensional restitution sweep over 0.50–0.95 did not remove this, so it was not hidden by tuning to the score.

### After the break: short-horizon agreement, longer-horizon secondary divergence

Start `13579`, 16 predicted paths, all stable observed balls scored (16 through 1 s, 15 at 2/3/5 s after animation filtering).

| Horizon | Median error | Maximum error | Observed balls >2 units | >5 units |
|---:|---:|---:|---:|---:|
| 0.1 s | 0.060 | 0.14 | 0/16 | 0/16 |
| 0.3 s | 0.029 | 0.22 | 0/16 | 0/16 |
| 0.5 s | 0.056 | 1.11 | 0/16 | 0/16 |
| 1 s | 0.062 | 7.77 | 1/16 | 1/16 |
| 2 s | 0.119 | 16.18 | 3/15 | 2/15 |
| 3 s | 0.259 | 26.58 | 3/15 | 2/15 |
| 5 s | 0.259 | 22.78 | 3/15 | 3/15 |

The median stays small because many paths remain close, but the maximum grows to several table-diameters after 1 s. A few predicted secondary paths diverge; a small median is not a guarantee for any particular ball or the final layout.

### Second motion interval: sensitivity to when the snapshot is taken

Fifteen raw state-1 balls were observed throughout; ten were stationary. “All max” is over all 15 stable balls, including the mostly exact stationary ones. “Pred paths” is the count modelled as moving or later awakened. The earliest starts miss a later activation even though most stationary balls stay exact.

| Start | Paths | All max .1/.3/.5/1/2/3/5 s | Predicted-path max 1/3/5 s |
|---:|---:|---|---|
| 14887 | 5 | 0.33 / 2.85 / 4.14 / 8.14 / 15.21 / 24.65 / 45.43 | 8.14 / 24.65 / 45.43 |
| 14890 | 5 | 0.96 / 2.78 / 4.42 / 8.12 / 14.29 / 24.07 / 44.70 | 8.12 / 24.07 / 44.70 |
| 14895 | 6 | 0.12 / 0.37 / 0.67 / 1.05 / 3.71 / 5.40 / 5.97 | 1.05 / 5.40 / 5.97 |
| 14900 | 6 | 0.15 / 0.22 / 0.19 / 0.95 / 1.74 / 2.19 / 2.59 | 0.95 / 2.19 / 2.59 |
| 14905 | 6 | 0.11 / 0.29 / 0.37 / 1.08 / 1.73 / 2.16 / 2.61 | 1.08 / 2.16 / 2.61 |
| 14910 | 6 | 0.11 / 0.15 / 0.26 / 1.26 / 2.98 / 5.38 / 6.82 | 1.26 / 5.38 / 6.82 |

At `14887` the omitted activation leaves ball 9 up to 0.48 units from its assumed resting position at 2 s and 12.70 at 3 s; at `14890` the corresponding values are 1.37 and 13.14 (14.98 at 5 s for both). Meanwhile a predicted ball (ball 6 at 14887/14890) reaches 24.65/24.07 error by 3 s. Starting later improves results at all reported horizons, but this is one interval: it is evidence of state sensitivity, not a rule that later snapshots always work. No report here is an average over independent trials.

### Third motion interval: ball 9 capture and the limits of a good classification

There were two forecast paths (cue `0` and ball `9`) and fifteen stable state-1 observations until ball 9's sink transition; the other thirteen stationary balls dominate the all-ball median (0.000). All-ball maximum error:

| Start | .1 s | .3 s | .5 s | 1 s | 2 s | 3 s | 5 s |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 15611 | 0.07 | 0.07 | 0.44 | 3.11 | 7.77 | 12.39 | 14.16 |
| 15614 | 0.09 | 0.10 | 0.85 | 3.39 | 7.91 | 12.63 | 14.16 |
| 15640 | 0.08 | 0.05 | 0.18 | 0.01 | 0.01 | 0.07 | 0.07 |
| 15643 | 0.23 | 0.26 | 0.27 | 0.05 | 0.05 | 0.11 | — |

At 15611/15614 the model's early contact causes a growing error in both balls: max path error is 3.11/3.39 at 1 s, and the surviving cue path is 7.77/7.91, 12.39/12.63 and 14.16 at 2/3/5 s. It still classifies ball 9 as a pocket candidate with ball contact. At 15640/15643, after contact, the direct cue path and capture are close: reported all-ball maxima are 0.05–0.27 through .5 s, and the reported error on the surviving cue path is only 0.01–0.11 over the measured later horizons. A correct `pocket_candidate` label does **not** imply the contact history or cue outcome is accurate; early third-interval forecasts demonstrate that directly.

### Pocket-candidate timing

A candidate is the model crossing an 8.5-unit capture circle around the fitted centre. “Observed crossing” linearly interpolates the two bracketing state-1 samples around that same circle. It is not the first state-2 animation frame. Positive timing error means the model is late.

| Start | Ball → pocket index | Model outcome/scope | Predicted s | Observed crossing s | Timing error | Predicted endpoint |
|---:|---|---|---:|---:|---:|---|
| 13579 | 4 → 2 (bottom-right) | `pocket_candidate` / direct | 1.008750 | 1.008351 | +0.40 ms | (124.9374, -61.1698) |
| 15611 | 9 → 4 (top-middle) | `pocket_candidate` / ball contact | 1.436250 | 1.344425 | +91.83 ms | (1.0768, 63.5767) |
| 15614 | 9 → 4 (top-middle) | `pocket_candidate` / ball contact | 1.386250 | 1.294179 | +92.07 ms | (1.0760, 63.5785) |
| 15640 | 9 → 4 (top-middle) | `pocket_candidate` / direct | 0.860833 | 0.861324 | -0.49 ms | (1.0763, 63.5750) |
| 15643 | 9 → 4 (top-middle) | `pocket_candidate` / direct | 0.810833 | 0.812346 | -1.51 ms | (1.0712, 63.5810) |

The observed raw transition from state 1 to state 2 occurred at +1.082754 s for ball 4 from start 13579 and +1.433932 s for ball 9 from start 15611. Those animation onsets are later than radius crossing and are not the model's target time. Across the 17 starts, the five candidate forecasts above correspond to the two observed pot events; the other twelve forecasts emitted no pocket candidate. That is a clean descriptive result on this trace, not a false-positive rate: the sample has two events, one table/version, and several overlapping forecasts of each.

## Limits and remaining gates

1. **Compiled for arm64; runtime is logged, but accuracy, latency and rendered output are not measured by these logs.** The CI build verifies Objective-C++ syntax, types, linking and arm64 code generation. The two supplied sessions establish actual R4B forecast generation/completion, live map-only behavior, invalidation around stop/warning transitions, map-disable clearing and preference retention across re-enable. They do not prove pixel-level draw correctness (the operator's visual report covers that), invalid-snapshot handling while forecast is active (early invalid snapshots had forecast off), or behavior of a valid forecast with Master on. Raw sample spacing includes stalls up to 1.77 s, mostly in initial capture; there is no measurement of forecast compute time, UIKit memory safety or sustained 10 Hz render cost at the 15 s/36,000-step limits.
2. **Model accuracy is insufficient for shot control.** Pre-impact rack propagation and post-contact third-interval tracking drift by many units; early second-interval starts miss an activation; contact chatter can overcount impulses. Do not feed the preview into R1–R3 aim/power/spin, auto-play, ownership or pot probability. R6 auto-play was not started or changed.
3. **Calibration is one trace.** Coefficients came from one 56.36.1 practice session with a limited set of shots. Ball restitution/cushion coefficients are initial estimates. Separate held-out traces spanning spins, speeds, cushions, pockets, re-racks and multi-ball clusters are needed before any quantitative accuracy or probability claim.
4. **Unsigned packaged candidate with operator-supplied runtime captures, not a verified signed release.** The arm64 CI dylib and unsigned v8.5 IPA exist and are identified by the hashes above. The operator reports signing, installing and running it externally and supplied files identifying the runtime as `8.5.0` / schema `9`. No signed v8.5 IPA, installed-build hash, device model/iOS or attestation linking the installed binary to our CI dylib was supplied. The old unsigned v8.4 IPA and hashes in the R4 guide remain v8.4 artifacts and must not be relabelled.
5. **Shipped diagnostic metadata is stale in two places.** Generic `session_configured` says `r4Prediction:false` / lists only R4A, and `session.json.tableAnalysis` still says there is no prediction, despite the R4B-specific event and actual forecast records. Source locations are above. A future build should derive these descriptions from the R4B capability, but no binary was changed or rebuilt for this evidence update.

Still outstanding from these files: device model/iOS and signed installed-build identity; predictor CPU/frame-time cost and sustained cadence; invalid-snapshot clearing while forecast is active; a valid forecast while Master is on; independent observation of memory writes; and quantitative accuracy of the new device forecasts against raw positions, especially collision paths. The operator's visual agreement on the initial simple tries is recorded, but is not a substitute for those measurements. No further manual test is needed to establish that R4B ran and completed forecasts as logged here.
