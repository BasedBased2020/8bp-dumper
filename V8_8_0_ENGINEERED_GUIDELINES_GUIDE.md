# v8.8.0 Engineered Guidelines — persistent pre-shot paths, larger markers, pocket legality rings

v8.8.0 changes the existing read-only Aim-panel section `ENGINEERED GUIDELINES - READ ONLY`. It adds no switch. The one default-off control is still labelled exactly `Engineered Guidelines` (accessibility identifier `engineeredGuidelines.toggle`); the old `EightBallR4SetPredictionEnabled` spelling still calls the same setter. There are no game-memory writes, shot executions or input automation in this work.

## Identity

- Version: `8.8.0`
- Product: `EightBallDynamicProbe-v8.8.0-EngineeredGuidelines`
- Event schema: `11` (additive JSON fields only)
- Prior release: v8.7.0 at `78a8fab50d7f02da31fec36d7786514e97de12c6`, documented in the [v8.7.0 guide](V8_7_0_ENGINEERED_GUIDELINES_GUIDE.md).
- v8.7.0 was not installed or rendered on a device here. The supplied v8.7 screenshot is visual evidence of that earlier overlay somewhere; this v8.8.0 source/build has not been installed, rendered or timed on a device.

## 1. Endpoint circles are larger; identity styling is unchanged

The radii are UIKit points in the overlay's coordinate space. Filled and outline styling still comes from ball identity, never ownership: cue and solids 1–8 are filled discs, stripes 9–15 are outline-only rings, and both use the same colour as that ball's path.

| Marker | v8.7.0 | v8.8.0 | Change |
|---|---:|---:|---|
| Filled disc radius | 3.1 pt | **6.2 pt** | 2× radius, 4× area |
| Stripe outline radius | 4.2 pt | **7.4 pt** | about 1.76× radius |
| Stripe outline stroke | 1.9 pt | **2.6 pt** | about 1.37× thickness |

The same larger marker is used for the pinned pre-shot endpoints and the live motion-forecast endpoints. Resting balls keep their endpoint circles. The named constants in `dylib/EngineeredGuidelines.h` feed drawing and session metadata, so the advertised measurements and renderer cannot drift apart.

## 2. Pre-shot paths are pinned until a valid newer forecast replaces them

The v8.7.0 working forecast was also the displayed forecast: release, motion, an ineligible sample or a rejected rollout cleared it. v8.8.0 separates them.

- `gR4GuidelinesCandidate` is scratch space for a new deterministic rollout.
- `gR4Guidelines` is the displayed **pin**: the last valid rollout and its rule annotations.
- A valid candidate is annotated with the current shooter's ownership, then committed atomically with `CommitValidGuidelineForecast`. Only `valid == true` candidates can replace the pin; invalid candidates leave every pinned byte unchanged.
- Release, observed motion, opponent turn, mode/settling changes and analyzer HOLD samples reset only the aiming eligibility/cadence. They do not clear `gR4Guidelines`. Returning to settled aiming refreshes immediately.
- Turning `Engineered Guidelines` off, configuring a new session or resetting runtime state explicitly clears both structures. There is no separate pin control.
- A pin exists only after the first valid settled-aiming rollout. Enabling the switch for the first time during a shot does not invent a forecast for that shot; the first pin appears at the next eligible aiming sample and then follows the retention rules above.

Drawing follows the same split. In a valid snapshot the overlay still paints recent observed trails and, only while balls are moving, the live motion forecast. Independently, whenever enabled and a pin exists, it paints the pinned pre-shot trajectories, their terminal markers and their pocket rings. The pinned block is not gated by `snapshotValid`, `geometryValid`, moving count, settled state, player turn or aiming state. It needs a usable surface projection to map points to the screen; if the projection is invalid, no strokes can be placed that sample and the pin is retained for the next valid projection.

Consequences during normal play after the first valid rollout:

| State | Pinned pre-shot paths, markers and rings | Live overlays |
|---|---|---|
| Settled aiming, local player | Refreshed at the existing 10 Hz cadence; valid rollout replaces pin | Observed trails only if present; no live motion forecast at rest |
| Release / cue and balls moving | Last shot prediction stays visible and unchanged | Recent observed trails and the live motion forecast join it |
| First settled sample / opponent's turn before aiming | Last local shot prediction remains | None while at rest |
| Opponent aiming | Valid opponent-shot rollout refreshes the pin using the opponent as shooter | None while at rest |
| Invalid snapshot, geometry warning, outside-ball hold | Pin retained; no new rollout accepted | Live trails/forecast are not painted from invalid data |
| Projection cannot map to the screen | Data retained; drawing suppressed until projection is valid again | Same |
| Switch off / new session | Cleared | Cleared |

Observed trails and the live motion forecast remain live, motion-only measurements. They are not historical animations replayed at rest. The static Engineered Guidelines prediction is the pinned block, and live motion output never erases it.

`r4_summary` now advertises `guidelinesPersistentAcrossReleaseAndTurnChange:true`, `guidelinesPinnedFromSampleNo`, rule fields and per-pocket verdicts. `r4_guidelines_summary` with `summaryKind:"preshot_onset"` is emitted when a valid rollout becomes available for an aiming episode. Session metadata advertises the larger radii, the persistence policy and the pocket-zone policy. Paths still omit point arrays from JSONL.

## 3. Pocket rings report predicted legality for the shooter

The deterministic rollout labels a ball `pocket_candidate` only when its captured position enters the existing predicted pocket-capture radius. That is geometric model output, not a confirmed pot, a probability or a guarantee. `AnnotateGuidelinePocketZones` classifies those candidates after a valid rollout; it never changes a trajectory or game state.

| Predicted ball | Open table (shooter group unassigned) | Shooter owns solids | Shooter owns stripes |
|---|---|---|---|
| Cue ball 0 in a pocket | red: scratch | red: scratch | red: scratch |
| Shooter's solids 1–7 | green | green | red |
| Shooter's stripes 9–15 | green | red | green |
| Opponent's balls | green if coloured | red | red |
| Eight, while any of shooter's seven group balls remains on table | red | red | red |
| Eight, after all seven of shooter's group balls are off table at rollout start | red | **green** | **green** |

Open-table policy treats all coloured object balls as legal because either group can be claimed; the eight is not legal there. Once a group is assigned, only that group's object balls are legal. The eight becomes legally targetable once that group has been cleared. Annotation deliberately does not promote the eight mid-rollout after predicting the last group ball's clearance; it reports legality using the table at rollout start. These are deterministic prediction rules for the overlay, not an implementation of the game's foul or turn engine.

### Which player is the shooter?

The overlay reads the values already sampled in `ProbeGame`:

- `hasEnteredPlayerTurn != 0` selects `playerClassificationBackup`.
- `hasEnteredPlayerTurn == 0` selects `opponentClassificationBackup`.
- Only sampled classification `1` maps to solids and `2` to stripes. Zero and every other value map to open/unassigned; the overlay does not guess a private group.

This is shooter-relative guidance. On the opponent's turn an actually updating valid rollout is their predicted shot, so "legal" refers to the opponent's assigned group; green/red can therefore swap relative to the local player's view. Between refreshes the previous pin keeps the colours it was committed with.

**Ownership evidence limit.** The rule engine is host-tested for both assigned groups, but the live ownership source is not device-proven after an assignment. All three supplied captures report player classification `0`, opponent classification `0` and rule state `0` throughout, including ordinary mode-7 play after pots; they exercise the open-table branch only. Mapping sampled value `1` to solids and `2` to stripes is inferred from the vocabulary of the already decoded ball classification field, not from an observed assigned player/opponent backup in a live capture. If the game leaves those backup fields at zero after an assignment, the overlay deliberately treats the table as unassigned rather than guessing; a new device trace covering an actual solids/stripes assignment is needed to confirm the nonzero source and see the assigned-group colours on screen.

### Drawing

The rings are centred at the sampled pocket centres projected through the same calibrated overlay conversion as the paths.

| Predicted verdict at that pocket | Painted ring |
|---|---|
| Legal only | bright green `0x35f27f`, radius 20.5 pt, stroke 3.4 pt |
| Illegal only | bright red `0xff3b4e`, radius 22.0 pt, stroke 3.4 pt |
| Both legal and illegal candidates predicted into the same pocket | inner green ring radius 16.5 pt plus outer red warning ring radius 22.0 pt |
| No pocket candidate or unresolved/time-limited path | no ring |

A dark under-stroke behind each coloured stroke keeps it legible on rails and cloth. Pocket rings are part of the pin and persist with the paths. A ball's endpoint marker colour/style is still its identity colour; red/green legality is expressed by the ring around the pocket, not by recolouring the ball or its path. Multiple candidates at one pocket collapse to one or two rings and the candidate counts still count each predicted ball.

## Verification

Local Windows host verification used `g++ -std=c++11 -Wall -Wextra -Werror`, adding `-O2` for trajectory prediction, surface and Engineered Guidelines as the workflow does. CI used `xcrun --sdk macosx clang++ -std=c++11 -Wall -Wextra -Werror` with the same optimisation split. All seven strict suites passed in both places on the edited source: aim `102`, power `166`, spin `118`, table analysis `556`, trajectory prediction `2581`, surface `159`, Engineered Guidelines **`647`**. Total **4,329 checks, zero failures**. The new Engineered Guidelines total is 191 checks above v8.7.0's 456.

The added checks cover enlarged marker/ring constants, identity marker styling unchanged, classification vocabulary and fail-closed unknown values, solids-versus-stripes flips on the same rollout, open-table policy, eight-ball early/late legality, cue scratch, one pocket with both verdicts, multiple candidates, non-candidate outcomes, invalid pocket indices, idempotence, invalid geometry/output clearing annotations, and byte-exact pin behaviour: a valid first commit, rejected/released aiming not overwriting it, invalid-pointer refusal, valid later replacement and explicit clear. One end-to-end case predicts a real deterministic cue-ball scratch into a pocket and confirms the raw rollout has no verdict before annotation and a red-only illegal verdict after it.

These are host checks of the pure logic and constants. The Objective-C++ renderer and sampled ownership fields require the macOS build and a real device run; a host test is not visual or device proof.

## CI build and unsigned package

- Source head: `f1b70d20d6f8504082b6fd1d8a82a24bf58f0eb6`.
- Successful workflow: [run 52309852205](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52309852205), job `161777432761`, workflow `build-dylib.yml`. Xcode `16.4 (16F6)`, iPhoneOS SDK `18.5`, dylib minimum iOS `15.0`.
- All seven host suites passed under macOS `clang++` with the totals above. The arm64 Objective-C++ compile and ad-hoc CI code-sign completed, so the renderer and telemetry additions are compiler-checked on the target toolchain; this does not execute them on a device.
- Artifact `EightBallDynamicProbeV8_8_0_EngineeredGuidelines`, id `18055823296`: ZIP **140,447 bytes**, SHA-256 `6f8d7339d1bb179a25d78e543e14c9514426e9d74b2f6332b35396be5dc0ada7`. API artifact digest matched the downloaded ZIP.
- CI-built `EightBallOffsetDump.dylib`: **414,464 bytes**, SHA-256 `39d0141249d970f46cd4878286e8f82cd7ce4274e3bef0116187ce9acc804464`. It is Mach-O 64-bit arm64 (`MH_DYLIB`) and contains `8.8.0`, the v8.8.0 product identity, the new summary keys, `legal_and_illegal` and `preshot_onset`.
- The artifact also contains the CI-built clean `libloader` (51,440 bytes, SHA-256 `94fe8ead493c7615df16c3c5ea7160ef9b715e434a43382414e5c6779ba38940`). As in prior packaging it is retained as build evidence and is **not** embedded; the original loader in the pinned unsigned base is preserved.

Unsigned package built from the verified v8.5.0 packaging base (100,433,273 bytes, SHA-256 `4ffcb10e02da86e2be00e6c32f5971fdf1e344c2919f0f207bfbb8a3256f4d52`), replacing only `Payload/pool.app/Frameworks/EightBallOffsetDump.dylib` with the exact CI dylib above:

- **IPA:** 100,445,552 bytes. SHA-256 `1ec859b04ff39ff22dfd64a0d43bf324f4c7aa4fa64636bbe70f36fe5d5a7029`.
- **Archive integrity:** CRC test passed; all 3,542 entries were read back. 3,541 entries are byte-for-byte identical to the base and only the embedded overlay changed. Its CRC, uncompressed size and compressed size changed; non-content ZIP metadata was preserved. The embedded dylib was read back at 414,464 bytes with SHA-256 `39d0141249d970f46cd4878286e8f82cd7ce4274e3bef0116187ce9acc804464`.
- The package is unsigned. No signing, installation or launch was performed here. The prior v8.7.0 unsigned IPA is unchanged.

### What still needs a device check

v8.8.0 has not been installed or run on a device. The new marker radii, persistent rendering, red/green ring placement and actual assigned-group ownership mapping are not yet visually verified; frame cost is not measured. The strongest previous device evidence remains v8.6.3 R4F, with v8.7.0 only CI-built and its screenshot supplied separately. The most useful next capture is an assigned-group game showing `guidelinesShooterGroup`, `guidelinesPocketZones`, the shooter classification raw values and a screenshot of both a green and red predicted pocket during and after a shot.
