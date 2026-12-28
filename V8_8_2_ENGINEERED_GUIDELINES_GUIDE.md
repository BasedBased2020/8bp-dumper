# v8.8.2 Engineered Guidelines — visible for Player One's whole live cue interval

v8.8.2 fixes the aiming-lifecycle defect that remained in v8.8.1. The one opt-in, default-off, read-only `Engineered Guidelines` switch keeps its label, placement, colours, markers and no-write behaviour. There are no new controls, game-memory writes, input automation or shot execution.

**What is fixed, and what is not.** Ordinary local aiming now satisfies the display gate, and the displayed rollout uses the sampled aim and power while the player holds a live local cue. The physics model, its measured coefficients and its prediction errors are unchanged from v8.8.1. **Forecast accuracy is not fixed and is not 100%.** The held-out shot still misses real pots and invents false ones. Before the release slider gives a positive power, the on-table paths are an explicitly labelled fixed-effort preview, not a forecast of the actual zero-power shot.

## Identity and changed files

- Version `8.8.2`; product `EightBallDynamicProbe-v8.8.2-EngineeredGuidelines`; event schema `13`.
- [EngineeredGuidelines.h](dylib/EngineeredGuidelines.h): pure local-cue ownership gate; explicit preview-effort policy; provenance fields in `PreShotForecast`; unchanged physical predictor and coefficients.
- [TableAnalysisOverlay.mm](dylib/TableAnalysisOverlay.mm): use the new gate and power policy in the producer; carry the sampled/rollout distinction into telemetry and status; correct metadata and comments that previously claimed opponent coverage or required the slider.
- [engineered_guidelines_test.cpp](dylib/tests/engineered_guidelines_test.cpp): frozen raw-telemetry ownership boundaries, preview substitution/provenance tests and unchanged strict physics tests.
- [ProbeIdentity.h](dylib/ProbeIdentity.h), [build_macos.sh](dylib/build_macos.sh), the [workflow](.github/workflows/build-dylib.yml) and [README.md](README.md): new identity, artifact name and release record.
- The historical [v8.8.1 guide](V8_8_1_ENGINEERED_GUIDELINES_GUIDE.md), its manifest and IPA remain unchanged. The new build was verified in host tests and CI, but it was not installed, signed or run on a phone here.

## 1. Root cause in v8.8.1

The old producer required all of:

```
abs(gameMode - 7) < 0.01 && cue.aimEnabled != 0 && abs(cue.powerMode - 1) < 0.01
```

`cue.powerMode` is release-slider/power-gesture state, not ownership or permission to draw. Raw sampling of four supplied 56.36.1 traces shows that it is zero throughout ordinary aiming and becomes one when the slider is touched. The old third condition therefore hid the display for nearly all of a local aim and showed it only during a pull. Removing that condition alone is not sufficient:

- `gameMode == 7` alone includes opponent aiming. The opponent's turn keeps `aimEnabled`, `enabled` and `inputActive` asserted while its cue moves and its power changes.
- `hasEnteredPlayerTurn` is Player One's local ownership indicator. It is not continuously one during a match; it returns to zero on opponent turns. It is also not always one at startup, and unaccepted modes can contain partial racks.
- At launch or an intermediate cue-off state, `enabled` and `inputActive` drop even if `aimEnabled` and ownership remain set. Those samples must not leave a stale forecast.

The replacement policy is [GuidelinePlayerOneIsUsingCue](dylib/EngineeredGuidelines.h):

```
finite(gameMode) && (gameMode == 5 || gameMode == 7)
&& finite/nonzero(hasEnteredPlayerTurn)
&& finite/nonzero(cue.enabled) && finite/nonzero(cue.aimEnabled)
&& finite/nonzero(cue.inputActive)
```

Modes 5 and 7 are the existing accepted play modes used by the guarded controls. Non-finite flags fail closed. The power value, `cue.powerMode`, slider visibility and touch state are not eligibility inputs.

The overlay still requires a valid snapshot, valid geometry, a valid current surface projection, no outside-playing-area warning, no observed moving balls, no transitional tracks and at least one tracked on-table ball. Geometry/projection refresh still runs before the rollout. If the cue gate or any readiness condition fails, the display and candidate are cleared whole and the refresh countdown resets on that sample.

While eligible, an exact change in sampled aim, sampled power, rollout power or preview status triggers an immediate recomputation. Unchanged inputs still refresh every six enabled samples. A valid candidate is copied whole and annotated for the current local player's group before commit; an invalid candidate clears the old frame. There is no pin and no history fallback. The renderer and enlarged marker/pocket-ring policy are unchanged.

## 2. What is visible at sampled zero power

Zero power is physically a stationary shot. The raw ordinary-aim samples have `cue.power == 0`, `currentPowerOffset == 0`, `maxCuePowerOffset == 100` and `animatePowerTarget == 0`; there is no hidden nonzero power to use. `GuidelineLaunchSpeed(0)` is zero and the pure predictor correctly returns resting paths with no simulated motion. Merely fixing the eligibility gate would therefore show endpoints but no directional stroke before the slider moves.

v8.8.2 separates measured power from display effort:

- `GuidelineRolloutPower(sampledPower, &aimOnlyPreview)` passes every finite nonzero value through unchanged. A finite sampled value of exactly zero, including negative zero, selects the positive constant `kGuidelineAimOnlyPreviewPower = 0.50` and sets the preview flag. Negative, over-one and non-finite values are not previewed or clamped here; the existing physical input validation still rejects them.
- `PredictEngineeredGuidelines` itself is unchanged in its zero-power physics. It records `power` as the rollout input and `sampledPower` equal to that input, with `aimOnlyPreview` false. The producer then replaces the candidate's provenance with the actual sampled power and preview decision before commit.
- In `PreShotForecast`, `power` is the effort actually rolled out, `sampledPower` is the measured input, and `aimOnlyPreview` says whether the fixed preview effort was substituted. A sampled power numerically equal to `0.50` is still a real sampled power and is not flagged as a preview.
- Any positive sampled power immediately replaces the preview with a physical rollout at that actual power, even a very small one. A slider pull that reports sampled power zero remains a preview because no shot power has been measured yet.

At the preview effort, launch speed is `194.205778` native units/s from the existing launch relation. The paths, endpoints and pocket rings then follow the same deterministic approximate rollout at that illustrative effort. **They are not a claim that the player has selected 50% power, will hit the balls that hard, or will get those outcomes.** The Aim panel reports `AIM PREVIEW`, states that sampled cue power is zero, names the fixed effort and its approximate nature. Positive-power results report `AIM`. If no valid result exists there is no preview or stale geometry to draw.

Telemetry in `R4SummaryFields` adds `guidelinesSampledPower` and `guidelinesAimOnlyPreview`; `guidelinesPower` and `guidelinesLaunchSpeed` describe the effective rollout. Session metadata adds `guidelinesAimOnlyPreviewPower` and `guidelinesAimOnlyPreviewPolicy`, removes the old slider/opponent wording, and now describes the local live-cue interval. Clearing or invalid output has zero provenance and preview false.

## 3. Raw-trace replay of the new lifecycle

A diagnostics-only host replay fed each raw record through the production analyzer and called the exact production pure gate and power policy. The counts below include snapshot/geometry/warning readiness and the settled-track conditions; they do not model the renderer's separate projection check. This is an offline replay of captured values, not proof of on-device redraw timing.

| Trace | Raw records | Gate and settled ready | Positive sampled power | Zero-power aim preview | Live opponent cue masked by ownership | Cue-off transitions masked |
|---|---:|---:|---:|---:|---:|---:|
| T1 | 9,085 | 3,766 | 108 | 3,658 | 1,408 | 2,048 |
| T2 | 1,356 | 231 | 43 | 188 | 0 | 689 |
| T3 | 3,130 | 642 | 73 | 569 | 58 | 1,252 |
| T4 | 7,494 | 1,961 | 738 | 1,223 | 2,101 | 1,478 |

The masked-cue columns count samples the old data-only alternatives would wrongly admit: the opponent has all live cue flags on but local ownership off, or the local cue is disabled with `enabled == 0` and `inputActive == 0`. The production conjunct also rejects unaccepted modes and unready analysis states.

Concrete T4 transitions, with raw sampled values and the replay's effective display state:

- `s2966`: mode 7, local ownership 1, enabled/aimEnabled/inputActive all 1, `powerMode == 0`, power 0. Display on as a preview; effective effort 0.5 gives launch `194.205778`, 16 moving rollout paths, 16 completed, `aimOnlyPreview == 1`.
- `s3000`: still ordinary aim, raw aim `6.282885307180`, sampled power 0; valid preview, `9,846` simulated steps, `4.1025 s` rollout horizon. This corrects the v8.8.1 blank display.
- `s3277`: slider state `powerMode == 1`, sampled power `0.016037405354`. Preview is replaced by that actual value: launch `5.338371`, one moving path, `859` steps, `0.357917 s`, `aimOnlyPreview == 0`. The path is short because the sampled pull is weak; it is not held at the preview effort.
- `s3623` and `s3808`: the pull is back at sampled power 0, so the display returns to a labelled preview rather than retaining a nonzero forecast.
- `s3873` to `s3906`: local ownership and aim remain set but the raw cue disables, input becomes inactive and the slider is not visible. Display off, no previous frame retained. At `s3907` a new aim `0.4392` arrives with the live cue restored; display on and the changed aim produces a different rollout (`9,749` steps, `4.062083 s` horizon at the preview effort).
- `s4143`: another actual pull, power `0.017819339282`, launch `5.934200`, moving paths follow the actual sampled input with preview off.
- `s4367`: raw power reaches 1 and observed motion begins; `enabled` and `inputActive` are zero, so the display clears immediately. `s4746`, `s4822`, `s5478`, `s6142` and later opponent aiming remain off because `hasEnteredPlayerTurn == 0`, even though the opponent's cue flags are on and its power changes.

T3 similarly admits ordinary local aim `s610` at sampled zero before any pull (`aim == 0`, preview on), actual pulls such as `s818` (`0.030292876779`, launch `10.120230`), and later local turns. T1 admits mode-5 local aim `s2199` and mode-7 ordinary aim `s2849`, follows actual pulls such as `s4620`, and clears at `s4644` launch and during opponent turns such as `s4666`. T2 has only a short local interval before its capture ends: `s519` through `s750`, with ordinary aim and one actual pull.

## 4. Forecast accuracy: measured results and remaining errors

No new physics coefficient or accuracy claim was adopted for v8.8.2. The v8.8.1 changes were already fitted to measured rails and evaluated on a held-out shot. The values remain: ball restitution `0.97`; cushion normal restitution `0.79`; tangential gain `0.166`; friction limit `0.09`; roll inertia `6.0`; sidespin coupling `-0.533`; sidespin retention `0.958`; slide deceleration `193`; roll deceleration `10.9`; spin transfer `2.5`; launch `663.06 * (1 - sqrt(1 - power))`; pocket candidate radius `8.5`; horizon `15 s`. The impulse equations and the 58-impact fit are documented in the [v8.8.1 guide](V8_8_1_ENGINEERED_GUIDELINES_GUIDE.md).

The held-out T4 shot at raw `s6242` is a strong test and a known failure. The corrected raw audit records `hasEnteredPlayerTurn == 0` at that sample; its measured positions and the subsequent native outcome are still valid physics data, but the ownership gate deliberately does not display over it. At full measured power and aim `2.864955476985`:

- The first struck stripe, ball 3, follows measured early rail and contact directions in the correct order. This is partial trajectory agreement, not exact reproduction.
- Ball 3 is actually captured at about `4.57 s` toward the top-right pocket and ball 1 also leaves the table. The model stops ball 3 on-table and predicts neither capture.
- The model predicts 13 moving balls and two pocket candidates: ball 6 into pocket 4 at about `2.55 s` and ball 10 into pocket 0 at about `5.32 s`. Neither is a real capture in the measured shot. It also moves several balls that stay still, and misses a tiny measured nudge of ball 15.
- Earlier residual measurements on this shot include ball 3's predicted on-table stop versus its real capture, ball 6's false pocket candidate at `2.546250 s`, ball 10's false candidate at `5.315417 s`, and a ball-8 final-position discrepancy of about `26.43` native units. The early ray direction is close; errors grow at grazing ball-ball contacts and change the downstream course.
- On the 47 moved, on-table endpoints in the historical replay, the older model's mean error was `60.586` native units and the measured-cushion model's was `60.300`. Median worsened from `40.356` to `46.287`; p90 improved from `155.534` to `136.215`; maximum was `206.049`. That is not a general accuracy win.

An artificial preview effort never improves or measures accuracy: its outcomes are not compared to the zero-power shot because it is not a forecast of that shot. The honest limit is that long multi-ball paths, eventual stops and pocket calls can be wrong, sometimes qualitatively. A 100% accuracy guarantee is not supported by these measurements, and no claim of a complete accuracy fix is made.

## 5. Verification, build and packaging

All seven strict host suites compiled with `-std=c++11 -O2 -Wall -Wextra -Werror` on Windows MinGW and passed **4,469 checks** total: aim geometry 102, power 166, spin 118, table analysis 556, trajectory prediction 2,581, surface 159, Engineered Guidelines 787 (up from 692). The 95 new EG checks cover frozen raw cue flags for startup/menu, local ordinary aim, local pull, launch and opponent turns; malformed/non-finite gate inputs; sampled-zero preview selection, exact provenance, positive/negative/non-finite/out-of-range power pass-through, physical zero-power behavior, direction-sensitive preview geometry, positive-power replacement, guaranteed whole-frame clear and the existing physics/marker/annotation invariants. The Objective-C++ overlay is compiled and linked by macOS CI, not by the Windows host compiler.

GitHub Actions [run 52319774521](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52319774521) (`workflow_dispatch`, job `161811253566`) succeeded on source head `34c619c5d4a503dfe5304b21579a31fd7b423d9a`. Its macOS runner used Xcode `16.4` (`16F6`) and iPhoneOS SDK `18.5`. It compiled and linked the Objective-C++ dylib for arm64 iOS with the workflow command above, passed all seven strict suites with the same counts as Windows, and uploaded artifact `18061401215`, `EightBallDynamicProbeV8_8_2_EngineeredGuidelines`. The downloaded ZIP is `141,643` bytes, SHA-256 `07107ca3f5fff02e997ee1e6d6ffbf2e740f2e03a33dc8077e4c7b39dd04d476`. Its dylib is `414,464` bytes, SHA-256 `c46c922ecdb511767e228bf84c4941b6eb5fbaaf9812ab71e3e8c5bcfd4a6abc`, CRC-32 `b43ca71e`; the Mach-O header reports 64-bit little-endian arm64, filetype 6, 23 load commands. The binary contains the v8.8.2 product identity and the new `guidelinesAimOnlyPreview`, `guidelinesSampledPower` and `AIM PREVIEW` strings, and does not contain the v8.8.1 product identity. The CI-built clean libloader remains `51,440` bytes, SHA-256 `94fe8ead493c7615df16c3c5ea7160ef9b715e434a43382414e5c6779ba38940`, retained but not substituted into the package.

The unsigned IPA is [8BallPool_56.36.1_DynamicProbeV8_8_2_EngineeredGuidelines_UNSIGNED.ipa](<../8bp_build/patched/8BallPool_56.36.1_DynamicProbeV8_8_2_EngineeredGuidelines_UNSIGNED.ipa>), `100,446,714` bytes, SHA-256 `189c3011829767e30c84496cb24375ab5d3d8b854006e1732cd51614d3937731`. The [package manifest](<../8bp_build/artifact_v8_8_2_engineered_guidelines/package_manifest.json>) records the independent ZIP CRC test, all 3,542 entries read back, 3,541 entries byte-identical to the verified v8.5 unsigned base, and only `Payload/pool.app/Frameworks/EightBallOffsetDump.dylib` replaced. The package is unsigned. No signing, installation or launch was performed. The v8.8.1 unsigned IPA and its manifest remain unchanged.

### What still needs a device check

The compiled artifact and offline evidence verify source behavior, not the phone experience. A raw trace from this new build has not been recorded, and the overlay has not been visually confirmed, timed or frame-profiled on a device. In particular, the `AIM PREVIEW` status and distinction from actual positive-power paths need a real render check; refresh latency during continuous aim and pull, clearing at launch/opponent ownership and frame cost remain unmeasured on hardware. The preview uses the same marker/ring renderer at an illustrative effort, so its visual dominance and usefulness also need observation. Most importantly, the physical prediction still misses real pots and produces false candidates as quantified above; installing v8.8.2 does not make the guidelines accurate enough to trust as exact pocket or endpoint predictions.
