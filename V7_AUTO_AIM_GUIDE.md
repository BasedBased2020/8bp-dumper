# v7.0.1 — automatic direct-pot aim (R1 candidate)

**Build status:** compiled for arm64 iOS in GitHub Actions, host-tested, and packaged unsigned. **v7.0.1 has now been installed and exercised on a device in Control mode (no write).** It successfully read the live narrow-table geometry, calculated headings for ball 11 to Top Right and Bottom Right, and tracked three real cue launches. Every Control trial reported zero writes. **Automatic mode—the calculated-heading write and its resulting shot—is still unvalidated on a device.** The last device-confirmed heading write is v6.0.0.

The earlier v7.0.0 was also installed and exercised in Control mode. The overlay, selectors, arm state, and first-power-edge trigger worked, but the game reported `TenByFiveNarrowTableProperties` at `Table + 0x3f8`. v7.0.0 required the regular class, so it refused calculation and made no write. v7.0.1's only change is selecting pocket-vector offsets from that runtime class. Its Control logs are archived below; they establish the live read, solver results, and baseline launch tracking, not an automatic write.

## Delivered build

| Item | Value |
|---|---|
| Source | `main` at `8134539` (solver `06e133b`, regular-only v7.0.0 `1b66eaa`, runtime-class layout fix `8134539`) |
| Workflow | [run 52160473296](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52160473296), **success** |
| CI toolchain | Xcode 16.4, iPhoneOS 18.5 SDK; target `arm64`, minimum iOS 15.0 |
| Dylib | [EightBallOffsetDump.dylib](../8bp_build/artifact_v7_0_1_narrow_layout/EightBallOffsetDump.dylib), 204,160 bytes, Mach-O 64-bit arm64 dylib |
| Dylib SHA-256 | `b59f59ae064a244c03195ce9b57727665350e57ce0244176da7d1913f1d2eef5` |
| Unsigned IPA | [8BallPool_56.36.1_DynamicProbeV7_0_1_AutoAim_UNSIGNED.ipa](../8bp_build/patched/8BallPool_56.36.1_DynamicProbeV7_0_1_AutoAim_UNSIGNED.ipa), 100,363,300 bytes |
| IPA SHA-256 | `8a0ab6e00e15226fac095ba9bbd3621bb91bb608220c2bbb63947ec899343109` |
| Package manifest | [package_manifest.json](../8bp_build/artifact_v7_0_1_narrow_layout/package_manifest.json) |
| Build verification record | [build_verification.json](../8bp_build/artifact_v7_0_1_narrow_layout/build_verification.json) |
| CI logs | [ci_v7_0_1_logs.zip](../8bp_build/artifact_v7_0_1_narrow_layout/ci_v7_0_1_logs.zip); extracted [host-test output](../8bp_build/artifact_v7_0_1_narrow_layout/ci_logs/build/4_Host-test%20pure%20ghost-ball%20solver.txt) and [compile output](../8bp_build/artifact_v7_0_1_narrow_layout/ci_logs/build/5_Compile%20arm64%20iOS%20dylib%20%28v7%20automatic%20direct-pot%20aim%29.txt) |
| Device evidence (v7.0.0) | [archived event logs](../8bp_build/artifact_v7_0_1_narrow_layout/device_v7_0_0_logs), [findings](../8bp_build/artifact_v7_0_1_narrow_layout/device_v7_0_0_findings.json) |
| Device evidence (v7.0.1 Control) | [archived event log](../8bp_build/artifact_v7_0_1_narrow_layout/device_v7_0_1_control/8bp_v7_events_20261227_194223Z.jsonl), [session metadata](<../8bp_build/artifact_v7_0_1_narrow_layout/device_v7_0_1_control/session (7).json>), [findings](../8bp_build/artifact_v7_0_1_narrow_layout/device_v7_0_1_control/device_v7_0_1_control_findings.json) |

The IPA is based on the validated v4 IPA (`cb5e87c2…16e947`). Only `Payload/pool.app/Frameworks/EightBallOffsetDump.dylib` was replaced: 3,541 of 3,542 entries are byte-identical with their ZIP metadata preserved; CRC test passed. The bundled loader is the same clean replacement already used by v6 (`94fe8ead…38940`). The IPA is **unsigned**; installing it requires the same separate re-sign/injection path as earlier builds. It is not a standalone App Store install.

The dylib is the separately compiled CI artifact downloaded from the new run. After extraction its SHA-256 matches the replacement recorded in the package manifest. It contains the v7.0.1 identity, both concrete class names, `geometryLayouts`, and the v7 event strings. CI's "Host-test" and compile steps both exited successfully. The earlier v7.0.0 binaries remain archived as the device-tested failure baseline; use v7.0.1 for the next test.

## What is implemented

1. The operator picks an **object ball, 1–15**, and one of the six **pockets** while idle.
2. On enabling **Arm**, the next transition from power idle to a local-player power pull triggers one live `ProbeRecord` calculation. Nothing is previewed from an earlier frame.
3. v7 follows only pointers already captured in that record: `Table + 0x3f8` → `mTableProperties`. It reads the object's runtime class, then uses that class's vector offsets: regular `+0x38` centres / `+0x50` aim points, or narrow `+0x68` centres / `+0x80` aim points. It also reads all four raw bounds doubles at `mTableCollisionBounds`, `Table + 0x5d0`.
4. It validates the geometry and samples of the same record, then calls the side-effect-free solver in `dylib/AimGeometry.h`. Active state is `1`; sampled potted balls are ignored as targets/obstacles.
5. For a valid direct pot it writes the normalized calculated heading **once**, as an exact binary64 double, to `VisualGuide.guideAimAngle` (`guide + 0x28`). There is no rounded-degree offset, manual delta, second store, retry store, or background shot loop. The event records readback, release, and measured launch direction.
6. **Control shot** performs the same live read and calculation, logs the heading, and tracks the baseline shot without writing the guide slot. It still requires the player's real power pull.
7. Only game modes **5 or 7**, with the local player matched and `hasEnteredPlayerTurn` set, are eligible. The operator must still address the cue, choose a normally reachable shot, and pull power. v7 does not choose legal shots or check eight-ball rules.

### Geometry model

The inputs are the sampled cue ball `C`, target `O`, their radii `rC` and `rT`, and the selected pocket's aim point `P` read from the live table-properties object's `mPocketAimPoints`:

```
u = (P - O) / |P - O|              object-ball travel direction
G = O - (rC + rT) * u              ghost-ball cue-centre position
heading = atan2(G.y - C.y, G.x - C.x)
```

`P` is the game's pocket aim point, not the visual pocket-centre diagnostic. The straight ghost-ball heading is normalized to `[0, 2π)` for the store. The model accepts a straight hit through forward cuts below 90° (`cos(cut) > 1e-9`). It rejects invalid/non-finite table or ball data, a potted/missing cue or target, cue–target overlap, zero-length geometry, a ghost outside the centre-bounded playing rectangle, and a cut at or beyond 90°.

Clearance is checked against every **other active sampled ball**, using its own radius and the live positions and radii from this shot's frame:

- cue centre sweep `C → G` against each other ball's exclusion disk `rC + rOther`;
- object centre sweep `O → P` against each other ball's exclusion disk `rT + rOther`;
- `<= 0` surface clearance is blocked, including a tangent path.

This is a static, single-shot, **straight-line direct-pot** solver. It assumes an equal-height rigid-sphere impact with the object leaving along the centre line. It does not predict cushion rebounds, combinations, swerves, throw, spin, jaw rattles, or object/cue paths after contact beyond the modelled launch line. Clearance is geometric only; power is not chosen or controlled. There is no runout planner or auto-play. R2–R6 remain future work.

## Operator controls

The draggable **8BP AUTO AIM** panel keeps Master, **Arm one shot**, **Control shot (no write)**, and the pinned event footer.

- Turn **Master** on (idle only for changing modes or selectors).
- Use the `BALL` `<` / `>` buttons to choose `BALL 1`…`BALL 15`; use the `POCKET` `<` / `>` buttons to cycle **Bottom Left, Bottom Middle, Bottom Right, Top Right, Top Middle, Top Left**.
- Leave **Control shot** off for an automatic write. Turn it on for a no-write calculation and baseline tracking. Both modes are available only while idle.
- Enable **Arm**. Status shows the chosen ball and pocket. Pull the cue's normal power control; the first rising edge triggers the trial. Pre-aim the cue in the general target direction so the game accepts the gesture. The calculation replaces the guide heading at that edge; the operator still supplies power and release.
- A successful write is disarmed immediately and writes exactly once. A new shot requires explicitly arming again. Turning Master off while armed cancels with `trial_cancelled`.
- Use the trace-stamped `8bp_v7_events_<stamp>.jsonl` beside the probe's normal v4 trace. The probe session metadata is `EightBallDynamicProbe-v7-AutoAim`, version `7.0.1`; per-event product is `EightBallDynamicProbe-v7`. Event schema is `4`: `session_configured.geometryLayouts` lists both supported classes and their offsets. Successful geometry diagnostics also report the selected `layout`, `pocketCentersVectorOffset`, and `objectAimPointsVectorOffset`. v6's analyzer expects v6 fields and is not a v7 evidence analyzer.

## Failure behaviour

Failure is fail-closed: the armed trial disarms, status reads `NO WRITE - <reason>`, and the event is `calculation_failed` with `writePerformed:false`, `writesIssued:0`, the target/pocket, baseline, gates, and whatever geometry/solver diagnostics are safe. No heading is written.

Live-read and sampling reasons: `non_finite_guide_aim`, `invalid_table_pointer`, `invalid_properties_pointer`, `unexpected_table_properties_class`, `pocket_aim_points_pointer_invalid`, `pocket_aim_points_span_invalid`, `pocket_aim_points_count_not_six`, `pocket_aim_point_value_invalid`, `pocket_centers_pointer_invalid`, `pocket_centers_span_invalid`, `pocket_center_value_invalid`, `table_bounds_unreadable`, `table_bounds_non_finite`, `table_bounds_dimensions_unexpected`, `sampled_ball_count_exceeds_schema`, `no_sampled_balls`, `invalid_sampled_ball_number`, `invalid_sampled_ball_state`, `ball_extraction_failed`, `non_finite_calculated_heading`.

Solver reasons: `invalid_table_geometry`, `invalid_ball_data`, `cue_not_on_table`, `target_not_on_table`, `cue_outside_playing_area`, `target_outside_playing_area`, `cue_overlaps_target`, `coincident_target_and_aim_point`, `zero_ghost_distance`, `ghost_outside_playing_area`, `cut_not_forward`, `cue_path_blocked`, `object_path_blocked`. Selectors wrap within valid ranges; the solver's own out-of-range statuses are defensive.

## Runtime facts and remaining assumptions

The v7.0.0 device session established that `Table + 0x3f8` leads to a live object whose runtime class is **`TenByFiveNarrowTableProperties`**. The v7.0.1 Control session then read that object successfully in game mode `7`. The ivar metadata and the observed v7.0.1 reads give:

| Read | Observed / assumed meaning |
|---|---|
| `Table + 0x3f8` | pointer to a live table-properties object. v7.0.1 requires the runtime class name to be exactly `TenByFiveTableProperties` (regular) or `TenByFiveNarrowTableProperties` (narrow, **observed on device**). Other classes/subclasses are still rejected. |
| regular properties `+0x38`, `+0x50` | `mPockets` and `mPocketAimPoints`, each a `std::vector<MCNumberPoint>` (24-byte vector; 16-byte x/y elements). v7.0.1 requires begin/end to be plausible aligned pointers, each span a positive multiple of 16 bytes, and exactly six points. These offsets are from metadata and have **not** been exercised on the observed narrow device table. |
| narrow properties `+0x68`, `+0x80` | `mPockets` and `mPocketAimPoints` respectively, same vector checks. **Read successfully on device:** every triggered trial logged layout `TenByFiveNarrowTableProperties`, vector offsets `0x68` centres and `0x80` aim points, and six aim points. The logged centre span was `0x60` bytes (six 16-byte points); the aim-point span was also six points. |
| `Table + 0x5d0` | `MCRect` bounds: `[origin.x, origin.y, width, height]`, four doubles. The overlay requires finite values with origin in ±1000, width 50…1000, height 25…1000 and derives `[minX,minY,maxX,maxY] = [b0,b1,b0+b2,b1+b3]`. The live narrow table returned `[-127, -63.5, 254, 127]`, which passed the gates and gave `[-127, 63.5] × [-63.5, 63.5]`. |

The raw bounds doubles are logged as `geometry.tableBoundsRawD0`…`D3`; vector addresses/counts, selected offsets, and partial solver results are logged for diagnosis. The live read returned the Top Right aim point `(125.14314575050763, 61.643145750507614)` and Bottom Right aim point `(125.14314575050763, -61.643145750507614)`. These are the first live confirmations of the narrow offsets, six-point counts, bounds values, and solver integration. They do not by themselves prove a ball was potted or that a written heading makes the cue launch along the calculated line. v7.0.1 still fails closed on any mismatch. The automatic branch remains the next device test.

## Verification

Host suite (`dylib/tests/aim_geometry_test.cpp`, compiled with `-std=c++11 -Wall -Wextra -Werror` on both Windows g++ and macOS CI clang++):

```
102 checks, 0 failures
```

It covers angle wrapping, straight and cut pots, signed deltas, blocking/tangency, clearances, invalid and degenerate data, potted states, differing radii, real-table coordinates, and the recorded fixture below. `TestRecordedPreshotFixture` uses 16 real ball positions/radii/states from v6 capture `device_v6_0_0_20261227_183124Z`, raw shard `…_001.bin`, zero-based record 12,204 (`sampleNo` 12205), target 13, bottom-left aim point. This was a no-write control frame, so its following measured cue velocity is independent of any v7 write:

- solver heading: `3.4437899501718623` rad = **197.3146296744°** (the literal with 17 significant digits is in the test);
- next-frame measured launch heading from cue velocity: `3.444907016268434` rad = **197.3786328472°**;
- signed prediction error: **+0.0011170660966 rad = +0.0640031728°**, asserted below 0.065°;
- model cut angle 8.0354302479°; positive straight-path clearances for both cue and object sweeps.

This is one directional launch observation, not evidence that the shot was potted or that v7's live geometry read works. A successful CI compile is also not runtime validation.

### Device observation of v7.0.0 (why v7.0.1 exists)

Three supplied event logs were reviewed and copied verbatim to [device evidence](../8bp_build/artifact_v7_0_1_narrow_layout/device_v7_0_0_logs). One starts a session with only configuration/overlay events (`192130Z`). The other two (`191708Z`, `192222Z`) contain eight arms total: **five `calculation_failed`, three `trial_cancelled`, zero triggers, zero releases, zero motion events, and zero writes**. All five failures were Control attempts with target/pocket selections including 1/Bottom Left, 2/Bottom Right, 10/Top Right, and 6/Bottom Left. Every failure reports:

```text
reason: unexpected_table_properties_class
geometry.tablePropertiesClassName: TenByFiveNarrowTableProperties
geometry.layout: TenByFiveTableProperties        (the rejected v7.0.0 expectation)
writePerformed: false
writesIssued: 0
observedGameMode: 7
```

The three cancellations were `feature_disabled` (Master turned off while armed), not solver results. One automatic-mode arm appears in the log but was cancelled before any power pull, so **no automatic write was attempted or tested on device**. These logs prove real overlay operation, mode 7, the actual properties class, Control arming, and the first-power-edge fail-closed path. They do not contain a successful geometry read, calculation, release, or launch. The complete machine-readable summary is [device_v7_0_0_findings.json](../8bp_build/artifact_v7_0_1_narrow_layout/device_v7_0_0_findings.json).

### Device observation of v7.0.1 in Control mode

The supplied [event log](../8bp_build/artifact_v7_0_1_narrow_layout/device_v7_0_1_control/8bp_v7_events_20261227_194223Z.jsonl) and [session metadata](<../8bp_build/artifact_v7_0_1_narrow_layout/device_v7_0_1_control/session (7).json>) identify session `ff8f93ea53e821f7`, `probeVersion:"7.0.1"`, `eventSchema:4`. The file is copied verbatim; its SHA-256 is `ddecab885e83e71e7d3ea5f35ffe007637257e7b0570a501d2566195f693536d`. The parsed [findings](../8bp_build/artifact_v7_0_1_narrow_layout/device_v7_0_1_control/device_v7_0_1_control_findings.json) retain the raw calculation and launch values.

The session logged one `mode_selected` with `kind:"control_no_write"`, five `trial_armed`, four `trial_triggered_control`, four `release_observed`, three `motion_observed`, one `trial_ended_no_launch`, and one `trial_cancelled`. There is **no write-trigger event**, every armed event has `writeIntent:false`, and every trigger, release, motion, timeout, and cancellation reports `writePerformed:false`, `writesIssued:0`.

| Trial | Selected ball → pocket | Solver heading | Baseline / manual direction | Delta from baseline | Observed launch | Launch − manual baseline | Launch − solver heading |
|---|---|---|---|---|---|---|---|
| 1 | 11 → Top Right | 90.856989° | 31.633000° | +59.223989° | 31.634904° | +0.001904° | −59.222085° |
| 2 | 11 → Top Right | 79.017068° | 91.830873° | −12.813805° | 91.833756° | +0.002882° | +12.816687° |
| 3 | 11 → Bottom Right | 277.305012° | 12.404536° | −95.099525° | none: `powerAtRelease:0`, timeout | — | — |
| 5 | 11 → Top Right | 80.769564° | 79.590130° | +1.179434° | 79.589068° | −0.001062° | −1.180496° |

Trial 4 was armed then cancelled `feature_disabled` before power, so it produced no calculation or release.

All four calculations logged `status:"ok"` in game mode 7 on runtime class `TenByFiveNarrowTableProperties`. For example, trial 5 sampled cue `(106.31134251792992, -23.82445314008737)` and target ball 11 `(114.288, 20.638)`, radius `3.800475`; computed ghost centre `(112.34283236557876, 13.29015924393431)` and launch direction `(0.1604055353806603, 0.9870511963516602)`; cut angle **5.597144°**; cue and object surface clearances **14.071713** and **22.601291**, with `cueBlockingBall:-1`, `objectBlockingBall:-1`. The diagnostic booleans `hasCueObstacle:true` / `hasObjectObstacle:true` mean a finite clearance was measured (with a finite-radius blocking-disk test), not that a ball blocks the path. The solver's `Ok` result plus positive clearances and no blocking ball establish the unobstructed path within this model.

The three measured launch headings follow the **manual baseline** within **0.0029°**, not the computed heading. That is the intended Control behaviour: no guide value was written, and the cue obeyed the operator's aim. Trial 3's zero-power release produced no launch; the probe correctly timed out and reported zero writes. These observations confirm the live geometry read, successful solver integration, no-write branch, and launch tracking. They say nothing about whether a shot was potted and do not validate the automatic write branch.

## Next device test

The installed v7.0.1 build is already the right binary; no rebuild or reinstall is needed. Control validation is complete. The next test is **one automatic-mode shot** on an easy, clear direct pot:

1. Wait until the table is idle after the prior shot. Leave **Master ON**.
2. Turn **Control shot (no write) OFF**. The event log should record `mode_selected` with `kind:"auto_aim_write"` and `dryRun:false`.
3. Select an easy object ball and its nearby pocket. If ball 11 is still available, another Top Right attempt is suitable; otherwise choose a new nearly straight shot. Do not use a bank, combination, or spin/power shot.
4. Pre-aim roughly toward the shot so the game accepts the gesture. Turn **Arm one shot ON**. Pull the normal power control once and release, holding the aim steady during the pull. The first power edge writes the computed heading once; v7 does not supply power or release.
5. Expect status either `DONE - launch error +X.XXX deg from calculated` (the guide read back at launch and the cue launched) or `DONE - readback NOT held; launch error +X.XXX deg`, or a fail-closed `NO WRITE - <reason>` if a gate rejects. No second automatic attempt should be made until the new log is reviewed.

Send the newest `8bp_v7_events_*.jsonl` after that single shot. Relevant evidence is `trial_triggered_write` (`preWriteReadbackRad`, `postWriteReadbackRad`, `readbackMatchesRequested`, `writesIssued:1`), `release_observed.readbackMatchesRequested`, and `motion_observed.readbackMatchesRequestedAtLaunch`, `launchVsRequestedErrorDeg`, and `launchVsPredictedHeadingErrorDeg`. Potting the ball is the game outcome; the first technical question is whether the one write sticks and the launch follows the requested heading.

## Rebuild and repackage

CI workflow `.github/workflows/build-dylib.yml` runs the host test first, then `bash dylib/build_macos.sh` with the existing Xcode/iPhoneOS flags, and uploads the dylib plus loader. Local host test on Windows:

```powershell
g++ -std=c++11 -Wall -Wextra -Werror -I 8bp_56.36.1\dylib `
  8bp_56.36.1\dylib\tests\aim_geometry_test.cpp -o 8bp_build\aim_geometry_test.exe
.\8bp_build\aim_geometry_test.exe
```

Repackaging uses the untouched validated v4 source and downloaded CI dylib; it preserves every other entry:

```powershell
python 8bp_build\package_v5_aim_test.py `
  --source 8bp_build\patched\8BallPool_56.36.1_DynamicProbeV4_UNSIGNED.ipa `
  --dylib 8bp_build\artifact_v7_0_1_narrow_layout\EightBallOffsetDump.dylib `
  --output 8bp_build\patched\8BallPool_56.36.1_DynamicProbeV7_0_1_AutoAim_UNSIGNED.ipa `
  --manifest 8bp_build\artifact_v7_0_1_narrow_layout\package_manifest.json `
  --product "8BallPool 56.36.1 DynamicProbeV7.0.1 AutoAim R1" --probe-version 7.0.1 `
  --change "Runtime-class-selected mPockets and mPocketAimPoints offsets for regular and narrow table properties." `
  --device-run "v7.0.1 Control no-write validated on device; automatic aim not yet tested"
```

Implementation files: `dylib/AimGeometry.h` (pure C++ solver), `dylib/AimSolveOverlay.mm` (live read with runtime-class dispatch, state machine, one write, UI, event schema), `dylib/tests/aim_geometry_test.cpp`, `dylib/Probe.mm` (v7 wiring and session identity), `dylib/build_macos.sh`, and `.github/workflows/build-dylib.yml`. The v6 overlay source is retained untouched as historical baseline; v7 does not compile it. v7.0.0 ran in Control mode up to the class gate. v7.0.1 ran in Control mode through live geometry, solver integration, and launch tracking with zero writes. The v7 automatic write branch has never been exercised on a device.
