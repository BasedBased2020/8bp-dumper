# v8.4.0 — R4A read-only table analysis and live map

**Status: the first operator practice smoke test passed on the installed v8.4.0 build. The rack map, read-only status, independent enable/disable/re-enable, live motion counts, speed rings, ball removal and telemetry were observed together in session `d5a91b685bb2c5c3`. This closes the first R4A smoke slice only; it is not a full R4–R6 completion or a pass of every item in the original checklist below.**

This is the first delivered R4 slice: an opt-in live table map built only from observed samples. It is deliberately smaller than the full R4–R6 programme. Full R4 trajectory prediction, R5 shot planning and R6 autoplay or broader UI work are not implemented here.

## Scope and isolation

R4A adds three things:

1. A pure C++11 analyzer that turns validated position samples into stable-ball tracks and recent observed trails.
2. A main-thread UIKit adapter and read-only card renderer, inside the existing dynamic probe.
3. An independent `Live table map` switch in the existing panel, with its own session metadata, diagnostics and tests.

It does **not** change raw sampling, the binary trace format, the aim solver, the R2 power guard or the R3 spin guard. Turning R4 on does not turn Master or any write arm on. Turning Master or any arm on does not turn R4 on. The R4 control is never disabled by Master, a dry-run choice or an armed shot.

There are no aim lines, ghost-ball destinations, shot recommendations, ownership estimates, potted-ball estimates, automation or touch handling in the R4 map. The map's ball identities come from sampled ball numbers only. A ball with number 3 is drawn as a solid even if the game state at that moment says it was potted; R4 does not infer team ownership or a potted count.

The existing R1–R3 code remains in the same package. The shared event writer is reused, and the existing product/session labels move to the new identity. Two old telemetry labels were also corrected without changing a write path: `mode_selected` now reports `kind:"control_no_write"` (it records selection, not an armed or writing trial), and an aim trial records its kind from the dry-run value captured when it was armed. See the [v8.3 spin guide](V8_3_SPIN_CONTROL_GUIDE.md), [power guide](V8_CONFIGURABLE_POWER_GUIDE.md) and [automatic-aim guide](V7_AUTO_AIM_GUIDE.md) for the retained arms.

## Release identity and files

| Item | v8.4.0 R4A |
|---|---|
| Probe version / session file version | `8.4.0` |
| Shared product label | `EightBallDynamicProbe-v8.4.0-R4TableAnalysis` |
| Event schema | `8` |
| Raw trace | `8BPTRC04`, remains v1, 3944-byte records, sampled fields unchanged |
| Session mode | `automatic_direct_pot_aim_guarded_r2_power_guarded_r3_spin_and_opt_in_read_only_r4_table_map` |
| New runtime feature | `r4a_read_only_table_analysis` |
| Default enablement | **off**; not persisted across launches |
| R4 game-memory access | reads only; no store, call into a game method, or write helper |
| R4 output | UIKit card plus append-only JSONL diagnostics; never an input to a write arm |
| CI artifact | `EightBallDynamicProbeV8_4_R4` |
| Successful workflow | [run 52270439704](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52270439704) |
| Binary source commit | `6f9256787c0eb213c1885e4b3e3c0c34b50553df` |

The implementation is split as follows:

- [`dylib/TableAnalysis.h`](dylib/TableAnalysis.h) is a platform-independent analyzer in namespace `eightball_r4`. It has no Foundation, UIKit, I/O or game-memory dependency.
- [`dylib/TableAnalysisOverlay.h`](dylib/TableAnalysisOverlay.h) and [`dylib/TableAnalysisOverlay.mm`](dylib/TableAnalysisOverlay.mm) contain the main-thread adapter, geometry reader, event emission and `EightBallR4MapView`.
- [`dylib/AimSolveOverlay.mm`](dylib/AimSolveOverlay.mm) remains the host panel and shared event sink. It calls the R4 adapter after the existing experiment processes each record and adds the R4 switch/status rows at the top of the panel's scroll content.
- [`dylib/ProbeIdentity.h`](dylib/ProbeIdentity.h) is now the single source for version, product and event schema. [`dylib/Probe.mm`](dylib/Probe.mm) uses it for session metadata; its sampling and raw output code are untouched.
- [`dylib/tests/table_analysis_test.cpp`](dylib/tests/table_analysis_test.cpp) is the strict host test suite. [`dylib/build_macos.sh`](dylib/build_macos.sh) compiles the new module and links CoreGraphics for the card's drawing calls. The [workflow](.github/workflows/build-dylib.yml) runs the new host suite before compiling the arm64 dylib.

## Operator controls and state

The normal floating 8BP icon opens the existing panel. The title stays `8BP AIM/POWER/SPIN`; the version under it reads `v8.4.0`. At the top of the scrolling controls is an accent-labelled section:

- Heading: `R4 TABLE ANALYSIS - READ ONLY`.
- Row: `Live table map`, with a switch whose accessibility identifier is `r4.table.toggle`.
- A monospaced status line, identifier `r4.table.status`.
- Hint: `Observed positions and recent trails only. Independent of Master; never predicts or writes.`

The switch starts off every launch. Turning it on calls only the R4 enable/reset/render path. It does not read game memory between records. Turning it off clears the analyzer and geometry, hides the card and makes later record processing return immediately. No R4 status, geometry or summary event is emitted while it remains off. Session configuration does emit one `r4_session_configured` capability event even when the option is never enabled.

The card is a normal non-interactive view behind the panel and floating icon. It sets `userInteractionEnabled = NO`, so it cannot intercept a pull, button press, drag or icon touch. It is hidden while disabled. The panel's status label is refreshed immediately on a toggle and then every 15 calls to the enabled record path; the map itself requests a redraw on each enabled processed record. Nothing in the render or control callback changes Master, aim, power, spin or their phases.

### Card states

The card is 300 by 176 points at the top-left safe-area inset. It is a floating diagnostic plot, **not** a projection drawn on top of the game table. On a small screen it can sit over part of the game view; the existing panel is layered above it. Close the panel or relocate the existing floating icon to expose more of the card. R4 does not add a new drag system.

| State | What is drawn |
|---|---|
| Off | Nothing; the view is hidden. |
| Enabled, no record processed | A teal outlined `WAITING FOR FIRST SAMPLE` card. It explicitly contains no table or balls. |
| Invalid raw snapshot | Amber `NO VALID SNAPSHOT` card with the problem mask and rejection count. No live table, balls or trails are drawn. |
| Valid snapshot, invalid geometry | Amber `TABLE GEOMETRY UNAVAILABLE` card with the stable-ball count and `NO STALE TABLE DRAWN`. The specific read failure is logged in `r4_geometry_observed`, not printed on the card or status line. No previous table or ball positions are drawn. |
| Valid geometry and snapshot, all within playing bounds | Dark rounded card with teal accent, `R4 TABLE / READ ONLY`, and live counts. |
| One or more stable balls extend beyond the playing rectangle | Same live plot with amber accent and a `CHECK ... outside` count; affected balls get red warning rings. |

An invalid snapshot clears tracks, trails and live counts in the analyzer before the renderer is updated; the renderer draws its hold card instead of the felt, pockets, balls or trails. The last geometry rectangle may remain stored for diagnostics and is not evidence of a valid current sample. Geometry failure clears the stored rectangle and outside flags. Returning to `live` requires fresh valid inputs; a hold card never leaves a stale previous plot underneath it. Tracking positions outside the rectangle is intentional: a ball crossing a boundary is shown and flagged, not silently hidden or clamped back into the table.

## Pure analyzer policy

### Inputs and identity

A record is read on the main thread and converted to an `eightball_r4::Snapshot`: sample number, monotonic nanoseconds, count and up to 16 balls with raw number, state, position, velocity and radius. The adapter uses sentinel values for malformed raw number/state/count so the pure validator rejects them; it does not sanitize a bad sample into a plausible-looking one.

The identity table is only:

| Sampled number | `Identity` | Card colour |
|---|---|---|
| 0 | `Cue` | white cue ball |
| 1–7 | `Solid` | yellow, blue, red, purple, orange, green, maroon respectively |
| 8 | `Eight` | near-black with the 8 label |
| 9–15 | `Stripe` | same number-specific colour as a central band on a white ball |
| anything else | `Unknown` | rejected before drawing |

Small contrast-adjusted numbers label the balls. There is no ownership label, nominated pocket, potted flag or prediction.

### Whole-snapshot validation

A candidate must have 1–16 balls. A snapshot is rejected as a whole when any of these holds:

- sampled count is zero or over 16;
- a number is outside 0–15, duplicated, or non-integral/non-finite in the raw adapter;
- a raw state is outside the accepted raw integer range (adapter), or a pure state is outside 0–16 (including the adapter's invalid sentinel);
- position or velocity has a non-finite component;
- radius is non-finite or outside 0.1–25;
- sample number is zero, or after an accepted sample it is not strictly greater than the last accepted sample number;
- after an accepted sample, monotonic time is not strictly greater than the last accepted time.

No partial subset is published. Rejection increments `rejectedSnapshots`, records a problem bitmask, clears observed/tracked/transitional/moving counts and every track's presence, speed, outside flag and trail, and sets `snapshotValid=false`. The next accepted snapshot starts without continuity across the rejected interval.

### Presence, motion and trails

- Raw state `1` is stable and can be on table. Stable balls are the only balls drawn or counted as tracked.
- State `0` is absent. Other raw states are transitional in an accepted snapshot; they are counted for diagnostics but not drawn and their trails are cleared.
- A ball absent from a valid sample is cleared without breaking other balls' continuity.
- Raw velocity magnitude drives hysteretic motion: `speed >= 1.0` starts moving; an already moving ball stops when `speed < 0.5`. Between the thresholds it keeps its previous classification. This avoids treating tiny settling values or a single noisy sample as sustained rolling.
- Only stable, tracked samples are appended to the trail, at most the most recent 24 positions. A new rolling segment replaces the previous completed trail. When motion ends through the low-speed hysteresis path, the final rolling segment remains visible as recent observed history in the ball's identity colour until a new moving segment, a discontinuity, absence/transition or clear replaces it. A stopped ball is still tracked; its motion ring is gone.
- A gap sample-number jump over 12, elapsed time over 0.25 s, a rejected snapshot or a structural break forbids joining the points on its two sides. The bridge is deliberately short: quick break shots can contain real sampled gaps and interpolation. Prior trail and interpolation baseline are discarded at breaks.
- Within a continuous interval, displacement is compared against a physical bound allowing both endpoints' speeds, a factor of two and one physics-unit slack (with implausible speeds capped at 5000). Exceeding it is a teleport/rerack reset: that ball's trail and interpolation baseline restart at the new position and its reset counter increments. A reset is not treated as motion and does not create a line to the old place. The count of gaps and the count of teleport resets are separate diagnostics.

The analyzer publishes stable `Analysis` and `Track` records by value/copy; the UI copies the analysis and never holds a pointer into moving state. `CopyAnalysis` and `Reset` are provided for the main-thread adapter. The host tests exercise wall-clock-only jumps, interpolation noise, hysteresis, threshold boundaries, all raw states, missing/duplicate/malformed data, trail capacity and replacement, gaps, teleports, geometry invalidation and resets.

### Geometry and outside test

Geometry is not part of the raw ball sample. The adapter reads the table object already used by v7 through its recorded address: table properties at `+0x3f8`, rectangle fields at `+0x5d0`. The runtime class of the properties object selects the layout rather than guessing across classes:

| Properties class | Six pocket centers | Six object aim points |
|---|---|---|
| `TenByFiveTableProperties` | `+0x38` | `+0x50` |
| `TenByFiveNarrowTableProperties` | `+0x68` | `+0x80` |

Both are six-pair vectors. The adapter checks pointer alignment/plausibility, vector span/count, finite components and bounded values before accepting the rectangle or either vector. Bounds are four doubles (`origin.x`, `origin.y`, `width`, `height`), converted to `minX/minY/maxX/maxY`. A failed read or unexpected class clears the previous geometry. AIM points are read and recorded as geometry diagnostics only; they are not drawn, solved or fed to an aim path. There is no new offset discovery or screen calibration in R4.

These are direct reads of live in-process objects, shared with the existing v7 diagnostic approach. The pointer gate is a plausibility check, not a memory-safety sandbox or exception handler. R4 is read-only, not a claim of fault tolerance for arbitrary corrupted process memory.

While enabled, geometry is refreshed on the first record and every 30 calls to the enabled record path (nominal 60 Hz is about twice a second), not by a wall-clock timer. Off or reset never reads geometry. A geometry rectangle is valid only if finite, origin within ±1000, dimensions in range, with the pure checker enforcing positive width/height and sane extent. Outside means a tracked ball's center ± its raw radius crosses any rectangle edge. Without valid geometry no outside claim is made. R4 does not infer whether a pocket center lies on rails, whether the camera matches the physics plot, or whether an outside reading means a rule violation.

## Drawing and legibility

The live card uses a fitted aspect-preserving pixels-per-physics-unit scale inside its felt area. **+X is right and +Y is up in the physics plot.** It draws:

- a dark rounded felt panel and six amber pocket-center symbols;
- only stable tracked balls, with cue white, colour-numbered solids, black 8 and white/colour-banded stripes;
- a temporary moving outer speed ring: teal below 50, amber from 50 to below 250, coral at 250 or above (raw physics units per second);
- recent trails only where the analyzer kept continuity, thinner and unfilled, moving colour while rolling and the ball's identity colour after the hysteresis stop;
- red warning rings for tracked balls whose radius extends beyond the geometry rectangle;
- tiny monospaced-digit labels, readable counts and a colour-coded accent.

The card never draws pockets from aim points, prediction rays, min/max ownership labels or text over the actual game table. Its only animation source is observed records; it has no timer, physics simulation, path extrapolation or ghost object. UI orientation and placement are implementation intentions and still require comparison with the real game on a device. A raw top-down physics plot can be correct in coordinates and still be visually surprising if the game uses a rotated or perspective view; that is an operator-validation item, not an established visual result.

## Telemetry

R4 joins the existing append-only event sink owned by `AimSolveOverlay.mm`; it does not open a second event stream. Events use the existing per-session sequence, shared file descriptor and fsync policy; each has `seq`, `event`, `product` and `sessionIdHex` from that shared envelope. Raw `.bin` records and their layout are unchanged. The session's `session.json` carries `product`, `probeVersion:"8.4.0"`, `eventSchema:8` and `controlMode`; `session_configured` carries the matching `probeVersion`, `eventSchema`, `mode` and `runtimeFeatures`. `Probe.mm` also records a descriptive `tableAnalysis` string next to the R2/R3 guard metadata. The per-event R4 records below do not repeat the version fields; take those from the session header/configuration.

New event names are additive to the v7/R2/R3 vocabulary and are all read-only diagnostics:

| Event | When | Principal content |
|---|---|---|
| `r4_session_configured` | R4 adapter configured beside the existing probe; always once, even with the switch off | feature and mode, `enabledByDefault:NO`, `writesGameMemory:NO`, `requiresMasterSwitch:NO`, reads policy, geometry layouts/refresh cadence, summary cadence, identity/state/motion policies, prediction NO, render/hold policies, hysteresis/trail/gap constants |
| `r4_enabled_changed` | Actual on/off transition only | enabled, mode, write intent NO, reset/geometry/data availability; enabling explicitly has no valid geometry yet; disabling records whether a final summary was emitted |
| `r4_geometry_observed` | First successful geometry read after enable, changed valid geometry, or changed failure reason; not every refresh | `sampleNo`, `geometryValid`, `geometrySource`; valid reads add bounds, pocket count, six pocket centers and six aim points; failures add a stable `failure` reason |
| `r4_status_changed` | State key changes among waiting, invalid snapshot, geometry unavailable, live, outside, or snapshot problem mask changes | sample/time, snapshot/geometry validity, accepted/rejected and ball counts, warning/problem masks and names; changes of moving count alone do not cause a new status event |
| `r4_summary` | Every 120 accepted snapshots while enabled; one final `summaryKind:"disabled"` on turning off if any accepted or rejected activity occurred | sample/time and last-valid sample, accepted/rejected totals, flight gaps, continuity resets, validity flags, warnings, observed/stable/transitional/absent/moving counts, plus per-stable-ball number/identity/position/velocity/speed/radius/motion/outside/trail count/reset count |

JSONL is diagnostic summary data, not a per-sample position log. The raw binary is the source for every observed position and recent trail point; the in-memory analyzer is what the map plots. If an R4 run is used as evidence, archive its raw chunks together with the JSONL and session file because the event summaries cannot reconstruct all plotted coordinates.

This release bumps the event schema to 8 and changes the shared product string. Old parsers that key on the previous `8.2.0-PowerAim` product must accept the new identity. Existing event names and payload roles used by R1–R3 are retained apart from the corrected selection/trial labels noted above. An old experiment parser was not run against a new R4 JSONL here; treat R4 events as additive diagnostics and validate any downstream reducer on recorded output.

## Verification actually performed

### Strict host tests

The new suite passed **529 checks** with zero failures, compiled as C++11 with `-Wall -Wextra -Werror` locally with `g++` and again in the macOS workflow with `xcrun --sdk macosx clang++`. The GitHub job also passed the retained pure suites: automatic-aim geometry **102**, R2 power **166**, R3 spin **118**. They were rerun locally as well. These are host/pure-policy results; they do not execute Objective-C runtime reads, UIKit drawing or device hooks.

### Offline raw replay

A temporary host replay utility linked the delivered pure analyzer and `ProbeLayout` without any Apple framework. It read every raw chunk from the existing v8.3 practice capture under the workspace's `8bp_build/device_v8_3_0_20261228_091219Z` directory, in filename order. The exact replay source is research output, not packaged in the dylib. It did not use UIKit, the overlay adapter, geometry reads, on-device R4 switches or the R4 event sink.

Observed output over 21,137 stored records:

- `accepted=21136 rejected=1 flightGaps=2 continuityResets=16 tracked=16 moving=0 warnings=1`.
- The sole rejection is the first stored record's empty sample (`sampledBalls=0`); the following record starts tracking. The warning is the expected geometry-invalid bit because the pure replay never supplied geometry.
- The final snapshot has all 16 balls stable and stopped. Each retains a 24-point trail from earlier rolling. Final moving count zero is not a claim that no sample ever moved; motion hystereses ran during replay.
- Teleport/rerack counters in that replay were cue and balls 1–6 once each, ball 7 twice, ball 8 zero, balls 9–15 once each, summing to 16 continuity resets. This matches the final capture's rack movement rather than connecting old and new positions.

This is offline evidence for pure ingestion, motion classification, trail retention and discontinuity policy over real sampled positions. The capture predates R4 and was collected with R4 off; it contains no R4 events, renderer frames or geometry observations. It is **not** device validation of v8.4.

### Actual iOS compilation and CI artifact

The workflow's Xcode 16.4 arm64 compilation step and upload both succeeded at the commit in the identity table. The first dispatch (`c6496f3`) reached the linker and exposed missing CoreGraphics link symbols; linking `-framework CoreGraphics` resolved them. The current artifact is from the successful rerun after that fix and the explicit waiting-card text. `llvm-objdump` identifies the downloaded dylib as Mach-O 64-bit ARM64 `DYLIB`; defined symbols include `EightBallR4Configure`, `EightBallR4ProcessRecord`, `EightBallR4CreateView`, `EightBallR4SetEnabled`, `EightBallR4StatusLine`, the `EightBallR4MapView` methods and the shared `EightBallV7WriteAuxEvent`. This is compile/link evidence, not proof that the code has no runtime defect.

The downloaded Actions artifact `EightBallDynamicProbeV8_4_R4` is retained in the workspace at `8bp_build/artifact_v8_4_0_r4a/` as `ci_artifact_v8_4_0_r4a.zip` plus `extracted/`:

| Artifact member | Bytes | SHA-256 |
|---|---:|---|
| `EightBallOffsetDump.dylib` | 363152 | `ffdce90613d8be08a9b481b33325e9e21a208bd5c202ba0f76e19ee5a55f65cd` |
| `libloader` | 51440 | `94fe8ead493c7615df16c3c5ea7160ef9b715e434a43382414e5c6779ba38940` |
| Actions zip itself | 117900 | `c8941c778b0bfa3ed657cc3074fc59da56d64d3888114497d3f13f0504efdc1b` |

The CI-built dylib was then packaged into an unsigned IPA at `8bp_build/patched/8BallPool_56.36.1_DynamicProbeV8_4_0_R4TableAnalysis_UNSIGNED.ipa` (100,423,921 bytes; SHA-256 `4644dbc34a4af96d101e1bc2125a8fedb0281037140956d34faa60debc626495`). The previous operator-delivered v8.3 unsigned IPA was the source; only `Payload/pool.app/Frameworks/EightBallOffsetDump.dylib` was replaced. All 3,542 entries and their uncompressed bytes were read back from the new archive; the other 3,541 entries and all unchanged packaging metadata were verified unchanged. The embedded dylib is 363,152 bytes with SHA-256 `ffdce90613d8be08a9b481b33325e9e21a208bd5c202ba0f76e19ee5a55f65cd`, matching the actions artifact. The packaging manifest is `8bp_build/artifact_v8_4_0_r4a/package_manifest.json`.

The IPA was delivered **unsigned for device installation**. The operator subsequently reported that the usual signing/install step worked and supplied screenshots and telemetry from the installed v8.4.0 build; the workspace still contains no signing credentials. Earlier v8.3 dylib/artifacts and guides were left unchanged.

## Device evidence — first R4A practice smoke passed

Evidence received 2026-12-28: the operator's enabled-panel, racked-table, moving and settled screenshots plus raw trace chunks, session JSON and R4 event JSONL from session `d5a91b685bb2c5c3`. The session identifies `EightBallDynamicProbe-v8.4.0-R4TableAnalysis`, version `8.4.0`, event schema `8`; all 94 JSONL lines are R4/session/overlay diagnostics and contain no R1–R3 arm or write event.

- **Read-only live display:** the panel showed `v8.4.0`, `R4 TABLE ANALYSIS - READ ONLY`, `Live table map` enabled, Master off and `R4 LIVE - 16 on table, 0 rolling. Geometry read-only.` Closing the panel exposed the separate rack card with `16 BALLS / 0 MOVING`, a correctly oriented fitted felt rectangle, six pocket markers, cue `0` left of the rack, and the numbered solid and stripe rack to the right.
- **Independent controls and fresh reset:** the log contains `r4_enabled_changed` true, then false with `finalSummaryWritten: true`, then true again. Both geometry reads selected the live properties class and returned valid bounds `[-127,127] × [-63.5,63.5]` with six pockets. After re-enable the analyzer restarted at zero accepted snapshots and produced a new valid status at sample 9487. R4 reported `writesGameMemory: false`, did not require Master, and remained read-only while Master was off.
- **Live motion agrees with the picture:** the moving screenshot showed `15 BALLS / 4 MOVING` with teal rings on balls `9, 11, 12, 15`; the matching periodic summary (seq 68) reports tracked `15`, moving `4`, absent ball `4`, and those four speeds `6.57`, `38.56`, `2.57`, `30.59`—all below the teal threshold of 50. A raw replay shows the initial cue speed of `377.46`, which lies in the source's coral speed band; only the late teal stage was captured visually. The settled screenshot showed `15 BALLS / 0 MOVING`, no rings, and the updated positions.
- **Presence and warning semantics:** ball `4` became transitional and then absent as it left the table; later ball `9` did the same, taking tracked count from `15` to `14`. `r4_status_changed` raised `ball_outside_playing_area` transiently during those exits and cleared it when the balls became absent. The snapshots remained valid with geometry valid; these were physical boundary warnings, not malformed input.
- **Retention and continuity:** raw replay from the fresh enable accepted all 7,198 records through sample 16,684 with zero rejected snapshots, zero continuity resets and zero flight gaps during observed motion. At the first stop the moved balls retained 24 trail samples. Those final tails span only about 0.3–1.3 physics units (under 3 screenshot-normalized pixels), smaller than the drawn ball radius of about 9 pixels, so identity-coloured lines are hidden under the balls rather than missing. A later idle sampling gap clears retained trails by design. The raw trace also contains later movement episodes not sent as screenshots; all remain observation-only.

Not yet demonstrated by this evidence: a fresh-launch visual check of the default-off state; repeat shots over a long session; the amber/coral ring bands as rendered; rerack-after-shot cleanup; explicit invalid-sample or missing-geometry hold cards, which may be impractical to trigger naturally; visual inspection of the outside-warning ring; and coexistence regression of R1–R3 write arms in the same run. These are coverage limits, not failures observed in this session.

## Remaining operator checks

1. **Default off:** launch with Master off and confirm R4 switch is off and no card is drawn. Check session identity/metadata says v8.4.0 schema 8 product `...R4TableAnalysis` and table analysis defaults off. Confirm no `r4_enabled_changed`, `r4_geometry_observed`, `r4_status_changed` or `r4_summary` occurs before enabling.
2. **Independent opt-in:** with Master off, enable only `Live table map`. Confirm the teal waiting card gives way to a live map or a specific hold card, the status line changes, and no aim/power/spin arm becomes enabled. Toggle off and verify the card hides, then on again and verify fresh reset state rather than the previous trails.
3. **Coexistence/pass-through:** with R4 on, open/close the panel, drag the icon if supported, take ordinary manual shots and run the previously validated aim/power/spin checks as regression. R4 must not intercept touches, change arm selection or alter a guarded shot. Compare arm/trial events with the documented R1–R3 behavior.
4. **Live geometry and orientation:** at a rack, on a clean break and mid-shot, compare the dark felt rectangle and six pocket markers with the actual table. Confirm cue identity and placement, solid colours and numbers 1–7, the black 8, stripe colours/numbers 9–15, and that the physics `+X right/+Y up` plot is readable or report any rotation/mirror. The map is floating, not overlaid on the table; judge ball arrangement, not screen registration. No alignment claim can be made until this is done on hardware.
5. **Motion and trails:** confirm rolling balls get speed rings, slow balls settle and leave the recent last segment in identity colour, the maximum history is short (24 accepted rolling samples), and a new roll replaces the old segment. Check that counts in `r4_status_changed`/periodic `r4_summary` agree with visible stable/moving counts. Check breaks and rack resets: no line should bridge a gap or teleport/rerack. Offline replay is not a substitute for seeing this rendered on the device.
6. **Fail-closed visual behavior:** on a cold/loading/menu state where geometry or a valid sample is unavailable, expect the explicit hold/waiting card with no stale table or balls. If a real malformed record happens naturally, verify the invalid-snapshot hold card, increased rejection count, cleared map/trails and fresh tracking afterward. Do not corrupt process memory merely to force this case; pure tests cover the malformed combinations.
7. **Outside indication:** if a tracked ball naturally extends beyond the rectangle, check the amber accent/`CHECK ... outside` status and red ring, and confirm its position is still plotted. Report whether legitimate near-rail/rack positions trigger it; that would be calibration/radius feedback, not permission to hide the warning.
8. **Telemetry:** after enabling confirm `r4_enabled_changed` with enabled YES and write intent NO, geometry-observed with the live class/bounds/vectors or a reason, status changes only on key changes, and periodic summaries at accepted-count intervals. Check values and `writesGameMemory:NO`/independence metadata are accurate. After disabling confirm final `r4_summary` (`summaryKind:"disabled"`) only if activity occurred, then `r4_enabled_changed` NO and no further R4 events. Archive raw + session + JSONL as one evidence set. If another parser consumes it, test that parser on schema 8.
9. **Regression and evidence:** supply device model/iOS/game view state, the signed build identity/hash, raw capture and events, which checks passed and any visual discrepancy. Treat compile/host/offline checks as already established and only these device items as open.

## Limits and next boundary

R4A delivers observation and visualization only. It does not estimate which player owns a group, what was potted, legal shots, contact order, win probability, future positions, intended pockets, aim corrections, spin/power choices or automatic input. It has no perspective calibration, on-table projection, tracking across a missing/reracked interval, or fault handler for arbitrary invalid pointers. It is default-off, main-thread, read-only, and separate from every write arm. Full R4 trajectory prediction, R5 shot planning and R6 autoplay/UI expansion remain unstarted; any proposal to build them should preserve this read-only slice and its measured limits rather than describing intended behavior as device-validated.
