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
    CHECK(kGuidelineCushionNormal == 0.79);
    CHECK(kGuidelineCushionTangentGain == 0.166);
    CHECK(kGuidelineCushionFriction == 0.09);
    CHECK(kGuidelineCushionRollInertia == 6.0);
    CHECK(kGuidelineCushionSpinCoupling == -0.533);
    CHECK(kGuidelineCushionSpinRetention == 0.958);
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

// Frozen raw-telemetry boundaries from the four supplied 56.36.1 traces.
// powerMode is deliberately absent: it is zero on ordinary local aiming and
// one only for slider interaction, so it cannot decide ownership or visibility.
static void TestPlayerOneCueOwnershipBoundaries() {
    struct RawBoundary {
        const char *trace;
        int sample;
        double mode;
        double entered;
        double cueEnabled;
        double aimEnabled;
        double inputActive;
        bool visible;
    };
    static const RawBoundary boundaries[] = {
        // Menus and loading screens: partial racks, rejected snapshots or
        // unaccepted modes are never eligible even with cue flags asserted.
        {"T1", 693, 12, 1, 1, 1, 1, false},
        {"T4", 1032, 12, 1, 1, 1, 1, false},
        {"T4", 1, -1, 0, 0, 0, 0, false},
        {"T3", 211, 16, 1, 0, 1, 0, false},
        // Local ordinary aiming and local slider pulls (pm 0, then pm 1):
        // the live cue flags are identical, so both stay visible.
        {"T4", 2966, 7, 1, 1, 1, 1, true},
        {"T4", 4366, 7, 1, 1, 1, 1, true},
        {"T4", 3277, 7, 1, 1, 1, 1, true},
        {"T4", 4367, 7, 1, 0, 1, 0, false},
        {"T3", 610, 7, 1, 1, 1, 1, true},
        {"T3", 831, 7, 1, 1, 1, 1, true},
        {"T3", 834, 7, 1, 0, 1, 0, false},
        {"T3", 1326, 7, 1, 1, 1, 1, true},
        {"T3", 1759, 7, 1, 0, 1, 0, false},
        {"T3", 2134, 7, 1, 1, 1, 1, true},
        {"T3", 2367, 7, 1, 1, 1, 1, true},
        {"T3", 3030, 7, 1, 1, 1, 1, true},
        {"T1", 2199, 5, 1, 1, 1, 1, true},
        {"T1", 2849, 7, 1, 1, 1, 1, true},
        {"T1", 4640, 7, 1, 1, 1, 1, true},
        {"T1", 4644, 7, 1, 0, 1, 0, false},
        {"T1", 5446, 7, 1, 1, 1, 1, true},
        {"T1", 5916, 7, 1, 0, 1, 0, false},
        {"T1", 6836, 7, 1, 1, 1, 1, true},
        // Opponent turns keep en/aimEnabled/inputActive all asserted while
        // their cue moves and pulls. Local ownership is the deciding bit.
        {"T4", 4746, 7, 0, 1, 1, 1, false},
        {"T4", 4822, 7, 0, 1, 1, 1, false},
        {"T4", 5478, 7, 0, 1, 1, 1, false},
        {"T4", 6142, 7, 0, 1, 1, 1, false},
        {"T4", 6248, 7, 0, 0, 1, 0, false},
        {"T4", 7000, 7, 0, 1, 1, 1, false},
        {"T3", 1305, 7, 0, 1, 1, 1, false},
        {"T3", 1252, 7, 0, 1, 1, 1, false},
        {"T1", 4666, 7, 0, 1, 1, 1, false},
        {"T1", 4699, 7, 0, 1, 1, 1, false},
        {"T1", 6281, 7, 0, 1, 1, 1, false},
        {"T1", 8111, 7, 0, 1, 1, 1, false},
    };
    for (size_t i = 0; i < sizeof(boundaries) / sizeof(boundaries[0]); i++) {
        const RawBoundary &b = boundaries[i];
        const bool got = GuidelinePlayerOneIsUsingCue(
            b.mode, b.entered, b.cueEnabled, b.aimEnabled, b.inputActive);
        CHECK(got == b.visible);
        if (got != b.visible) std::printf("  boundary %s s%d\n", b.trace, b.sample);
    }
    CHECK(GuidelinePlayerOneIsUsingCue(5, 1, 1, 1, 1));
    CHECK(!GuidelinePlayerOneIsUsingCue(6, 1, 1, 1, 1));
    CHECK(!GuidelinePlayerOneIsUsingCue(7.01, 1, 1, 1, 1));
    CHECK(!GuidelinePlayerOneIsUsingCue(NAN, 1, 1, 1, 1));
    CHECK(!GuidelinePlayerOneIsUsingCue(7, NAN, 1, 1, 1));
    CHECK(!GuidelinePlayerOneIsUsingCue(7, 1, NAN, 1, 1));
    CHECK(!GuidelinePlayerOneIsUsingCue(7, 1, 1, NAN, 1));
    CHECK(!GuidelinePlayerOneIsUsingCue(7, 1, 1, 1, NAN));
    CHECK(!GuidelinePlayerOneIsUsingCue(7, 1, 1, 1, 0));
    CHECK(!GuidelinePlayerOneIsUsingCue(7, 1, 1, 0, 1));
    CHECK(!GuidelinePlayerOneIsUsingCue(7, 1, 0, 1, 1));
    CHECK(!GuidelinePlayerOneIsUsingCue(INFINITY, 1, 1, 1, 1));
}

static void TestAimPreviewPowerIsExplicitAndSeparateFromPhysics() {
    bool preview = true;
    CHECK(kGuidelineAimOnlyPreviewPower > 0.0 && kGuidelineAimOnlyPreviewPower <= 1.0);
    CHECK(GuidelineRolloutPower(0.0, &preview) == kGuidelineAimOnlyPreviewPower);
    CHECK(preview);
    preview = false;
    CHECK(GuidelineRolloutPower(-0.0, &preview) == kGuidelineAimOnlyPreviewPower);
    CHECK(preview);

    // Even a sampled power numerically equal to the preview effort is real
    // sampled power, not a preview. Positive, negative and out-of-range values
    // are passed through for the physical rollout/validator to handle.
    static const double sampled[] = {0.0001, 0.019601, 0.25, 0.5, 1.0, -0.1, 1.1};
    for (size_t i = 0; i < sizeof(sampled) / sizeof(sampled[0]); i++) {
        preview = true;
        CHECK(GuidelineRolloutPower(sampled[i], &preview) == sampled[i]);
        CHECK(!preview);
    }
    const double nan = std::numeric_limits<double>::quiet_NaN();
    const double inf = std::numeric_limits<double>::infinity();
    preview = true;
    CHECK(std::isnan(GuidelineRolloutPower(nan, &preview)) && !preview);
    preview = true;
    CHECK(std::isinf(GuidelineRolloutPower(inf, &preview)) && !preview);
    CHECK(GuidelineRolloutPower(0.0, NULL) == kGuidelineAimOnlyPreviewPower);

    // The pure predictor remains exact at sampled zero power.
    Snapshot s = Empty();
    AddBall(s, 0, -60.0, 0.0);
    AddBall(s, 1, 20.0, 30.0);
    AddBall(s, 9, -20.0, -30.0);
    const Analysis a = Analyze(s);
    const PreShotForecast zero = Predict(a, 0.0, 0.0);
    CHECK(zero.valid && zero.completed && zero.movingPathCount == 0);
    CHECK(zero.power == 0.0 && zero.sampledPower == 0.0 && !zero.aimOnlyPreview);
    CHECK(zero.launchSpeed == 0.0);

    // Display wiring (mirrors the producer): ordinary aiming at sampled zero
    // gets a nonzero, direction-sensitive preview while retaining provenance.
    preview = false;
    const double previewPower = GuidelineRolloutPower(0.0, &preview);
    PreShotForecast shown = Predict(a, 0.0, previewPower);
    shown.sampledPower = 0.0;
    shown.aimOnlyPreview = preview;
    CHECK(shown.valid && shown.completed && shown.movingPathCount == 1);
    CHECK(shown.power == kGuidelineAimOnlyPreviewPower && shown.sampledPower == 0.0);
    CHECK(shown.aimOnlyPreview);
    CHECK(shown.launchSpeed == GuidelineLaunchSpeed(kGuidelineAimOnlyPreviewPower));
    CHECK(shown.paths[0].hasPath && shown.paths[0].pointCount >= 2);
    CHECK(shown.paths[0].end.x > a.tracks[0].x);
    const PreShotForecast aimedElsewhere = Predict(a, 0.20, previewPower);
    CHECK(aimedElsewhere.valid && aimedElsewhere.movingPathCount == 1);
    CHECK(Distance(shown.paths[0].end, aimedElsewhere.paths[0].end) > 1.0);

    // Any positive sampled power replaces the preview with that actual value.
    preview = true;
    const double weakPower = GuidelineRolloutPower(0.10, &preview);
    PreShotForecast weak = Predict(a, 0.0, weakPower);
    weak.sampledPower = 0.10;
    weak.aimOnlyPreview = preview;
    CHECK(weak.valid && weak.movingPathCount == 1 && !weak.aimOnlyPreview);
    CHECK(weak.power == 0.10 && weak.sampledPower == 0.10);
    CHECK(weak.launchSpeed == GuidelineLaunchSpeed(0.10));
    CHECK(weak.launchSpeed < shown.launchSpeed);
    CHECK(Distance(weak.paths[0].end, shown.paths[0].end) > 1.0);

    // Whole-frame copy retains both values; clearing removes the preview too.
    PreShotForecast display = {};
    CHECK(CommitValidGuidelineForecast(&display, &shown));
    CHECK(display.power == kGuidelineAimOnlyPreviewPower && display.sampledPower == 0.0);
    CHECK(display.aimOnlyPreview && display.movingPathCount == 1);
    CHECK(CommitValidGuidelineForecast(&display, &weak));
    CHECK(display.power == 0.10 && display.sampledPower == 0.10 && !display.aimOnlyPreview);
    CHECK(!CommitValidGuidelineForecast(&display, NULL));
    CHECK(!display.valid && display.power == 0.0 && display.sampledPower == 0.0);
    CHECK(!display.aimOnlyPreview);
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

static void TestEnlargedMarkersAndPocketZoneMeasurements() {
    // v8.8.0 enlarges the endpoint circles without changing identity styling.
    CHECK(kGuidelineEndpointFilledRadiusPoints == 6.2);
    CHECK(kGuidelineEndpointOutlineRadiusPoints == 7.4);
    CHECK(kGuidelineEndpointOutlineStrokePoints == 2.6);
    CHECK(kGuidelineEndpointFilledRadiusPoints > 3.1);
    CHECK(kGuidelineEndpointOutlineRadiusPoints > 4.2);
    CHECK(kGuidelineEndpointOutlineStrokePoints > 1.9);
    CHECK(kGuidelineEndpointFilledRadiusPoints == 2.0 * 3.1);
    CHECK(kGuidelineEndpointOutlineRadiusPoints > kGuidelineEndpointFilledRadiusPoints);
    CHECK(kGuidelinePocketGreenRadiusPoints == 20.5);
    CHECK(kGuidelinePocketGreenWithRedRadiusPoints == 16.5);
    CHECK(kGuidelinePocketRedRadiusPoints == 22.0);
    CHECK(kGuidelinePocketZoneStrokePoints == 3.4);
    CHECK(kGuidelinePocketGreenWithRedRadiusPoints < kGuidelinePocketGreenRadiusPoints);
    CHECK(kGuidelinePocketGreenRadiusPoints < kGuidelinePocketRedRadiusPoints);
    CHECK(kGuidelinePocketZoneStrokePoints > kGuidelineEndpointOutlineStrokePoints);
    for (int n = 0; n <= 8; n++) CHECK(GuidelineMarkerStyleForBall(n) == kGuidelineMarkerFilled);
    for (int n = 9; n <= 15; n++) CHECK(GuidelineMarkerStyleForBall(n) == kGuidelineMarkerOutline);
}

static void TestOwnershipVocabulary() {
    CHECK(GuidelineGroupFromClassification(1.0) == kGuidelineGroupSolids);
    CHECK(GuidelineGroupFromClassification(2.0) == kGuidelineGroupStripes);
    CHECK(GuidelineGroupFromClassification(0.0) == kGuidelineGroupOpenOrUnassigned);
    CHECK(GuidelineGroupFromClassification(3.0) == kGuidelineGroupOpenOrUnassigned);
    CHECK(GuidelineGroupFromClassification(4.0) == kGuidelineGroupOpenOrUnassigned);
    CHECK(GuidelineGroupFromClassification(-1.0) == kGuidelineGroupOpenOrUnassigned);
    CHECK(GuidelineGroupFromClassification(std::numeric_limits<double>::quiet_NaN()) ==
          kGuidelineGroupOpenOrUnassigned);
    CHECK(GuidelineGroupForBallNumber(0) == kGuidelineGroupOpenOrUnassigned);
    for (int n = 1; n <= 7; n++) CHECK(GuidelineGroupForBallNumber(n) == kGuidelineGroupSolids);
    CHECK(GuidelineGroupForBallNumber(8) == kGuidelineGroupOpenOrUnassigned);
    for (int n = 9; n <= 15; n++) CHECK(GuidelineGroupForBallNumber(n) == kGuidelineGroupStripes);
    CHECK(GuidelineGroupForBallNumber(16) == kGuidelineGroupOpenOrUnassigned);
    CHECK(std::string(GuidelineGroupName(kGuidelineGroupOpenOrUnassigned)) == "open_or_unassigned");
    CHECK(std::string(GuidelineGroupName(kGuidelineGroupSolids)) == "solids");
    CHECK(std::string(GuidelineGroupName(kGuidelineGroupStripes)) == "stripes");
    CHECK(std::string(GuidelineGroupName(999)) == "open_or_unassigned");
    CHECK(std::string(GuidelinePocketZoneName(0)) == "none");
    CHECK(std::string(GuidelinePocketZoneName(1)) == "legal");
    CHECK(std::string(GuidelinePocketZoneName(2)) == "illegal");
    CHECK(std::string(GuidelinePocketZoneName(3)) == "legal_and_illegal");
    CHECK(std::string(GuidelinePocketZoneName(3 | 0xF0)) == "legal_and_illegal");
    CHECK(std::string(GuidelinePocketZoneName(4)) == "none");
}

static void TestPocketZonesFollowShooterOwnership() {
    Snapshot s = Empty();
    AddBall(s, 0, -30.0, 20.0);
    AddBall(s, 1, -60.0, 30.0);
    AddBall(s, 2, -80.0, 20.0);
    AddBall(s, 8, 0.0, 35.0);
    AddBall(s, 9, 60.0, -30.0);
    AddBall(s, 10, 80.0, -20.0);
    const Analysis a = Analyze(s);
    PreShotForecast f = Predict(a, 0.37, 0.0);
    CHECK(f.valid && f.onTableCount == 6);
    // Keep real resting paths, then mark six candidate cases explicitly so
    // every legality branch is tested without depending on a lucky bank shot.
    f.paths[1].outcome = kForecastPocketCandidate;
    f.paths[1].pocketIndex = 0; // solid, legal to solids
    f.paths[9].outcome = kForecastPocketCandidate;
    f.paths[9].pocketIndex = 1; // stripe, illegal to solids
    f.paths[8].outcome = kForecastPocketCandidate;
    f.paths[8].pocketIndex = 2; // eight while solids remain, illegal
    f.paths[0].outcome = kForecastPocketCandidate;
    f.paths[0].pocketIndex = 3; // cue scratch, always illegal
    f.paths[2].outcome = kForecastPocketCandidate;
    f.paths[2].pocketIndex = 4; // solid, legal
    f.paths[10].outcome = kForecastPocketCandidate;
    f.paths[10].pocketIndex = 4; // stripe, illegal; same pocket has both
    f.pocketCandidateCount = 6;
    AnnotateGuidelinePocketZones(&f, a.geometry, kGuidelineGroupSolids);
    CHECK(f.pocketZoneRulesEvaluated && !f.pocketZoneOpenTable && !f.pocketZoneEightLegal);
    CHECK(f.pocketZoneShooterGroup == kGuidelineGroupSolids);
    CHECK(f.legalPocketCandidateCount == 2 && f.illegalPocketCandidateCount == 4);
    CHECK(f.pocketZoneMask[0] == kGuidelinePocketZoneLegal);
    CHECK(f.pocketZoneMask[1] == kGuidelinePocketZoneIllegal);
    CHECK(f.pocketZoneMask[2] == kGuidelinePocketZoneIllegal);
    CHECK(f.pocketZoneMask[3] == kGuidelinePocketZoneIllegal);
    CHECK(f.pocketZoneMask[4] == (kGuidelinePocketZoneLegal | kGuidelinePocketZoneIllegal));
    CHECK(f.pocketZoneMask[5] == kGuidelinePocketZoneNone);
    for (int p = 0; p < kMaxPockets; p++) {
        CHECK(f.pocketZoneCenters[p].x == a.geometry.pocketCenters[p].x);
        CHECK(f.pocketZoneCenters[p].y == a.geometry.pocketCenters[p].y);
    }
    // Repeating the same annotation is idempotent.
    const PreShotForecast once = f;
    AnnotateGuidelinePocketZones(&f, a.geometry, kGuidelineGroupSolids);
    CHECK(std::memcmp(&once, &f, sizeof(f)) == 0);
    // The same physical rollout flips colours when the shooter owns stripes.
    AnnotateGuidelinePocketZones(&f, a.geometry, kGuidelineGroupStripes);
    CHECK(f.pocketZoneShooterGroup == kGuidelineGroupStripes);
    CHECK(!f.pocketZoneOpenTable && !f.pocketZoneEightLegal);
    CHECK(f.legalPocketCandidateCount == 2 && f.illegalPocketCandidateCount == 4);
    CHECK(f.pocketZoneMask[0] == kGuidelinePocketZoneIllegal);
    CHECK(f.pocketZoneMask[1] == kGuidelinePocketZoneLegal);
    CHECK(f.pocketZoneMask[2] == kGuidelinePocketZoneIllegal);
    CHECK(f.pocketZoneMask[3] == kGuidelinePocketZoneIllegal);
    CHECK(f.pocketZoneMask[4] == (kGuidelinePocketZoneLegal | kGuidelinePocketZoneIllegal));
    CHECK(f.pocketZoneMask[5] == kGuidelinePocketZoneNone);
    // Open table: any coloured ball is a legal object; eight and scratch are not.
    AnnotateGuidelinePocketZones(&f, a.geometry, kGuidelineGroupOpenOrUnassigned);
    CHECK(f.pocketZoneRulesEvaluated && f.pocketZoneOpenTable && !f.pocketZoneEightLegal);
    CHECK(f.pocketZoneShooterGroup == kGuidelineGroupOpenOrUnassigned);
    CHECK(f.legalPocketCandidateCount == 4 && f.illegalPocketCandidateCount == 2);
    CHECK(f.pocketZoneMask[0] == kGuidelinePocketZoneLegal);
    CHECK(f.pocketZoneMask[1] == kGuidelinePocketZoneLegal);
    CHECK(f.pocketZoneMask[2] == kGuidelinePocketZoneIllegal);
    CHECK(f.pocketZoneMask[3] == kGuidelinePocketZoneIllegal);
    CHECK(f.pocketZoneMask[4] == kGuidelinePocketZoneLegal); // both coloured on an open table
    // Unrecognised ownership is open; invalid pointers and invalid forecasts
    // fail closed and never retain stale rings from an earlier annotation.
    AnnotateGuidelinePocketZones(&f, a.geometry, 999);
    CHECK(f.pocketZoneShooterGroup == kGuidelineGroupOpenOrUnassigned && f.pocketZoneOpenTable);
    CHECK(f.legalPocketCandidateCount == 4 && f.illegalPocketCandidateCount == 2);
    AnnotateGuidelinePocketZones(NULL, a.geometry, kGuidelineGroupSolids);
    f.valid = false;
    AnnotateGuidelinePocketZones(&f, a.geometry, kGuidelineGroupSolids);
    CHECK(!f.pocketZoneRulesEvaluated && !f.pocketZoneOpenTable && !f.pocketZoneEightLegal);
    CHECK(f.pocketZoneShooterGroup == kGuidelineGroupOpenOrUnassigned);
    CHECK(f.legalPocketCandidateCount == 0 && f.illegalPocketCandidateCount == 0);
    for (int p = 0; p < kMaxPockets; p++) {
        CHECK(f.pocketZoneMask[p] == 0);
        CHECK(f.pocketZoneCenters[p].x == 0.0 && f.pocketZoneCenters[p].y == 0.0);
    }
    f.valid = true;
    TableGeometry bad = a.geometry;
    bad.pocketCenters[2].x = std::numeric_limits<double>::quiet_NaN();
    AnnotateGuidelinePocketZones(&f, bad, kGuidelineGroupStripes);
    CHECK(!f.pocketZoneRulesEvaluated && f.legalPocketCandidateCount == 0 &&
          f.illegalPocketCandidateCount == 0);
    for (int p = 0; p < kMaxPockets; p++) CHECK(f.pocketZoneMask[p] == 0);
}

static void TestEightBecomesLegalOnlyAfterGroupCleared() {
    Snapshot s = Empty();
    AddBall(s, 0, -30.0, 20.0);
    AddBall(s, 8, 0.0, 35.0);
    AddBall(s, 9, 60.0, -30.0);
    const Analysis a = Analyze(s);
    PreShotForecast f = Predict(a, 0.37, 0.0);
    CHECK(f.valid && f.paths[8].hasPath && !f.paths[1].hasPath);
    f.paths[8].outcome = kForecastPocketCandidate;
    f.paths[8].pocketIndex = 2;
    f.paths[9].outcome = kForecastPocketCandidate;
    f.paths[9].pocketIndex = 1;
    f.paths[0].outcome = kForecastPocketCandidate;
    f.paths[0].pocketIndex = 3;
    f.pocketCandidateCount = 3;
    // All seven solids are off table at rollout start: eight is legal to solids.
    // The opponent's stripe is still illegal on this shot.
    AnnotateGuidelinePocketZones(&f, a.geometry, kGuidelineGroupSolids);
    CHECK(f.pocketZoneRulesEvaluated && !f.pocketZoneOpenTable && f.pocketZoneEightLegal);
    CHECK(f.legalPocketCandidateCount == 1 && f.illegalPocketCandidateCount == 2);
    CHECK(f.pocketZoneMask[2] == kGuidelinePocketZoneLegal);
    CHECK(f.pocketZoneMask[1] == kGuidelinePocketZoneIllegal);
    CHECK(f.pocketZoneMask[3] == kGuidelinePocketZoneIllegal);
    // Stripes remain on table, so the eight is not yet legal to stripes.
    AnnotateGuidelinePocketZones(&f, a.geometry, kGuidelineGroupStripes);
    CHECK(!f.pocketZoneEightLegal);
    CHECK(f.legalPocketCandidateCount == 1 && f.illegalPocketCandidateCount == 2);
    CHECK(f.pocketZoneMask[1] == kGuidelinePocketZoneLegal);
    CHECK(f.pocketZoneMask[2] == kGuidelinePocketZoneIllegal);
    CHECK(f.pocketZoneMask[3] == kGuidelinePocketZoneIllegal);
    // Open table does not promote the eight even when one group is absent.
    AnnotateGuidelinePocketZones(&f, a.geometry, kGuidelineGroupOpenOrUnassigned);
    CHECK(f.pocketZoneOpenTable && !f.pocketZoneEightLegal);
    CHECK(f.legalPocketCandidateCount == 1 && f.illegalPocketCandidateCount == 2);
    CHECK(f.pocketZoneMask[2] == kGuidelinePocketZoneIllegal);
    // Non-candidate outcomes never create a zone, even with a stale index.
    f.paths[8].outcome = kForecastTimeLimit;
    f.paths[9].outcome = kForecastRailUnresolved;
    f.paths[0].outcome = kGuidelineResting;
    AnnotateGuidelinePocketZones(&f, a.geometry, kGuidelineGroupSolids);
    CHECK(f.pocketZoneEightLegal);
    CHECK(f.legalPocketCandidateCount == 0 && f.illegalPocketCandidateCount == 0);
    for (int p = 0; p < kMaxPockets; p++) CHECK(f.pocketZoneMask[p] == 0);
    // Out-of-range candidate pocket indices are ignored, never written.
    f.paths[8].outcome = kForecastPocketCandidate;
    f.paths[8].pocketIndex = -1;
    AnnotateGuidelinePocketZones(&f, a.geometry, kGuidelineGroupSolids);
    CHECK(f.legalPocketCandidateCount == 0 && f.illegalPocketCandidateCount == 0);
    f.paths[8].pocketIndex = kMaxPockets;
    AnnotateGuidelinePocketZones(&f, a.geometry, kGuidelineGroupSolids);
    CHECK(f.legalPocketCandidateCount == 0 && f.illegalPocketCandidateCount == 0);
}

static void TestForecastRepresentsOnlyCurrentAim() {
    Snapshot s = Empty();
    AddBall(s, 0, -60.0, 0.0);
    AddBall(s, 1, 80.0, 0.0);
    const Analysis a = Analyze(s);
    PreShotForecast first = Predict(a, 0.0, 0.20);
    CHECK(first.valid);
    AnnotateGuidelinePocketZones(&first, a.geometry, kGuidelineGroupOpenOrUnassigned);
    PreShotForecast display;
    std::memset(&display, 0xA5, sizeof(display));
    CHECK(CommitValidGuidelineForecast(&display, &first));
    CHECK(std::memcmp(&display, &first, sizeof(display)) == 0);
    const PreShotForecast firstCopy = display;
    PreShotForecast cleared = {};

    // A rejected candidate cannot leave the earlier aim, endpoints, markers or
    // pocket rings on screen. It replaces the display with the cleared value.
    Analysis broken = a;
    broken.tracks[0].moving = true;
    PreShotForecast rejected = Predict(broken, 0.4, 0.60);
    CHECK(!rejected.valid);
    CHECK(!CommitValidGuidelineForecast(&display, &rejected));
    CHECK(std::memcmp(&display, &cleared, sizeof(display)) == 0);
    CHECK(display.pathCount == 0 && display.pocketCandidateCount == 0);
    CHECK(display.pocketZoneMask[0] == 0 && display.pocketZoneMask[1] == 0);
    CHECK(!display.paths[0].hasPath && display.paths[0].pointCount == 0);

    // A caller may hand over a stale or partly overwritten buffer. Only its
    // validity decides whether it can be shown; a false one still clears all.
    CHECK(CommitValidGuidelineForecast(&display, &first));
    rejected.valid = false;
    std::memset(&rejected.paths[0].end, 0x5A, 1);
    rejected.problems = 0xDEADBEEF;
    rejected.pathCount = 99;
    CHECK(!CommitValidGuidelineForecast(&display, &rejected));
    CHECK(std::memcmp(&display, &cleared, sizeof(display)) == 0);

    // Release, motion, hold and turn end supply no candidate. No old frame
    // survives that notification and can reappear later.
    CHECK(CommitValidGuidelineForecast(&display, &first));
    CHECK(!CommitValidGuidelineForecast(&display, NULL));
    CHECK(std::memcmp(&display, &cleared, sizeof(display)) == 0);
    CHECK(!CommitValidGuidelineForecast(NULL, &first));

    // Every valid aim replaces the previous one whole, including ownership.
    PreShotForecast second = Predict(a, 0.12, 0.20);
    CHECK(second.valid && second.aimRadians != first.aimRadians);
    AnnotateGuidelinePocketZones(&second, a.geometry, kGuidelineGroupSolids);
    CHECK(CommitValidGuidelineForecast(&display, &first));
    CHECK(std::memcmp(&display, &firstCopy, sizeof(display)) == 0);
    CHECK(CommitValidGuidelineForecast(&display, &second));
    CHECK(std::memcmp(&display, &second, sizeof(display)) == 0);
    CHECK(std::memcmp(&display, &firstCopy, sizeof(display)) != 0);
    CHECK(display.aimRadians == 0.12 && display.power == 0.20);
    CHECK(display.pocketZoneShooterGroup == kGuidelineGroupSolids);
}

// Frozen geometry and launch inputs from one held-out raw sample. This locks
// the measured-rail spin response and its effect on the following ball-ball
// contact. It is a regression corridor, not a claim that long cascades predict
// the eventual pockets or that every shot follows this trace.
static void TestMeasuredBankSpinCorridor() {
    static const double pin[16][3] = {
        {0, 118.821487778, -23.099222417},
        {1, -106.462830478, -44.514565560},
        {2, 84.776406011, -24.984486894},
        {3, 51.602207156, -4.169989304},
        {4, 38.813642116, -10.958566853},
        {5, 48.061764424, 32.106742115},
        {6, 31.743993391, 27.454190491},
        {7, 91.838655377, -38.295711704},
        {8, -23.380652769, 51.682488177},
        {9, -24.573978583, -34.666849779},
        {10, 44.450295087, -40.865867525},
        {11, -121.283376968, -21.055848295},
        {12, -93.986591423, 8.981939923},
        {13, 89.426153071, 38.998448340},
        {14, 82.556261089, -0.627166886},
        {15, -40.784323647, 39.072960327},
    };
    Snapshot s = Empty(6242);
    for (int n = 0; n < 16; n++) AddBall(s, (int)pin[n][0], pin[n][1], pin[n][2]);
    const Analysis a = Analyze(s);
    const PreShotForecast f = Predict(a, 2.864955476985, 1.0);
    CHECK(f.valid && f.completed && !f.timedOut && f.problems == 0);
    CHECK(f.onTableCount == 16 && f.pathCount == 16 && f.movingPathCount == 13);
    const ForecastTrajectory &stripe = f.paths[3];
    CHECK(stripe.hasPath && stripe.scope == kForecastScopeBallContact);
    CHECK(stripe.railContacts == 4 && stripe.ballContacts == 4);
    // (forecast seconds, x, y): launch contact, left-rail and top-rail spin
    // responses, then the B3-B8-B5 contact sequence. Position tolerance covers
    // only the four-decimal rounding of this frozen expected table.
    static const double corridor[][3] = {
        {0.095417, 51.6022, -4.1700},
        {0.362083, -105.5864, 37.0659},
        {0.393750, -123.1995, 41.7291},
        {0.410417, -115.8732, 43.7572},
        {0.527083, -66.0230, 57.5108},
        {0.546667, -57.9013, 59.6995},
        {0.563333, -51.3475, 58.2184},
        {0.616667, -30.6936, 53.6480},
        {0.633333, -30.5046, 53.9269},
    };
    for (size_t k = 0; k < sizeof(corridor) / sizeof(corridor[0]); k++) {
        int found = -1;
        for (int i = 0; i < stripe.pointCount; i++) {
            if (std::fabs(stripe.pointSeconds[i] - corridor[k][0]) < 6.0e-7) {
                found = i;
                break;
            }
        }
        CHECK(found >= 0);
        if (found < 0) continue;
        CHECK(std::fabs(stripe.points[found].x - corridor[k][1]) < 0.002);
        CHECK(std::fabs(stripe.points[found].y - corridor[k][2]) < 0.002);
    }
}

static void TestRealPocketCandidateGetsWarningThroughAnnotation() {
    Snapshot s = Empty();
    AddBall(s, 0, -60.0, 0.0);
    const Analysis a = Analyze(s);
    const double aim = std::atan2(-72.0, 60.0) + 2.0 * kPi; // into the bottom middle pocket
    const PreShotForecast rolled = Predict(a, aim, 0.20);
    CHECK(rolled.valid && rolled.completed && rolled.pocketCandidateCount == 1);
    CHECK(rolled.paths[0].hasPath && rolled.paths[0].outcome == kForecastPocketCandidate);
    CHECK(rolled.paths[0].pocketIndex == 1);
    // Raw prediction has no ownership input and therefore no visual verdict.
    CHECK(rolled.pocketZoneShooterGroup == 0 && !rolled.pocketZoneRulesEvaluated);
    CHECK(rolled.legalPocketCandidateCount == 0 && rolled.illegalPocketCandidateCount == 0);
    PreShotForecast annotated = rolled;
    AnnotateGuidelinePocketZones(&annotated, a.geometry, kGuidelineGroupOpenOrUnassigned);
    CHECK(annotated.pocketZoneRulesEvaluated && annotated.pocketZoneOpenTable);
    CHECK(annotated.legalPocketCandidateCount == 0 && annotated.illegalPocketCandidateCount == 1);
    CHECK(annotated.pocketZoneMask[1] == kGuidelinePocketZoneIllegal);
    CHECK(annotated.pocketZoneMask[0] == 0 && annotated.pocketZoneMask[2] == 0);
    AnnotateGuidelinePocketZones(&annotated, a.geometry, kGuidelineGroupStripes);
    CHECK(annotated.pocketZoneRulesEvaluated && !annotated.pocketZoneOpenTable);
    // A scratch is illegal regardless of the shooter's assigned group.
    CHECK(annotated.legalPocketCandidateCount == 0 && annotated.illegalPocketCandidateCount == 1);
    CHECK(annotated.pocketZoneMask[1] == kGuidelinePocketZoneIllegal);
}

static void TestPocketedBallsDoNotHoldTheAimHostage() {
    Snapshot potted = Empty();
    AddBall(potted, 0, -60.0, 0.0);
    AddBall(potted, 1, 60.0, 20.0);
    AddBall(potted, 2, -20.0, 30.0);
    BallSample &gone = AddBall(potted, 3, 154.95, -64.7602);
    gone.state = 4;
    gone.velocity.y = -35.0;
    const Analysis a = Analyze(potted);
    CHECK(a.observedBallCount == 4 && a.trackedBallCount == 3);
    CHECK(a.transitionalCount == 1 && a.inPlayTransitionalCount == 0);
    CHECK(GuidelineTableIsSettledForAim(a));
    CHECK(!a.tracks[3].onTable && a.tracks[3].nonStableOutsidePlayingArea);
    const PreShotForecast f = Predict(a, 0.0, 0.20);
    CHECK(f.valid && f.completedPathCount == f.pathCount);
    CHECK(f.pathCount == 3 && f.onTableCount == 3 && !f.paths[3].hasPath);
    CHECK(f.paths[0].hasPath && f.paths[1].hasPath && f.paths[2].hasPath);

    // A transition on the playing surface is live and must still hold.
    Snapshot inside = potted;
    inside.balls[3].position.x = -20.0;
    inside.balls[3].position.y = 30.0;
    inside.balls[3].state = 2;
    inside.balls[3].velocity.y = 0.0;
    Analysis b = Analyze(inside);
    CHECK(b.transitionalCount == 1 && b.inPlayTransitionalCount == 1);
    CHECK(!GuidelineTableIsSettledForAim(b));

    // Merely crossing the rail line is not enough: a ball still overlapping
    // the playing rectangle remains a live transition.
    Snapshot straddling = potted;
    straddling.balls[3].position.x = 129.0;
    straddling.balls[3].position.y = 0.0;
    Analysis c = Analyze(straddling);
    CHECK(c.transitionalCount == 1 && c.inPlayTransitionalCount == 1);
    CHECK(!c.tracks[3].nonStableOutsidePlayingArea);
    CHECK(!GuidelineTableIsSettledForAim(c));

    // One potted ball does not mask a second ball genuinely transitioning.
    Snapshot mixed = inside;
    mixed.sampledCount++;
    BallSample &alsoGone = mixed.balls[4];
    alsoGone = gone;
    alsoGone.number = 4;
    Analysis d = Analyze(mixed);
    CHECK(d.observedBallCount == 5 && d.trackedBallCount == 3);
    CHECK(d.transitionalCount == 2 && d.inPlayTransitionalCount == 1);
    CHECK(!GuidelineTableIsSettledForAim(d));

    // Geometry refresh reclassifies retained samples without requiring luck
    // with the 30-sample refresh cadence. Unknown geometry is conservative.
    Analyzer analyzer;
    TableGeometry unavailable = {};
    analyzer.SetGeometry(unavailable);
    CHECK(analyzer.Ingest(potted));
    Analysis e;
    analyzer.CopyAnalysis(&e);
    CHECK(e.transitionalCount == 1 && e.inPlayTransitionalCount == 1);
    CHECK(!GuidelineTableIsSettledForAim(e));
    analyzer.SetGeometry(DeviceGeometry());
    analyzer.CopyAnalysis(&e);
    CHECK(e.transitionalCount == 1 && e.inPlayTransitionalCount == 0);
    CHECK(GuidelineTableIsSettledForAim(e));
    analyzer.SetGeometry(unavailable);
    analyzer.CopyAnalysis(&e);
    CHECK(e.inPlayTransitionalCount == 1);
    CHECK(!GuidelineTableIsSettledForAim(e));
}

static void TestOnlyLiveMotionHasPaintableTrails() {
    Snapshot s = Empty();
    AddBall(s, 0, -60.0, 0.0);
    AddBall(s, 1, 20.0, 0.0);
    Analysis a = Analyze(s);
    Track &t = a.tracks[1];
    t.trailCount = 5;
    t.moving = false;
    CHECK(!GuidelineShouldPaintObservedTrail(t));
    t.moving = true;
    CHECK(GuidelineShouldPaintObservedTrail(t));
    t.trailCount = 1;
    CHECK(!GuidelineShouldPaintObservedTrail(t));
    t.trailCount = kTrailCapacity + 1;
    CHECK(!GuidelineShouldPaintObservedTrail(t));
    t.trailCount = kTrailCapacity;
    t.onTable = false;
    CHECK(!GuidelineShouldPaintObservedTrail(t));
    t.onTable = true;
    CHECK(GuidelineShouldPaintObservedTrail(t));
}

static void TestRestMarkersEqualTheirDrawnPathEndpoint() {
    Snapshot s = Empty();
    AddBall(s, 0, -60.0, 0.0);
    AddBall(s, 1, 80.0, 0.0);
    AddBall(s, 9, 20.0, 30.0);
    const Analysis a = Analyze(s);
    for (int k = 0; k < 20; k++) {
        const double aim = 0.05 + 0.08 * k;
        for (int j = 0; j < 4; j++) {
            const double power = j == 0 ? 0.0 : (j == 1 ? 0.02 : (j == 2 ? 0.20 : 1.0));
            const PreShotForecast f = Predict(a, aim, power);
            CHECK(f.valid);
            for (int n = 0; n < kMaxBalls; n++) {
                const ForecastTrajectory &p = f.paths[n];
                if (!p.hasPath) continue;
                Vec2 marker;
                const bool hasRest = GuidelineTerminalRestMarker(p, &marker);
                const bool restOutcome = p.outcome == kGuidelineResting || p.outcome == kForecastStop;
                CHECK(hasRest == restOutcome);
                if (hasRest) {
                    CHECK(marker.x == p.end.x && marker.y == p.end.y);
                    CHECK(marker.x == p.points[p.pointCount - 1].x &&
                          marker.y == p.points[p.pointCount - 1].y);
                }
            }
        }
    }
    // Non-rest outcomes never acquire a resting marker, even when they have
    // a perfectly finite endpoint and a drawable stroke.
    ForecastTrajectory pocket = Predict(a, std::atan2(-72.0 + 0.0, 60.0) + 2.0 * kPi, 0.20).paths[0];
    CHECK(pocket.outcome == kForecastPocketCandidate && pocket.pointCount >= 2);
    Vec2 marker;
    CHECK(!GuidelineTerminalRestMarker(pocket, &marker));
    ForecastTrajectory moved = pocket;
    moved.outcome = kForecastStop;
    CHECK(GuidelineTerminalRestMarker(moved, &marker));
    moved.points[moved.pointCount - 1].x += 1.0e-9;
    CHECK(!GuidelineTerminalRestMarker(moved, &marker));
    moved = pocket;
    moved.outcome = kForecastTimeLimit;
    CHECK(!GuidelineTerminalRestMarker(moved, &marker));
    moved.outcome = kForecastRailUnresolved;
    CHECK(!GuidelineTerminalRestMarker(moved, &marker));
}

int main() {
    TestLaunchRelationAndConstants();
    TestEndpointMarkerPolicy();
    TestZeroPowerAllBallsResting();
    TestPlayerOneCueOwnershipBoundaries();
    TestAimPreviewPowerIsExplicitAndSeparateFromPhysics();
    TestRollingCueKeepsUnstruckBallsResting();
    TestCollisionAwakensObjectAndEndsAtRest();
    TestRejectedInputClearsEveryResult();
    TestEnlargedMarkersAndPocketZoneMeasurements();
    TestOwnershipVocabulary();
    TestPocketZonesFollowShooterOwnership();
    TestEightBecomesLegalOnlyAfterGroupCleared();
    TestForecastRepresentsOnlyCurrentAim();
    TestMeasuredBankSpinCorridor();
    TestRealPocketCandidateGetsWarningThroughAnnotation();
    TestPocketedBallsDoNotHoldTheAimHostage();
    TestOnlyLiveMotionHasPaintableTrails();
    TestRestMarkersEqualTheirDrawnPathEndpoint();
    if (gFailures != 0) {
        std::printf("engineered_guidelines_test: %d checks, %d failures\n", gChecks, gFailures);
        return 1;
    }
    std::printf("engineered_guidelines_test: %d checks passed\n", gChecks);
    return 0;
}
