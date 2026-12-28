#include "TableAnalysis.h"

#include <cmath>
#include <cstdio>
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

static const uint64_t kFrameNs = 16666667ULL;
static const double kFrameSeconds = (double)kFrameNs * 1.0e-9;

static TableGeometry GoodGeometry() {
    TableGeometry g = {};
    g.valid = true;
    g.minX = -133.333;
    g.maxX = 133.333;
    g.minY = -66.666;
    g.maxY = 66.666;
    g.pocketCount = 6;
    const double xs[6] = {-130.0, 0.0, 130.0, 130.0, 0.0, -130.0};
    const double ys[6] = {-64.0, -65.0, -64.0, 64.0, 65.0, 64.0};
    for (int i = 0; i < 6; i++) {
        g.pocketCenters[i].x = xs[i];
        g.pocketCenters[i].y = ys[i];
        g.pocketAimPoints[i] = g.pocketCenters[i];
    }
    return g;
}

// A spread-out, stable opening position. Tests change one property at a time.
static Snapshot Base(uint64_t sampleNo = 1, uint64_t mono = ~0ULL) {
    Snapshot s = {};
    s.sampleNo = sampleNo;
    s.monotonicNs = mono == ~0ULL ? sampleNo * kFrameNs : mono;
    s.sampledCount = 16;
    for (int i = 0; i < 16; i++) {
        s.balls[i].number = i;
        s.balls[i].state = kStableState;
        s.balls[i].position.x = -105.0 + (i % 8) * 28.0;
        s.balls[i].position.y = (i < 8) ? -25.0 : 25.0;
        s.balls[i].velocity.x = 0.0;
        s.balls[i].velocity.y = 0.0;
        s.balls[i].radius = 3.800475;
    }
    return s;
}

static void Place(Snapshot &s, int number, double x, double y,
                  double vx = 0.0, double vy = 0.0, int state = kStableState) {
    for (int i = 0; i < s.sampledCount; i++) {
        if (s.balls[i].number != number) continue;
        s.balls[i].position.x = x;
        s.balls[i].position.y = y;
        s.balls[i].velocity.x = vx;
        s.balls[i].velocity.y = vy;
        s.balls[i].state = state;
        return;
    }
}

static void TestIdentityAndDefaults() {
    CHECK(kMaxBalls == 16 && kMaxPockets == 6 && kTrailCapacity == 24);
    CHECK(kStableState == 1);
    CHECK(IdentityForNumber(0) == Identity::Cue);
    for (int n = 1; n <= 7; n++) CHECK(IdentityForNumber(n) == Identity::Solid);
    CHECK(IdentityForNumber(8) == Identity::Eight);
    for (int n = 9; n <= 15; n++) CHECK(IdentityForNumber(n) == Identity::Stripe);
    CHECK(IdentityForNumber(-1) == Identity::Unknown);
    CHECK(IdentityForNumber(16) == Identity::Unknown);
    CHECK(std::string(IdentityName(Identity::Cue)) == "cue");
    CHECK(std::string(IdentityName(Identity::Solid)) == "solid");
    CHECK(std::string(IdentityName(Identity::Eight)) == "eight");
    CHECK(std::string(IdentityName(Identity::Stripe)) == "stripe");
    CHECK(std::string(IdentityName(Identity::Unknown)) == "unknown");

    Analyzer analyzer;
    const Analysis &a = analyzer.analysis();
    CHECK(!a.snapshotValid && a.snapshotProblems == kProblemNone);
    CHECK(!a.geometryValid && a.warnings == kWarningNone);
    CHECK(a.acceptedSnapshots == 0 && a.rejectedSnapshots == 0);
    CHECK(a.observedBallCount == 0 && a.trackedBallCount == 0);
    CHECK(a.sampleNo == 0 && a.lastValidSampleNo == 0);
    for (int n = 0; n < 16; n++) {
        CHECK(a.tracks[n].number == n);
        CHECK(a.tracks[n].identity == IdentityForNumber(n));
        CHECK(!a.tracks[n].observed && !a.tracks[n].onTable && !a.tracks[n].moving);
        CHECK(a.tracks[n].presence == kAbsent && a.tracks[n].trailCount == 0);
    }
}

static void TestGeometryGate() {
    TableGeometry g = GoodGeometry();
    CHECK(IsValidTableGeometry(g));
    Analyzer analyzer;
    analyzer.SetGeometry(g);
    CHECK(analyzer.analysis().geometryValid);
    CHECK(analyzer.analysis().geometry.minX == g.minX);
    CHECK(analyzer.analysis().warnings == kWarningNone);

    TableGeometry bad = g;
    bad.valid = false;
    CHECK(!IsValidTableGeometry(bad));
    bad = g;
    bad.pocketCount = 5;
    CHECK(!IsValidTableGeometry(bad));
    bad = g;
    bad.maxX = bad.minX + 49.0;
    CHECK(!IsValidTableGeometry(bad));
    bad = g;
    bad.maxY = bad.minY + 24.0;
    CHECK(!IsValidTableGeometry(bad));
    bad = g;
    bad.maxY = std::numeric_limits<double>::quiet_NaN();
    CHECK(!IsValidTableGeometry(bad));
    bad = g;
    bad.pocketCenters[4].x = std::numeric_limits<double>::infinity();
    CHECK(!IsValidTableGeometry(bad));
    bad = g;
    bad.pocketAimPoints[2].y = 2000.0;
    CHECK(!IsValidTableGeometry(bad));
    bad = g;
    bad.minX = 2000.0;
    CHECK(!IsValidTableGeometry(bad));

    CHECK(analyzer.Ingest(Base()));
    analyzer.SetGeometry(bad);
    CHECK(!analyzer.analysis().geometryValid);
    CHECK(analyzer.analysis().geometry.maxX == 0.0);
    CHECK((analyzer.analysis().warnings & kWarningGeometryInvalid) != 0);
    CHECK(analyzer.analysis().trackedBallCount == 16);
    CHECK(!analyzer.analysis().tracks[0].outsideBounds);
    analyzer.SetGeometry(g);
    CHECK(analyzer.analysis().geometryValid);
    CHECK((analyzer.analysis().warnings & kWarningGeometryInvalid) == 0);
}

static void TestAcceptedSnapshotAndClassification() {
    Analyzer analyzer;
    const TableGeometry g = GoodGeometry();
    analyzer.SetGeometry(g);
    const Snapshot s = Base();
    CHECK(analyzer.Ingest(s));
    const Analysis &a = analyzer.analysis();
    CHECK(a.snapshotValid && a.snapshotProblems == kProblemNone);
    CHECK(a.acceptedSnapshots == 1 && a.rejectedSnapshots == 0);
    CHECK(a.sampleNo == 1 && a.lastValidSampleNo == 1);
    CHECK(a.monotonicNs == kFrameNs && a.lastValidMonoNs == kFrameNs);
    CHECK(a.observedBallCount == 16 && a.trackedBallCount == 16);
    CHECK(a.transitionalCount == 0 && a.absentCount == 0);
    CHECK(a.movingBallCount == 0 && a.warnings == kWarningNone);
    for (int n = 0; n < 16; n++) {
        const Track &t = a.tracks[n];
        CHECK(t.observed && t.onTable && !t.moving);
        CHECK(t.presence == kStable && t.identity == IdentityForNumber(n));
        CHECK(t.x == s.balls[n].position.x && t.y == s.balls[n].position.y);
        CHECK(t.vx == 0.0 && t.vy == 0.0 && t.speed == 0.0);
        CHECK(t.radius == 3.800475);
        CHECK(t.trailCount == 0 && t.hasPreviousStable);
        CHECK(!t.outsideBounds && t.teleportResets == 0);
    }
    CHECK(!analyzer.Ingest(s));
    CHECK(analyzer.analysis().rejectedSnapshots == 1);
    CHECK(analyzer.analysis().acceptedSnapshots == 1);
    CHECK(analyzer.analysis().snapshotProblems == kProblemClock);
}

static void TestOutsidePlayingArea() {
    Analyzer analyzer;
    analyzer.SetGeometry(GoodGeometry());
    Snapshot s = Base();
    Place(s, 0, -129.0, 0.0);
    CHECK(analyzer.Ingest(s));
    CHECK(!analyzer.analysis().tracks[0].outsideBounds);
    Snapshot next = Base(2);
    Place(next, 0, -130.0, 0.0);
    CHECK(analyzer.Ingest(next));
    CHECK(analyzer.analysis().tracks[0].outsideBounds);
    CHECK((analyzer.analysis().warnings & kWarningBallOutsidePlayingArea) != 0);
    next = Base(3);
    Place(next, 9, 0.0, 63.0);
    Place(next, 0, -129.0, 0.0);
    CHECK(analyzer.Ingest(next));
    CHECK(analyzer.analysis().tracks[9].outsideBounds);
    next = Base(4);
    Place(next, 0, -129.0, 0.0);
    CHECK(analyzer.Ingest(next));
    CHECK(!analyzer.analysis().tracks[9].outsideBounds);
    CHECK(analyzer.analysis().warnings == kWarningNone);
    Place(next, 0, std::numeric_limits<double>::infinity(), 0.0);
    CHECK(!analyzer.Ingest(next));
    CHECK((analyzer.analysis().snapshotProblems & kProblemPosition) != 0);
    CHECK((analyzer.analysis().warnings & kWarningBallOutsidePlayingArea) == 0);
    CHECK((analyzer.analysis().warnings & kWarningSnapshotInvalid) != 0);
}

static void TestInvalidSnapshotRejection() {
    const TableGeometry g = GoodGeometry();
    {
        Analyzer a;
        a.SetGeometry(g);
        Snapshot s = Base();
        s.sampledCount = 0;
        CHECK(!a.Ingest(s));
        CHECK(a.analysis().snapshotProblems == kProblemEmpty);
        CHECK(a.analysis().rejectedSnapshots == 1 && a.analysis().acceptedSnapshots == 0);
        CHECK((a.analysis().warnings & kWarningSnapshotInvalid) != 0);
        CHECK(a.analysis().observedBallCount == 0);
    }
    {
        Analyzer a;
        a.SetGeometry(g);
        Snapshot s = Base();
        s.sampledCount = 17;
        CHECK(!a.Ingest(s));
        CHECK((a.analysis().snapshotProblems & kProblemTooMany) != 0);
    }
    {
        Analyzer a;
        a.SetGeometry(g);
        Snapshot s = Base();
        s.balls[4].number = 16;
        CHECK(!a.Ingest(s));
        CHECK((a.analysis().snapshotProblems & kProblemNumber) != 0);
    }
    {
        Analyzer a;
        a.SetGeometry(g);
        Snapshot s = Base();
        s.balls[4].number = 3;
        CHECK(!a.Ingest(s));
        CHECK((a.analysis().snapshotProblems & kProblemDuplicate) != 0);
    }
    {
        Analyzer a;
        a.SetGeometry(g);
        Snapshot s = Base();
        s.balls[7].state = 17;
        CHECK(!a.Ingest(s));
        CHECK((a.analysis().snapshotProblems & kProblemState) != 0);
        s.balls[7].state = -1;
        CHECK(!a.Ingest(s));
        CHECK((a.analysis().snapshotProblems & kProblemState) != 0);
    }
    {
        Analyzer a;
        a.SetGeometry(g);
        Snapshot s = Base();
        s.balls[1].position.y = std::numeric_limits<double>::quiet_NaN();
        CHECK(!a.Ingest(s));
        CHECK((a.analysis().snapshotProblems & kProblemPosition) != 0);
    }
    {
        Analyzer a;
        a.SetGeometry(g);
        Snapshot s = Base();
        s.balls[1].velocity.x = std::numeric_limits<double>::infinity();
        CHECK(!a.Ingest(s));
        CHECK((a.analysis().snapshotProblems & kProblemVelocity) != 0);
    }
    {
        Analyzer a;
        a.SetGeometry(g);
        Snapshot s = Base();
        s.balls[1].radius = 0.0;
        CHECK(!a.Ingest(s));
        CHECK((a.analysis().snapshotProblems & kProblemRadius) != 0);
        s.balls[1].radius = std::numeric_limits<double>::quiet_NaN();
        CHECK(!a.Ingest(s));
        CHECK((a.analysis().snapshotProblems & kProblemRadius) != 0);
    }
    {
        Analyzer a;
        a.SetGeometry(g);
        Snapshot s = Base();
        s.balls[1].spinY = std::numeric_limits<double>::infinity();
        CHECK(!a.Ingest(s));
        CHECK((a.analysis().snapshotProblems & kProblemSpin) != 0);
        s = Base();
        s.balls[1].spinX = -std::numeric_limits<double>::quiet_NaN();
        CHECK(!a.Ingest(s));
        CHECK((a.analysis().snapshotProblems & kProblemSpin) != 0);
        s = Base();
        s.balls[1].spinZ = std::numeric_limits<double>::infinity();
        CHECK(!a.Ingest(s));
        CHECK((a.analysis().snapshotProblems & kProblemSpin) != 0);
        CHECK(a.analysis().rejectedSnapshots == 3 && a.analysis().acceptedSnapshots == 0);
    }
    {
        Analyzer a;
        a.SetGeometry(g);
        CHECK(a.Ingest(Base(1, 0)));
        CHECK(a.analysis().snapshotValid);
        CHECK(a.analysis().monotonicNs == 0);
        Snapshot s = Base(2);
        s.monotonicNs = 0;
        CHECK(!a.Ingest(s));
        CHECK((a.analysis().snapshotProblems & kProblemClock) != 0);
    }
    {
        Analyzer a;
        a.SetGeometry(g);
        Snapshot s = Base();
        s.sampleNo = 0;
        CHECK(!a.Ingest(s));
        CHECK((a.analysis().snapshotProblems & kProblemClock) != 0);
    }
}

static void TestRejectedSnapshotDoesNotPublishOrJoin() {
    Analyzer analyzer;
    analyzer.SetGeometry(GoodGeometry());
    Snapshot moving = Base(1);
    Place(moving, 0, -90.0, 0.0, 60.0, 0.0);
    CHECK(analyzer.Ingest(moving));
    CHECK(analyzer.analysis().tracks[0].moving);
    CHECK(analyzer.analysis().tracks[0].trailCount == 1);
    Snapshot bad = Base(2);
    Place(bad, 0, -89.0, 0.0, 60.0, 0.0);
    bad.balls[5].position.x = std::numeric_limits<double>::infinity();
    CHECK(!analyzer.Ingest(bad));
    const Analysis &a = analyzer.analysis();
    CHECK(!a.snapshotValid && a.sampleNo == 2 && a.lastValidSampleNo == 1);
    CHECK(a.acceptedSnapshots == 1 && a.rejectedSnapshots == 1);
    CHECK(a.trackedBallCount == 0 && a.movingBallCount == 0 && a.observedBallCount == 0);
    CHECK((a.warnings & kWarningSnapshotInvalid) != 0);
    for (int n = 0; n < 16; n++) {
        CHECK(!a.tracks[n].observed && !a.tracks[n].onTable && !a.tracks[n].moving);
        CHECK(a.tracks[n].trailCount == 0 && !a.tracks[n].hasPreviousStable);
    }
    Snapshot good = Base(3);
    Place(good, 0, -88.0, 0.0, 60.0, 0.0);
    CHECK(analyzer.Ingest(good));
    CHECK(analyzer.analysis().acceptedSnapshots == 2);
    CHECK(analyzer.analysis().rejectedSnapshots == 1);
    CHECK(analyzer.analysis().snapshotValid);
    CHECK(analyzer.analysis().warnings == kWarningNone);
    // First frame after rejection is a new segment, never a line across it.
    CHECK(analyzer.analysis().tracks[0].trailCount == 1);
    CHECK(analyzer.analysis().tracks[0].x == -88.0);
    CHECK(analyzer.analysis().tracks[0].teleportResets == 0);
}

static void TestRawVelocityMotionAndHysteresis() {
    Analyzer analyzer;
    analyzer.SetGeometry(GoodGeometry());
    Snapshot s = Base(1);
    Place(s, 0, -90.0, 0.0, 0.99, 0.0);
    CHECK(analyzer.Ingest(s));
    CHECK(analyzer.analysis().tracks[0].speed == 0.99);
    CHECK(!analyzer.analysis().tracks[0].moving);
    CHECK(analyzer.analysis().movingBallCount == 0);
    CHECK(analyzer.analysis().tracks[0].trailCount == 0);

    s = Base(2);
    Place(s, 0, -90.0 + 1.0 / 60.0, 0.0, 1.0, 0.0);
    CHECK(analyzer.Ingest(s));
    CHECK(analyzer.analysis().tracks[0].moving);
    CHECK(analyzer.analysis().movingBallCount == 1);
    CHECK(analyzer.analysis().tracks[0].trailCount == 1);

    s = Base(3);
    Place(s, 0, -90.0 + 1.0 / 60.0 + 0.75 / 60.0, 0.0, 0.75, 0.0);
    CHECK(analyzer.Ingest(s));
    CHECK(analyzer.analysis().tracks[0].moving);
    CHECK(analyzer.analysis().tracks[0].trailCount == 2);

    s = Base(4);
    Place(s, 0, -90.0 + 1.0 / 60.0 + 0.75 / 60.0 + 0.49 / 60.0, 0.0, 0.49, 0.0);
    CHECK(analyzer.Ingest(s));
    CHECK(!analyzer.analysis().tracks[0].moving);
    CHECK(analyzer.analysis().movingBallCount == 0);
    CHECK(analyzer.analysis().tracks[0].speed == 0.49);
    // A stopped ball retains the path of the segment that just ended.
    CHECK(analyzer.analysis().tracks[0].trailCount == 2);
    CHECK(analyzer.analysis().tracks[0].teleportResets == 0);
    for (int n = 1; n < 16; n++) CHECK(analyzer.analysis().tracks[n].trailCount == 0);
}

static void TestTrailCapacityAndNewSegment() {
    Analyzer analyzer;
    analyzer.SetGeometry(GoodGeometry());
    double x = -100.0;
    const double speed = 30.0;
    for (int i = 0; i < 30; i++) {
        Snapshot s = Base((uint64_t)i + 1);
        Place(s, 3, x, 10.0, speed, 0.0);
        CHECK(analyzer.Ingest(s));
        CHECK(analyzer.analysis().tracks[3].moving);
        x += speed * kFrameSeconds;
    }
    const Analysis &a = analyzer.analysis();
    CHECK(a.tracks[3].trailCount == kTrailCapacity);
    CHECK(a.continuityResets == 0 && a.flightGaps == 0);
    CHECK(a.tracks[3].teleportResets == 0);
    const double lastX = x - speed * kFrameSeconds;
    CHECK(std::fabs(a.tracks[3].x - lastX) < 1.0e-12);
    CHECK(std::fabs(a.tracks[3].trail[23].x - lastX) < 1.0e-12);
    CHECK(a.tracks[3].trail[0].x > -100.0);
    CHECK(a.tracks[3].trail[23].x > a.tracks[3].trail[0].x);

    Snapshot stop = Base(31);
    Place(stop, 3, x, 10.0, 0.0, 0.0);
    CHECK(analyzer.Ingest(stop));
    CHECK(!analyzer.analysis().tracks[3].moving);
    CHECK(analyzer.analysis().tracks[3].trailCount == kTrailCapacity);
    CHECK(analyzer.Ingest(stop) == false); // same sample number is stale

    x += 0.01;
    Snapshot again = Base(32);
    Place(again, 3, x, 10.0, speed, 0.0);
    CHECK(analyzer.Ingest(again));
    CHECK(analyzer.analysis().tracks[3].moving);
    CHECK(analyzer.analysis().tracks[3].trailCount == 1);
    CHECK(analyzer.analysis().tracks[3].trail[0].x == x);
}

static void TestTeleportAndGaps() {
    {
        Analyzer analyzer;
        analyzer.SetGeometry(GoodGeometry());
        Snapshot s = Base(1);
        Place(s, 0, -90.0, 0.0);
        CHECK(analyzer.Ingest(s));
        s = Base(2);
        Place(s, 0, -90.0, 0.0, 60.0, 0.0);
        CHECK(analyzer.Ingest(s));
        double x = -90.0 + 60.0 * kFrameSeconds;
        s = Base(3);
        Place(s, 0, x, 0.0, 60.0, 0.0);
        CHECK(analyzer.Ingest(s));
        CHECK(analyzer.analysis().tracks[0].trailCount == 2);
        // Re-rack: velocity and old velocity are tiny, displacement is not.
        s = Base(4);
        Place(s, 0, -63.5, 0.0, 0.0, 0.0);
        CHECK(analyzer.Ingest(s));
        CHECK(analyzer.analysis().tracks[0].teleportResets == 1);
        CHECK(analyzer.analysis().continuityResets == 1);
        CHECK(analyzer.analysis().tracks[0].trailCount == 0);
        CHECK(!analyzer.analysis().tracks[0].moving);
        s = Base(5);
        Place(s, 0, -63.5, 0.0, 0.0, 0.0);
        CHECK(analyzer.Ingest(s));
        CHECK(analyzer.analysis().tracks[0].teleportResets == 1);
        s = Base(6);
        Place(s, 0, -50.0, 0.0, 300.0, 0.0);
        CHECK(analyzer.Ingest(s));
        CHECK(analyzer.analysis().tracks[0].teleportResets == 2);
        CHECK(analyzer.analysis().tracks[0].trailCount == 1);
        CHECK(analyzer.analysis().tracks[0].trail[0].x == -50.0);
    }
    {
        // Same-frame high velocity must not excuse an accumulated jump.
        Analyzer analyzer;
        analyzer.SetGeometry(GoodGeometry());
        double x = -80.0;
        for (int i = 0; i < 2; i++) {
            Snapshot s = Base((uint64_t)i + 1);
            Place(s, 0, x, 0.0, 600.0, 0.0);
            CHECK(analyzer.Ingest(s));
            x += 600.0 * kFrameSeconds;
        }
        CHECK(analyzer.analysis().tracks[0].trailCount == 2);
        Snapshot s = Base(3);
        Place(s, 0, x + 40.0, 0.0, 600.0, 0.0);
        CHECK(analyzer.Ingest(s));
        CHECK(analyzer.analysis().tracks[0].teleportResets == 1);
        CHECK(analyzer.analysis().tracks[0].trailCount == 1);
    }
    {
        Analyzer analyzer;
        analyzer.SetGeometry(GoodGeometry());
        Snapshot s = Base(1);
        Place(s, 2, 20.0, 5.0, 40.0, 0.0);
        CHECK(analyzer.Ingest(s));
        s = Base(14);
        Place(s, 2, 20.0 + 40.0 * kFrameSeconds, 5.0, 40.0, 0.0);
        CHECK(analyzer.Ingest(s));
        CHECK(analyzer.analysis().flightGaps == 1);
        CHECK(analyzer.analysis().continuityResets == 0);
        CHECK(analyzer.analysis().tracks[2].teleportResets == 0);
        CHECK(analyzer.analysis().tracks[2].trailCount == 1);
        CHECK(analyzer.analysis().tracks[2].moving);
        for (int n = 0; n < 16; n++) {
            if (n == 2) continue;
            CHECK(analyzer.analysis().tracks[n].trailCount == 0);
        }
        // A long wall-clock gap breaks continuity even with a small number
        // delta. The nominal timer usually produces both gaps together.
        s = Base(15);
        s.monotonicNs += 300000000ULL;
        Place(s, 2, 20.0, 5.0, 0.0, 0.0);
        CHECK(analyzer.Ingest(s));
        CHECK(analyzer.analysis().flightGaps == 2);
        CHECK(!analyzer.analysis().tracks[2].moving);
        CHECK(analyzer.analysis().tracks[2].trailCount == 0);
    }
}

static void TestPresenceTransitionsAndMissingBalls() {
    Analyzer analyzer;
    analyzer.SetGeometry(GoodGeometry());
    Snapshot s = Base(1);
    Place(s, 4, 10.0, 10.0, 50.0, 0.0);
    CHECK(analyzer.Ingest(s));
    CHECK(analyzer.analysis().tracks[4].trailCount == 1);
    s = Base(2);
    Place(s, 4, 10.0, 10.0, 50.0, 0.0, 2);
    CHECK(analyzer.Ingest(s));
    Analysis a = analyzer.analysis();
    CHECK(a.observedBallCount == 16 && a.trackedBallCount == 15);
    CHECK(a.transitionalCount == 1 && a.movingBallCount == 0);
    CHECK(a.tracks[4].observed && !a.tracks[4].onTable && !a.tracks[4].moving);
    CHECK(a.tracks[4].presence == kTransitional && a.tracks[4].trailCount == 0);
    CHECK(!a.tracks[4].hasPreviousStable);
    s = Base(3);
    Place(s, 4, 10.0, 10.0, 0.0, 0.0, 4);
    CHECK(analyzer.Ingest(s));
    CHECK(analyzer.analysis().transitionalCount == 1);
    CHECK(!analyzer.analysis().tracks[4].onTable);
    s = Base(4);
    Place(s, 4, 10.0, 10.0, 0.0, 0.0, 1);
    CHECK(analyzer.Ingest(s));
    CHECK(analyzer.analysis().tracks[4].onTable);
    CHECK(analyzer.analysis().tracks[4].trailCount == 0);
    CHECK(analyzer.analysis().tracks[4].teleportResets == 0);

    // State zero is sampled while loading and is not a ball in play.
    s = Base(5);
    Place(s, 4, 0.0, 0.0, 0.0, 0.0, 0);
    CHECK(analyzer.Ingest(s));
    a = analyzer.analysis();
    CHECK(a.observedBallCount == 16 && a.trackedBallCount == 15);
    CHECK(a.transitionalCount == 0 && a.absentCount == 1);
    CHECK(a.tracks[4].observed && a.tracks[4].presence == kAbsent);
    CHECK(!a.tracks[4].onTable && a.tracks[4].x == 0.0 && a.tracks[4].y == 0.0);

    // Missing numbers are absent rather than zero-position balls.
    s = Base(6);
    s.sampledCount = 15;
    for (int i = 0; i < 15; i++) s.balls[i] = Base(6).balls[i < 7 ? i : i + 1];
    CHECK(analyzer.Ingest(s));
    a = analyzer.analysis();
    CHECK(a.observedBallCount == 15 && a.trackedBallCount == 15);
    CHECK(a.transitionalCount == 0 && a.absentCount == 1);
    CHECK(!a.tracks[7].observed && a.tracks[7].presence == kAbsent);
    CHECK(!a.tracks[7].onTable && a.tracks[7].trailCount == 0);
}

static void TestCopyResetAndCounters() {
    Analyzer analyzer;
    analyzer.SetGeometry(GoodGeometry());
    CHECK(analyzer.Ingest(Base(1)));
    Analysis copy;
    analyzer.CopyAnalysis(&copy);
    CHECK(copy.acceptedSnapshots == 1 && copy.trackedBallCount == 16);
    CHECK(analyzer.Ingest(Base(2)));
    CHECK(copy.acceptedSnapshots == 1 && copy.sampleNo == 1);
    CHECK(analyzer.analysis().acceptedSnapshots == 2);
    analyzer.Reset();
    const Analysis &a = analyzer.analysis();
    CHECK(a.acceptedSnapshots == 0 && !a.snapshotValid && !a.geometryValid);
    CHECK(a.warnings == kWarningNone && a.sampleNo == 0);
    CHECK(a.tracks[0].identity == Identity::Cue && !a.tracks[0].onTable);
    CHECK(a.tracks[9].identity == Identity::Stripe);
}

static void TestRawTraceBoundaryPolicy() {
    // Values below come from the supplied v8.3 raw trace. A stopped ball can
    // drift a fraction of a unit through interpolation; a rail re-rack moved
    // ball 9 by 26.473 units with sampled velocity zero.
    CHECK(kMovingStartSpeed == 1.0 && kMovingStopSpeed == 0.5);
    CHECK(kPositionSlack == 1.0 && kPositionRateFactor == 2.0);
    CHECK(kMaxGapSamples == 12 && kMaxGapSeconds == 0.25);
    CHECK(kMinRadius == 0.1 && kMaxRadius == 25.0);
    Analyzer analyzer;
    analyzer.SetGeometry(GoodGeometry());
    Snapshot s = Base(1);
    Place(s, 9, 0.0, 0.0, 0.0, 0.0);
    CHECK(analyzer.Ingest(s));
    s = Base(2);
    Place(s, 9, 0.15, 0.0, 0.0, 0.0); // above raw noise, below slack
    CHECK(analyzer.Ingest(s));
    CHECK(analyzer.analysis().tracks[9].teleportResets == 0);
    s = Base(3);
    Place(s, 9, 26.473, 0.0, 0.0, 0.0);
    CHECK(analyzer.Ingest(s));
    CHECK(analyzer.analysis().tracks[9].teleportResets == 1);
    CHECK(analyzer.analysis().tracks[9].trailCount == 0);
}

static void TestSpinSurfaceVelocityAndClearing() {
    Analyzer analyzer;
    analyzer.SetGeometry(GoodGeometry());
    Snapshot s = Base(1);
    s.balls[0].radius = 3.8;
    s.balls[0].spinX = 2.0;
    s.balls[0].spinY = -3.0;
    s.balls[0].spinZ = 7.25;
    CHECK(analyzer.Ingest(s));
    Track t = analyzer.analysis().tracks[0];
    CHECK(t.onTable);
    CHECK(std::fabs(t.surfaceVelocity.x - 11.4) < 1e-12);
    CHECK(std::fabs(t.surfaceVelocity.y - 7.6) < 1e-12);
    CHECK(t.speed == 0.0 && !t.moving);

    // A malformed spin vector rejects the whole snapshot and clears the
    // derived vector even though the last position/radius remain diagnostic.
    s = Base(2);
    s.balls[0].spinX = std::numeric_limits<double>::quiet_NaN();
    CHECK(!analyzer.Ingest(s));
    t = analyzer.analysis().tracks[0];
    CHECK(t.surfaceVelocity.x == 0.0 && t.surfaceVelocity.y == 0.0);
    CHECK(!t.onTable && !t.observed);

    s = Base(3);
    s.balls[0].radius = 3.8;
    s.balls[0].spinX = 2.0;
    s.balls[0].spinY = -3.0;
    CHECK(analyzer.Ingest(s));
    CHECK(std::fabs(analyzer.analysis().tracks[0].surfaceVelocity.x - 11.4) < 1e-12);
    s = Base(4);
    s.balls[0].state = 2;
    s.balls[0].spinX = 200.0;
    CHECK(analyzer.Ingest(s));
    t = analyzer.analysis().tracks[0];
    CHECK(t.presence == kTransitional && !t.onTable);
    CHECK(t.surfaceVelocity.x == 0.0 && t.surfaceVelocity.y == 0.0);

    s = Base(5);
    s.balls[0].radius = 3.8;
    s.balls[0].spinX = 2.0;
    s.balls[0].spinY = -3.0;
    CHECK(analyzer.Ingest(s));
    CHECK(analyzer.analysis().tracks[0].surfaceVelocity.y == 7.6);
    s = Base(6);
    s.sampledCount = 15; // Number 0 is missing from this accepted snapshot.
    s.balls[0] = s.balls[15];
    CHECK(analyzer.Ingest(s));
    t = analyzer.analysis().tracks[0];
    CHECK(!t.onTable && t.presence == kAbsent);
    CHECK(t.surfaceVelocity.x == 0.0 && t.surfaceVelocity.y == 0.0);

    s = Base(7);
    s.balls[0].radius = 3.8;
    s.balls[0].spinX = 2.0;
    s.balls[0].spinY = -3.0;
    CHECK(analyzer.Ingest(s));
    analyzer.Reset();
    t = analyzer.analysis().tracks[0];
    CHECK(!t.onTable && t.surfaceVelocity.x == 0.0 && t.surfaceVelocity.y == 0.0);
}

int main() {
    TestIdentityAndDefaults();
    TestGeometryGate();
    TestAcceptedSnapshotAndClassification();
    TestOutsidePlayingArea();
    TestInvalidSnapshotRejection();
    TestRejectedSnapshotDoesNotPublishOrJoin();
    TestRawVelocityMotionAndHysteresis();
    TestTrailCapacityAndNewSegment();
    TestTeleportAndGaps();
    TestPresenceTransitionsAndMissingBalls();
    TestCopyResetAndCounters();
    TestRawTraceBoundaryPolicy();
    TestSpinSurfaceVelocityAndClearing();
    if (gFailures != 0) {
        std::printf("table_analysis_test: %d checks, %d failures\n", gChecks, gFailures);
        return 1;
    }
    std::printf("table_analysis_test: %d checks passed\n", gChecks);
    return 0;
}
