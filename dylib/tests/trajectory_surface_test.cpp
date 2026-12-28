#include "TrajectorySurface.h"

#include <cmath>
#include <cstdio>
#include <limits>

using namespace eightball_r4;

static int gChecks = 0;
static int gFailures = 0;

#define CHECK(condition)                                                        \
    do {                                                                        \
        ++gChecks;                                                              \
        if (!(condition)) {                                                     \
            ++gFailures;                                                        \
            std::printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #condition);    \
        }                                                                       \
    } while (0)

static bool Near(double a, double b) {
    return std::fabs(a - b) <= 1.0e-10;
}

static bool SamePoint(SurfacePoint p, double x, double y) {
    return Near(p.x, x) && Near(p.y, y);
}

static void TestIdentityStrokes() {
    const uint32_t base[8] = {
        0xf4f4ec, 0xf2c94c, 0x3478e5, 0xe5484d, 0x9652d1, 0xf08b32, 0x2fa35b, 0x9a3344,
    };
    SurfaceStroke s;
    s.rgb = 0xffffffffu;
    s.kind = kSurfaceLineDashed;
    CHECK(SurfaceStrokeForBall(0, &s));
    CHECK(s.rgb == 0xf4f4ec);
    CHECK(s.kind == kSurfaceLineSolid);

    for (int n = 1; n <= 7; n++) {
        s.rgb = 0;
        s.kind = kSurfaceLineNone;
        CHECK(SurfaceStrokeForBall(n, &s));
        CHECK(s.rgb == base[n]);
        CHECK(s.kind == kSurfaceLineSolid);
    }

    s.rgb = 0xffffffffu;
    s.kind = kSurfaceLineDashed;
    CHECK(SurfaceStrokeForBall(8, &s));
    CHECK(s.rgb == 0x121820);
    CHECK(s.kind == kSurfaceLineSolid);

    for (int n = 9; n <= 15; n++) {
        s.rgb = 0;
        s.kind = kSurfaceLineNone;
        CHECK(SurfaceStrokeForBall(n, &s));
        CHECK(s.rgb == base[n - 8]);
        CHECK(s.kind == kSurfaceLineDashed);
        SurfaceStroke solid;
        CHECK(SurfaceStrokeForBall(n - 8, &solid));
        CHECK(s.rgb == solid.rgb);
        CHECK(s.kind != solid.kind);
    }

    const int invalidNumbers[] = {-100, -1, 16, 17, 255, 0x7fffffff};
    for (int i = 0; i < 6; i++) {
        s.rgb = 0x123456;
        s.kind = kSurfaceLineDashed;
        CHECK(!SurfaceStrokeForBall(invalidNumbers[i], &s));
        CHECK(s.rgb == 0);
        CHECK(s.kind == kSurfaceLineNone);
    }
    CHECK(!SurfaceStrokeForBall(1, nullptr));
}

static void TestProjection() {
    SurfaceProjection p;
    SurfacePoint q;
    // Physics +Y up; UIKit points down. A 0.5 by 0.25 scale offset like a
    // portrait table placed below the HUD.
    CHECK(SurfaceProjectionBuilder::FromWindowSamples(
        {40.0, 500.0}, {40.5, 500.0}, {40.0, 499.75}, &p));
    CHECK(p.valid);
    CHECK(p.Map(0.0, 0.0, &q) && SamePoint(q, 40.0, 500.0));
    CHECK(p.Map(200.0, 400.0, &q) && SamePoint(q, 140.0, 400.0));
    CHECK(p.Map(-100.0, -50.0, &q) && SamePoint(q, -10.0, 512.5));

    // Parent rotation/shear survives composition, and mapped differences are
    // linear in physics-space displacement.
    CHECK(SurfaceProjectionBuilder::FromWindowSamples(
        {100.0, 300.0}, {101.25, 298.0}, {98.75, 301.5}, &p));
    CHECK(p.Map(10.0, 20.0, &q));
    SurfacePoint a;
    SurfacePoint b;
    SurfacePoint c;
    CHECK(p.Map(0.0, 0.0, &a) && SamePoint(a, 100.0, 300.0));
    CHECK(p.Map(10.0, 0.0, &b));
    CHECK(p.Map(0.0, 20.0, &c));
    CHECK(Near(q.x, a.x + (b.x - a.x) + (c.x - a.x)));
    CHECK(Near(q.y, a.y + (b.y - a.y) + (c.y - a.y)));
    // Combined scale and orientation are not lost by the basis samples.
    CHECK(Near(p.xx, 1.25) && Near(p.yx, -2.0));
    CHECK(Near(p.xy, -1.25) && Near(p.yy, 1.5));
    CHECK(p.Map(40.0, 0.0, &q) && Near(q.x, 150.0) && Near(q.y, 220.0));

    SurfaceProjection before = p;
    CHECK(!SurfaceProjectionBuilder::FromWindowSamples(
        {1.0, 2.0}, {1.0, 2.0}, {3.0, 4.0}, &p));
    // Failure leaves the previous value untouched, so callers must replace
    // their state only on a successful return.
    CHECK(p.valid);
    CHECK(p.xx == before.xx && p.yy == before.yy);
    CHECK(!SurfaceProjectionBuilder::FromWindowSamples(
        {1.0, 2.0}, {3.0, 4.0}, {5.0, 6.0}, &p));

    const double nan = std::numeric_limits<double>::quiet_NaN();
    const double inf = std::numeric_limits<double>::infinity();
    CHECK(!SurfaceProjectionBuilder::FromWindowSamples({nan, 0.0}, {1.0, 0.0}, {0.0, 1.0}, &p));
    CHECK(!SurfaceProjectionBuilder::FromWindowSamples({0.0, 0.0}, {inf, 0.0}, {0.0, 1.0}, &p));
    CHECK(!SurfaceProjectionBuilder::FromWindowSamples({0.0, 0.0}, {1.0, 0.0}, {0.0, 1.0}, nullptr));

    SurfaceProjection invalid;
    invalid.valid = false;
    invalid.xx = invalid.xy = invalid.tx = invalid.yx = invalid.yy = invalid.ty = 0.0;
    CHECK(!invalid.Map(0.0, 0.0, &q));
    CHECK(invalid.Map(0.0, 0.0, &q) == false);
    CHECK(SurfaceProjectionBuilder::FromWindowSamples({0.0, 0.0}, {1.0, 0.0}, {0.0, 1.0}, &p));
    CHECK(!p.Map(nan, 0.0, &q));
    CHECK(!p.Map(0.0, inf, &q));
    CHECK(!p.Map(0.0, 0.0, nullptr));
}

static bool Close(double a, double b, double tolerance) {
    return std::fabs(a - b) <= tolerance;
}

static void TestCapturedRenderCalibration() {
    const CapturedRenderCalibration calibration = CapturedV862RenderCalibration();
    CHECK(calibration.reportedXPerVisibleX == 0.776651);
    CHECK(calibration.reportedXOffsetPixels == 5.709);
    CHECK(calibration.reportedYPerVisibleY == 0.777078);
    CHECK(calibration.reportedYOffsetPixels == 97.120);
    CHECK(calibration.screenshotPixelsPerOverlayPoint == 3.0);

    // Exact coefficients from the successful r4_projection_changed event in
    // the supplied v8.6.2 log. They were finite and non-singular, but placed
    // the unique eight capsule about 375 original screenshot pixels left of
    // the visible black ball. Calibration corrects that display-space bias.
    SurfaceProjection reported = {
        true,
        1.7007764490639374, 0.0, 363.7073180035847,
        0.0, -1.7007916148115783, 215.21950572874488,
    };
    SurfaceProjection calibrated = {};
    CHECK(CalibrateCapturedRenderProjection(reported, calibration, &calibrated));
    CHECK(calibrated.valid);
    CHECK(Close(calibrated.xx, 2.1898850951893932, 1.0e-9));
    CHECK(Close(calibrated.xy, 0.0, 1.0e-9));
    CHECK(Close(calibrated.tx, 465.85186654441274, 1.0e-9));
    CHECK(Close(calibrated.yx, 0.0, 1.0e-9));
    CHECK(Close(calibrated.yy, -2.1887012819968887, 1.0e-9));
    CHECK(Close(calibrated.ty, 235.29963838303432, 1.0e-9));
    CHECK(CalibrateCapturedRenderProjection(reported, calibration, &calibrated));

    // The inferred physics position of the eight in the supplied v8.6.2
    // screenshot maps to (573.18, 167.46) overlay points. In original
    // screenshot pixels that is (1719.55, 502.37), against the observed black
    // silhouette centre of approximately (1716, 502.5): 3.55 px in X and
    // 0.13 px in Y. These are the captured 13-trail fit residuals, not a new
    // device run or a claim of per-frame ground truth.
    SurfacePoint eight = {0.0, 0.0};
    CHECK(calibrated.Map(49.01252525513318, 30.99704000750580, &eight));
    CHECK(Close(3.0 * eight.x, 1719.55, 0.01));
    CHECK(Close(3.0 * eight.y, 502.37, 0.01));
    CHECK(Close(3.0 * eight.x - 1716.0, 3.55, 0.01));
    CHECK(Close(3.0 * eight.y - 502.5, -0.13, 0.01));

    // Plausibility against the cloth, not an independent ground-truth check.
    // Raw table extents map across the visible playfield rather than ending
    // at x=1739 native pixels, on the wooden rail and short of the right side.
    SurfacePoint topRight = {0.0, 0.0};
    SurfacePoint bottomLeft = {0.0, 0.0};
    CHECK(calibrated.Map(127.0, 63.5, &topRight));
    CHECK(calibrated.Map(-127.0, -63.5, &bottomLeft));
    CHECK(Close(3.0 * topRight.x, 2231.90, 0.01));
    CHECK(Close(3.0 * topRight.y, 288.95, 0.01));
    CHECK(Close(3.0 * bottomLeft.x, 563.21, 0.01));
    CHECK(Close(3.0 * bottomLeft.y, 1122.85, 0.01));

    // Inverting the measured relation recovers the reported point when the
    // input is that relation applied to an arbitrary visible coordinate.
    SurfaceProjection biased = {
        true,
        calibration.reportedXPerVisibleX, 0.0,
        calibration.reportedXOffsetPixels / calibration.screenshotPixelsPerOverlayPoint,
        0.0, calibration.reportedYPerVisibleY,
        calibration.reportedYOffsetPixels / calibration.screenshotPixelsPerOverlayPoint,
    };
    SurfacePoint recovered = {0.0, 0.0};
    CHECK(CalibrateCapturedRenderProjection(biased, calibration, &calibrated));
    CHECK(calibrated.Map(321.25, 123.5, &recovered));
    CHECK(Close(recovered.x, 321.25, 1.0e-10));
    CHECK(Close(recovered.y, 123.5, 1.0e-10));

    // Scaling, orientation, and shear already present in intermediate
    // coordinates survive calibration; only the measured output bias is
    // removed. This keeps the renderer's general affine path intact.
    SurfaceProjection sheared = {
        true,
        1.25, -0.5, 90.0,
        2.0, -3.0, 210.0,
    };
    SurfaceProjection correctedShear = {};
    CHECK(CalibrateCapturedRenderProjection(sheared, calibration, &correctedShear));
    CHECK(Close(correctedShear.xx, 1.25 / 0.776651, 1.0e-12));
    CHECK(Close(correctedShear.xy, -0.5 / 0.776651, 1.0e-12));
    CHECK(Close(correctedShear.yx, 2.0 / 0.777078, 1.0e-12));
    CHECK(Close(correctedShear.yy, -3.0 / 0.777078, 1.0e-12));

    SurfaceProjection sentinel = {
        true,
        7.0, 8.0, 9.0,
        10.0, 11.0, 12.0,
    };
    SurfaceProjection untouched = sentinel;
    SurfaceProjection invalid = reported;
    invalid.valid = false;
    CHECK(!CalibrateCapturedRenderProjection(invalid, calibration, &untouched));
    CHECK(untouched.valid && untouched.xx == sentinel.xx && untouched.ty == sentinel.ty);
    CapturedRenderCalibration bad = calibration;
    bad.reportedXPerVisibleX = 0.0;
    CHECK(!CalibrateCapturedRenderProjection(reported, bad, &untouched));
    bad = calibration;
    bad.reportedYPerVisibleY = -1.0;
    CHECK(!CalibrateCapturedRenderProjection(reported, bad, &untouched));
    bad = calibration;
    bad.screenshotPixelsPerOverlayPoint = 0.0;
    CHECK(!CalibrateCapturedRenderProjection(reported, bad, &untouched));
    bad = calibration;
    bad.reportedXOffsetPixels = std::numeric_limits<double>::quiet_NaN();
    CHECK(!CalibrateCapturedRenderProjection(reported, bad, &untouched));
    bad = calibration;
    bad.reportedYPerVisibleY = std::numeric_limits<double>::infinity();
    CHECK(!CalibrateCapturedRenderProjection(reported, bad, &untouched));
    CHECK(!CalibrateCapturedRenderProjection(reported, calibration, nullptr));
    CHECK(untouched.xx == sentinel.xx && untouched.yy == sentinel.yy && untouched.ty == sentinel.ty);
}

int main() {
    TestIdentityStrokes();
    TestProjection();
    TestCapturedRenderCalibration();
    std::printf("trajectory_surface_test: %d checks, %d failures\n", gChecks, gFailures);
    return gFailures == 0 ? 0 : 1;
}
