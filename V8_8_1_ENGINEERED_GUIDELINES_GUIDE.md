# v8.8.1 Engineered Guidelines — current-aim forecasts, measured cushion spin

v8.8.1 repairs two defects in the shipped v8.8.0 `Engineered Guidelines` switch: its displayed forecasts survived the end of aiming, and its cushion response did not reproduce measured rail exits. The switch keeps its label, default-off state, placement and read-only behaviour. There are no new controls, game-memory writes, shot executions or input automation.

**Accuracy status:** the display lifetime is fixed in source. The physics is improved on the measured portions, but the user-visible forecasting problem is **not fully solved**. On the held-out brown-stripe bank shot the new rollout still misses both actual captures, including the stripe that went to the top-right pocket, and still produces false pocket candidates. Do not present v8.8.1 as a reliable pot predictor.

## Identity and changed production files

- Version `8.8.1`; product `EightBallDynamicProbe-v8.8.1-EngineeredGuidelines`; event schema `12`.
- [ProbeIdentity.h](dylib/ProbeIdentity.h), [build_macos.sh](dylib/build_macos.sh) and the [build workflow](.github/workflows/build-dylib.yml) carry the new identity and artifact name.
- [EngineeredGuidelines.h](dylib/EngineeredGuidelines.h): impulsive cushion response, per-ball sidespin, exposed coefficients and whole-value commit helper.
- [TableAnalysisOverlay.mm](dylib/TableAnalysisOverlay.mm): aiming-only producer lifecycle, rendering gate, metadata and status text.
- [engineered_guidelines_test.cpp](dylib/tests/engineered_guidelines_test.cpp): clearing/replacement policy and a frozen held-out physics corridor.
- The historical [v8.8.0 guide](V8_8_0_ENGINEERED_GUIDELINES_GUIDE.md) and v8.8.0 artifacts are left unchanged. v8.8.1 has not been installed, rendered, timed or signed on a device here.

## 1. No forecast survives the aim that produced it

`gR4Guidelines` is the single displayed current-aim value. `gR4GuidelinesCandidate` is scratch space only. `CommitValidGuidelineForecast(display, candidate)` copies a valid candidate whole. A null or invalid candidate clears the display whole; it never retains a previous aim. A null display is left untouched and returns false. A valid replacement carries its own trajectories, endpoint positions, pocket rings, source sample, aim and power with it. There is no annotation or retention step after a rejection.

The overlay producer now applies these rules:

- Only a ready, settled, at-rest aiming sample with a valid current surface projection is eligible. A release, observed motion, analyzer hold, invalid snapshot or geometry, invalid projection, non-settled sample or ended aiming clears the displayed forecast, clears the candidate and resets the refresh countdown on that same sample. The predictor's no-candidate notification passes null to the same clear path. Projection refresh runs before the rollout so a surface failure cannot leave the prior frame available to reappear.
- While eligible, a changed sampled aim angle or cue power triggers an immediate rollout, and a valid candidate replaces the previous one immediately. There is no waiting for the periodic refresh when the input changed.
- With unchanged inputs, the existing cadence refreshes every six enabled samples (10 Hz at the nominal 60 Hz sampling). A rejected periodic rollout also clears the display.
- The displayed value is annotated before commit using the current shooter's group. A valid-to-valid replacement does not fabricate a new onset; invalid-to-valid emits the existing `preshot_onset` summary. Summary events read the currently displayed value, so paths, endpoints and zone counts disappear after a clear.
- Switching off or resetting the session still clears runtime state. Motion-time observed trails and the separate live motion forecast keep their previous rules; they are not pin replacement data.

The renderer draws pre-shot paths, terminal circles and pocket rings only when enabled, `_guidelines.valid`, `snapshotValid` and `geometryValid` all hold. The pre-shot block is inside the same valid-snapshot/geometry guard as the live layer. Invalid projection never paints and, because it is now an eligibility failure cleared by the producer, does not retain a frame to replay. The enlarged filled cue/solid and outline-only stripe markers, and green/red ownership rings from v8.8.0, are unchanged.

Session metadata now reports `guidelinesPersistentAcrossReleaseAndTurnChange: NO`, `guidelinesShownOnlyForCurrentAim: YES`, `guidelinesRefreshOnInputChange: YES`, and `guidelinesInputSampleNo`. The old pinned-field name and wording are removed. Status text says AIM estimate, LIVE forecast only, or HOLD with the display cleared. READY is not reported for a stale forecast.

## 2. Cushion response fitted to measured rail impacts

The old model used ad-hoc tangential retention and spin scaling. It was replaced by an impulse at the rail with a friction cone and separate sidespin state. Ball-ball collisions keep equal-mass normal restitution `0.97`; they do not change either ball's spin or sidespin in this model. Sliding/rolling integration is unchanged: slide deceleration `193`, roll deceleration `10.9`, spin transfer `2.5`, launch `663.06 * (1 - sqrt(1 - power))`, zero initial sidespin, 15 s horizon.

| Quantity | Value | Role |
|---|---:|---|
| `kGuidelineCushionNormal` | 0.79 | normal-speed restitution |
| `kGuidelineCushionTangentGain` | 0.166 | tangential slip-to-impulse gain |
| `kGuidelineCushionFriction` | 0.09 | Coulomb impulse limit |
| `kGuidelineCushionRollInertia` | 6.0 | tangential impulse to sidespin |
| `kGuidelineCushionSpinCoupling` | -0.533 | incoming normal speed to rolling-axis spin |
| `kGuidelineCushionSpinRetention` | 0.958 | retained rolling-axis spin |

For an x rail let `u` be incoming x velocity, `w` incoming y velocity and `q` per-ball sidespin. The low rail has orientation `-1`, the high rail `+1`. The y-rail equations swap axes: use incoming y as normal, incoming x as tangent, orientation `+1` at low y and `-1` at high y. In both cases:

```
slip    = tangent + orientation * radius * sidespin
limit   = kGuidelineCushionFriction * (1 + kGuidelineCushionNormal) * abs(normalIncoming)
impulse = clamp(-kGuidelineCushionTangentGain * slip, -limit, +limit)
normalOutgoing  = -kGuidelineCushionNormal * normalIncoming
tangentOutgoing = tangent + impulse
sidespin       += orientation * (kGuidelineCushionRollInertia / radius) * impulse
rollingAxisSpin = kGuidelineCushionSpinCoupling * normalIncoming
                + kGuidelineCushionSpinRetention * rollingAxisSpin
```

The speed along the rolling axis on that rail is `normalIncoming`, while the in-plane surface component along the tangent is left as it was at impact and then evolved by the ordinary sliding/rolling friction integration. The impulse is applied once per rail contact and changes the tangent velocity and sidespin before the next flight. The exposed metadata keys are the table names above (`cushionNormalRestitution`, `cushionTangentGain`, `cushionFriction`, `cushionRollInertia`, `cushionSidespinCoupling`, `cushionSidespinRetention`), plus `initialSidespin: 0`.

### What the coefficients are based on

The fit used four supplied 56.36.1 raw traces and 58 clean detected rail impacts. Across all 58, the fitted rolling-axis relation was approximately `post = -0.5340 * normalIncoming + 0.9594 * priorSpin` with RMSE about `8.77`; the subset with negligible measured rolling spin gave `-0.5323` and `0.9498`. Production uses the rounded `-0.533` and `0.958`. Normal restitution observations clustered around `0.78–0.80`, hence `0.79`. Uncapped tangent gain estimates clustered near `0.161–0.166`, hence `0.166`; friction `0.09` and inertia `6.0` were chosen with that fit. These are offline empirical estimates, not a recovered engine formula or a device-calibrated probability.

The four-trace fit is in-sample. The manual shot below is the one held-out multi-ball check. A sweep of ball restitution `0.99` and normal restitution `.795/.80/.805` was not adopted: `.99` looked closer on some individual finals but was worse over the historical replay, and the alternatives still produced false pots and unstable downstream paths. Coefficients were left at measured fits rather than tuned to make the held-out shot look right.

## 3. Evidence, including what still fails

### Held-out brown-stripe bank shot

Input geometry came from raw sample 6242 of the fourth trace; the sampled aim was about `2.864955476985` rad and power `1.0`. Measured quantities were read from the raw later samples, excluding canned pocket-animation positions from the on-table comparison.

- The first struck stripe (ball 3) leaves the cue, reaches the left rail and then the top rail in the correct corridors. The fitted response changes the rail-exit direction and sidespin that the old model got wrong. The model's predicted ball-3→ball-8 contact at about `0.617 s` is within roughly a tenth of a native unit of the contact position inferred from raw samples; the measured contact time is later, about `0.680 s`. The following predicted ball-8→ball-5 contact at about `0.80 s` is within about half a native unit on the table (inferred measured time about `0.85 s`). The measured ball-8 exit after the first ball contact was about `-14.56°`; the model is within a few tenths of a degree. That small residual matters at the next grazing impact and later dominates the cascade.
- **Real captures missed:** in the raw shot ball 3 is captured at roughly `4.57 s`, going to the top-right pocket, and ball 1 also leaves the table. The new default rollout stops ball 3 on-table and predicts neither capture. Baseline v8.8.0 likewise missed both.
- **False calls remain:** the new model reports 13 movers and two pocket candidates. It predicts ball 6 into pocket 4 at about `2.55 s` and ball 10 into pocket 0 at about `5.32 s`; neither happens in that shot. It also launches several balls that never move there. Baseline reported five movers and one false candidate, ball 15→pocket 5.
- The new model does put ball 3 on the correct early rail/contact course and wakes ball 5 and ball 8 in the measured order. It does not keep that accuracy through the full break. A tiny real nudge of ball 15 is also missed. Positions beyond roughly the middle of the cascade are not trustworthy.

### Historical replay and the limit of the claim

On the old replay set, v8.8.0's 47 compared, moved on-table endpoints had mean error `60.586`, median `40.356`, p90 `155.534`, max `204.550` native units. The new default has mean `60.300`, median `46.287`, p90 `136.215`, max `206.049` over 47 compared endpoints. The p90 tail improved; the median got worse. Break shots often disagree on which balls move, and slow-roll shots are much closer. This replay is not a representative accuracy estimate for all shots and does not show a general accuracy win. The honest summary is: a more faithful measured cushion response, better early directions, still an approximate deterministic preview with unreliable long cascades and pocket calls.

## 4. Verification

Seven strict host suites compile with `-std=c++11 -O2 -Wall -Wextra -Werror` on Windows MinGW here and pass **4,374 checks** total: aim geometry 102, power 166, spin 118, table analysis 556, trajectory prediction 2,581, surface 159, Engineered Guidelines 692 (was 647). The new EG checks assert the coefficients, whole-value clearing on invalid/null with no old geometry or zone retained, valid replacement, and a nine-point trajectory corridor from the held-out raw geometry. Passing that corridor checks the intended physics response, not correctness of its final pot calls.

The CI log confirms the same seven suites passed on macOS: the counts are the same 4,374 checks. The Objective-C++ overlay was not compiled locally on Windows; GitHub Actions compiled and linked it for arm64 iOS on macOS, so syntax/link verification of the overlay comes from that CI build. Device rendering, touch aim/power changes, release/motion clearing, frame cost and actual gameplay accuracy remain unverified here.

## 5. Build and packaging record

Source head `4993b1c818e739c3ce5c8b5cf4bb5ce14d6b524a` was pushed to `main`. GitHub Actions [run 52315737676](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52315737676), run number 38, completed successfully for that exact head with Xcode 16.4 (16F6) and iPhoneOS SDK 18.5. Its job log reports all seven strict host suites passing and writes `Mach-O 64-bit dynamically linked shared library arm64`.

- Artifact `EightBallDynamicProbeV8_8_1_EngineeredGuidelines`, id `18059770151`: ZIP **140,929 bytes**, SHA-256 `8b67adccdee5f9ab05901dfa92ad2969f1f83093e80921bec97817527834f1c3`. The GitHub API digest matched the downloaded ZIP. It contains `EightBallOffsetDump.dylib` and the clean `libloader`.
- CI-built `EightBallOffsetDump.dylib`: **414,464 bytes**, SHA-256 `935a1ac3410e459733188da5624b774feb31f4be39c9c7d63f8ddcd0fe949c88`, CRC `e35ea049`. The binary header is 64-bit little-endian Mach-O (`0xfeedfacf`), CPU type arm64, file type `MH_DYLIB`. Its strings contain `8.8.1`, the v8.8.1 product identity, the new aiming-only metadata keys and the new cushion coefficient keys. Old v8.8.0 identity strings and `guidelinesPinnedFromSampleNo` are absent. (The separate live motion predictor still has its own older cushion keys; this release did not change that predictor.)
- CI-built `libloader`: 51,440 bytes, SHA-256 `94fe8ead493c7615df16c3c5ea7160ef9b715e434a43382414e5c6779ba38940`. As in earlier packages it is retained as build evidence and not embedded; packaging preserves the source IPA's original loader.

The unsigned package is [8BallPool_56.36.1_DynamicProbeV8_8_1_EngineeredGuidelines_UNSIGNED.ipa](<../8bp_build/patched/8BallPool_56.36.1_DynamicProbeV8_8_1_EngineeredGuidelines_UNSIGNED.ipa>): **100,446,088 bytes**, SHA-256 `76211b6d94e27baed8da88741db9dd41b02ded084425c46176217f42ed217942`. It was built from the unchanged unsigned v8.5 packaging base (`4ffcb1…f4d52`) by replacing only `Payload/pool.app/Frameworks/EightBallOffsetDump.dylib` with the exact CI dylib above. Full archive readback: CRC test passed, 3,542 entries, all 3,542 read back, 3,541 byte-identical to the source, and only the embedded dylib changed. Its content CRC, file size and compressed size changed; compression type, mode, timestamps and other non-content ZIP metadata were preserved. The [package manifest](<../8bp_build/artifact_v8_8_1_engineered_guidelines/package_manifest.json>) records the details. The package is unsigned; no signing, installation or launch was performed. The v8.8.0 unsigned IPA and its manifest remain unchanged.

### What still needs a device check

v8.8.1 was built and packaged here but not installed or run on a phone. The source and host tests support the lifecycle and early measured rail response; device evidence is still needed for actual touch aim/power redraw latency, complete clearing at release and during motion, the current-shooter ring annotation through real turns, and frame cost. The prior v8.6.3 R4F remains the strongest device-proven baseline. Most importantly, a new raw capture of this version should be treated as a test of the physical forecast as well: the held-out bank shot still misses real pots and invents others, so the accuracy complaint is only partially addressed.
