// Host-side regression tests for AimGeometry.h. Build with any C++11 compiler:
//   g++ -std=c++11 -Wall -Wextra -Werror -I dylib dylib/tests/aim_geometry_test.cpp
#include "AimGeometry.h"

#include <cmath>
#include <cstdio>
#include <cstring>

using namespace eightball_aim_v7;

static int gChecks = 0;
static int gFailures = 0;

#define CHECK(expr) do { ++gChecks; if (!(expr)) { \
    ++gFailures; std::printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #expr); \
} } while (0)

#define CHECK_NEAR(actual, expected, tolerance) do { \
    const double _a = (actual); const double _e = (expected); const double _t = (tolerance); \
    ++gChecks; if (!(std::fabs(_a - _e) <= _t)) { ++gFailures; \
    std::printf("FAIL %s:%d: %s = %.17g, expected %.17g +/- %g\n", __FILE__, __LINE__, #actual, _a, _e, _t); } \
} while (0)

static const double kR = 3.800475;
static const double kRad = kPi / 180.0;

static TableInput RealTable() {
    TableInput t;
    t.minX = -127.0; t.maxX = 127.0;
    t.minY = -63.5; t.maxY = 63.5;
    t.pocketCount = 6;
    const double cx[6] = {-130.8, 0.0, 130.8, 130.8, 0.0, -130.8};
    const double cy[6] = {-67.3, -71.0, -67.3, 67.3, 71.0, 67.3};
    const double ax[6] = {-125.14314575050763, 0.0, 125.14314575050763,
                          125.14314575050763, 0.0, -125.14314575050763};
    const double ay[6] = {-61.643145750507614, -63.0, -61.643145750507614,
                          61.643145750507614, 63.0, 61.643145750507614};
    for (int i = 0; i < 6; i++) {
        t.pocketCenters[i] = {cx[i], cy[i]};
        t.pocketAimPoints[i] = {ax[i], ay[i]};
    }
    return t;
}

static BallInput Cue(double x, double y, double r = kR) {
    BallInput b; b.number = 0; b.state = 1; b.position = {x, y}; b.radius = r; return b;
}

static BallInput Object(int n, double x, double y, double r = kR) {
    BallInput b; b.number = n; b.state = 1; b.position = {x, y}; b.radius = r; return b;
}

static void TestAngles() {
    CHECK_NEAR(NormalizeRadians(0.0), 0.0, 0.0);
    CHECK_NEAR(NormalizeRadians(-kPi / 2.0), 3.0 * kPi / 2.0, 1e-15);
    CHECK_NEAR(NormalizeRadians(5.0 * kPi), kPi, 1e-14);
    CHECK_NEAR(NormalizeRadians(kTwoPi), 0.0, 0.0);
    CHECK_NEAR(NormalizeRadians(-1e-17), 0.0, 1e-15);
    CHECK(std::isnan(NormalizeRadians(NAN)));
    CHECK_NEAR(SignedAngleDelta(170.0 * kRad, -170.0 * kRad), 20.0 * kRad, 1e-14);
    CHECK_NEAR(SignedAngleDelta(-170.0 * kRad, 170.0 * kRad), -20.0 * kRad, 1e-14);
    CHECK_NEAR(SignedAngleDelta(0.0, 359.0 * kRad), -1.0 * kRad, 1e-14);
    CHECK_NEAR(SignedAngleDelta(0.0, 0.000123456789 * kRad),
               0.000123456789 * kRad, 1e-17);
    CHECK_NEAR(SignedAngleDelta(kTwoPi - 0.2, 0.3), 0.5, 1e-15);
}

static void TestStraightPot() {
    const TableInput t = RealTable();
    const BallInput balls[] = {Cue(0.0, -30.0), Object(4, 0.0, 0.0)};
    const Solution s = Solve(balls, 2, 4, 4, t); // top-middle aim point (0, 63)
    CHECK(s.status == Status::Ok);
    CHECK_NEAR(s.objectDirection.x, 0.0, 0.0);
    CHECK_NEAR(s.objectDirection.y, 1.0, 0.0);
    CHECK_NEAR(s.ghost.x, 0.0, 0.0);
    CHECK_NEAR(s.ghost.y, -2.0 * kR, 1e-13);
    CHECK_NEAR(s.launchHeadingRad, kPi / 2.0, 1e-15);
    CHECK_NEAR(s.launchHeadingNormalizedRad, kPi / 2.0, 1e-15);
    CHECK_NEAR(s.cutAngleRad, 0.0, 1e-15);
    CHECK_NEAR(s.ghostDistance, 30.0 - 2.0 * kR, 1e-13);
    CHECK(s.cueClearance == kNoObstacleClearance);
    CHECK(s.objectClearance == kNoObstacleClearance);
    CHECK(s.cueBlockingBall == -1 && s.objectBlockingBall == -1);
    CHECK(std::strcmp(StatusName(s.status), "ok") == 0);
}

static void TestCutShot() {
    const TableInput t = RealTable();
    const Vec2 o = {20.0, 0.0};
    const Vec2 p = t.pocketAimPoints[3]; // top-right
    const double l = std::hypot(p.x - o.x, p.y - o.y);
    const Vec2 u = {(p.x - o.x) / l, (p.y - o.y) / l};
    const Vec2 g = {o.x - 2.0 * kR * u.x, o.y - 2.0 * kR * u.y};
    const double launchAngle = std::atan2(u.y, u.x) - 30.0 * kRad;
    const Vec2 v = {std::cos(launchAngle), std::sin(launchAngle)};
    const Vec2 c = {g.x - 50.0 * v.x, g.y - 50.0 * v.y};
    const BallInput balls[] = {Cue(c.x, c.y), Object(9, o.x, o.y)};
    const Solution s = Solve(balls, 2, 9, 3, t);
    CHECK(s.status == Status::Ok);
    CHECK_NEAR(s.ghost.x, g.x, 1e-13);
    CHECK_NEAR(s.ghost.y, g.y, 1e-13);
    CHECK_NEAR(s.cueDirection.x, v.x, 1e-14);
    CHECK_NEAR(s.cueDirection.y, v.y, 1e-14);
    CHECK_NEAR(s.cutAngleRad, 30.0 * kRad, 1e-12);
    CHECK_NEAR(s.ghostDistance, 50.0, 1e-12);
    CHECK_NEAR(s.launchHeadingNormalizedRad, NormalizeRadians(launchAngle), 1e-14);
    CHECK(s.objectClearance == kNoObstacleClearance);
}

static void TestSignedAimDelta() {
    // The write is an exact heading, not a rounded degree offset.
    const double baseline = NormalizeRadians(170.0 * kRad);
    const double desired = NormalizeRadians(-170.0 * kRad);
    const double delta = SignedAngleDelta(baseline, desired);
    CHECK_NEAR(delta / kRad, 20.0, 1e-12);
    CHECK_NEAR((desired - delta) / kRad, 170.0, 1e-12);

    const double rawBaseline = -25.0 * kRad;
    const double wanted = 0.15;
    const double fromRaw = NormalizeRadians(rawBaseline) + SignedAngleDelta(NormalizeRadians(rawBaseline), wanted);
    CHECK_NEAR(NormalizeRadians(fromRaw), wanted, 1e-15);
    CHECK(std::fabs(wanted * 180.0 / kPi - std::round(wanted * 180.0 / kPi)) > 0.1);
}

static void TestCuePathObstruction() {
    const TableInput t = RealTable();
    const BallInput clear[] = {Cue(0.0, -30.0), Object(4, 0.0, 0.0)};
    CHECK(Solve(clear, 2, 4, 4, t).status == Status::Ok);

    const BallInput blocked[] = {Cue(0.0, -30.0), Object(4, 0.0, 0.0), Object(7, 0.0, -18.0)};
    const Solution s = Solve(blocked, 3, 4, 4, t);
    CHECK(s.status == Status::CuePathBlocked);
    CHECK(s.cueBlockingBall == 7);
    CHECK(s.cueClearance < 0.0);
    CHECK(s.objectBlockingBall == -1);
    CHECK(s.objectClearance > 10.0); // obstacle is behind the object ball
}

static void TestClearanceMargins() {
    const TableInput t = RealTable();
    // Straight cue sweep is x=0, y in [-30,-7.60095]. An obstacle 2r away
    // from that line is tangent; a small positive margin is clear.
    const BallInput inside[] = {Cue(0.0, -30.0), Object(4, 0.0, 0.0),
                                Object(7, 2.0 * kR - 0.0001, -18.0)};
    const Solution si = Solve(inside, 3, 4, 4, t);
    CHECK(si.status == Status::CuePathBlocked);
    CHECK_NEAR(si.cueClearance, -0.0001, 1e-12);
    CHECK(si.cueBlockingBall == 7);

    const BallInput outside[] = {Cue(0.0, -30.0), Object(4, 0.0, 0.0),
                                 Object(7, 2.0 * kR + 0.0001, -18.0)};
    const Solution so = Solve(outside, 3, 4, 4, t);
    CHECK(so.status == Status::Ok);
    CHECK_NEAR(so.cueClearance, 0.0001, 1e-12);
    CHECK(so.cueBlockingBall == -1);

    const BallInput tangent[] = {Cue(0.0, -30.0), Object(4, 0.0, 0.0),
                                 Object(7, 2.0 * kR, -18.0)};
    const Solution st = Solve(tangent, 3, 4, 4, t);
    CHECK(st.status == Status::CuePathBlocked);
    CHECK(st.cueClearance <= 0.0);
}

static void TestObjectPathObstruction() {
    const TableInput t = RealTable();
    const BallInput balls[] = {Cue(0.0, -30.0), Object(4, 0.0, 0.0), Object(11, 0.0, 30.0)};
    const Solution s = Solve(balls, 3, 4, 4, t);
    CHECK(s.status == Status::ObjectPathBlocked);
    CHECK(s.objectBlockingBall == 11);
    CHECK(s.objectClearance < 0.0);
    CHECK(s.cueBlockingBall == -1); // it is behind the cue sweep's endpoint
    CHECK(s.cueClearance > 29.0);
}

static void TestCutNotForward() {
    const TableInput t = RealTable();
    const Vec2 o = {20.0, 0.0};
    const Vec2 p = t.pocketAimPoints[3];
    const double l = std::hypot(p.x - o.x, p.y - o.y);
    const Vec2 u = {(p.x - o.x) / l, (p.y - o.y) / l};
    const Vec2 g = {o.x - 2.0 * kR * u.x, o.y - 2.0 * kR * u.y};
    const double badAngle = std::atan2(u.y, u.x) + 120.0 * kRad;
    const Vec2 v = {std::cos(badAngle), std::sin(badAngle)};
    // Hiding the ghost centre behind the wrong side of the object ball makes
    // the cue sweep approach with an obtuse cut.
    const Vec2 c = {g.x - 20.0 * v.x, g.y - 20.0 * v.y};
    const BallInput balls[] = {Cue(c.x, c.y), Object(9, o.x, o.y)};
    const Solution s = Solve(balls, 2, 9, 3, t);
    CHECK(s.status == Status::CutNotForward);
    CHECK(s.ghostDistance > 0.0);
}

static void TestInvalidInputs() {
    const TableInput t = RealTable();
    const BallInput base[] = {Cue(0.0, -30.0), Object(4, 0.0, 0.0)};
    CHECK(Solve(base, 2, 0, 4, t).status == Status::TargetOutOfRange);
    CHECK(Solve(base, 2, 16, 4, t).status == Status::TargetOutOfRange);
    CHECK(Solve(base, 2, 4, -1, t).status == Status::PocketOutOfRange);
    CHECK(Solve(base, 2, 4, 6, t).status == Status::PocketOutOfRange);
    CHECK(Solve(base, 2, 9, 4, t).status == Status::TargetNotOnTable);
    CHECK(Solve(base, 0, 4, 4, t).status == Status::CueNotOnTable);
    CHECK(Solve(base, -1, 4, 4, t).status == Status::InvalidBallData);
    CHECK(Solve(nullptr, 2, 4, 4, t).status == Status::InvalidBallData);

    BallInput potted[] = {Cue(0.0, -30.0), Object(4, 0.0, 0.0)};
    potted[0].state = 4;
    CHECK(Solve(potted, 2, 4, 4, t).status == Status::CueNotOnTable);
    potted[0].state = 1; potted[1].state = 4;
    CHECK(Solve(potted, 2, 4, 4, t).status == Status::TargetNotOnTable);

    BallInput nanPos[] = {Cue(NAN, -30.0), Object(4, 0.0, 0.0)};
    CHECK(Solve(nanPos, 2, 4, 4, t).status == Status::InvalidBallData);
    BallInput badRadius[] = {Cue(0.0, -30.0, 0.0), Object(4, 0.0, 0.0)};
    CHECK(Solve(badRadius, 2, 4, 4, t).status == Status::InvalidBallData);
    BallInput nanOther[] = {Cue(0.0, -30.0), Object(4, 0.0, 0.0), Object(7, NAN, 0.0)};
    CHECK(Solve(nanOther, 3, 4, 4, t).status == Status::InvalidBallData);
    BallInput badNumber[] = {Cue(0.0, -30.0), Object(4, 0.0, 0.0), Object(16, 5.0, 5.0)};
    CHECK(Solve(badNumber, 3, 4, 4, t).status == Status::InvalidBallData);
    BallInput duplicateTarget[] = {Cue(0.0, -30.0), Object(4, 0.0, 0.0), Object(4, 5.0, 0.0)};
    CHECK(Solve(duplicateTarget, 3, 4, 4, t).status == Status::InvalidBallData);

    BallInput outsideCue[] = {Cue(124.0, -30.0), Object(4, 0.0, 0.0)};
    CHECK(Solve(outsideCue, 2, 4, 4, t).status == Status::CueOutsidePlayingArea);
    BallInput outsideTarget[] = {Cue(0.0, -30.0), Object(4, 123.5, 0.0)};
    CHECK(Solve(outsideTarget, 2, 4, 4, t).status == Status::TargetOutsidePlayingArea);
    BallInput outsideOther[] = {Cue(0.0, -30.0), Object(4, 0.0, 0.0), Object(7, 0.0, 61.0)};
    CHECK(Solve(outsideOther, 3, 4, 4, t).status == Status::InvalidBallData);

    TableInput badTable = t;
    badTable.maxX = badTable.minX;
    CHECK(Solve(base, 2, 4, 4, badTable).status == Status::InvalidTableGeometry);
    badTable = t; badTable.pocketAimPoints[2].x = NAN;
    CHECK(Solve(base, 2, 4, 4, badTable).status == Status::InvalidTableGeometry);
    badTable = t; badTable.pocketCount = 7;
    CHECK(Solve(base, 2, 4, 4, badTable).status == Status::InvalidTableGeometry);
}

static void TestDegenerateGeometry() {
    const TableInput real = RealTable();
    TableInput wide = real;
    wide.minX = -200.0; wide.maxX = 200.0;
    wide.minY = -200.0; wide.maxY = 200.0;

    const BallInput overlapping[] = {Cue(0.0, -3.0), Object(4, 0.0, 0.0)};
    CHECK(Solve(overlapping, 2, 4, 4, real).status == Status::CueOverlapsTarget);

    // In the straight shot the ghost centre is (0,-2r), exactly one combined
    // radius from the object ball. A cue already there has no launch line.
    const BallInput atGhost[] = {Cue(0.0, -2.0 * kR), Object(4, 0.0, 0.0)};
    CHECK(Solve(atGhost, 2, 4, 4, real).status == Status::ZeroGhostDistance);

    const double aimX = real.pocketAimPoints[4].x;
    const double aimY = real.pocketAimPoints[4].y; // side target is (0,63)
    const BallInput onAim[] = {Cue(-30.0, 0.0), Object(4, aimX, aimY)};
    CHECK(Solve(onAim, 2, 4, 4, wide).status == Status::CoincidentTargetAndAimPoint);

    // Object at the right cushion aimed across the table at a far-left
    // pocket: its object->aim line puts the ghost outside the rail.
    const BallInput railTarget[] = {Cue(0.0, 0.0), Object(12, 123.0, 0.0)};
    const Solution s = Solve(railTarget, 2, 12, 0, real);
    CHECK(s.status == Status::GhostOutsidePlayingArea);
    CHECK(s.objectDirection.x < 0.0);
    CHECK(s.ghost.x > 127.0 - kR);
}

static void TestObjectStatesAndRadii() {
    const TableInput t = RealTable();
    // Potted (state 4) and falling (state 2) balls are not standing obstacles.
    BallInput balls[] = {Cue(0.0, -30.0), Object(4, 0.0, 0.0),
                         Object(7, 0.0, -18.0), Object(8, 0.0, 30.0)};
    balls[2].state = 4; balls[3].state = 2;
    const Solution s = Solve(balls, 4, 4, 4, t);
    CHECK(s.status == Status::Ok);
    CHECK(s.cueClearance > 10.0);
    CHECK(s.objectClearance > 10.0);
    CHECK(s.cueBlockingBall == -1 && s.objectBlockingBall == -1);

    // A non-default radius is respected in the ghost and exclusion distances.
    const BallInput odd[] = {Cue(0.0, -30.0, 4.0), Object(4, 0.0, 0.0, 3.0)};
    const Solution so = Solve(odd, 2, 4, 4, t);
    CHECK(so.status == Status::Ok);
    CHECK_NEAR(so.ghost.y, -7.0, 1e-14);
    CHECK_NEAR(so.cutAngleRad, 0.0, 1e-15);
}

// Independent observational fixture: the real v6 trace records, not values
// produced by this solver. Source: device_v6_0_0_20261227_183124Z,
// 8bp_trace_20261227_183124Z_b43f230e_001.bin, zero-based record 12204
// (sampleNo 12205), the last stationary frame before trial 5's launch.
// Target 13, bottom-left aim point. That shot was a no-write control, so its
// launch heading is an independent measurement, not the output we would send.
static void TestRecordedPreshotFixture() {
    const struct { double x; double y; } samples[16] = {
        {113.45360150556368, 35.504304401440692}, // 0, cue, state 1
        {-18.5621, 33.9698}, { -37.9892, -41.2266},
        {54.774374320195165, 58.65215589643539},
        {-119.49125519462875, -8.07651957914889},
        {12.227, -55.5217}, {120.9155, -17.8856}, {80.2264, -53.8633},
        {59.6479, -13.1154}, {56.57654405973316, 50.24589115662462},
        {67.8431, -22.0755}, {35.8514, 51.4916},
        {154.95, -64.7602}, // 12, state 4, already potted
        {8.4998, 1.6725}, {-97.85518367452326, 1.4632593885482654},
        {-87.0805, 37.3736},
    };
    BallInput balls[16];
    for (int i = 0; i < 16; i++) {
        balls[i] = Object(i, samples[i].x, samples[i].y, kR);
        if (i == 0) balls[i].number = 0;
        if (i == 12) balls[i].state = 4;
    }
    const Solution s = Solve(balls, 16, 13, 0, RealTable());
    CHECK(s.status == Status::Ok);
    CHECK_NEAR(s.ghost.x, 15.368845537097375, 1e-13);
    CHECK_NEAR(s.ghost.y, 4.9268285500672269, 1e-13);
    CHECK_NEAR(s.launchHeadingNormalizedRad, 3.4437899501718623, 1e-14);
    CHECK_NEAR(s.cutAngleRad * 180.0 / kPi, 8.0354302479061115, 1e-11);
    const double clearanceCue = s.cueClearance;
    const double clearanceObject = s.objectClearance;
    CHECK(clearanceCue > 22.8 && s.cueBlockingBall == -1);
    CHECK(clearanceObject > 11.2 && s.objectBlockingBall == -1);

    // The immediately following raw record contains the observed cue velocity.
    // Compare that independent heading with the solver's static prediction.
    const double measured = NormalizeRadians(std::atan2(-75.15078885441079, -240.12023060813408));
    const double errorDeg = SignedAngleDelta(s.launchHeadingNormalizedRad, measured) * 180.0 / kPi;
    CHECK_NEAR(measured, 3.444907016268434, 1e-14);
    CHECK_NEAR(errorDeg, 0.064003172770705, 1e-11);
    CHECK(std::fabs(errorDeg) < 0.065);
}

int main() {
    TestAngles();
    TestStraightPot();
    TestCutShot();
    TestSignedAimDelta();
    TestCuePathObstruction();
    TestClearanceMargins();
    TestObjectPathObstruction();
    TestCutNotForward();
    TestInvalidInputs();
    TestDegenerateGeometry();
    TestObjectStatesAndRadii();
    TestRecordedPreshotFixture();
    std::printf("%d checks, %d failures\n", gChecks, gFailures);
    return gFailures == 0 ? 0 : 1;
}
