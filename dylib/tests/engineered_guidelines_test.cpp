// Strict host tests for the pure Engineered Guidelines pre-shot model.
// The production horizon is retained: these cases are inexpensive ordinary
// shots, not a synthetic stress run.
#include "EngineeredGuidelines.h"
#include "TrajectorySurface.h"

#include <cmath>
#include <cstdio>
#include <cstring>
#include <limits>
#include <string>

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

static const double kRadius = 3.800475;
static const double kPi = 3.14159265358979323846;

static TableGeometry DeviceGeometry() {
    TableGeometry g = {};
    g.valid = true;
    g.minX = -127.0;
    g.maxX = 127.0;
    g.minY = -63.5;
    g.maxY = 63.5;
    g.pocketCount = kMaxPockets;
    const double xs[kMaxPockets] = {-130.8, 0.0, 130.8, 130.8, 0.0, -130.8};
    const double ys[kMaxPockets] = {-67.3, -72.0, -67.3, 67.3, 72.0, 67.3};
    for (int i = 0; i < kMaxPockets; i++) {
        g.pocketCenters[i].x = xs[i];
        g.pocketCenters[i].y = ys[i];
        g.pocketAimPoints[i].x = xs[i] * 0.96;
        g.pocketAimPoints[i].y = ys[i] * 0.92;
    }
    return g;
}

static Snapshot Empty(uint64_t sample = 1) {
    Snapshot s = {};
    s.sampleNo = sample;
    s.monotonicNs = sample * 16666667ULL;
    return s;
}

static BallSample &AddBall(Snapshot &s, int number, double x, double y) {
    BallSample &b = s.balls[s.sampledCount++];
    b.number = number;
    b.state = kStableState;
    b.position.x = x;
    b.position.y = y;
    b.radius = kRadius;
    return b;
}

static Analysis Analyze(const Snapshot &s) {
    Analyzer analyzer;
    analyzer.SetGeometry(DeviceGeometry());
    CHECK(analyzer.Ingest(s));
    Analysis a;
    analyzer.CopyAnalysis(&a);
    CHECK(a.snapshotValid && a.geometryValid);
    return a;
}

static PreShotForecast Predict(const Analysis &a, double aim, double power) {
    PreShotForecast out;
    std::memset(&out, 0xA5, sizeof(out));
    PredictEngineeredGuidelines(a, aim, power, &out);
    return out;
}

static double Distance(Vec2 a, Vec2 b) {
    return std::sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y));
}

static bool Finite(Vec2 p) {
    return std::isfinite(p.x) && std::isfinite(p.y);
}

static void TestLaunchRelationAndConstants() {
    CHECK(GuidelineLaunchSpeed(0.0) == 0.0);
    CHECK(GuidelineLaunchSpeed(-1.0) == 0.0);
    CHECK(GuidelineLaunchSpeed(std::numeric_limits<double>::quiet_NaN()) == 0.0);
    CHECK(std::fabs(GuidelineLaunchSpeed(1.0) - 663.06) < 1.0e-9);
    CHECK(GuidelineLaunchSpeed(2.0) == GuidelineLaunchSpeed(1.0));
    CHECK(std::fabs(GuidelineLaunchSpeed(0.64) - 265.224) < 1.0e-9);
    CHECK(std::fabs(GuidelineLaunchSpeed(0.25) - 663.06 * (1.0 - std::sqrt(0.75))) < 1.0e-9);
    double prior = 0.0;
    for (int i = 1; i <= 100; i++) {
        const double speed = GuidelineLaunchSpeed(i / 100.0);
        CHECK(speed > prior && speed <= 663.06);
        prior = speed;
    }
    CHECK(kGuidelineSlideDecel == 193.0 && kGuidelineRollDecel == 10.9);
    CHECK(kGuidelineBallRestitution == 0.97);
    CHECK(kGuidelineSlideDecel > kGuidelineRollDecel);
    CHECK(kGuidelineMaxSteps == 36000 && kGuidelineHorizon == 15.0);
    CHECK(std::string(GuidelineOutcomeName(kGuidelineResting)) == "resting");
    CHECK(std::string(GuidelineOutcomeName(kGuidelineLaunched)) == "launched");
    CHECK(std::string(GuidelineOutcomeName(kForecastStop)) == "stop");
    CHECK(std::string(GuidelineOutcomeName(kForecastPocketCandidate)) == "pocket_candidate");
    CHECK(std::string(GuidelineOutcomeName(kForecastTimeLimit)) == "time_limit");
    CHECK(std::string(GuidelineOutcomeName(kForecastRailUnresolved)) == "rail_unresolved");
    CHECK(std::string(GuidelineOutcomeName(999)) == "unknown");
}

static void TestEndpointMarkerPolicy() {
    CHECK(kMaxBalls == 16);
    CHECK(GuidelineMarkerStyleForBall(0) == kGuidelineMarkerFilled);
    for (int n = 1; n <= 8; n++) CHECK(GuidelineMarkerStyleForBall(n) == kGuidelineMarkerFilled);
    for (int n = 9; n <= 15; n++) CHECK(GuidelineMarkerStyleForBall(n) == kGuidelineMarkerOutline);
    CHECK(GuidelineMarkerStyleForBall(-1) == kGuidelineMarkerNone);
    CHECK(GuidelineMarkerStyleForBall(16) == kGuidelineMarkerNone);
    CHECK(GuidelineMarkerStyleForBall(1000) == kGuidelineMarkerNone);
    for (int n = 0; n < kMaxBalls; n++) {
        SurfaceStroke s;
        CHECK(SurfaceStrokeForBall(n, &s));
        CHECK(s.kind != kSurfaceLineNone);
        // Outline-only endpoint policy must not silently become filled for stripes.
        CHECK((GuidelineMarkerStyleForBall(n) == kGuidelineMarkerOutline) == (n >= 9));
    }
    CHECK(std::string(GuidelineMarkerStyleName(kGuidelineMarkerFilled)) == "filled");
    CHECK(std::string(GuidelineMarkerStyleName(kGuidelineMarkerOutline)) == "outline");
    CHECK(std::string(GuidelineMarkerStyleName(kGuidelineMarkerNone)) == "none");
    CHECK(std::string(GuidelineMarkerStyleName(999)) == "none");
}

static void TestZeroPowerAllBallsResting() {
    Snapshot s = Empty();
    AddBall(s, 0, -60.0, 0.0);
    AddBall(s, 1, 60.0, 0.0);
    AddBall(s, 8, 0.0, 20.0);
    BallSample &stripe = AddBall(s, 9, 0.0, -20.0);
    stripe.spinX = 8.0;
    stripe.spinY = -12.0;
    const Analysis a = Analyze(s);
    const Analysis before = a;
    PreShotForecast f = Predict(a, 0.37, 0.0);
    CHECK(f.valid && f.completed && !f.timedOut && f.problems == 0);
    CHECK(f.sampleNo == a.sampleNo);
    CHECK(f.power == 0.0 && f.aimRadians == 0.37 && f.launchSpeed == 0.0);
    CHECK(f.onTableCount == 4 && f.pathCount == 4 && f.movingPathCount == 0);
    CHECK(f.restingCount == 4 && f.completedPathCount == 4);
    CHECK(f.pocketCandidateCount == 0 && f.unresolvedCount == 0);
    CHECK(f.steps == 0 && f.simulatedSeconds == 0.0);
    for (int n = 0; n < kMaxBalls; n++) {
        const ForecastTrajectory &p = f.paths[n];
        CHECK(p.number == n);
        if (n != 0 && n != 1 && n != 8 && n != 9) {
            CHECK(!p.hasPath && p.pointCount == 0 && p.end.x == 0.0 && p.end.y == 0.0);
            continue;
        }
        CHECK(p.hasPath && p.outcome == kGuidelineResting && p.scope == kForecastScopeDirect);
        CHECK(p.pointCount == 1 && p.pointSeconds[0] == 0.0 && p.predictedSeconds == 0.0);
        CHECK(p.ballContacts == 0 && p.railContacts == 0 && p.pocketIndex == -1);
        CHECK(Distance(p.end, p.points[0]) == 0.0);
    }
    CHECK(f.paths[0].end.x == -60.0 && f.paths[0].end.y == 0.0);
    CHECK(f.paths[9].end.x == 0.0 && f.paths[9].end.y == -20.0);
    CHECK(std::memcmp(&before, &a, sizeof(a)) == 0);
    PreShotForecast g = Predict(a, 0.37, 0.0);
    CHECK(std::memcmp(&f, &g, sizeof(f)) == 0);
}

static void TestRollingCueKeepsUnstruckBallsResting() {
    Snapshot s = Empty();
    AddBall(s, 0, -60.0, 0.0);
    AddBall(s, 1, 80.0, 0.0);
    AddBall(s, 9, 20.0, 30.0);
    const Analysis a = Analyze(s);
    const double power = 0.20;
    const PreShotForecast f = Predict(a, 0.0, power);
    CHECK(f.valid && f.completed && !f.timedOut && f.problems == 0);
    CHECK(f.onTableCount == 3 && f.pathCount == 3 && f.movingPathCount == 1 && f.restingCount == 2);
    CHECK(f.completedPathCount == 3 && f.pocketCandidateCount == 0 && f.unresolvedCount == 0);
    CHECK(f.steps > 0 && f.steps < kGuidelineMaxSteps);
    CHECK(std::fabs(f.simulatedSeconds - f.steps * kForecastStepSeconds) < 1.0e-12);
    CHECK(std::fabs(f.launchSpeed - GuidelineLaunchSpeed(power)) < 1.0e-12);
    const ForecastTrajectory &cue = f.paths[0];
    CHECK(cue.hasPath && cue.outcome == kForecastStop && cue.scope == kForecastScopeDirect);
    CHECK(cue.pointCount >= 2 && cue.pointCount <= kForecastMaxPathPoints && !cue.pointsTruncated);
    CHECK(cue.end.x > -60.0 && cue.end.x < 80.0 - 2.0 * kRadius);
    CHECK(cue.end.y == 0.0 && cue.ballContacts == 0 && cue.railContacts == 0);
    CHECK(cue.predictedSeconds > 0.0 && cue.predictedSeconds <= f.simulatedSeconds + 1.0e-9);
    CHECK(f.simulatedSeconds - cue.predictedSeconds < kForecastStepSeconds + 1.0e-9);
    CHECK(Distance(cue.end, cue.points[cue.pointCount - 1]) == 0.0);
    for (int n = 1; n < kMaxBalls; n++) {
        const ForecastTrajectory &p = f.paths[n];
        if (!p.hasPath) continue;
        CHECK(n == 1 || n == 9);
        CHECK(p.outcome == kGuidelineResting && p.pointCount == 1 && p.predictedSeconds == 0.0);
        CHECK(p.end.x == a.tracks[n].x && p.end.y == a.tracks[n].y);
        CHECK(p.points[0].x == p.end.x && p.points[0].y == p.end.y);
    }
    const PreShotForecast weaker = Predict(a, 0.0, 0.10);
    CHECK(weaker.valid && weaker.completed && weaker.paths[0].outcome == kForecastStop);
    CHECK(weaker.paths[0].end.x < cue.end.x);
}

static void TestCollisionAwakensObjectAndEndsAtRest() {
    Snapshot s = Empty();
    AddBall(s, 0, -20.0, 0.0);
    AddBall(s, 1, 0.0, 0.0);
    AddBall(s, 9, 70.0, 30.0);
    const Analysis a = Analyze(s);
    const PreShotForecast f = Predict(a, 0.0, 0.12);
    CHECK(f.valid && f.completed && !f.timedOut && f.problems == 0);
    CHECK(f.onTableCount == 3 && f.pathCount == 3 && f.movingPathCount == 2 && f.restingCount == 1);
    CHECK(f.completedPathCount == 3 && f.unresolvedCount == 0);
    CHECK(f.steps > 100 && f.simulatedSeconds > 1.0);
    for (int n = 0; n < kMaxBalls; n++) {
        const ForecastTrajectory &p = f.paths[n];
        CHECK(p.number == n);
        if (!p.hasPath) {
            CHECK(p.pointCount == 0 && p.outcome == kGuidelineResting && p.end.x == 0.0);
            continue;
        }
        CHECK(p.pointCount >= 1 && p.pointCount <= kForecastMaxPathPoints);
        CHECK(Finite(p.end));
        for (int i = 0; i < p.pointCount; i++) {
            CHECK(Finite(p.points[i]) && std::isfinite(p.pointSeconds[i]));
            CHECK(p.pointSeconds[i] >= 0.0 && p.pointSeconds[i] <= f.simulatedSeconds + 1.0e-9);
            if (i > 0) CHECK(p.pointSeconds[i] > p.pointSeconds[i - 1]);
        }
        CHECK(Distance(p.end, p.points[p.pointCount - 1]) == 0.0);
        CHECK(p.outcome == kGuidelineResting || p.outcome == kForecastStop ||
              p.outcome == kForecastPocketCandidate || p.outcome == kGuidelineLaunched);
    }
    const ForecastTrajectory &cue = f.paths[0];
    const ForecastTrajectory &object = f.paths[1];
    const ForecastTrajectory &untouched = f.paths[9];
    CHECK(cue.ballContacts > 0 && object.ballContacts > 0);
    CHECK(object.scope == kForecastScopeBallContact);
    CHECK(object.pointCount >= 2 && object.end.x > 0.0);
    CHECK(object.end.x > 7.0 && object.end.x < 127.0);
    CHECK(cue.end.x < 0.0);
    CHECK(cue.outcome == kForecastStop || cue.outcome == kForecastPocketCandidate ||
          cue.outcome == kForecastRailUnresolved);
    CHECK(untouched.outcome == kGuidelineResting && untouched.ballContacts == 0);
    CHECK(untouched.end.x == 70.0 && untouched.end.y == 30.0);

    const PreShotForecast again = Predict(a, 0.0, 0.12);
    CHECK(std::memcmp(&f, &again, sizeof(f)) == 0);
    const PreShotForecast angled = Predict(a, kPi / 2.0, 0.50);
    CHECK(angled.valid && angled.completed);
    CHECK(angled.paths[1].outcome == kGuidelineResting);
    CHECK(angled.paths[0].railContacts > 0 && angled.paths[0].ballContacts == 0);
    CHECK(angled.paths[0].end.y < 0.0 && std::fabs(angled.paths[0].end.x + 20.0) < 1.0e-9);
}

static void TestRejectedInputClearsEveryResult() {
    Snapshot s = Empty();
    AddBall(s, 0, -30.0, 0.0);
    AddBall(s, 1, 20.0, 15.0);
    const Analysis good = Analyze(s);
    PreShotForecast f = Predict(good, 0.2, 0.30);
    CHECK(f.valid && f.pathCount == 2 && f.paths[0].hasPath);

    Analysis a = good;
    a.snapshotValid = false;
    f = Predict(a, 0.2, 0.30);
    CHECK(!f.valid && f.problems == kForecastProblemSnapshot && f.pathCount == 0 && f.steps == 0);
    CHECK(f.paths[0].pointCount == 0 && !f.paths[0].hasPath && f.paths[0].number == 0);
    CHECK(f.sampleNo == a.sampleNo && f.aimRadians == 0.2 && f.power == 0.30 && f.launchSpeed == 0.0);

    a = good;
    a.geometryValid = false;
    f = Predict(a, 0.2, 0.30);
    CHECK(!f.valid && f.problems == kForecastProblemGeometry && f.pathCount == 0);

    a = good;
    a.geometry.valid = false;
    f = Predict(a, 0.2, 0.30);
    CHECK(!f.valid && (f.problems & kForecastProblemGeometry) != 0 && f.pathCount == 0);

    a = good;
    a.warnings |= kWarningBallOutsidePlayingArea;
    f = Predict(a, 0.2, 0.30);
    CHECK(!f.valid && f.problems == kForecastProblemUnsettled && f.pathCount == 0);

    a = good;
    a.tracks[0].moving = true;
    f = Predict(a, 0.2, 0.30);
    CHECK(!f.valid && f.problems == kForecastProblemUnsettled);
    CHECK(f.pathCount == 0 && f.onTableCount == 0 && f.movingPathCount == 0 && f.steps == 0);
    CHECK(f.paths[0].number == 0 && f.paths[15].number == 15);

    a = good;
    a.tracks[0].observed = false;
    f = Predict(a, 0.2, 0.30);
    CHECK(!f.valid && (f.problems & kForecastProblemInput) != 0 && f.pathCount == 0);

    a = good;
    a.tracks[1].x = 126.0;
    f = Predict(a, 0.2, 0.30);
    CHECK(!f.valid && f.problems == kForecastProblemInput && f.pathCount == 0);

    a = good;
    a.tracks[1].speed = std::numeric_limits<double>::quiet_NaN();
    f = Predict(a, 0.2, 0.30);
    CHECK(!f.valid && f.problems == kForecastProblemInput && f.pathCount == 0);

    f = Predict(good, std::numeric_limits<double>::quiet_NaN(), 0.30);
    CHECK(!f.valid && f.problems == kForecastProblemInput && f.pathCount == 0);
    f = Predict(good, -0.01, 0.30);
    CHECK(!f.valid && f.problems == kForecastProblemInput && f.pathCount == 0);
    f = Predict(good, 2.0 * kPi + 0.01, 0.30);
    CHECK(!f.valid && f.problems == kForecastProblemInput && f.pathCount == 0);
    f = Predict(good, 0.2, -0.01);
    CHECK(!f.valid && f.problems == kForecastProblemInput && f.launchSpeed == 0.0 && f.pathCount == 0);
    f = Predict(good, 0.2, 1.01);
    CHECK(!f.valid && f.problems == kForecastProblemInput && f.launchSpeed == 0.0 && f.pathCount == 0);
    f = Predict(good, 0.2, std::numeric_limits<double>::infinity());
    CHECK(!f.valid && f.problems == kForecastProblemInput && f.pathCount == 0);

    // Angles at both ends of the documented closed interval are accepted.
    f = Predict(good, 0.0, 0.30);
    CHECK(f.valid);
    f = Predict(good, 2.0 * kPi, 0.30);
    CHECK(f.valid);

    Analysis blank = {};
    f = Predict(blank, 0.0, 0.50);
    CHECK(!f.valid && f.problems == (kForecastProblemSnapshot | kForecastProblemGeometry));
    CHECK(f.pathCount == 0 && f.onTableCount == 0 && f.steps == 0);
    PredictEngineeredGuidelines(good, 0.2, 0.30, NULL); // Null output is a safe no-op.
}

int main() {
    TestLaunchRelationAndConstants();
    TestEndpointMarkerPolicy();
    TestZeroPowerAllBallsResting();
    TestRollingCueKeepsUnstruckBallsResting();
    TestCollisionAwakensObjectAndEndsAtRest();
    TestRejectedInputClearsEveryResult();
    if (gFailures != 0) {
        std::printf("engineered_guidelines_test: %d checks, %d failures\n", gChecks, gFailures);
        return 1;
    }
    std::printf("engineered_guidelines_test: %d checks passed\n", gChecks);
    return 0;
}
