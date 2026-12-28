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

int main() {
    TestIdentityStrokes();
    TestProjection();
    std::printf("trajectory_surface_test: %d checks, %d failures\n", gChecks, gFailures);
    return gFailures == 0 ? 0 : 1;
}
