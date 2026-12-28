# v8.2.0 - guarded configurable power (R2, historical release guide)

> **Current release is [v8.3.0 with guarded R3 spin/English](V8_3_SPIN_CONTROL_GUIDE.md).** R2 is retained in that probe. This file preserves the original R2 design notes, which describe the earlier unguarded v8.0.1 experiment; use the v8.3 guide for current controls, validation status and hashes. For v8.2.0, the operator reported that all checks passed, including configurable power and Automatic Aim cooperation. That is operator-reported device validation, not a raw measurement made in this workspace. The raw v8.2.0 trace analyzed here covers guarded R2 power at targets 45% and 90%; it is a zero-English baseline and is not R3 evidence.

**Historical v8.0.1 status: implemented, host-tested, compiled and packaged; the original candidate was not device-validated before the guarded v8.2.0 revision.** v7's automatic aim is retained, and the R2 configurable-power mode lives in the same overlay. They cannot be armed together. The older v7.0.1 delivery and its evidence are unchanged.

## What you can select

- Power targets: **35%, 40%, 45%, ... 100%**, in 5% steps. Default: **65%**.
- The selected value is normalized binary64 power: `percent / 100.0`. The default 65% is `0.65`.
- R2 writes **`VisualCue.mPower` at `cueAddress + 0x3f0`**, once. It does not substitute a speed formula.
- **35–100%** was chosen because natural launches were observed to fire throughout that sampled range. This does not claim lower values cannot work.

## How it works

The game's normal power gesture, aim release, and shot capture remain in charge. There is no hook, code patch, swizzle, or replacement setter.

1. Turn Master on. Choose a target with the power `<` / `>` buttons. Leave **Control shot (no write)** off.
2. Turn **Arm power** on. Then make the game's normal power pull. The first rising `cue.powerMode` sample starts observation. It must be game mode 5 or 7, the local player's turn, with a plausible cue pointer.
3. While the finger is still down, the probe watches `cue.power`, `cue.previousTouchPointX`, and `cue.previousTouchPointY`.
4. **Five consecutive active samples with all three values identical** arm the single store. This takes about 67 ms at 60 Hz. Any value change, release, unreadable value, or loss of eligibility resets the count.
5. At the fifth identical sample, after rechecking every gate, R2 stores the selected binary64 target to `cueAddress + 0x3f0`. It immediately reads the slot back and records pre-write value, requested value, post-write value, error, and exact-match result. It does **not** update the derived `mCurrentPowerOffset`; the game reads `mPower` in its shot path.
6. After that store, the switch goes off and the state only reads. R2 never retries and never corrects a changed value.
7. Keep holding still briefly after `PWR COMMITTED`, then release without dragging. The game launches normally. The trace records whether the value survived until release and launch.

The game's shot transform rounds power to a `1/10000` grid, using nearest-integer rounding (ties away from zero). Every selectable whole percent is already on that grid, and the host test checks that quantization leaves each target unchanged.

## Controls

The draggable panel title is **8BP POWER + AIM**, version `v8.0.1`.

The panel is fixed at 320 points wide. Its header and live status are pinned; only the controls between them scroll vertically. The R2 controls and the shared Control shot toggle come first, with the retained v7 aim controls below. This replaces v8.0.0, whose wider, taller form extended beyond the landscape screen and hid the bottom status line. The v8.0.1 layout compiled natively; its appearance on the phone still needs a visual check.

| Control | Effect |
|---|---|
| Master | Enables the panel. Off while armed or waiting before commit cancels that power trial with zero writes. A trial that already wrote still tracks to release and launch after Master goes off; it cannot write again. |
| `v8.power.down` / `v8.power.up` | Select 35–100% in 5% steps. Only while idle. |
| `v8.power.arm` | Arm the next power pull. Each arm is a new `powerTrialId`. It goes off automatically on commit, refusal, cancel, or completion; it never rearms itself. |
| Control shot (no write) | Shared by both features. With power, logs a natural pull without the stable-hold gate and without any store. |
| Arm one shot, BALL, POCKET | The retained v7 aim controls. Aim and power cannot be armed together. |

Aim and power target/mode controls remain idle-only. If an arm is refused or the pull releases before commit, no store occurs. Master and the feature switch are separate from the shared Control toggle; turning Control on while idle is the baseline mode.

## What the new logs mean

Probe version is `8.0.1`, product `EightBallDynamicProbe-v8.0.1-PowerAim`, event schema `5`. The event file is `8bp_v8_events_<stamp>.jsonl`; use it with the normal `8bp_trace_*.bin` and `session.json`. The raw binary format is unchanged (`8BPTRC04`, 3,944-byte records). `session_configured.panelLayout` records the v8.0.1 fixed-width pinned-status layout. The raw ring is sampled before the overlay, so the commit event's immediate `postWriteReadback` is the direct readback evidence for that write; later raw records should show the value the game retains.

Power events (all carry a `powerTrialId` where applicable):

| Event | Meaning |
|---|---|
| `power_target_selected` | Operator changed the target while idle. `targetNormalized` is the requested double. |
| `power_trial_armed` | A new arm. Records `writeIntent` and `mode`. |
| `power_watch_started` | Eligible rising edge in write mode. Baseline power/touch, addresses, game mode, trigger sample. |
| `power_control_tracking_started` | Same rising edge in Control mode; no stability gate and no write. |
| `power_committed` | The one store happened. Check `writesIssued:1`, `postWriteReadback`, `readbackError`, `readbackMatchesRequested`, `binary64ExactReadback`, `correctionWritesAllowed:false`. |
| `power_write_not_held` | First post-write mismatch. `observedPower`, `observedError`, `powerModeActive`, one write and zero corrective writes. Not success. |
| `power_released` | Natural release observation. `powerAtRelease`, `releasePowerError`, `releasePowerMatchesRequested`, `driftObservedAfterWrite`, `powerHeldAtRelease`. |
| `power_launch_observed` | First sampled cue-ball speed above `0.5`: `launchSpeed = hypot(cueBall.velocityX, cueBall.velocityY)`, its square, both velocity components, `powerAtLaunch`, `launchPowerError`, `launchPowerMatchesRequested`, and `powerHeldAtLaunch`. Also includes release/commit sample and timing offsets. |
| `power_released_before_commit` | Zero-write outcome: pull did not provide five identical active samples. Records how many were seen and the natural power at release. Natural launch is still tracked, with `writePerformed:false`. |
| `power_trial_refused` | Rising edge was not an eligible local turn. Zero writes. |
| `power_trial_cancelled` | Master or feature armed switch turned off before commit. Zero writes. |
| `power_trial_ended_no_launch` | No cue speed above threshold within 1.5 seconds of release. Does not claim a launch occurred. |

`session_configured` carries the power metadata: target field and offset, allowed range/step, stable sample count and signals, tolerance `1e-6`, at most one write per trial/arm/shot, correction writes disallowed, and the launch metric. Power records use `requestedNormalizedPower` or `targetNormalized` depending on the event; they mean the selected binary64 value. Older aim fields in the shared configuration still describe v7 aim and its `guideAddress + 0x28` target.

### Reading a result honestly

- **Write happened and held:** `power_committed.writesIssued == 1`, `readbackMatchesRequested == true`; `power_released.powerHeldAtRelease == true`; `power_launch_observed.powerHeldAtLaunch == true`. Then compare its measured `launchSpeed` with a natural baseline and another selected target.
- **Readback happened but the game overwrote it:** a `power_write_not_held` event and/or `powerHeldAtRelease:false` or `powerHeldAtLaunch:false`. One write may exist, but target enforcement did not hold. There is no correction.
- **No write:** `power_released_before_commit`, `power_trial_refused`, or `power_trial_cancelled` with `writesIssued:0`. The shot may still have happened naturally.
- The exact equality, tolerance, readback, and launch speed are evidence about the sampled field and first measured cue velocity. They are not a claim that every downstream collision outcome is controlled or that a ball was potted.

## Try it on device

No new v7 test is needed. This is the R2 candidate protocol.

1. Open the panel with Master on. Note the selected percent. Turn **Control shot** on, then **Arm power**. Pull the cue's normal power control through a comfortable range and release. A baseline should log `power_control_tracking_started`, `power_released` with `writePerformed:false`, and `power_launch_observed` with the natural `launchSpeed`. If no launch event appears, wait for `power_trial_ended_no_launch` and check that a real shot was released.
2. After the trial finishes, turn Control off. Select a target such as **45%** and turn **Arm power** on.
3. Pull the normal power control. While keeping the finger down, stop moving and **hold still until the status says `PWR COMMITTED 45%`**. Hold a moment longer, then lift straight up without dragging. A useful first attempt is a deliberate slow pull and pause, not a quick flick.
4. Read the status. `PWR DONE 45% - held launch ...` follows launch tracking; `PWR OVERWRITTEN` means the game changed the value after the single write and the trial failed enforcement. `PWR MISSED` means release came too early and no write happened. Arm again explicitly for another attempt.
5. For a configurable-power comparison, repeat with a clearly different target, for example **80%**, and the same kind of natural pull. Report the event log and matching raw trace. Three successful targets spread across the range (for example 45%, 65%, 90%) with natural baselines would test the selection effect; one successful target alone would only prove that a value could be written once.

Suggested first R2 run is small: one Control pull, then one 45% attempt and one 80% attempt, all with ordinary legal aiming supplied by the operator. R2 controls only power; it does not choose aim, spin, or legal shots.

## Research basis

- The normalized binary64 `mPower` lives at `VisualCue + 0x3f0`. The normal setter at `0x1001faa08` clamps, stores it, and updates the derived offset `+0x458 = mPower * mMaxCuePowerOffset (+0x4b8)`.
- The release routine at `0x100d66dd8` reads live power through the getter proxy at `0x1000302a0`, builds transformed shot parameters at `0x100d67160`, and the game consumes those downstream. The transform `0x100d66a30` reads the scale `10000.0` at `0x1036f5f40`, rounds with `frinta`, divides, and writes back.
- The probe's first release sample already has gesture flags off and non-zero cue velocity. Queued touch processing calls the setter before that point, so a write made only after observing release would be too late. That was the reason to write once during a stable active hold.

The older v6 trace is baseline observation, not an R2 trial. Its 11 natural bursts range from `mPower 0.3403` to `1.0`, with first sampled release cue speed `122.1168` to `663.066`. Speed rises strongly with power but is nonlinear and may include an initial deceleration step; no fitted formula is claimed. The v6 raw parse also contains identical active power+touch runs of 5, 8, and 16 samples, while many fast pulls never reach five. The R2 hold rule is therefore intentionally stricter than an ordinary flick.

## Known limits and what is not yet established

- **Device proof is still required.** Host tests do not run Objective-C++ on iOS. Until raw R2 device records show otherwise, live write survival through release and launch, and a launch-strength response across targets, remain unproven.
- A click, tap, or fast flick with fewer than five identical active samples writes nothing. A rail-clamped value with a still-moving touch is not stable.
- A queued game touch update can overwrite the target after the single store. R2 detects this and reports failure; it does not retry. Release jitter immediately after commit is the main practical risk.
- Control mode intentionally has no hold gate. It measures natural gestures and writes nothing.
- Only normalized power is controlled. The derived animation/UI fields are not written. Spin/English, trajectory prediction, power-to-spin selection, rule checking, and auto-play remain future stages.

## Build verification

Build provenance is commit **`3abfe3d03680c32d3beeec9cfc19371b1b930ac4`** on `main`. GitHub Actions [run `52169448113`](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52169448113) succeeded on macOS 15.8.3 with Xcode 16.4 and iPhoneOS SDK 18.5. This is the v8.0.0 single-write design from `ef50688` plus the panel layout fix; the R2 policy and rewrite paths are unchanged.

| Check | Result |
|---|---|
| CI host solver suite, Apple Clang strict flags | **102 checks, 0 failures** |
| CI R2 policy suite, Apple Clang strict flags | **146 checks, 0 failures** |
| Native Compile arm64 iOS dylib step | **success** |
| Dylib | Mach-O arm64 dynamic library, **263,792 bytes**, SHA-256 `d337e71ab1ebe7f7d9fb30aad518c50c667f2486427f2c36c6920630cf715434` |
| Loader | **51,440 bytes**, unchanged SHA-256 `94fe8ead493c7615df16c3c5ea7160ef9b715e434a43382414e5c6779ba38940` |
| Unsigned IPA | **100,379,989 bytes**, SHA-256 `fbd1fb84b184d62f993096385a3bd4475e97d9ea482b6e51b05384ec5e6d792a` |
| Package integrity | zip CRC test ok; 3,542 entries; **3,541 unchanged**, only `Payload/pool.app/Frameworks/EightBallOffsetDump.dylib` replaced |
| Source IPA | v4 unsigned, SHA-256 `cb5e87c25f8f8899e43d552a150963b298b25f3a790f71bb7a0144600716e947`, unchanged |
| Device run of this build | **not yet performed; pending** |

The signed property is `false`: the IPA is unsigned. The v8.0.1 native artifact is archived under `8bp_build/artifact_v8_0_1_panel_fit`, the IPA under `8bp_build/patched`, and the v7.0.1 dylib and IPA hashes were verified unchanged. The earlier v8.0.0 artifact under `8bp_build/artifact_v8_0_0_r2_power` is kept unchanged as superseded. Host tests validate policy and geometry; the successful Apple compile validates native syntax and linkage, not runtime behavior on iOS. Runtime evidence must come from a v8 device trace.
