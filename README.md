# 8 Ball Pool iOS 56.36.1 — recovered offsets

Target: `com.miniclip.8ballpoolmult` 56.36.1 (build 5385), decrypted arm64 Mach-O `pool`,
image base `0x100000000`.

## Latest dynamic probes

The original reverse-engineering notes below describe the first static/runtime dumpers. The current probe line is separate:

- **v8.8.3 Engineered Guidelines — potted-ball readiness, live-only trails and matched rest markers (unsigned candidate; see the [v8.8.3 guide](V8_8_3_ENGINEERED_GUIDELINES_GUIDE.md)):** raw traces showed that a potted ball sampled in state 4 outside the rails kept the total transitional count positive forever, so the v8.8.2 aim gate never reopened after a pot. The new `inPlayTransitionalCount` excludes only samples whose whole circle is provably beyond the playing rectangle; in-play transitions and straddling balls still block, potted balls still never become forecast bodies or obstacles, and geometry refresh reclassifies retained samples. Raw replay raised valid gated rows from 231 to 457 on T2 and 642 to 1,195 on T3, with zero invalid candidates while gated on all three traces. Retained stopped-ball trails are no longer painted; only a currently moving on-table ball has a paintable observed trail. Each draw explicitly clears the context before eligibility returns, disabled or non-live-mode 5/7 updates drop all copied frame data, and a main-run-loop watchdog withdraws the frame after 0.5 s without a live-mode update. Rest circles now exist only for completed predicted resting/stopping paths and use the exact last point of the drawn stroke; pocket candidates, time limits and unresolved exits get no rest circle. **The physical forecast is still approximate:** internal endpoint/last-point mismatches are zero across 84,633 audited paths, but the fitted predictor still misses actual rests and pots; marker alignment is not accuracy. All seven strict host suites pass locally (**5,295 checks**, Engineered Guidelines **1,613**). CI build and unsigned IPA details are in the guide. The UIKit changes are CI-compiled only, not device-rendered; exact native physics is not yet integrated.
- **v8.8.2 Engineered Guidelines — visible for Player One's complete live cue interval (historical, superseded by v8.8.3 above; see the [v8.8.2 guide](V8_8_2_ENGINEERED_GUIDELINES_GUIDE.md)):** v8.8.1 mistakenly required the release-slider flag `cue.powerMode == 1`, so ordinary aiming showed nothing. The new local-player cue gate uses `hasEnteredPlayerTurn`, `cue.enabled`, `cue.aimEnabled` and `cue.inputActive` in accepted modes 5 or 7; it never uses `powerMode` or the power value for eligibility. Raw traces show why both ends are needed: `powerMode` is zero throughout ordinary local aim, while opponent turns assert the live cue flags with `hasEnteredPlayerTurn == 0`; launch or a cue-off hold clears the screen. A sampled power of zero still computes the physical zero-speed result and produces no moving path. To keep the aim direction visible before the slider is touched, the display alone rolls out a clearly labelled **50% effort aim preview**, retaining `guidelinesSampledPower: 0` and `guidelinesAimOnlyPreview: YES`; any positive sampled power immediately replaces it with a rollout at that actual power. **Forecast accuracy is not fixed:** the measured cushion model and its held-out misses are unchanged from v8.8.1, and the preview is not a prediction of the actual shot. No new switch or game writes. All seven strict host suites pass locally (**4,469 checks**, Engineered Guidelines **787**); CI build and IPA details are recorded in the guide. Not installed or run on a device here.
- **v8.8.1 Engineered Guidelines — current-aim forecasts and impulsive cushion spin (historical, superseded by v8.8.2 above; see the [v8.8.1 guide](V8_8_1_ENGINEERED_GUIDELINES_GUIDE.md)):** the existing default-off switch replaced its forecast immediately on aim or power changes and cleared it on release, motion, hold, turn end, invalid input, switch-off or reset. Pre-shot paths, endpoint markers and pocket rings were drawn only for the current valid settled aiming state; there was no pin. The rollout uses a fitted cushion friction/spin impulse instead of the earlier ad-hoc tangential retention. **Forecast accuracy is not fully fixed:** the held-out brown-stripe bank shot follows the first rails and contacts better but still misses the actual pots and reports two false pocket candidates; complex multi-ball paths remain unreliable. **The aiming gate was still wrong:** requiring the slider's power mode hid all guidelines during ordinary aiming, as v8.8.2 fixes. No new switch or game writes. All seven strict host suites passed locally (**4,374 checks**, Engineered Guidelines **692**); CI build and IPA details are recorded in the guide. Not installed or run on a device here.
- **v8.8.0 Engineered Guidelines — persistent pre-shot paths, larger markers and pocket-legality rings (historical, superseded by v8.8.2 above; CI-built only):** the same one default-off, read-only Aim-panel switch labelled exactly `Engineered Guidelines` now pins its last valid pre-shot paths for every on-table ball, their endpoint circles, and associated red/green pocket rings through release, motion, HOLD samples and the opponent turn. Valid settled aiming refreshes the pin; release and turn changes never clear it; switch off/session reset does. Larger endpoints keep identity styling: filled cue/solids radius 6.2 pt (was 3.1), outline-only stripes radius 7.4 pt with 2.6 pt stroke (was 4.2/1.9), same ball-identity colours. Predicted `pocket_candidate` outcomes only are annotated for the shooter: open table coloured balls green and eight/scratch red; assigned solids or stripes legal only for the shooter's group, the other group and early eight red, scratch always red; after the shooter's seven group balls are off table the eight turns green. A pocket predicted to receive both gets an inner green ring plus an outer red warning ring. Observed trails and live motion forecasts remain motion-only live layers and never erase the pin. No new toggle, default unchanged, no game writes or shot execution. All seven strict host suites pass locally and in CI, **4,329 checks total** (Engineered Guidelines 647, +191); head `f1b70d20d6f8504082b6fd1d8a82a24bf58f0eb6`; [run 52309852205](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52309852205) built the arm64 dylib with Xcode 16.4 / iPhoneOS SDK 18.5. CI dylib 414,464 bytes SHA-256 `39d0141249d970f46cd4878286e8f82cd7ce4274e3bef0116187ce9acc804464`; unsigned IPA `8bp_build/patched/8BallPool_56.36.1_DynamicProbeV8_8_0_EngineeredGuidelines_UNSIGNED.ipa`, 100,445,552 bytes, SHA-256 `1ec859b04ff39ff22dfd64a0d43bf324f4c7aa4fa64636bbe70f36fe5d5a7029`, 3,542 entries read back, only the embedded dylib changed. **Not installed or rendered on a device here.** The live player/opponent classification backups were zero (open table) in all three supplied captures; the sampled-to-solids/stripes mapping is inferred and actual assigned-group colours still need a device trace. Full rules, telemetry, evidence and limits: [v8.8.0 Engineered Guidelines guide](V8_8_0_ENGINEERED_GUIDELINES_GUIDE.md).
- **v8.7.0 Engineered Guidelines (historical; superseded by v8.8.0 above; CI-built only):** one default-off, read-only Aim-panel switch labelled exactly `Engineered Guidelines` controls observed identity trails, live motion forecasts, and new pre-shot predicted paths for every on-table ball from the sampled aim and power. Endpoint markers use the same ball colour as the path: filled circles for the cue and solids 1-8, outline-only rings for stripes 9-15. The separate forecast toggle was removed; the old setter is a compatibility alias for the same switch. The pure C++11 rollout uses `launchSpeed = 663.06 * (1 - sqrt(1 - power))`, fitted friction, restitution and cushion coefficients, and a 15 s horizon. Seven strict local host suites pass **4,138 checks** (new suite **456**), including all six historical suites. An in-sample replay of ten pre-shot candidates from three supplied raw traces accepted eight; two were withheld because stale moving analyzer tracks (problem mask `4`). Across 47 moved, still-on-table endpoint comparisons the mean error was **60.586 native units**, median **40.356**, p90 **155.534**, max **204.550**; slow-roll examples were much smaller than breaks. This is approximate deterministic geometry, not a calibrated pot probability, and the coefficients were not validated on held-out traces. The new overlay was **not installed, rendered or timed on a device** here; v8.6.3 R4F remains the last device-proven calibration. [Run 52306316303](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52306316303) succeeded on source head `78a8fab50d7f02da31fec36d7786514e97de12c6` with Xcode 16.4 (16F6) / iPhoneOS SDK 18.5: all seven host suites repeated and the arm64 dylib was built. The CI dylib is 414,272 bytes, SHA-256 `3216e34168eab548ca20d96c279a57312bd43c4240841dd6034900e4c7f98816` (artifact `EightBallDynamicProbeV8_7_0_EngineeredGuidelines`, ID `18054233683`, ZIP SHA-256 `4dd3fa01f6f3bfc6767f911c734330112d6beec401131d882cca4b3b6f609004`). The **unsigned IPA** is `8bp_build/patched/8BallPool_56.36.1_DynamicProbeV8_7_0_EngineeredGuidelines_UNSIGNED.ipa` (100,441,780 bytes, SHA-256 `a0a9ff450e826e279362939500b366f7c5c66a5c5049e61b358a4a6726c9df3c`), with all 3,542 entries read back and only the embedded dylib changed. Details, per-shot results, marker policy, provenance and limitations are in the [v8.7.0 Engineered Guidelines guide](V8_7_0_ENGINEERED_GUIDELINES_GUIDE.md).
- **v8.6.3 R4F captured visible-ball projection calibration (unsigned candidate; new device run pending):** the supplied v8.6.2 log and screenshot proved that the live Cocos/UIKit conversion is finite and non-singular but still reports the rendered balls compressed toward the upper left. Thirteen short trails in the earlier supplied v8.6.0 frame measured the display bias as `reported_x = 0.776651 * visible_x + 5.709` and `reported_y = 0.777078 * visible_y + 97.120` in 3x native pixels; the v8.6.2 eight capsule sits about 375 native pixels left of its silhouette, and the inverse places it within about 3.55 px in X and 0.13 px in Y. v8.6.3 applies that empirical inverse after the live conversion and logs both affines. The physics/model, read-only policy, observed/forecast point selection, and the identity-coloured 2.5-point solid/dashed stroke style are unchanged. All six strict host suites passed locally and in CI, **3,682 checks total** (R4C surface suite 159), on head `4cc84c691cc5bfc00e7c740d9c5b3dd960b5473f`; [run 52300744450](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52300744450) built the arm64 dylib with Xcode 16.4 / iPhoneOS SDK 18.5. The CI `EightBallOffsetDump.dylib` is 397,504 bytes, SHA-256 `cd6f57a0a409a3a3070ae1b36d955a00848ffdd0c2fa6a0137caa99a926e308c`; the **unsigned IPA** is `8bp_build/patched/8BallPool_56.36.1_DynamicProbeV8_6_3_R4FVisibleBallCalibration_UNSIGNED.ipa` (100,435,150 bytes, SHA-256 `17d62d4d3528fa17e0bf575435244b34acea936e5f73550aaab9e9f1562501c2`), with all 3,542 entries read back and only the embedded dylib changed. **v8.6.3 has not been installed or rendered on a device here:** a signed-install screenshot with the calibration diagnostics and calibrated strokes on the balls is still required. Evidence, formula, diagnostics, scope, and artifacts are in the [v8.6.3 R4F guide](V8_6_3_R4F_VISIBLE_BALL_CALIBRATION_GUIDE.md).
- **v8.6.2 R4E live UIKit game-surface lookup (historical; superseded by the v8.6.3 candidate above):** the supplied v8.6.1 device event log shows R4 enabled, overlay installed, valid snapshots and table geometry with 15-16 tracked balls, but all four `r4_projection_changed` events report `valid:false`, `problems:32`, and only `game_surface_view_unavailable`. No conversion ran and no surface fields were logged. Static decoding of 56.36.1 shows the legacy `CCDirector.openGLView` abstraction belongs to the `CCGLView : NSObject` wrapper family, not UIKit, while the actual UIKit render view is `CCGLView_MCPlatform : UIView`. v8.6.1's `isKindOfClass:[UIView class]` gate could not accept that legacy surface abstraction. v8.6.2 removes that lookup, walks connected-scene window view trees for live `CCGLView_MCPlatform` views, picks the largest visible match, and converts the Cocos raw-surface samples through that real `UIView` into window then overlay points. Projection still fails closed, and the new event records the class lookup, scanned window count, candidate count/details, selected bounds/frame, and affine coefficients when valid. All six strict local host suites passed (**3,639** checks), and GitHub Actions run [52294816431](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52294816431) repeated them and compiled the arm64 dylib with Xcode 16.4 / iPhoneOS SDK 18.5 on code head `ade681a`. The dylib is 397,376 bytes, SHA-256 `cd2b14dc2c557a014c73d69fcd082a48ffa195d2d771f342e5a0bd7fe0556635`; the **unsigned IPA** is `8bp_build/patched/8BallPool_56.36.1_DynamicProbeV8_6_2_R4EUiKitSurfaceDiscovery_UNSIGNED.ipa` (100,434,093 bytes, SHA-256 `2738cf1684bc8659f2d17b1adaffcccac308b4cc2cf85f27dcaf9f78e66be6e6`), with all 3,542 entries read back and only the embedded dylib changed. Device evidence, added diagnostics, and artifact details are in the [v8.6 guide](V8_6_ON_TABLE_TRAJECTORY_GUIDE.md). **v8.6.2 was subsequently checked on the supplied device:** its screenshot and log showed a successful `r4_projection_changed`, but the strokes were still compressed and the eight capsule was about 375 native pixels left of the ball. That measured misalignment motivated v8.6.3; the historical v8.6.2 artifact is unchanged.
- **v8.6.1 R4D frame-coordinate correction (historical; device log showed the new render guard always failed, superseded by the v8.6.2 candidate):** a supplied device screenshot of v8.6.0 showed all 16 colour/style strokes drawing, but compressed and shifted toward the upper left. Thirteen short trails gave `rendered_x = 0.776651 * ball_x + 5.709` and `rendered_y = 0.777078 * ball_y + 97.120` in original screenshot pixels (RMS 2.67 px and 5.53 px). Static analysis of 56.36.1 shows the old code treated Cocos `convertToWindowSpace:` output as UIKit window points, although `convertToUI:` produces coordinates in the game view's `bounds`. v8.6.1 attempted to resolve `CCDirector.openGLView` and convert those surface-bounds points through UIKit into game-window coordinates before mapping to the overlay. The change is confined to coordinate conversion and failure handling; model, constants, colours, and styles are untouched. All six strict host suites passed locally (**3,639** checks), and GitHub Actions run [52292030658](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52292030658) repeated them and compiled the arm64 dylib with Xcode 16.4 / iPhoneOS SDK 18.5 on code head `b619c40`. The dylib is 397,152 bytes, SHA-256 `b30240aa72f4865a4f1d320337e5381ca419d720687edd645be311ade71d6790`; the new **unsigned IPA** is 100,431,524 bytes, SHA-256 `ab4bb0c2487ceaa670443d62579911680416631fe887d4607daede663c124317`, with all 3,542 archive entries read back and only the embedded dylib changed. See the updated [v8.6 guide](V8_6_ON_TABLE_TRAJECTORY_GUIDE.md) for the measurement, conversion chain, added projection diagnostics, and artifact locations. **This candidate was subsequently run on a device; the supplied v8.6.1 JSONL never produced a valid projection (`problems:32`, only `game_surface_view_unavailable`), so it drew nothing.** See the v8.6.2 entry above and the [v8.6 guide](V8_6_ON_TABLE_TRAJECTORY_GUIDE.md) for the device evidence and static class analysis.
- **v8.6.0 R4C (historical; device screenshot showed systematic upper-left compression, superseded by the v8.6.2 candidate):** replaces the floating top-left map with a transparent full-screen overlay projected through the game's current rendered ball layout. Both observed trails and opt-in experimental forecast paths use the same identity stroke: cue 0 is warm-white solid, solids 1-7 use their palette colours solid, 8 is near-black solid, and stripes 9-15 are dashed in the corresponding solid colour. The trajectory model and its constants are untouched. The **116-check** new pure stroke/projection suite and all **3,639** host checks passed with strict local `g++` and on macOS in GitHub Actions run [52288868256](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52288868256) on code head `7267a71`. Xcode 16.4 / iPhoneOS 18.5 compiled and uploaded the arm64 dylib (396,896 bytes, SHA-256 `563e0a270e7959ad58885f6b03c9718ad2d55d9e72b2fb756c3baaf9a5812076`). The patched [v8.6 guide](V8_6_ON_TABLE_TRAJECTORY_GUIDE.md) records the colour table, runtime layout offsets, diagnostics, build evidence and limits. An **unsigned IPA** is at `8bp_build/patched/8BallPool_56.36.1_DynamicProbeV8_6_0_R4COnTableTrajectories_UNSIGNED.ipa` (100,430,916 bytes, SHA-256 `3b89dd400f613f97f9a7bb6c2b825fa314be4f100eaa7ef23312fae9f8ef84ea`); only its embedded dylib differs from the v8.5 unsigned base, and all 3,542 archive entries passed readback. Generic session metadata now advertises R4B/R4C and defaults-off forecast, probe version is `8.6.0`, and event schema is `10`. **A supplied device screenshot later showed that these R4C paths rendered but were systematically compressed toward the upper left:** the stroke implementation worked, but v8.6.0 projection alignment was wrong and that build remains uncorrected. No projection log, device model, or signed build hash accompanied the screenshot.
- **v8.5.0 R4B (arm64 CI build succeeded, unsigned IPA packaged; operator-supplied raw/event captures from two device sessions audited):** adds a second default-off opt-in, `Trajectory forecast (experimental)`, beside the retained R4A observed table map. It is a pure C++11 deterministic short-horizon preview from sampled state only, with no writes, shot execution or calibrated probabilities. The forecast preference requires the map but not Master. The **2,581-check** trajectory suite plus aim **102**, power **166**, spin **118** and table analysis **556** passed locally with strict host `g++` and again on macOS in GitHub Actions run [52281332919](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52281332919) on head `a7bbe76`. The Xcode 16.4 / iPhoneOS 18.5 compile and upload steps succeeded. The operator then signed and installed the packaged build externally and reported that the experimental forecast drew only while `Live table map` was enabled, with dashed paths visually following the balls in their initial try. The operator subsequently supplied **six files from two sessions**. They are retained byte-identically under the ignored `8bp_build/device_v8_5_0_20261228_111952Z/`; an independent audit parsed **23,147 raw records** (`17,908` across two chunks in session `88172ca2d8a5b0f4`, `5,239` in `3c36cbd37910b99f`), and **182 JSONL events** (`119` and `63`). All headers, record counts, sample-number sequences and referenced event sample timestamps agree. The logs identify `8.5.0` / schema `9` and contain **nine `r4_forecast_summary` records** (seven direct/rail, single-path cases and two ball-contact cases with `16` and `11` completed paths). They also record map-only observations with forecast off and zero paths, forecast invalidation at motion stop, retention across map off/on, and forecasts running with Master off. These are runtime observations from the supplied build, **not calibrated accuracy**, a signed-binary attestation or a frame-time measurement. **Known metadata defect:** both generic `session_configured` events still say `r4Prediction:false` and omit R4B from `runtimeFeatures`, and the supplied `session.json` still has R4A-only `tableAnalysis` wording; the R4-specific `r4_session_configured` event correctly advertises `prediction:true`. Source lines and the evidence table are in the [R4B guide](V8_5_TRAJECTORY_FORECAST_GUIDE.md#operator-supplied-device-telemetry). The device model/iOS and signed installed binary hash remain unrecorded. Raw sampling intervals include stalls, so the captures are not an uninterrupted-60-Hz or frame-time measurement. The CI artifact `EightBallDynamicProbeV8_5_R4B` zip is 127,753 bytes (SHA-256 `927863d1f67616855c950b9995d9f766ea8f295fe632565111e8df00363e1874`) and contains the 397,424-byte arm64 dylib (SHA-256 `ac6aa8f6d8a47a09cfaeda0e7dc73f13d113cc37cfa2aad29a0ede853759f5e2`). An **unsigned IPA** is packaged at `8bp_build/patched/8BallPool_56.36.1_DynamicProbeV8_5_0_R4BTrajectoryForecast_UNSIGNED.ipa` (100,433,273 bytes; SHA-256 `4ffcb10e02da86e2be00e6c32f5971fdf1e344c2919f0f207bfbb8a3256f4d52`). It replaces only the overlay dylib in the v8.4 unsigned IPA: all 3,542 entries were read back, the other 3,541 entries and their metadata are unchanged, and the embedded dylib matches CI. As in the v8.4 package, the CI-built clean `libloader` was inspected but not embedded; the base IPA's existing loader is preserved. Offline replay of the saved v8.4 practice trace through the production-default evaluator completed all **17** sampled starts without rejection or time-limit, but showed rapid drift when a forecast predicted rack/contact motion: after the break the reported maximum error was at most 1.11 units through 0.5 s, while pre-impact forecasts already exceeded 20 units by 0.5 s and early third-interval contact forecasts later reached a reported 14.16 units. Five candidate forecasts matched the two observed pot events, but classifications and short timing agreement do not make this an aiming or probability feature. Shared product/version is `EightBallDynamicProbe-v8.5.0-R4BTrajectoryForecast` / `8.5.0`, event schema `9`. See the [R4B guide](V8_5_TRAJECTORY_FORECAST_GUIDE.md) for controls, model constants, telemetry, CI and packaging evidence, all 17 starts, limitations and the remaining device gates. The v8.4 device smoke and unsigned IPA below remain v8.4 evidence only.
- **v8.4.0 R4A (first read-only live-map slice; device smoke passed):** adds an opt-in, default-off live table map using observed positions and recent trails only. `Live table map` is independent of Master and every R1–R3 arm; it never predicts, infers ownership/potted state or writes game memory. Raw sampling/format and write-arm policies are unchanged. GitHub Actions run [52270439704](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52270439704) passed the new **529-check** R4 analyzer suite plus aim **102**, power **166** and spin **118**, then compiled the arm64 ios dylib and uploaded `EightBallDynamicProbeV8_4_R4`. An offline host replay of the existing raw v8.3 practice trace accepted **21,136** of **21,137** records (the first record is empty), with 2 flight gaps, 16 rerack/discontinuity resets and 16 stopped tracked balls at the end; this exercises only the pure analyzer, not on-device R4 UI or geometry. Shared product/version is now `EightBallDynamicProbe-v8.4.0-R4TableAnalysis` / `8.4.0`, event schema `8`. An **unsigned IPA** is packaged at `8bp_build/patched/8BallPool_56.36.1_DynamicProbeV8_4_0_R4TableAnalysis_UNSIGNED.ipa` (100,423,921 bytes; SHA-256 `4644dbc34a4af96d101e1bc2125a8fedb0281037140956d34faa60debc626495`). It replaces only the overlay dylib in the previous operator-delivered v8.3 unsigned IPA with the final CI artifact; all entries were read back and the embedded dylib hash matches. The operator signed and installed it with the usual external tooling and reported that it worked. **The first practice smoke passed on device:** the installed v8.4.0 build showed independent read-only enable/disable, the rack map, live motion counts and speed rings, ball removal and matching telemetry in session `d5a91b685bb2c5c3`. This is not a pass of the whole original checklist or a claim that trajectory prediction exists. See the [v8.4 R4 guide](V8_4_TABLE_ANALYSIS_GUIDE.md) for evidence, controls, fail-closed behavior, event reference, artifact hashes, remaining checks and limits.
- **v8.3.0 (previous candidate; R3 operator-reported directional pass recorded):** adds guarded configurable spin/English to the same probe as retained automatic aim and guarded R2 power. Side X and vertical Y are selected on a 10% grid inside the native unit disk. A lazily installed interposition redirects native `VisualEnglishControl updateEnglish:` and `setEnglish:` calls for the exact sampled control to the selected vector, then disarms on launch, cancel or inactivity; R3 makes no direct memory stores. GitHub Actions compiled the arm64 iOS dylib; the new host policy suite passed **118 checks**, alongside **102** aim and **166** power checks. Raw R2 logs cannot validate R3: their sampled English vector/animation/input-active fields were zero, and nonzero cue spin occurs from ordinary rolling. See the [v8.3 R3 guide](V8_3_SPIN_CONTROL_GUIDE.md) for the static basis, panel/log reference, artifact hashes, operator-reported R2 status and required device evidence. The unsigned IPA is prepared by the operator's usual signing path; this workspace did not sign or install it.
- **v8.2.0 (operator-reported all checks passed):** guarded configurable power plus retained automatic aim cooperation. The operator reported that all v8.2.0 checks passed; this is device feedback, not a workspace-instrumented measurement. The workspace separately holds raw v8.2.0 logs that verify one guarded R2 state transition in two trials (targets 45% and 90%), while the device pass for the full check list is operator-reported. See the [R2 guide](V8_CONFIGURABLE_POWER_GUIDE.md) and its retained raw-baseline notes.
- **v7.0.1 (latest candidate, device-validated in both modes):** automatic ghost-ball calculation for a chosen object ball and pocket. Compiles for arm64 iOS, **102 host solver checks passed**, unsigned IPA packaged, no binary changes since device validation. **Control (no write):** read live `TenByFiveNarrowTableProperties` geometry at `0x68`/`0x80`, solved four mode-7 trials with `status:"ok"`, tracked three manual launches within `0.0029°` of the unchanged baseline, issued **zero writes**. **Automatic:** three shots each issued exactly **one** heading write; pre-write readback equalled the baseline, post-write readback bit-exactly matched the requested heading, readback held through release and launch, and measured launches followed the calculated heading within **0.0022°** despite changing it by +55.895°, −43.445°, and −13.061°. One ball 5 → Top Right selection was safely refused as `cut_not_forward` with zero writes; retargeting ball 5 → Top Left succeeded. **Operator-reported outcome: all three successful automatic shots potted the selected ball.** The event log measures aim and launch direction, not pocketing; the pot report is observational and recorded separately, not an instrumented pot rate.
- **v7.0.0 (first device test, superseded):** installed and exercised in Control mode. The panel, arming, and power-edge trigger worked, but the live object was `TenByFiveNarrowTableProperties`; the regular-only build refused calculation and made no write. That safe refusal exposed the layout mismatch fixed in v7.0.1. That build's automatic mode was never validated.
- **v6.0.0 (prior stable baseline):** operator-chosen signed offset, raw-confirmed at +15°/−30° in mode 7; no automatic target/pocket calculation. The latest device-confirmed aim writes are the three v7.0.1 automatic writes above.

See the [v7 automatic aim guide](V7_AUTO_AIM_GUIDE.md) for v7.0.1 hashes, controls, failure reasons, remaining runtime assumptions, supplied device evidence, and rebuild commands.

## Original static-analysis status

**Status: compiled, not yet run on a device.** The offsets below come from the binary's
Objective-C metadata and arm64 disassembly. The runtime dumper compiled successfully in GitHub
Actions (run #3, commit `aa4a90b`), but has not yet been verified inside the running game.

### Two decrypted copies of 56.36.1 checked

| Source | `pool` bytes | SHA-256 of `pool` | Result |
|---|---:|---|---|
| eeveedecrypter archive | 82,954,064 | `f26e002233291b1405025866b634b7663f0a88834e25357665e36248cf644c90` | Used for the original static analysis and disassembly. GBox repack rejected (cause not established). |
| `8-ball-pool-v56.36.1-IPAOMTK.COM.ipa` | 81,211,568 | `da5a4e2388da30be0fff0074e3c97291b45a57ef1cec4696626e6c791478a195` | Decrypted (`cryptid=0`), arm64. Re-ran `objc_offsets.py`: all 8,869 class layouts are identical to the original report. All non-zerofill Mach-O sections are byte-identical; the file-size difference is in `__LINKEDIT`. Existing offsets and dylib remain applicable. |

## What the binary actually is

It is a native arm64 Objective-C++ / Cocos2d game, not Unity. There is no il2cpp metadata.
The useful game state is a mix of Objective-C objects (`GameManager`, `Table`, `Ball`,
`VisualCue`, ...) and plain C++ objects owned by them (`mVisualGuide`, `_ruleset`, ...).

## Files

| File | What it is |
|---|---|
| `objc_offsets.py` | Reproducible parser for the Mach-O chained-fixup ObjC metadata. |
| `offsets_all.json` | All 8,869 classes: instance size plus each ivar's name, offset, size, full type encoding. |
| `core_offsets.txt` | Readable layout of the 18 gameplay classes (the ones to read first). |
| `dylib/OffsetDump.mm` | Runtime dumper source. Reads the candidate live values; not yet exercised on a device. |
| `dylib/Makefile`, `dylib/EightBallOffsetDump.plist` | Theos build files / bundle filter. |

Re-run the parser:

```powershell
python objc_offsets.py "C:\path\to\pool" --json offsets_all.json --core core_offsets.txt
```

Offsets in the report are **instance-relative byte offsets**: add them to the object pointer.
They are not virtual addresses, and they are not file offsets.

## Getting the live objects

`GameManager` has a class method `+sharedGameManager` (also `+isGameManagerInitialized`,
`+releaseSharedGameManager`). No other lookup is needed.

```objc
id gm = ((id (*)(id, SEL))objc_msgSend)((id)objc_getClass("GameManager"),
                                        sel_registerName("sharedGameManager"));
```

The pointer fields below are non-owning reads; the owning objects keep them alive.

## Actionable offsets

### GameManager (instance size `0x9c8`)

| Offset | Type | Field |
|---|---|---|
| `+0x430` | `Table *` | `mTable` |
| `+0x470` | `double` (`MCNumber`) | `_aimAngleBackup` |
| `+0x500` | `VisualCue *` | `mVisualCue` |
| `+0x508` | `VisualCueWide *` | `mVisualCueWide` |
| `+0x510` | `VisualEnglishControl *` | `mVisualEnglishControl` |
| `+0x518` | `VisualCueBallControl *` | `mVisualCueBallControl` |
| `+0x558` | `PoolPlayer *` | `mPlayer` |
| `+0x560` | `PoolPlayer *` | `mOpponent` |
| `+0x568` | `uint32_t` | `_gameGeneration` |
| `+0x7b0` | `bool` | `mHideGuidelinesMode` |

### VisualCue (instance size `0x720`)

| Offset | Type | Field |
|---|---|---|
| `+0x3e0` | `Table *` | `mTable` |
| `+0x3e8` | `void *` (C++ `VisualGuide *`) | `mVisualGuide` |
| `+0x3f0` | `double` (`MCNumber.mValue`) | `mPower` |
| `+0x3ff` | `bool` | `mEnabled` |
| `+0x401` | `bool` | `_powerControlActive` |
| `+0x458` | `double` (`MCNumber`) | `mCurrentPowerOffset` |
| `+0x4b0` | `double` (`MCNumber`) | `mMaxAngleForPowerMode` |
| `+0x4b8` | `double` (`MCNumber`) | `mMaxCuePowerOffset` |
| `+0x4d8` | `double` (`MCNumber`) | `mAngleSpeedMultiplier` |
| `+0x688` | `double` (`MCNumber`) | `mCurrentAngleMultiplier` |
| `+0x690` | `bool` | `mHideGuidelinesMode` |
| `+0x718` | `MCDrawObject *` | `mDrawObject` |

`MCNumber` is a struct with one `double mValue` at offset 0, so the double lives directly at
the ivar offset.

**Aim angle.** It is not an ObjC ivar of `VisualCue`; it lives in the C++ `VisualGuide`:

```
VisualGuide *vg = *(VisualGuide **)((char *)visualCue + 0x3e8);
double angle   = *(double *)((char *)vg + 0x28);
```

Evidence from the arm64 code:

```
-[VisualCue aimAngle]            ; returns {MCNumber=d}
    ldr x0, [x0, x9]             ; x9 = [fast-ivar-offset slot 0x630] = 0x3e8 -> mVisualGuide
    b   0x1001ad204
  0x1001ad204: ldr d0, [x0, #0x28] ; str d0, [x8] (sret) ; ret

-[VisualCue setAimAngle:]        ; argument {MCNumber=d}
    ... ldr x0, [x0, mVisualGuide] ; ldr d0, [x2] ; str d0, [sp,#8]
    bl  0x1001ad210               ; stores the double at guide+0x28, then may animate
```

**Power.** `-[VisualCue power]` reads `[self + 0x3f0]`. `-[VisualCue setPower:]` clamps the input
to the range from constants at `0x104a88420`/`0x104a88428`, stores it at `+0x3f0`, then recomputes
`mCurrentPowerOffset` (`+0x458`) as `mPower * mMaxCuePowerOffset` (`+0x4b8`). A raw write to
`+0x3f0` bypasses that bookkeeping.

The other double at `VisualGuide+0x48` was observed but its role is not confirmed.

### Ball (instance size `0xbd`)

`Ball._physicsProperties` starts at `Ball+0x20` and is an 80-byte struct. Its field layout is
taken from the full Objective-C type encoding
`{BallPhysicsProperties="position"{?="x"{MCNumber="mValue"d}"y"{MCNumber="mValue"d}}"velocity"{...}...}`:

| Offset from Ball | Field |
|---|---|
| `+0x20` | `position.x` (double) |
| `+0x28` | `position.y` |
| `+0x30` | `velocity.x` |
| `+0x38` | `velocity.y` |
| `+0x40` | `radius` |
| `+0x48` | `spin.x` |
| `+0x50` | `spin.y` |
| `+0x58` | `spin.z` |
| `+0x60` | `mass` |
| `+0x68` | `volume` |
| `+0xa8` | `classification` (int) |
| `+0xac` | `state` (int) |
| `+0xb0` | `number` (uint32_t) |

### Table (instance size `0x7c0`)

| Offset | Type | Field |
|---|---|---|
| `+0x408` | 64-byte struct | `_frictionProperties` |
| `+0x478` | `void *` | `_ruleset` (C++ object) |
| `+0x498` | `NSArray *` | `mBalls` (array of `Ball *`) |
| `+0x4a0` | `NSMutableArray *` | `mBallsPotted` |
| `+0x4d8` | `TableCollisionEvent *` | `mBallBallCollisionEvent` |
| `+0x4e0` | `TableCollisionEvent *` | `mBallCushionCollisionEvent` |
| `+0x4e8` | 232-byte struct | `_shotResults` |
| `+0x5d0` | 32-byte `MCRect` | `mTableCollisionBounds` |
| `+0x5f0` | 32-byte `MCRect` | `mReSpotBounds` |
| `+0x618` | 16-byte `CGPoint` | `mVisualTableOrigin` |
| `+0x7b8` | `double` (`MCNumber`) | `_combinedBallRadiusSquared` |

`MCRect` = `{ origin { x: MCNumber, y: MCNumber }, size { width: MCNumber, height: MCNumber } }`.
`_frictionProperties` begins with seven `MCNumber` doubles (sliding, rolling, spinning, etc.)
and ends with a `Table *` at `Table+0x440`.

### Other dumped classes

`core_offsets.txt` has the full lists for `VisualCueWide`, `VisualCueBallControl`,
`VisualEnglishControl`, `BallManager`, `PoolPlayer`, `LocalPoolPlayer`, `RemotePoolPlayer`,
`GameControls`, `TablePocket`, `TableBallEvent`, `TableCollisionEvent`, `AimEvent`,
`AimModeDelayedInputAction`, and `GameHUD`.

A few that matter:

- `VisualCueWide`: one ivar, `_visualGuide` at `+0x3f0` (another C++ guide pointer).
- `VisualEnglishControl`: `mEnglish` (two doubles) at `+0x3f8`; `mSpinLevel` at `+0x468`.
- `BallManager`: `_balls` (`NSMutableDictionary`) at `+0x8`.
- `TableBallEvent`: `mBall` at `+0x10`, `mValue` at `+0x18`.
- `TableCollisionEvent`: `_collisions` (`vector<shared_ptr<Collision>>`) at `+0x10`.

## What is not solved

- **Guideline length.** The guideline shader uniform is `u_guidelineLength`. Its value is computed
  inside the C++ guide's draw path at `0x1001aed38` from geometry and several scale/time inputs,
  then uploaded with `bl 0x10178eb24`. It is not a plain ivar on `VisualCue`. A "long guideline"
  hack needs more work there (hook/patch the computed float or the C++ routine).
- **Shot path.** We confirmed the values the UI reads/writes (`aimAngle`, `power`, ball physics).
  We did not trace whether a raw write to `VisualGuide+0x28` or `Ball+0x20` survives into the
  actual shot simulation and network send.
- **On-device loading.** No dylib was built or tested. Stock iOS will not load an injected,
  unsigned dylib into an App Store app; that requires a working re-sign/injection path for the
  device. This workspace has no macOS SDK, clang, or Theos.
- Earlier claims of `OffsetDump.c`, `offset_config.txt`, or `build.sh` existing were wrong; they
  are not in this workspace. The files listed above are the real output.

## Runtime dumper

`dylib/OffsetDump.mm` is a Theos tweak source. At process start it writes
`8bp_static_offsets.txt` (layouts read from the device runtime) and every second overwrites
`8bp_live.txt` with a snapshot: GameManager pointers, `mPower`, the C++ aim angle, and every
ball's physics fields. Output goes to `<sandbox>/Documents/8bp_dump/` and
`<sandbox>/tmp/8bp_dump/`; paths are also logged under `[8bp-dump]`.

Build on a Mac with Theos: `cd dylib && make`. The source has not been compiled anywhere.
