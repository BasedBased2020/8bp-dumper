// Four seconds exercises the real horizon guard quickly while still leaving
// every ordinary shot below time to settle. Production omits this override.
#define EIGHTBALL_FORECAST_MAX_SECONDS 4.0
#include "TrajectoryPrediction.h"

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
static const uint64_t kFrameNs = 16666667ULL;

// Bounds and pocket centres read from the first device trace. Aim points are
// only geometry metadata here; the forecast uses the pocket capture circles.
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
    s.monotonicNs = sample * kFrameNs;
    return s;
}

static BallSample &AddBall(Snapshot &s, int number, double x, double y,
                           double vx, double vy) {
    BallSample &b = s.balls[s.sampledCount++];
    b.number = number;
    b.state = kStableState;
    b.position.x = x;
    b.position.y = y;
    b.velocity.x = vx;
    b.velocity.y = vy;
    b.radius = kRadius;
    return b;
}

// Set the sampled spin so r * (-spinY, spinX) equals velocity: free rolling.
static void SpinAsRolling(BallSample &b) {
    b.spinX = b.velocity.y / b.radius;
    b.spinY = -b.velocity.x / b.radius;
}

static Analysis Analyze(const Snapshot &s) {
    Analyzer analyzer;
    analyzer.SetGeometry(DeviceGeometry());
    CHECK(analyzer.Ingest(s));
    Analysis result;
    analyzer.CopyAnalysis(&result);
    return result;
}

static TrajectoryForecast Predict(const Analysis &a) {
    TrajectoryForecast f;
    // Deliberately dirty storage: the producer must clear every rejected or
    // idle forecast rather than leave a previous frame behind.
    std::memset(&f, 0xA5, sizeof(f));
    PredictTrajectories(a, &f);
    return f;
}

static bool FiniteVec(Vec2 p) {
    return std::isfinite(p.x) && std::isfinite(p.y);
}

static double Distance(Vec2 a, Vec2 b) {
    return std::sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y));
}

static void TestModelConstantsAndOutcomeNames() {
    CHECK(kForecastMaxPathPoints == 128);
    CHECK(kForecastStepSeconds > 0.0 && kForecastStepSeconds < 0.001);
    CHECK(kForecastMaxSeconds == 4.0 && kForecastMaxSteps == 9600);
    CHECK(kForecastSlideDecel > kForecastRollDecel && kForecastRollDecel > 0.0);
    CHECK(kForecastSpinTransfer == 2.5);
    CHECK(kForecastBallRestitution > 0.0 && kForecastBallRestitution < 1.0);
    CHECK(kForecastCushionNormalRestitution > 0.0 &&
          kForecastCushionNormalRestitution < 1.0);
    CHECK(kForecastCushionTangentRetention > 0.0 &&
          kForecastCushionTangentRetention < 1.0);
    CHECK(kForecastCushionSpinNormalRetention < kForecastCushionSpinTangentRetention);
    CHECK(kForecastPocketCaptureRadius > kRadius);
    CHECK(std::string(ForecastOutcomeName(kForecastNotMoving)) == "not_moving");
    CHECK(std::string(ForecastOutcomeName(kForecastStop)) == "stop");
    CHECK(std::string(ForecastOutcomeName(kForecastPocketCandidate)) == "pocket_candidate");
    CHECK(std::string(ForecastOutcomeName(kForecastTimeLimit)) == "time_limit");
    CHECK(std::string(ForecastOutcomeName(kForecastRailUnresolved)) == "rail_unresolved");
    CHECK(std::string(ForecastOutcomeName(99)) == "unknown");
    Snapshot noMoving = Empty();
    AddBall(noMoving, 0, -60.0, 0.0, 0.0, 0.0);
    const Analysis idle = Analyze(noMoving);
    PredictTrajectories(idle, 0); // A null destination is ignored, not dereferenced.
}

static void TestStationaryNoWriteAndDeterminism() {
    Snapshot s = Empty();
    BallSample &b = AddBall(s, 0, -60.0, -20.0, 0.0, 0.0);
    b.spinX = 7.0;
    b.spinY = -11.0;
    b.spinZ = 3.0;
    const Analysis a = Analyze(s);
    const Analysis before = a;
    TrajectoryForecast f = Predict(a);
    CHECK(f.valid && f.completed && !f.timedOut && f.problems == 0);
    CHECK(f.sampleNo == a.sampleNo);
    CHECK(f.inputMovingCount == 0 && f.pathCount == 0 && f.steps == 0);
    CHECK(f.simulatedSeconds == 0.0 && f.completedPathCount == 0);
    CHECK(f.pocketCandidateCount == 0 && f.unresolvedCount == 0);
    for (int i = 0; i < kMaxBalls; i++) {
        CHECK(!f.paths[i].hasPath && f.paths[i].number == i);
        CHECK(f.paths[i].outcome == kForecastNotMoving);
        CHECK(f.paths[i].pointCount == 0 && !f.paths[i].pointsTruncated);
    }
    CHECK(std::memcmp(&before, &a, sizeof(a)) == 0);
    TrajectoryForecast g = Predict(a);
    CHECK(std::memcmp(&f, &g, sizeof(f)) == 0);
}

static void TestInvalidInputsWithholdAndClear() {
    Snapshot s = Empty();
    AddBall(s, 0, -60.0, -20.0, 30.0, 0.0);
    SpinAsRolling(s.balls[0]);
    const Analysis good = Analyze(s);
    TrajectoryForecast f = Predict(good);
    CHECK(f.valid && f.pathCount == 1 && f.paths[0].hasPath);

    Analysis a = good;
    a.snapshotValid = false;
    f = Predict(a);
    CHECK(!f.valid && f.problems == kForecastProblemSnapshot);
    CHECK(f.pathCount == 0 && f.paths[0].pointCount == 0 && !f.paths[0].hasPath);
    CHECK(!f.completed && !f.timedOut && f.steps == 0 && f.simulatedSeconds == 0.0);
    CHECK(f.sampleNo == a.sampleNo);

    a = good;
    a.geometryValid = false;
    f = Predict(a);
    CHECK(!f.valid && f.problems == kForecastProblemGeometry && f.pathCount == 0);

    a = good;
    a.geometry.valid = false;
    f = Predict(a);
    CHECK(!f.valid && (f.problems & kForecastProblemGeometry) != 0 && f.pathCount == 0);

    a = good;
    a.warnings |= kWarningBallOutsidePlayingArea;
    f = Predict(a);
    CHECK(!f.valid && f.problems == kForecastProblemUnsettled && f.pathCount == 0);
    CHECK(f.sampleNo == a.sampleNo);

    a = good;
    a.tracks[0].vx = std::numeric_limits<double>::quiet_NaN();
    f = Predict(a);
    CHECK(!f.valid && f.problems == kForecastProblemInput && f.pathCount == 0);

    a = good;
    a.tracks[0].surfaceVelocity.x = std::numeric_limits<double>::infinity();
    f = Predict(a);
    CHECK(!f.valid && f.problems == kForecastProblemInput && f.pathCount == 0);

    a = good;
    a.tracks[0].x = 126.0; // Finite but outside the playing rect for this radius.
    f = Predict(a);
    CHECK(!f.valid && f.problems == kForecastProblemInput && f.pathCount == 0);

    // A stable reading outside the rect is withheld by the Analysis warning;
    // it must not be confused with a state-2/4 sink animation.
    s = Empty();
    AddBall(s, 0, 125.0, 0.0, 0.0, 0.0);
    a = Analyze(s);
    CHECK(a.snapshotValid && a.warnings == kWarningBallOutsidePlayingArea);
    f = Predict(a);
    CHECK(!f.valid && f.problems == kForecastProblemUnsettled && f.pathCount == 0);

    // A default-constructed Analysis carries no observation at all.
    Analysis blank = {};
    f = Predict(blank);
    CHECK(!f.valid && f.problems == (kForecastProblemSnapshot | kForecastProblemGeometry));
    CHECK(f.pathCount == 0);
}

static void TestTransitionalAnimationsAreNotBodies() {
    Snapshot plain = Empty();
    AddBall(plain, 0, -80.0, 0.0, 30.0, 0.0);
    SpinAsRolling(plain.balls[0]);
    const Analysis baseline = Analyze(plain);
    const TrajectoryForecast baseForecast = Predict(baseline);
    CHECK(baseForecast.valid && baseForecast.pathCount == 1);
    CHECK(baseForecast.paths[0].outcome == kForecastStop);

    Snapshot withAnimation = plain;
    BallSample &sink = AddBall(withAnimation, 4, -60.0, 0.0, 900.0, -700.0);
    sink.state = 4; // Directly in the cue's path, with impossible animation speed.
    BallSample &rail = AddBall(withAnimation, 9, 154.95, 34.0, -350.0, 44.0);
    rail.state = 2;
    rail.spinX = 900.0;
    const Analysis observed = Analyze(withAnimation);
    CHECK(observed.snapshotValid && observed.transitionalCount == 2);
    CHECK(observed.movingBallCount == 1 && observed.trackedBallCount == 1);
    CHECK(!observed.tracks[4].onTable && !observed.tracks[9].onTable);
    CHECK(observed.tracks[4].surfaceVelocity.x == 0.0);
    CHECK(observed.warnings == kWarningNone);
    const TrajectoryForecast f = Predict(observed);
    CHECK(f.valid && f.problems == 0 && f.completed && !f.timedOut);
    CHECK(f.pathCount == 1 && f.paths[0].hasPath && !f.paths[4].hasPath);
    CHECK(!f.paths[9].hasPath && f.inputMovingCount == 1);
    CHECK(f.paths[0].outcome == baseForecast.paths[0].outcome);
    CHECK(f.paths[0].scope == kForecastScopeDirect && f.paths[0].ballContacts == 0);
    CHECK(f.paths[0].railContacts == 0);
    CHECK(Distance(f.paths[0].end, baseForecast.paths[0].end) < 1.0e-9);
    CHECK(std::fabs(f.paths[0].predictedSeconds - baseForecast.paths[0].predictedSeconds) < 1.0e-12);
}

static double CheckPathShape(const TrajectoryForecast &f, int n) {
    const ForecastTrajectory &p = f.paths[n];
    CHECK(p.hasPath && p.pointCount >= 2 && p.pointCount <= kForecastMaxPathPoints);
    CHECK(FiniteVec(p.end) && std::isfinite(p.predictedSeconds));
    CHECK(Distance(p.end, p.points[p.pointCount - 1]) < 1.0e-9);
    CHECK(std::fabs(p.pointSeconds[p.pointCount - 1] - p.predictedSeconds) < 1.0e-9);
    for (int i = 0; i < p.pointCount; i++) {
        CHECK(FiniteVec(p.points[i]) && std::isfinite(p.pointSeconds[i]));
        CHECK(p.pointSeconds[i] >= 0.0 && p.pointSeconds[i] <= kForecastMaxSeconds + 1.0e-9);
        if (i > 0) {
            CHECK(p.pointSeconds[i] >= p.pointSeconds[i - 1]);
            CHECK(Distance(p.points[i], p.points[i - 1]) > 1.0e-7);
        }
    }
    return p.predictedSeconds;
}

static TrajectoryForecast RollingStop() {
    Snapshot s = Empty();
    BallSample &b = AddBall(s, 0, -80.0, 0.0, 30.0, 0.0);
    SpinAsRolling(b);
    return Predict(Analyze(s));
}

static void TestRollingStopAndCounters() {
    const TrajectoryForecast f = RollingStop();
    CHECK(f.valid && f.completed && !f.timedOut && f.problems == 0);
    CHECK(f.inputMovingCount == 1 && f.pathCount == 1 && f.steps > 0);
    CHECK(f.completedPathCount == 1 && f.pocketCandidateCount == 0 && f.unresolvedCount == 0);
    const ForecastTrajectory &p = f.paths[0];
    CHECK(p.number == 0 && p.hasPath && p.outcome == kForecastStop);
    CHECK(p.scope == kForecastScopeDirect && p.pocketIndex == -1);
    CHECK(p.ballContacts == 0 && p.railContacts == 0 && !p.pointsTruncated);
    const double expectedTime = 30.0 / kForecastRollDecel;
    const double expectedDistance = 30.0 * 30.0 / (2.0 * kForecastRollDecel);
    const double time = CheckPathShape(f, 0);
    CHECK(std::fabs(time - expectedTime) < 1.0e-9);
    CHECK(std::fabs(p.end.x - (-80.0 + expectedDistance)) < 0.03);
    CHECK(std::fabs(p.end.y) < 1.0e-9);
    CHECK(std::fabs(f.simulatedSeconds - expectedTime) <= kForecastStepSeconds + 1.0e-12);
    CHECK(f.steps == (int)std::ceil(expectedTime / kForecastStepSeconds - 1.0e-9));
    CHECK(std::fabs(p.pointSeconds[0]) < 1.0e-12);
    CHECK(std::fabs(p.points[0].x + 80.0) < 1.0e-12);
    for (int i = 1; i <= 15; i++) CHECK(!f.paths[i].hasPath);
}

static void TestSlidingFrictionAndFollowSpin() {
    Snapshot rollingSnapshot = Empty();
    BallSample &rb = AddBall(rollingSnapshot, 0, -60.0, -20.0, 30.0, 0.0);
    SpinAsRolling(rb);
    const TrajectoryForecast rolling = Predict(Analyze(rollingSnapshot));

    // No initial spin: the ball skids, friction decelerates translation at
    // 193 and spins it up until the contact rolls. Stop is sooner than rolling.
    Snapshot slidingSnapshot = Empty();
    AddBall(slidingSnapshot, 0, -60.0, -20.0, 30.0, 0.0);
    const TrajectoryForecast sliding = Predict(Analyze(slidingSnapshot));
    CHECK(sliding.valid && sliding.completed && sliding.pathCount == 1);
    const ForecastTrajectory &p = sliding.paths[0];
    CHECK(p.outcome == kForecastStop && p.scope == kForecastScopeDirect);
    CHECK(p.ballContacts == 0 && p.railContacts == 0 && p.pocketIndex == -1);
    const double time = CheckPathShape(sliding, 0);
    const double slipTime = 30.0 / ((1.0 + kForecastSpinTransfer) * kForecastSlideDecel);
    const double releaseSpeed = 30.0 - kForecastSlideDecel * slipTime;
    const double expectedTime = slipTime + releaseSpeed / kForecastRollDecel;
    CHECK(std::fabs(time - expectedTime) < 0.002);
    CHECK(time < rolling.paths[0].predictedSeconds - 0.7);
    CHECK(p.end.x < rolling.paths[0].end.x - 19.0);
    CHECK(p.end.x > -60.0 && p.end.x < -37.0);
    CHECK(std::fabs(p.end.y + 20.0) < 1.0e-9);
    // The sliding spin-up phase is sampled more densely than rolling.
    bool denseSlidingSample = false;
    for (int i = 1; i < p.pointCount; i++) {
        if (p.pointSeconds[i] - p.pointSeconds[i - 1] < 0.02) denseSlidingSample = true;
    }
    CHECK(denseSlidingSample);
}

static void TestBackspinReversesDirection() {
    Snapshot s = Empty();
    BallSample &b = AddBall(s, 0, -40.0, 10.0, 5.0, 0.0);
    b.spinY = 30.0 / kRadius; // surface velocity x = -30, against +5 translation
    const TrajectoryForecast f = Predict(Analyze(s));
    CHECK(f.valid && f.completed && !f.timedOut && f.pathCount == 1);
    const ForecastTrajectory &p = f.paths[0];
    CHECK(p.outcome == kForecastStop && p.scope == kForecastScopeDirect);
    CHECK(p.railContacts == 0 && p.ballContacts == 0 && p.pocketIndex == -1);
    const double time = CheckPathShape(f, 0);
    const double slipTime = 35.0 / ((1.0 + kForecastSpinTransfer) * kForecastSlideDecel);
    const double reverseSpeed = kForecastSlideDecel * slipTime - 5.0;
    CHECK(std::fabs(time - (slipTime + reverseSpeed / kForecastRollDecel)) < 0.006);
    CHECK(std::fabs(p.end.x - (-40.0 - reverseSpeed * reverseSpeed / (2.0 * kForecastRollDecel))) < 0.03);
    CHECK(std::fabs(p.end.y - 10.0) < 1.0e-9);
    double maxX = p.points[0].x;
    for (int i = 1; i < p.pointCount; i++) if (p.points[i].x > maxX) maxX = p.points[i].x;
    CHECK(maxX > -39.97); // Peak of the forward slide is about 0.065 units.
    CHECK(p.end.x < maxX - 0.1);
}

static void TestCushionReboundAndSpinRetention() {
    Snapshot s = Empty();
    BallSample &b = AddBall(s, 0, 80.0, -20.0, 60.0, 0.0);
    SpinAsRolling(b);
    const TrajectoryForecast f = Predict(Analyze(s));
    CHECK(f.valid && f.completed && !f.timedOut && f.pathCount == 1);
    CHECK(f.completedPathCount == 1 && f.unresolvedCount == 0 && f.pocketCandidateCount == 0);
    const ForecastTrajectory &p = f.paths[0];
    CHECK(p.outcome == kForecastStop && p.scope == kForecastScopeRail);
    CHECK(p.railContacts == 1 && p.ballContacts == 0 && p.pocketIndex == -1);
    const double time = CheckPathShape(f, 0);
    CHECK(time > 3.0 && time < 3.1);
    CHECK(std::fabs(p.end.y + 20.0) < 1.0e-9);
    CHECK(p.end.x < 100.0 && p.end.x > 90.0);
    double maxX = p.points[0].x;
    for (int i = 1; i < p.pointCount; i++) if (p.points[i].x > maxX) maxX = p.points[i].x;
    CHECK(std::fabs(maxX - (127.0 - kRadius)) < 0.03);
    CHECK(p.end.x < maxX - 25.0);

    // A vertical bank off the top rail with no pocket at the impact point
    // reverses normal velocity and never becomes a pocket candidate.
    Snapshot bank = Empty();
    BallSample &bb = AddBall(bank, 0, 99.0, 40.0, 0.0, 30.0);
    SpinAsRolling(bb);
    const TrajectoryForecast g = Predict(Analyze(bank));
    CHECK(g.valid && g.completed && g.pathCount == 1);
    CHECK(g.paths[0].outcome == kForecastStop && g.paths[0].scope == kForecastScopeRail);
    CHECK(g.paths[0].railContacts == 1 && g.paths[0].pocketIndex == -1);
    CHECK(g.pocketCandidateCount == 0);
    CheckPathShape(g, 0);
    CHECK(std::fabs(g.paths[0].end.x - 99.0) < 1.0e-9);
    CHECK(g.paths[0].end.y < 59.0 && g.paths[0].end.y > 40.0);
}

static void TestPocketCaptureVersusWall() {
    Snapshot s = Empty();
    const double dx = 130.8 - (-80.0);
    const double dy = -67.3 - (-20.0);
    const double len = std::sqrt(dx * dx + dy * dy);
    BallSample &b = AddBall(s, 0, -80.0, -20.0, 80.0 * dx / len, 80.0 * dy / len);
    SpinAsRolling(b);
    const TrajectoryForecast f = Predict(Analyze(s));
    CHECK(f.valid && f.completed && !f.timedOut && f.problems == 0);
    CHECK(f.pathCount == 1 && f.completedPathCount == 1 && f.pocketCandidateCount == 1);
    CHECK(f.unresolvedCount == 0 && f.inputMovingCount == 1);
    const ForecastTrajectory &p = f.paths[0];
    CHECK(p.outcome == kForecastPocketCandidate && p.pocketIndex == 2);
    CHECK(p.scope == kForecastScopeDirect && p.ballContacts == 0 && p.railContacts == 0);
    const double time = CheckPathShape(f, 0);
    CHECK(time > 3.1 && time < 3.7);
    const double d = std::sqrt((p.end.x - 130.8) * (p.end.x - 130.8) +
                               (p.end.y + 67.3) * (p.end.y + 67.3));
    CHECK(d <= kForecastPocketCaptureRadius + 1.0e-6);
    CHECK(d > kForecastPocketCaptureRadius - 2.0);
    // The capture circle includes the inner mouth, so capture occurs while
    // the centre is still inside the playing rectangle near the rail lip.
    CHECK(p.end.x < 127.0 && p.end.y < -63.5);
    // Capture is an ending event for this path, not a stop or a timer expiry.
    CHECK(f.steps == (int)std::ceil(time / kForecastStepSeconds - 1.0e-9));

    // A slower shot straight at the right rail is a cushion, not a pocket.
    Snapshot wall = Empty();
    BallSample &wb = AddBall(wall, 0, 80.0, -20.0, 40.0, 0.0);
    SpinAsRolling(wb);
    const TrajectoryForecast g = Predict(Analyze(wall));
    CHECK(g.valid && g.completed && g.pathCount == 1 && g.pocketCandidateCount == 0);
    CHECK(g.paths[0].outcome == kForecastStop);
    CHECK(g.paths[0].railContacts >= 1 && g.paths[0].pocketIndex == -1);
    CheckPathShape(g, 0);
}

static void TestEqualMassTransferAndAwakenedPath() {
    Snapshot s = Empty();
    BallSample &cue = AddBall(s, 0, -60.0, 0.0, 40.0, 0.0);
    SpinAsRolling(cue);
    AddBall(s, 1, -20.0, 0.0, 0.0, 0.0); // Stationary object ball with no spin.
    const Analysis a = Analyze(s);
    CHECK(a.movingBallCount == 1 && a.trackedBallCount == 2);
    const TrajectoryForecast f = Predict(a);
    CHECK(f.valid && f.completed && !f.timedOut && f.problems == 0);
    CHECK(f.inputMovingCount == 1 && f.pathCount == 2 && f.completedPathCount == 2);
    CHECK(f.pocketCandidateCount == 0 && f.unresolvedCount == 0);
    CHECK(f.paths[0].outcome == kForecastStop && f.paths[0].scope == kForecastScopeBallContact);
    CHECK(f.paths[1].outcome == kForecastStop && f.paths[1].scope == kForecastScopeBallContact);
    CHECK(f.paths[0].ballContacts == 1 && f.paths[1].ballContacts == 1);
    CHECK(f.paths[0].railContacts == 0 && f.paths[1].railContacts == 0);
    CHECK(f.paths[0].pocketIndex == -1 && f.paths[1].pocketIndex == -1);
    const double t0 = CheckPathShape(f, 0);
    const double t1 = CheckPathShape(f, 1);
    CHECK(t1 > t0); // The struck ball rolls farther and settles after the cue.
    // Awakened ball starts on its contact frame, at its pre-impact position.
    CHECK(f.paths[1].pointSeconds[0] > 0.9 && f.paths[1].pointSeconds[0] < 1.0);
    CHECK(std::fabs(f.paths[1].points[0].y) < 1.0e-9);
    CHECK(f.paths[1].points[0].x >= -20.0 && f.paths[1].points[0].x < -19.0);
    CHECK(f.paths[1].end.x > -10.0 && f.paths[1].end.x < 5.0);
    CHECK(f.paths[0].end.x > -28.0 && f.paths[0].end.x < -20.0);
    CHECK(f.paths[1].end.x > -5.0);
    CHECK(f.paths[1].end.x - f.paths[0].end.x > 2.0 * kRadius);
    CHECK(f.paths[1].pointCount < f.paths[0].pointCount);
    TrajectoryForecast again = Predict(a);
    CHECK(std::memcmp(&f, &again, sizeof(f)) == 0);

    // Resting balls with invalid spin magnitudes are still just obstacles:
    // sampled spin alone never turns a stationary ball into a moving body.
    Snapshot resting = Empty();
    AddBall(resting, 0, -30.0, 0.0, 0.0, 0.0).spinX = 800.0;
    AddBall(resting, 1, -22.399525, 0.0, 0.0, 0.0).spinY = -800.0;
    const TrajectoryForecast idle = Predict(Analyze(resting));
    CHECK(idle.valid && idle.completed && idle.inputMovingCount == 0 && idle.pathCount == 0);
}

static void TestShortCascadeAndSeparation() {
    Snapshot s = Empty();
    BallSample &cue = AddBall(s, 0, -70.0, 0.0, 60.0, 0.0);
    SpinAsRolling(cue);
    AddBall(s, 1, -25.0, 0.0, 0.0, 0.0);
    AddBall(s, 2, -17.399525, 0.0, 0.0, 0.0); // Touching ball 1 (2*r = 7.60095).
    const TrajectoryForecast f = Predict(Analyze(s));
    CHECK(f.valid && f.completed && !f.timedOut && f.problems == 0);
    CHECK(f.pathCount == 3 && f.completedPathCount == 3);
    CHECK(f.pocketCandidateCount == 0 && f.unresolvedCount == 0);
    for (int i = 0; i < 3; i++) {
        CHECK(f.paths[i].hasPath && f.paths[i].outcome == kForecastStop);
        CHECK(f.paths[i].scope == kForecastScopeBallContact);
        CHECK(f.paths[i].ballContacts >= 1);
        CHECK(f.paths[i].railContacts == 0 && f.paths[i].pocketIndex == -1);
        CheckPathShape(f, i);
    }
    CHECK(f.paths[1].pointSeconds[0] > 0.0);
    CHECK(f.paths[2].pointSeconds[0] >= f.paths[1].pointSeconds[0]);
    CHECK(f.paths[0].end.x < f.paths[1].end.x && f.paths[1].end.x < f.paths[2].end.x);
    // The last ball carries the chain away; final centres stay separated.
    CHECK(f.paths[2].end.x - f.paths[1].end.x > 2.0 * kRadius);
    CHECK(f.paths[1].end.x - f.paths[0].end.x > 2.0 * kRadius);
    CHECK(f.paths[1].ballContacts > f.paths[2].ballContacts);
    TrajectoryForecast again = Predict(Analyze(s));
    CHECK(std::memcmp(&f, &again, sizeof(f)) == 0);
}

static void TestPathCapAndTimeLimitGuards() {
    Snapshot s = Empty();
    BallSample &b = AddBall(s, 0, -80.0, 0.0, 3000.0, 0.0);
    SpinAsRolling(b);
    const TrajectoryForecast f = Predict(Analyze(s));
    CHECK(f.valid && f.timedOut && !f.completed && f.problems == 0);
    CHECK(f.inputMovingCount == 1 && f.pathCount == 1);
    CHECK(f.steps == kForecastMaxSteps && f.steps == 9600);
    CHECK(std::fabs(f.simulatedSeconds - kForecastMaxSeconds) < 1.0e-9);
    const ForecastTrajectory &p = f.paths[0];
    CHECK(p.outcome == kForecastTimeLimit && p.hasPath);
    CHECK(p.pointCount == kForecastMaxPathPoints && p.pointsTruncated);
    CHECK(f.completedPathCount == 0 && f.unresolvedCount == 0 && f.pocketCandidateCount == 0);
    CHECK(std::fabs(p.predictedSeconds - kForecastMaxSeconds) < 1.0e-9);
    CHECK(p.railContacts > 1 && std::isfinite(p.end.x) && std::isfinite(p.end.y));
    for (int i = 0; i < p.pointCount; i++) {
        CHECK(std::isfinite(p.points[i].x) && std::isfinite(p.points[i].y));
        CHECK(std::isfinite(p.pointSeconds[i]));
        CHECK(p.pointSeconds[i] >= 0.0 && p.pointSeconds[i] <= kForecastMaxSeconds + 1.0e-9);
        CHECK(std::fabs(p.points[i].x) <= 127.0 && std::fabs(p.points[i].y) <= 63.5);
        if (i > 0) {
            CHECK(p.pointSeconds[i] > p.pointSeconds[i - 1]);
            CHECK(Distance(p.points[i], p.points[i - 1]) > 1.0e-7);
        }
    }
    CHECK(p.points[p.pointCount - 1].x == p.end.x && p.points[p.pointCount - 1].y == p.end.y);
    CHECK(p.pointSeconds[p.pointCount - 1] == p.predictedSeconds);
}

int main() {
    TestModelConstantsAndOutcomeNames();
    TestStationaryNoWriteAndDeterminism();
    TestInvalidInputsWithholdAndClear();
    TestTransitionalAnimationsAreNotBodies();
    TestRollingStopAndCounters();
    TestSlidingFrictionAndFollowSpin();
    TestBackspinReversesDirection();
    TestCushionReboundAndSpinRetention();
    TestPocketCaptureVersusWall();
    TestEqualMassTransferAndAwakenedPath();
    TestShortCascadeAndSeparation();
    TestPathCapAndTimeLimitGuards();
    if (gFailures != 0) {
        std::printf("trajectory_prediction_test: %d checks, %d failures\n", gChecks, gFailures);
        return 1;
    }
    std::printf("trajectory_prediction_test: %d checks passed\n", gChecks);
    return 0;
}
