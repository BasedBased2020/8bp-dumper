# v8.3.0 — guarded configurable spin / English (R3)

**Implementation status: host-tested and compiled for arm64 iOS in GitHub Actions; device behavior is not yet validated for R3.** The package is built from the same overlay that retains v7 automatic aim and the guarded v8.2 R2 power controls. Aim, power and spin are three separate arms and cannot be active together.

The operator reported that **all v8.2.0 checks passed**, including configurable power and Automatic Aim cooperation. That is an operator report, not an instrumented result measured in this workspace. No v8.3 device log or operator result has been supplied yet. This guide separates the raw-verified R2 baseline, static analysis of the game, host-tested code, and the still-pending R3 device checks.

## Version and retained features

| Item | v8.3.0 |
|---|---|
| Probe version in session metadata | `8.3.0` |
| Event schema | `7` |
| Raw trace magic / record | `8BPTRC04` / v1, 3944 bytes, unchanged |
| Run mode | `automatic_direct_pot_aim_guarded_r2_power_and_guarded_r3_spin` |
| Runtime features | `v7_1_automatic_aim`, `r2_guarded_configurable_power`, `r3_guarded_configurable_spin` |
| R3 mode names | `r3_guarded_spin` (real), `spin_control_no_write` (Control) |
| CI artifact | `EightBallDynamicProbeV8_3` |

The package still contains the unchanged automatic aim solver and the R2 power guard. Their arming gates now also require the spin phase to be idle. Changing dry-run, target ball, pocket, aim, power or spin selection is refused while another arm or a guarding/commit phase is active. `spinGuardWasEngaged` was added to `master_changed`. Turning Master off disarms a real R3 guard and records the outcome; turning the spin arm off cancels an armed or guarding trial.

R3 is deliberately **not** described as simultaneous aim + power + spin. Automatic aim, R2 power and R3 spin each own a shot only when that single arm is enabled. R3 observes `cue.powerMode` for activity and timing but does not set power. A natural manual pull can be used during R3; R2 power cannot be armed in that same trial.

## What R3 selects

The selection is two integer percentages, each on the 10% grid from −100 through +100:

- **Side X:** `sidePercent / 100.0`, positive means native **right**.
- **Vertical Y:** `verticalPercent / 100.0`, positive means native **up**.
- Default: side 0%, vertical 0%. The reset button is `0`.
- A valid selection must satisfy `x² + y² <= 1` (with a `1e-12` squared tolerance only for binary rounding of exact grid points).

Each valid percentage is encoded directly as binary64 (`60` gives `60 / 100.0`, not a renormalized approximation). Examples: `(0,0)`, `(±100,0)`, `(0,±100)`, `(30,−40)`, `(±70,±70)` and `(±60,±80)` are valid. `(80,70)`, `(100,10)` and `(100,100)` are outside the disk and refused. The buttons step one axis by 10%. At the rim a step that would leave the disk is refused without clamping or rotating the other component. Moving inward remains allowed.

These are the native coordinate directions read from `VisualEnglishControl` disassembly. **Which physical side/top/back spin each sign produces, and the actual cue-ball response curve, are not device-validated here.** The plain `X` and `Y` labels in the UI are intentional. Do not treat “vertical +” as a proven top-spin label until raw R3 shots establish the mapping.

## Why this mechanism

Static analysis of the decrypted 56.36.1 arm64 binary (image base `0x100000000`) found:

| Address | Method | Observed native behavior |
|---|---|---|
| `0x100245a9c` | `-[VisualEnglishControl setEnglish:]` | Loads two doubles through `x2`, stores them into `mEnglish` at instance offsets `+0x3f8/+0x400`, then tail-calls `updateVisuals`. |
| `0x100245de4` | `-[VisualEnglishControl updateEnglish:]` | Copies the two-double vector through `x2`, calls `animateToEnglish:time:` (time constant bits `0x3fa47ae147ae147b`, about 0.04 s), converts the vector for the registered callback, then sets/executes its parameter. |
| `0x100245e74` | `-[VisualEnglishControl updateEnglishFromTouchPoint:]` | Scales the touch by `1 / mInputRadius`, records entry into the input area, normalizes magnitude to at most one, and calls `updateEnglish:`. |
| `0x100245b78` | `-[VisualEnglishControl animateToEnglish:time:]` | Stores the animation target and velocity; the animation path eventually calls `setEnglish:`. |
| `0x100245adc` | `-[VisualEnglishControl setSpinLevel:cueCollectionRank:]` | Updates UI/statistic fields `+0x468/+0x46c`; it is not the chosen spin vector. |

The registered callback leads to `-[GameManager englishChangedCallback:]` at `0x100138e28`, which queues an `AimEvent` for a non-standard local game and updates shot-info English. The full local-player `playTurn:` consumer was not recovered from the Objective-C metadata parser: `PoolPlayer playTurn:` is an abstract return, and the concrete runtime-added method was not located. Therefore static analysis supports `mEnglish` and its native animation/callback as the control path, but **does not prove by itself that the unresolved shot consumer reads it or how strongly physics responds**.

R3 does not write `Ball` spin fields. Raw ball spin is an output/observation, including rolling and cushion/ball contact. In the supplied v8.2 raw baseline, launches with zero English produced nonzero cue-ball spin: for example at sample 7003 `spin=(−0.2370943, 1.919381, 0)`, rising to roughly `(−3.4, 27, 0)` by sample 7015. Nonzero spin at launch or later is not evidence that R3 controlled English.

## Guard design

R3 uses native method interposition, not a direct memory store:

1. On the first **real** spin arm, resolve `VisualEnglishControl` with `objc_getClass`, resolve both `updateEnglish:` and `setEnglish:` with `class_getInstanceMethod`, save both original IMPs, and replace both methods with the overlay's C guard. Both methods are required. If either is unavailable, arming is refused with `spin_guard_unavailable` and no write occurs. Control (no-write) mode never installs or engages the guard.
2. After arming, the next sample must satisfy the local eligibility gates. The power and aim arms must already be idle. The same accepted-play-mode gate as existing power is used; the sampled player must be nonzero, equal `lastPlayerAddress`, and `hasEnteredPlayerTurn` must be nonzero; cue and English pointers must be plausible. `cue.powerMode` must be zero at engagement, so arming during an active pull is refused rather than racing it. R2 raw evidence was mode 7; other modes are not promoted to device-validated by this build.
3. On the first eligible sample, bind the guard to that exact sampled `rec.englishAddress`, the selected binary64 vector, and the current trial. Log `spin_guard_engaged` with the raw baseline fields. From then until disarm, only calls whose Objective-C receiver equals that exact bound control are considered.
4. For a considered call, the guard validates the target, counts the call, records the incoming bits, and calls the **original IMP** with `x2` pointing to the selected target vector. If incoming `x` and `y` already have exactly the target bits, the call is counted as an equal-value interposition, not a substitution. If either differs, it increments substitutions and records the first differing incoming vector. Any nonfinite or outside-disk target, any different receiver, and every call while idle pass through untouched.
5. Interposing both methods covers the normal path: the next native animation recomputation or direct native setter call is redirected again until the guard disarms. The game's own animation, callback, visual update and queued event still run; R3 substitutes the value handed to those native methods. This also means native code that tries to recenter the bound control during the armed interval is redirected to the target until launch is observed.
6. Disarm occurs on a sampled cue-ball launch, spin Arm off, Master off, loss of eligibility, unexpected guard state, or **10 seconds** with no valid interposed call on the bound control and no sampled active power mode. Interposed calls refresh monotonic activity time; a sampled nonzero `cue.powerMode` also refreshes it. Disarming is an atomic state change to pass-through. The two IMP replacements remain installed for process lifetime but do nothing while disarmed; there is no async Objective-C, allocation, or logging work in the hook itself.
7. At launch, R3 first disarms, snapshots the guard counters, and logs the raw English vector, animation target/state, cue-ball spin and velocity in `spin_launch_observed`. Aim and power code continue to run under their existing independent gates.

The overlay makes **zero direct memory stores for R3**. `directStoresIssued` is always zero. “Writes” in R3 events mean native accessor invocations whose vector argument was supplied by the guard:

- `spinGuardCallsSeen` / `targetDeliveredCalls`: total valid calls interposed on the exact control, including equal-value calls.
- `spinGuardInputsReplaced` / `automaticSubstitutions` / `writesIssued`: calls where at least one incoming component differed in binary64 bits and was replaced by the selected vector.
- `spinGuardUpdateCalls` / `spinGuardSetCalls`: split by selector.
- `writePerformed`: for real mode, true iff at least one native call was interposed with the selected target pointer; it can be true with zero substitutions when the incoming vector already equalled the target. Always false for Control mode or an attack that never reached the control.
- `targetDeliveredCalls`: zero unless `writePerformed` is true.
- Raw readback is separate evidence: `nativeEnglishX/Y` is what the sampler actually read at launch. `nativeEnglishMatchesRequested` uses absolute tolerance `1e-9` per component; bit-exact flags test the two binary64 encodings. Animation-target and error fields are also logged. A counted call does not by itself assert readback matched.

The guard is bound to the sampled control rather than searching for controls at call time. If the game replaces that control, the old calls pass and the next sample cancels with `eligibility_lost`; the new control is not silently guarded.

## Controls and everyday use

1. Open the overlay (`8`) and turn **Master Enable** on.
2. In **R3 SPIN / ENGLISH**, choose SIDE X and VERTICAL Y with `−`/`+`, or `0` to recenter. Values appear as `SIDE +60%   VERT −80%` in the panel. Invalid outside-disk moves are refused and reported in status/log.
3. Leave **Control shot (no write)** on for observation only, or off for a real guard. Control tracks a natural trial without installing the guard and records zero writes/substitutions.
4. Turn **Arm next spin / English test** on while aim and power are idle. A real arm logs `spin_trial_armed`. If power is active or the sample is not an eligible local turn, R3 logs `spin_trial_refused` and turns the arm off without writing.
5. On the first eligible sample the status changes to `SPIN GUARD ACTIVE`. Touch or drag the game's own English control. For real mode the selected target is what native English methods receive and the game's normal pull/release launches the shot. Holding still in power mode refreshes activity; not touching English and not pulling for 10 s cancels and releases the guard.
6. At launch the status reports calls interposed/substitutions and whether raw readback matched. The guard is then off; the arm switch turns off. Turn Master off or Arm off at any time to cancel immediately.

Buttons are disabled while Master is off or any trial phase is busy. The fixed-width panel keeps header and live status pinned and places the expanded controls in its existing vertical scroll view. New accessibility identifiers are `v8.spin.arm`, `v8.spin.value`, `v8.spin.sideDown`, `v8.spin.sideUp`, `v8.spin.verticalDown`, `v8.spin.verticalUp`, `v8.spin.center`. Existing `v7.*`, `v8.power.*`, `v8.power.arm`, aim and dry-run identifiers are retained.

## R3 event reference

All events are JSON lines in the existing `8bp_v8_events_*.jsonl` stream, with `probeVersion:"8.3.0"` and `eventSchema:7` in session metadata. Raw trace samples are unchanged. Event names below are new in v8.3.0 and do not replace v7/R2 events.

| Event | Meaning |
|---|---|
| `spin_target_selected` | Changed/reset selection (and a refused step when routed through the model). Fields include axis, delta, previous/current percentages, target doubles and bits, and squared magnitude. |
| `spin_trial_armed` | Arm accepted. Trial id, requested percentages/vector/bits, `writeIntent` (real only), `directStoreIntent:NO`, mode, guard requirement/install. |
| `spin_guard_unavailable` | Invalid target or either native method absent. No guard engagement or write. |
| `spin_trial_refused` | Armed, but first eligibility check failed (for example active power, wrong turn, ineligible mode/pointer). No engagement or write. |
| `spin_guard_engaged` | Real trial bound to exact `englishAddress`. Includes trial id, target, baseline raw English state, addresses, mode and zero initial counts; guard fields follow. |
| `spin_control_tracking_started` | Control-mode counterpart. No guard is engaged, no writes. |
| `spin_trial_cancelled` | Armed or guarding trial stopped. Includes stage, reason, mode, release flag and counts when a real guard existed. Reasons include `feature_disabled`, `master_disabled`, `eligibility_lost`, `guard_disengaged_externally`, `gate_disabled`, and the inactivity timeout reason. |
| `spin_launch_observed` | Cue-ball launch observed during guarding. Includes trial id, target and bits, mode, trigger/engagement/launch samples and timing, addresses, raw native English vector/error/readback flags, animation target/time/input flags, cue-ball spin/velocity, guard snapshot and write-count semantics. |

Spin guard fields in a snapshot/result include target and bits, `spinGuardCallsSeen`, `spinGuardInputsReplaced`, `spinGuardUpdateCalls`, `spinGuardSetCalls`, last incoming vector and bits when a call occurred, first replaced incoming vector/bits when a substitution occurred, and monotonic last activity. `spinGuardEngagedAfterCall` is false in cancel/launch snapshots because disarm precedes the snapshot; it does not erase the counts. Cancellation at launch is not emitted as a second cancellation event. `master_changed` additionally reports `spinGuardWasEngaged`; a spin cancellation is written before the existing power/aim master events.

Raw fields to inspect beside events include `englishAddress`, `english.enabled`, `english.inputActive`, `english.enteredInputArea`, `english.englishX/Y`, `english.animateEnglishTime/SpeedX/Y/TargetX/Y`, `english.spinLevel`, `balls[0].velocityX/Y`, `balls[0].spinX/Y/Z` and the subsequent sampled trajectory. `nativeEnglishSpinLevelStat` is only a statistic, not chosen spin.

## Validation status

### R2 baseline already supplied

The copied raw evidence in the workspace is v8.2.0, mode 7, session `80f781cb19d81b79`, trace `8bp_trace_20261228_061454Z_19d81b79_001.bin`:

- 13,151 records without gaps, 30 events.
- Trial 2 target 45%: trigger 6639, commit 6669, release/launch 7003; pre `.5274528607930222` read back exact `.45`, 335/335 commit-through-release records exact, 186 guard calls with 171 replacements.
- Trial 3 target 90%: trigger 9245, commit 9272, release/launch 9465; pre `1.0` read back exact `.9`, 194/194 exact, 154 guard calls with 143 replacements.
- In the supplied R2 raw records, the sampled `englishX/Y`, animation fields and `inputActive` were all zero at every record. There was no natural nonzero English gesture in those logs. That zero-English launch is useful as a physics baseline, not as an R3 gesture.

Consequently those logs validate the R2 starting point and establish a confound-free baseline for later comparison; they are **not R3 validation**. The operator's v8.2.0 pass report is recorded separately as operator-reported and no extra logs were requested for it.

### R3 still needs device evidence

No R3 run is claimed. To move R3 from implemented to device-validated, supply normal probe session/events/raw trace plus concise operator observations. A useful acceptance sequence is:

1. **Load/identity:** install the signed build prepared from the v8.3.0 artifact by the operator's usual method. Session metadata says probe `8.3.0`, schema `7`. This workspace does not sign or install IPAs.
2. **Natural/zero-English baseline:** use Control mode or ordinary game input on comparable shots. Record raw `english.*` during a natural touch and the cue-ball spin/trajectory with no English. Establish normal rolling/contact spin for the same shot type and power; do not classify any nonzero `spinX/Y/Z` as control success.
3. **Real guard delivery:** select a nonzero valid axis target, arm on the local turn, touch/drag the game English control, pull and launch normally. Expected event chain is `spin_trial_armed` → `spin_guard_engaged` → `spin_launch_observed` (or an explicit refusal/cancel with reason). Verify `spinGuardUpdateCalls > 0` or `spinGuardSetCalls > 0` as applicable, `spinGuardInputsReplaced > 0` when a natural incoming vector differs, `writePerformed:true`, `directStoresIssued:0`, and a nonzero removal at launch (`spinGuardEngaged:false`, `spinGuardReleasedAtLaunch:true`). Compare raw sampled `english.englishX/Y` and animation target to the requested binary64 vector at and after launch. A call count alone is not raw readback proof.
4. **Signs and magnitudes:** repeat with distinct valid targets covering +X, −X, +Y, −Y and at least one diagonal such as `(60,80)` or `(70,70)`, plus a smaller magnitude on an axis. Match aim/power/shot geometry where practical. Build a table of requested vector, guard substitutions, raw English readback, immediate cue-ball spinX/Y/Z, launch velocity and observed trajectory. Record whether signs, directions and magnitude ordering are repeatable. Negative tests at the rim are already host-tested; a device outside-disk press should show no target change.
5. **Fail-closed/lifecycle:** confirm turning Arm or Master off before launch yields `spin_trial_cancelled` with no later launch event for that trial; after Master-off the game's English drags behave normally. A real armed trial with no touch and no power activity should cancel after about 10 s. Arming/dry-run during aim or power should be unavailable; power/aim while spin is armed should be unavailable.
6. **Retained cooperation:** re-exercise R2 configurable power and automatic aim in v8.3.0 after adding spin. v8.2.0's pass is operator-reported, not a substitute for checking this new binary. Since arms are exclusive, verify each retained feature in its own trial and verify the other switches/selection controls are gated while one is active.

Acceptance is more than “spin became nonzero.” Evidence should show the native target delivered, raw English readback, disarm at launch, and a repeatable spin/trajectory difference from the zero-English baseline that tracks signs and magnitude. Until those are reported, R3 device behavior, physical top/back mapping, shot-consumer strength and safety across game modes remain unvalidated.

## Known limits

- Static native disassembly and host tests cannot execute the iOS hook. The first real-device arm is the first runtime test of the method IMP replacement; Control mode is available first and never installs it.
- The exact concrete local `playTurn:` consumer was not recovered. `mEnglish`, animation and callback are strongly indicated, but shot-physics consumption and magnitude are inferred, not raw-proven for R3.
- R3 changes the control vector through native methods, not the physics engine or `Ball` fields. It does not guarantee pocketing, legal shots, a particular spin level, or that the game uses the full magnitude.
- Only the exact bound `VisualEnglishControl` is interposed. Different controls/receivers pass through; a replaced control cancels at the next sample. A control method invoked from another thread can still see the engaged atomic target, but counters are relaxed atomics and the expected use is the game's main thread.
- The guard remains installed in passive pass-through after its first real arm; it is disarmed, not unloaded. Restoring original IMPs is not attempted because that would race in-flight message dispatch.
- `cueBallLaunch` uses the existing sampled cue-ball speed gate; a shot that leaves below threshold or changes turn first is logged as cancellation/no delivery, not as a successful launch.
- R3 is one feature in a probe used on the operator's own app/device. The workspace did not sign, install, or run the binary.

## Build and verification

The workflow is [`.github/workflows/build-dylib.yml`](.github/workflows/build-dylib.yml), `workflow_dispatch` on `main`. It host-tests the pure policy, builds the arm64 iPhoneOS dylib and libloader shim with the repository script, and uploads `EightBallDynamicProbeV8_3`.

Host R3 checks compile `dylib/tests/spin_control_test.cpp` with `-std=c++11 -Wall -Wextra -Werror` and cover axis bounds/grid, exact binary64 components, all four rim points, positive/negative signs, diagonals, invalid corners, constrained one-axis steps, unchanged/invalid returns, zero reset, NaN/infinity targets and pass-through/same/replacement guard decisions including `-0.0` and one-bit changes. The implementation header is [`dylib/SpinControl.h`](dylib/SpinControl.h); integration is in [`dylib/AimSolveOverlay.mm`](dylib/AimSolveOverlay.mm).

The local Windows cross-check used LLVM clang and g++ with the same strict host flags: **118 R3 checks passed** in each build. The actual Apple SDK compile, earlier 102 aim and 166 power host checks, artifact sizes and SHA-256 values are recorded from the completed GitHub Actions run below.

### Final build evidence

Final source commit: `76ab1ee0a96f8839345dadec3acbf81801e6cca0` (the first implementation commit `0d3da66` also compiled, but is superseded by the count/clarity and documentation changes in the final commit).

| Item | Measured result |
|---|---|
| GitHub Actions run | [52242161641](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52242161641), run number 25, job `161553897955`, conclusion `success` |
| Toolchain | Xcode 16.4, build 16F6; iPhoneOS 18.5 SDK; target arm64 |
| Host aim checks | **102 checks, 0 failures** |
| Host R2 guard checks | **166 checks, 0 failures** |
| Host R3 guard checks | **118 checks passed** |
| Dylib | 323,024 bytes, Mach-O 64-bit arm64 `MH_DYLIB`; SHA-256 `b175eaadef6b046238428eba33cccef5a9b2c37f590eb3a081dd1c1ed8b5d599` |
| libloader shim | 51,440 bytes; SHA-256 `94fe8ead493c7615df16c3c5ea7160ef9b715e434a43382414e5c6779ba38940` (unchanged) |
| CI artifact | `EightBallDynamicProbeV8_3`, artifact id `18027533388`, zip 96,545 bytes; SHA-256 `99525f77b42f6ce60cce933965d386f45c6e5ce798c092c4ff1406962a37e32d` |
| CI logs archive | 12,570 bytes; SHA-256 `5c8fe95107fbb10a1438a5dbf228a662f4336b17e1e60d49b72cbccbe05b0ba2` |
| Unsigned IPA | 100,402,930 bytes; SHA-256 `81a9703969ae20dd545975082d590f79e640853c1328d18d68d826bb7f2cd55b` |

The IPA is outside the git repository at `8bp_build/patched/8BallPool_56.36.1_DynamicProbeV8_3_0_GuardedSpin_UNSIGNED.ipa`. It was built from the verified v8.2.0 unsigned IPA (`00ffb733…4385c`) by replacing only `Payload/pool.app/Frameworks/EightBallOffsetDump.dylib` with the final CI artifact's dylib. Independent post-package audit re-read both archives: ZIP CRC test `ok`, 3,542 entries, 3,541 unchanged entries have identical decompressed content and identical ZIP metadata (CRC, sizes, compression, dates, permissions/attributes, flags, comments/extras), and the replacement entry keeps the original packaging metadata and mode `100755`. Embedded dylib equals the CI artifact byte-for-byte; old dylib SHA-256 was `6adba58d…f27`. The new dylib is **not signed for device installation**. Detailed audit: `8bp_build/artifact_v8_3_0_guarded_spin/independent_audit.json`.

CI compiled both Objective-C++/C sources for iPhoneOS and produced the arm64 library, ran all three pure host suites, and uploaded the artifact. These facts validate compilation, linkage and host policy only. No CI step or local test ran the hook on iOS, so there is no R3 device result to report.
