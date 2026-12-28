# v8.6.3 R4F - visible-ball calibration for R4 trajectories (candidate)

v8.6.3 corrects where the R4 strokes are drawn. The v8.6.2 device evidence
showed that the projection was finite and non-singular but still compressed
away from the rendered balls. This revision leaves the sampled physics,
forecast model, colours, and stroke geometry unchanged and replaces none of
that data with a hand-drawn rendering. It adds a display-only inverse of the
measured render bias.

This is an **unsigned, CI-built candidate**. It has not been installed or
checked on a device in this revision.

Version: `8.6.3`

Product: `EightBallDynamicProbe-v8.6.3-R4FVisibleBallCalibration`

Event schema: `10` (unchanged)

## What the supplied devices established

The supplied v8.6.0 screenshot showed all sixteen identity strokes drawing,
but the strokes were compressed and shifted toward the upper left. Thirteen
short trails in that screenshot gave, in original native screenshot pixels:

```text
rendered_x = 0.776651 * visible_ball_x + 5.709
rendered_y = 0.777078 * visible_ball_y + 97.120
```

The fit RMS was 2.67 pixels in X and 5.53 pixels in Y. Here `rendered` is the
position of our drawn trail and `visible_ball` is the position of the ball art
in the same screenshot. The fit concerns the display transform only.

The supplied v8.6.2 event log and screenshot then showed that the UIKit
surface lookup ran but did not remove the bias. Its `r4_projection_changed`
at sequence 7 reported:

```text
xx =  1.7007764490639374    xy = 0    tx = 363.7073180035847
yx = 0                      yy = -1.7007916148115783    ty = 215.21950572874488
```

Those are overlay points on the installed 932x430-point overlay, on a 3x
screen. In native pixels the reported mapping is therefore:

```text
reported_native_x = 5.102329 * raw_x + 1091.121954
reported_native_y = -5.102375 * raw_y + 645.658517
```

The dark-eight capsule in the supplied v8.6.2 motion screenshot was about
375 native pixels left of the rendered black-eight silhouette: observed
capsule centroid approximately `(1341.2, 487.5)`, visible silhouette centre
approximately `(1716, 502.5)`. That is far too large to be ordinary one-frame
motion lag. Applying the earlier
measured inverse to the capsule gives approximately `(1719.55, 502.37)`,
within about 3.55 pixels in X and 0.13 pixels in Y of the observed silhouette.
That cross-check is why the same inverse is applied in v8.6.3.

## The correction

Let `P = (p.x, p.y)` be the overlay-point result of the existing live
Cocos/UIKit conversion. The measured native reported coordinates are
`(3*p.x, 3*p.y)`. Inverting the measured relation gives the calibrated overlay
coordinate used for drawing:

```text
calibrated_x = (p.x - 5.709 / 3) / 0.776651
calibrated_y = (p.y - 97.120 / 3) / 0.777078
```

For the v8.6.2 coefficients above, the affine actually consumed by the
renderer is:

| Coefficient | Calibrated overlay points |
|---|---:|
| `xx` | `2.1898850951893932` |
| `xy` | `0` |
| `tx` | `465.85186654441274` |
| `yx` | `0` |
| `yy` | `-2.1887012819968887` |
| `ty` | `235.29963838303432` |

The correction independently rescales each output axis and removes its
translation offset. It preserves any rotation or shear already in the
reported affine. It is applied after `SurfaceProjectionBuilder` has accepted
the converted three-sample affine. The calibrated result also has to be
finite and non-degenerate; otherwise R4 fails closed as before. The inverse
and its constants live in [`dylib/TrajectorySurface.h`](dylib/TrajectorySurface.h),
not in the model or sampling code.

As a sanity check, not as ground truth, raw table extents `x=-127..127`,
`y=-63.5..63.5` now map to approximately `x=563.2..2231.9`,
`y=289.0..1122.8` native pixels. The old reported affine put them at
`x=443.1..1739.1`, ending on the wooden rail and well short of the right
edge of the cloth. The calibrated extents span the visible playfield in the
supplied landscape frame.

## What is drawn

The identity palette and stroke rules are unchanged from
[the v8.6 guide](V8_6_ON_TABLE_TRAJECTORY_GUIDE.md). Cue `0` is warm-white
solid; solids `1`-`7` use their identity colours solid; eight `8` is
`#121820` solid; stripes `9`-`15` use the corresponding solid colour dashed.
All strokes remain opaque, 2.5 points wide, with round caps and joins. The
observed trail and opt-in forecast each map every path point through the same
calibrated projection. There is no post-calibration stroke rewrite and no
change to which observed or forecast points are drawn.

R4 remains read-only and opt-in. On-table observed trails, the separate
default-off experimental forecast, power, spin/English, and aim controls are
unchanged. No shot is executed here.

## Projection diagnostics

`r4_projection_changed` keeps schema 10 and its existing six coefficient keys
`xx`, `xy`, `tx`, `yx`, `yy`, `ty`. In v8.6.3 those six values are the
**post-calibration values actually used by the renderer**.

When the event is valid it also reports:

- `convertedXx`, `convertedXy`, `convertedTx`, `convertedYx`, `convertedYy`,
  `convertedTy`: the pre-calibration Cocos/UIKit affine.
- `displayCalibration`: `captured_v86_visible_ball_trails_inverse_applied`.
- `displayCalibrationReportedXPerVisibleX` = `0.776651`,
  `displayCalibrationReportedXOffsetPixels` = `5.709`,
  `displayCalibrationReportedYPerVisibleY` = `0.777078`,
  `displayCalibrationReportedYOffsetPixels` = `97.120`.
- `displayCalibrationScreenshotPixelsPerOverlayPoint` = `3.0`.
- `displayCalibrationFitResidualRmsXPixels` = `2.67`,
  `displayCalibrationFitResidualRmsYPixels` = `5.53`.
- `displayCoordinates` explains that the six established coefficient keys
  are calibrated values.

`valid:true` still means only that the final affine is finite and
non-degenerate. It is not a semantic or ground-truth alignment certificate.

## Verification

All six strict host suites passed locally with C++11, `-Wall -Wextra -Werror`
(`-O2` on the forecast and surface suites):

| Suite | Checks |
|---|---:|
| Pure ghost-ball solver | 102 |
| R2 guarded power | 166 |
| R3 guarded spin/English | 118 |
| R4 read-only table analysis | 556 |
| R4B experimental forecast | 2,581 |
| R4C stroke identity and projection | 159 |
| **Total** | **3,682** |

The R4C suite grew from 116 to 159 checks. It now covers the supplied v8.6.2
coefficients, the inverse's calibrated coefficients, the black-eight
cross-check, raw-extent plausibility, exact recovery of an arbitrary visible
point from a synthetic biased affine, retention of shear, and fail-closed
numeric handling. No test is a substitute for a rendered device frame.

GitHub Actions run
[52300744450](https://github.com/BasedBased2020/8bp-dumper/actions/runs/52300744450)
repeated the same six suites and compiled the arm64 iOS dylib on code head
`4cc84c691cc5bfc00e7c740d9c5b3dd960b5473f`. The runner reported Xcode 16.4
(16F6), iPhoneOS SDK 18.5, and a minimum iOS target of 15.0. The workflow
conclusion is `success`; the build contains the v8.6.3 product identity and
the new calibration diagnostics, and does not contain the v8.6.2 identity.

### CI artifact

- Artifact: `EightBallDynamicProbeV8_6_3_R4F`, ID `18051962163`.
- Downloaded artifact ZIP: 129,567 bytes, SHA-256
  `263fc1abe86516e6a97909d71c2d99d4ce0232fc7cc0683daffc3deaf4247e18`.
- Extracted `EightBallOffsetDump.dylib`: 397,504 bytes, SHA-256
  `cd6f57a0a409a3a3070ae1b36d955a00848ffdd0c2fa6a0137caa99a926e308c`.
- CI-built clean `libloader`: 51,440 bytes, SHA-256
  `94fe8ead493c7615df16c3c5ea7160ef9b715e434a43382414e5c6779ba38940`.
- Build evidence is in `8bp_build/artifact_v8_6_3_r4f/`.

### Unsigned IPA

The v8.6.3 dylib was placed into the verified unsigned v8.5.0 packaging base
by `8bp_build/r4_research/package_v863_unsigned.py`. The source loader and all
other entries were preserved; the CI-built clean loader is evidence only and
was not embedded, matching the prior packaging policy.

`C:\Users\User\Documents\deepseek-harness\Clean Work\8bp_build\patched\8BallPool_56.36.1_DynamicProbeV8_6_3_R4FVisibleBallCalibration_UNSIGNED.ipa`

- Size: 100,435,150 bytes.
- SHA-256: `17d62d4d3528fa17e0bf575435244b34acea936e5f73550aaab9e9f1562501c2`.
- ZIP CRC test: clean; all 3,542 entries read back.
- Exactly one entry differs from the source: the embedded
  `Payload/pool.app/Frameworks/EightBallOffsetDump.dylib`.
- Read back embedded dylib: 397,504 bytes, SHA-256
  `cd6f57a0a409a3a3070ae1b36d955a00848ffdd0c2fa6a0137caa99a926e308c`,
  byte-identical to the extracted CI artifact.
- Package manifest:
  `8bp_build/artifact_v8_6_3_r4f/package_manifest.json`.

The IPA is unsigned and was not installed by this work. Archive validation
proves build and packaging integrity only.

## Scope and validation still required

The calibration constants are an empirical fit for the captured 56.36.1
landscape render path on the supplied 3x screen. They are not a universal
table projection. A different device resolution, orientation, viewport,
camera/table zoom, or game render layout needs a fresh rendered-ball fit;
`valid:true` alone will not detect that the fitted layout changed. The v8.6.3
binary was compiled and its pure calibration math tested, but **v8.6.3 has
not been run on a device or game frame**.

The next check is a signed install of this candidate, then a screenshot while
balls are moving with the observed trails enabled and the matching
`r4_projection_changed` event. The diagnostic should show the old converted
coefficients plus the calibrated coefficients in the six standard keys, and
the strokes should sit on the ball centres and follow them around cushions.
The forecast's physics remains experimental and was not fitted here. The
historical v8.6.2 artifact remains unchanged and still has the measured
misalignment.
