// Experimental v8.9.0 native live forecast.
//
// On arm64 iOS this creates private synthetic Ball/Table instances, invokes the
// supplied build's original Table numeric frame at its measured offset, and
// reads the synthetic objects back. It is the in-process counterpart of the
// PC Unicorn Oracle, not a C++ port of its arithmetic. No live game object is
// passed to the native frame. The bridge is deliberately separate from the
// fitted rollout and is labelled experimental until device results exist.
#if defined(__APPLE__) && defined(__arm64__)

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <cstdio>
#include <limits>

#include "NativeForecastBridge.h"
#include "NativeForecastTableData.h"

namespace eightball_native {
namespace {

using eightball_r4::ForecastTrajectory;
using eightball_r4::Snapshot;
using eightball_r4::TrajectoryForecast;
using eightball_r4::Vec2;

// The methods in this binary return small C++ value wrappers through x8, not
// through d0/v0. A non-trivial C++ return type makes clang emit that same sret
// convention for the replacement methods. T is layout-compatible with the
// value the native method writes to [x8].
template <typename T> struct SretValue {
    T value;
    explicit SretValue(const T &v) : value(v) {}
    SretValue(const SretValue &o) : value(o.value) {}
    ~SretValue() {}
};

struct Bounds4 { double a, b, c, d; };

struct VecTriple { const void *begin; const void *end; const void *capacity; };

// Original Table method address in the supplied arm64 image and the internal
// numeric frame reached by the Unicorn harness. The delta is independent of
// ASLR. Table's public update: is not the same entry: it checks a different
// ivar and has a different calling convention.
static const uintptr_t kSuppliedTableUpdateImp = 0x1000c0afcULL;
static const uintptr_t kSuppliedNumericFrame = 0x100027c14ULL;

static const double kStepSeconds = 0.005;
static const int kMaxFrames = 3000;  // 15 seconds, matching production horizon.

struct BridgeSession {
    double frameTime;
    id table;
    NSMutableArray *balls;
    id props;
    id ballEvent;
    id cushionEvent;
};
static BridgeSession gSession = {};

static Class gTableSubclass = Nil;
static Class gBallClass = Nil;
static Class gPropsClass = Nil;
static unsigned char *gBallRaw[16] = {};
static size_t gBallInstanceSize = 0;
static NSMutableArray *gBallArray = nil;
static id gPropsObject = nil;
static alignas(16) unsigned char gShapeBacking[0x400] = {};
static VecTriple gShapeVector = {};
static alignas(16) unsigned char gPropsBacking[9][0x100] = {};
static id gEventBall = nil;
static id gEventCushion = nil;
static alignas(16) unsigned char gFrictionBacking[0x80] = {};
static alignas(16) unsigned char gPhysicsBacking[0x80] = {};
static alignas(16) unsigned char gShotResultsBacking[0x1000] = {};
static bool gObjectSetupAttempted = false;
static bool gObjectsReady = false;
static const char *gFailure = "not-started";

static inline unsigned char *Raw(id object) {
    return const_cast<unsigned char *>(static_cast<const unsigned char *>(
        (__bridge const void *)object));
}

static inline uint32_t ReadU32(const unsigned char *p, size_t off) {
    uint32_t v = 0;
    std::memcpy(&v, p + off, sizeof(v));
    return v;
}

static inline double ReadF64(const unsigned char *p, size_t off) {
    double v = 0.0;
    std::memcpy(&v, p + off, sizeof(v));
    return v;
}

static inline void WriteF64(unsigned char *p, size_t off, double v) {
    std::memcpy(p + off, &v, sizeof(v));
}

static inline void WriteU64(unsigned char *p, size_t off, uintptr_t v) {
    std::memcpy(p + off, &v, sizeof(v));
}

static void CopyPoints(unsigned char *dst, size_t bytes, const double (*points)[2], int count) {
    const size_t needed = (size_t)count * 16u;
    if (needed > bytes) return;
    std::memcpy(dst, points, needed);
}

static void PrepareVectors() {
    static const int kCounts[9] = {
        7, 7, 9, 9, 6, 6,
        (int)(sizeof(table_data::ballRunnerShape) / sizeof(table_data::ballRunnerShape[0])),
        (int)(sizeof(table_data::ballRunnerLeft) / sizeof(table_data::ballRunnerLeft[0])),
        (int)(sizeof(table_data::ballRunnerRight) / sizeof(table_data::ballRunnerRight[0])),
    };
    const double (*profiles[9])[2] = {
        table_data::corner, table_data::tight_corner,
        table_data::side, table_data::tight_side,
        table_data::pockets, table_data::pocketAimPoints,
        table_data::ballRunnerShape, table_data::ballRunnerLeft,
        table_data::ballRunnerRight,
    };
    unsigned char *props = Raw(gPropsObject);
    for (int i = 0; i < 9; i++) {
        CopyPoints(gPropsBacking[i], 0x100, profiles[i], kCounts[i]);
        WriteU64(props, 0x08 + (size_t)i * 0x18, (uintptr_t)gPropsBacking[i]);
        WriteU64(props, 0x10 + (size_t)i * 0x18, (uintptr_t)(gPropsBacking[i] + kCounts[i] * 16));
        WriteU64(props, 0x18 + (size_t)i * 0x18, (uintptr_t)(gPropsBacking[i] + 0x100));
    }
    const int shapeCount = (int)(sizeof(table_data::tableShape) /
                                 sizeof(table_data::tableShape[0]));
    CopyPoints(gShapeBacking, sizeof(gShapeBacking), table_data::tableShape, shapeCount);
    gShapeVector.begin = gShapeBacking;
    gShapeVector.end = gShapeBacking + shapeCount * 16;
    gShapeVector.capacity = gShapeBacking + sizeof(gShapeBacking);
    unsigned char *header = reinterpret_cast<unsigned char *>(&gShapeVector);
    WriteU64(header, 0, (uintptr_t)gShapeVector.begin);
    WriteU64(header, 8, (uintptr_t)gShapeVector.end);
    WriteU64(header, 16, (uintptr_t)gShapeVector.capacity);
    std::memcpy(gFrictionBacking, table_data::kFriction, sizeof(table_data::kFriction));
    WriteU64(gFrictionBacking, 56, 0);
    WriteU64(gPhysicsBacking, 0, (uintptr_t)(gPhysicsBacking + 0x40));
    WriteU64(gPhysicsBacking, 8, (uintptr_t)(gPhysicsBacking + 0x40));
}

// ---- Synthetic Table overrides. Only the dynamic subclass has these IMPs. ----

static id NFBalls(id, SEL) { return gBallArray; }

static SretValue<double> NFLogicalTime(id, SEL) {
    return SretValue<double>(gSession.frameTime);
}

static SretValue<double> NFCombinedRadius(id, SEL) {
    const double diameter = 2.0 * table_data::kBallRadius;
    return SretValue<double>(diameter * diameter);
}

static SretValue<Bounds4> NFTableBounds(id, SEL) {
    const Bounds4 b = {table_data::kTableBounds[0], table_data::kTableBounds[1],
                       table_data::kTableBounds[2], table_data::kTableBounds[3]};
    return SretValue<Bounds4>(b);
}

static uintptr_t NFIsFast(id, SEL) { return 0; }

static void *NFFriction(id, SEL) {
    WriteU64(gFrictionBacking, 56, (uintptr_t)gSession.table);
    return gFrictionBacking;
}

static void *NFPhysicsAreas(id, SEL) { return gPhysicsBacking; }
static void *NFShotResults(id, SEL) { return gShotResultsBacking; }
static void *NFTableProperties(id, SEL) { return (__bridge void *)gSession.props; }
static void *NFTableShape(id, SEL) { return &gShapeVector; }
static void *NFRuleset(id, SEL) { return nullptr; }
static void *NFRuleVoid(id, SEL) { return nullptr; }
static id NFEventBall(id, SEL) { return gSession.ballEvent; }
static id NFEventCushion(id, SEL) { return gSession.cushionEvent; }
static id NFPottedCallback(id, SEL) { return nil; }
static void NFCheckCushionRule(id, SEL, id) {}
static void NFRemoveRunner(id, SEL, id) {}

// The PC Oracle models a pocket terminal as: clear linear/spin velocity and
// set state 4. We do not run a visual side-runner rollout; forecast consumers
// only need the terminal capture position and state, not an animation.
static void NFAddRunner(id, SEL, id ball, BOOL) {
    if (ball == nil) return;
    unsigned char *p = Raw(ball);
    std::memset(p + 0x30, 0, 16);
    std::memset(p + 0x48, 0, 24);
    const uint32_t state = 4;
    std::memcpy(p + 0xac, &state, sizeof(state));
}

static void AddOverride(Class cls, const char *selector, IMP imp) {
    class_addMethod(cls, sel_registerName(selector), imp, "v@:");
}

static bool PrepareObjects() {
    if (gObjectSetupAttempted) return gObjectsReady;
    gObjectSetupAttempted = true;
    Class table = objc_getClass("Table");
    gBallClass = objc_getClass("Ball");
    gPropsClass = objc_getClass("TenByFiveNarrowTableProperties");
    Class eventClass = objc_getClass("TableCollisionEvent");
    if (table == Nil || gBallClass == Nil || gPropsClass == Nil || eventClass == Nil) {
        gFailure = "classes-unavailable";
        return false;
    }
    gTableSubclass = objc_allocateClassPair(table, "EightBallNativeForecastTable_v890", 0);
    if (gTableSubclass == Nil) {
        gFailure = "subclass-allocation";
        return false;
    }
    AddOverride(gTableSubclass, "balls", (IMP)&NFBalls);
    AddOverride(gTableSubclass, "getLogicalFrameTime", (IMP)&NFLogicalTime);
    AddOverride(gTableSubclass, "combinedBallRadiusSquared", (IMP)&NFCombinedRadius);
    AddOverride(gTableSubclass, "tableBounds", (IMP)&NFTableBounds);
    AddOverride(gTableSubclass, "isFastComputationEnabled", (IMP)&NFIsFast);
    AddOverride(gTableSubclass, "frictionProperties", (IMP)&NFFriction);
    AddOverride(gTableSubclass, "physicsAreas", (IMP)&NFPhysicsAreas);
    AddOverride(gTableSubclass, "shotResults", (IMP)&NFShotResults);
    AddOverride(gTableSubclass, "tableProperties", (IMP)&NFTableProperties);
    AddOverride(gTableSubclass, "tableShape", (IMP)&NFTableShape);
    AddOverride(gTableSubclass, "ruleset", (IMP)&NFRuleVoid);
    AddOverride(gTableSubclass, "ballBallCollisionEvent", (IMP)&NFEventBall);
    AddOverride(gTableSubclass, "ballCushionCollisionEvent", (IMP)&NFEventCushion);
    AddOverride(gTableSubclass, "ballPottedCallback", (IMP)&NFPottedCallback);
    AddOverride(gTableSubclass, "checkValidCushionShotCollision:", (IMP)&NFCheckCushionRule);
    AddOverride(gTableSubclass, "removeFromBallRunner:", (IMP)&NFRemoveRunner);
    AddOverride(gTableSubclass, "addToBallRunner:playSound:", (IMP)&NFAddRunner);
    objc_registerClassPair(gTableSubclass);

    gSession.table = class_createInstance(gTableSubclass, 0);
    gPropsObject = class_createInstance(gPropsClass, 0);
    gEventBall = class_createInstance(eventClass, 0);
    gEventCushion = class_createInstance(eventClass, 0);
    gBallArray = [[NSMutableArray alloc] initWithCapacity:16];
    gBallInstanceSize = class_getInstanceSize(gBallClass);
    if (gSession.table == nil || gPropsObject == nil || gEventBall == nil ||
        gEventCushion == nil || gBallArray == nil || gBallInstanceSize < 0xb0) {
        gFailure = "synthetic-allocation";
        return false;
    }
    for (int i = 0; i < 16; i++) {
        id ball = class_createInstance(gBallClass, 0);
        if (ball == nil) {
            gFailure = "ball-allocation";
            return false;
        }
        gBallRaw[i] = Raw(ball);
        [gBallArray addObject:ball];
    }
    gSession.balls = gBallArray;
    gSession.props = gPropsObject;
    gSession.ballEvent = gEventBall;
    gSession.cushionEvent = gEventCushion;
    PrepareVectors();
    WriteU64(Raw(gSession.table), 0x498, (uintptr_t)(__bridge void *)gBallArray);
    gObjectsReady = true;
    return true;
}

struct RawPoint { Vec2 p; double t; };
struct RawTrace {
    RawPoint *points;
    int count;
    int capacity;
    int number;
    bool moved;
    uint32_t finalState;
    double finalVx, finalVy, finalSx, finalSy, finalSz;
};

static double PerpendicularDistance(const RawPoint &p, const RawPoint &a, const RawPoint &b) {
    const double dx = b.p.x - a.p.x;
    const double dy = b.p.y - a.p.y;
    const double px = p.p.x - a.p.x;
    const double py = p.p.y - a.p.y;
    const double den = std::sqrt(dx * dx + dy * dy);
    if (den == 0.0) return std::sqrt(px * px + py * py);
    return std::fabs(dx * py - dy * px) / den;
}

static void MarkSimplified(const RawTrace &trace, int a, int b, bool *marked, int &count) {
    if (count >= eightball_r4::kForecastMaxPathPoints || b <= a + 1) return;
    double best = 0.0;
    int bestIndex = -1;
    for (int i = a + 1; i < b; i++) {
        const double d = PerpendicularDistance(trace.points[i], trace.points[a], trace.points[b]);
        if (d > best) { best = d; bestIndex = i; }
    }
    if (bestIndex < 0 || best <= 1.0e-12) return;
    marked[bestIndex] = true;
    count++;
    MarkSimplified(trace, a, bestIndex, marked, count);
    MarkSimplified(trace, bestIndex, b, marked, count);
}

static void FillPath(const RawTrace &trace, ForecastTrajectory *out) {
    out->pointCount = 0;
    out->pointsTruncated = false;
    if (trace.count <= 0) return;
    int kept = 0;
    if (trace.count <= eightball_r4::kForecastMaxPathPoints) {
        for (int i = 0; i < trace.count; i++) {
            out->points[kept] = trace.points[i].p;
            out->pointSeconds[kept] = trace.points[i].t;
            kept++;
        }
    } else {
        bool *marked = (bool *)std::calloc((size_t)trace.count, sizeof(bool));
        if (marked == nullptr) return;
        marked[0] = true;
        marked[trace.count - 1] = true;
        int marks = 2;
        MarkSimplified(trace, 0, trace.count - 1, marked, marks);
        for (int i = 0; i < trace.count && kept < eightball_r4::kForecastMaxPathPoints; i++) {
            if (!marked[i]) continue;
            out->points[kept] = trace.points[i].p;
            out->pointSeconds[kept] = trace.points[i].t;
            kept++;
        }
        std::free(marked);
        // A very jagged path reaching the cap is represented by its most
        // significant vertices and its true last endpoint. The endpoint was
        // marked first, so replace the last kept slot only if a middle vertex
        // filled the cap before it was visited.
        if (kept == eightball_r4::kForecastMaxPathPoints &&
            (out->points[kept - 1].x != trace.points[trace.count - 1].p.x ||
             out->points[kept - 1].y != trace.points[trace.count - 1].p.y)) {
            out->points[kept - 1] = trace.points[trace.count - 1].p;
            out->pointSeconds[kept - 1] = trace.points[trace.count - 1].t;
            out->pointsTruncated = true;
        }
        if (kept < trace.count) out->pointsTruncated = true;
    }
    out->pointCount = kept;
    out->end = trace.points[trace.count - 1].p;
}

static bool IsNativeMoving(const unsigned char *p) {
    return ReadF64(p, 0x30) != 0.0 || ReadF64(p, 0x38) != 0.0 ||
           ReadF64(p, 0x48) != 0.0 || ReadF64(p, 0x50) != 0.0 || ReadF64(p, 0x58) != 0.0;
}

static void FreeTraces(RawTrace *traces, int n) {
    if (traces == nullptr) return;
    for (int i = 0; i < n; i++) std::free(traces[i].points);
    std::free(traces);
}

}  // namespace

const char *LastFailure(void) {
#if !(defined(__APPLE__) && defined(__arm64__))
    return "unsupported-host";
#else
    return gFailure ? gFailure : "unknown";
#endif
}

#if !(defined(__APPLE__) && defined(__arm64__))
bool PredictLive(const eightball_r4::Analysis &, const eightball_r4::Snapshot &,
                 eightball_r4::TrajectoryForecast *) { return false; }
#else
bool PredictLive(const eightball_r4::Analysis &analysis, const Snapshot &snapshot,
                 TrajectoryForecast *output) {
    if (output == nullptr) { gFailure = "null-output"; return false; }
    if (!analysis.snapshotValid || !analysis.geometryValid) { gFailure = "input-not-ready"; return false; }
    if (snapshot.sampledCount <= 0 || snapshot.sampledCount > eightball_r4::kMaxBalls) {
        gFailure = "snapshot-count"; return false;
    }
    if (!PrepareObjects()) return false;

    // Reset all kinematic fields but preserve each instance's isa. Inactive
    // balls stay state 0 and are ignored by the original frame.
    for (int n = 0; n < 16; n++) {
        std::memset(gBallRaw[n] + sizeof(uintptr_t), 0, gBallInstanceSize - sizeof(uintptr_t));
    }
    int active = 0;
    for (int i = 0; i < snapshot.sampledCount; i++) {
        const eightball_r4::BallSample &b = snapshot.balls[i];
        if (b.number < 0 || b.number >= 16) { gFailure = "ball-number"; return false; }
        unsigned char *p = gBallRaw[b.number];
        WriteF64(p, 0x20, b.position.x);
        WriteF64(p, 0x28, b.position.y);
        WriteF64(p, 0x30, b.velocity.x);
        WriteF64(p, 0x38, b.velocity.y);
        WriteF64(p, 0x40, b.radius);
        WriteF64(p, 0x48, b.spinX);
        WriteF64(p, 0x50, b.spinY);
        WriteF64(p, 0x58, b.spinZ);
        const double volume = std::pow(b.radius, 3.0) *
            (3.14159265358979323846 * (4.0 / 3.0));
        WriteF64(p, 0x60, volume * table_data::kBallDensity);
        const uint32_t state = (uint32_t)b.state;
        std::memcpy(p + 0xac, &state, sizeof(state));
        if (b.state == 1) active++;
    }
    if (active == 0) { gFailure = "no-active-balls"; return false; }

    RawTrace *traces = (RawTrace *)std::calloc(16, sizeof(RawTrace));
    if (traces == nullptr) { gFailure = "trace-allocation"; return false; }
    int traceCount = 0;
    for (int i = 0; i < snapshot.sampledCount; i++) {
        const eightball_r4::BallSample &b = snapshot.balls[i];
        if (b.state != 1) continue;
        RawTrace &rt = traces[traceCount++];
        rt.number = b.number;
        rt.capacity = kMaxFrames + 2;
        rt.points = (RawPoint *)std::calloc((size_t)rt.capacity, sizeof(RawPoint));
        if (rt.points == nullptr) { gFailure = "point-allocation"; FreeTraces(traces, traceCount); return false; }
        rt.points[0].p = b.position;
        rt.points[0].t = 0.0;
        rt.count = 1;
        rt.finalState = 1;
        rt.finalVx = b.velocity.x; rt.finalVy = b.velocity.y;
        rt.finalSx = b.spinX; rt.finalSy = b.spinY; rt.finalSz = b.spinZ;
    }
    if (traceCount == 0) { gFailure = "no-active-traces"; FreeTraces(traces, traceCount); return false; }

    Class tableClass = objc_getClass("Table");
    Method updateMethod = tableClass ? class_getInstanceMethod(tableClass, sel_registerName("update:")) : NULL;
    if (updateMethod == NULL) { gFailure = "update-method-missing"; FreeTraces(traces, traceCount); return false; }
    const uintptr_t originalImp = (uintptr_t)method_getImplementation(updateMethod);
    if (originalImp == 0 || originalImp < (kSuppliedTableUpdateImp - kSuppliedNumericFrame)) {
        gFailure = "frame-address"; FreeTraces(traces, traceCount); return false;
    }
    const uintptr_t frameAddress = originalImp - (kSuppliedTableUpdateImp - kSuppliedNumericFrame);
    typedef void (*NativeFrame)(id, void *, uint64_t);
    NativeFrame frame = (NativeFrame)frameAddress;

    TrajectoryForecast result;
    std::memset(&result, 0, sizeof(result));
    result.valid = true;
    result.sampleNo = snapshot.sampleNo;
    result.inputMovingCount = analysis.movingBallCount;
    gSession.frameTime = kStepSeconds;
    int simulatedFrames = 0;
    bool stillMoving = true;
    for (int tick = 1; tick <= kMaxFrames && stillMoving; tick++) {
        alignas(16) unsigned char state[0x100] = {};
        state[0] = 1;
        const double target = gSession.frameTime + kStepSeconds;
        std::memcpy(state + 8, &target, sizeof(target));
        frame(gSession.table, state, 1);
        simulatedFrames = tick;
        stillMoving = false;
        for (int i = 0; i < traceCount; i++) {
            RawTrace &rt = traces[i];
            unsigned char *p = gBallRaw[rt.number];
            const uint32_t s = ReadU32(p, 0xac);
            const Vec2 pos = {ReadF64(p, 0x20), ReadF64(p, 0x28)};
            rt.finalState = s;
            rt.finalVx = ReadF64(p, 0x30); rt.finalVy = ReadF64(p, 0x38);
            rt.finalSx = ReadF64(p, 0x48); rt.finalSy = ReadF64(p, 0x50); rt.finalSz = ReadF64(p, 0x58);
            if (s == 1 || (s != 1 && rt.moved && rt.count > 0 &&
                (rt.points[rt.count - 1].p.x != pos.x || rt.points[rt.count - 1].p.y != pos.y))) {
                if (rt.count < rt.capacity) {
                    if (rt.count > 0 && (rt.points[rt.count - 1].p.x != pos.x || rt.points[rt.count - 1].p.y != pos.y || rt.moved)) {
                        rt.moved = true;
                    }
                    rt.points[rt.count].p = pos;
                    rt.points[rt.count].t = tick * kStepSeconds;
                    rt.count++;
                }
            }
            if (s == 1 && IsNativeMoving(p)) stillMoving = true;
        }
    }

    bool anyTimedOut = false;
    for (int i = 0; i < traceCount; i++) {
        RawTrace &rt = traces[i];
        // A ball is on the path if its initial native velocity/spin was nonzero
        // or the native frame moved it later. Duplicate stationary samples are
        // collapsed to one point.
        bool changed = rt.moved;
        if (!changed && rt.count > 1) {
            for (int j = 1; j < rt.count; j++) {
                if (rt.points[j].p.x != rt.points[0].p.x || rt.points[j].p.y != rt.points[0].p.y) {
                    changed = true; break;
                }
            }
        }
        if (!changed) continue;
        if (rt.finalState == 1 && (rt.finalVx != 0.0 || rt.finalVy != 0.0 || rt.finalSx != 0.0 ||
            rt.finalSy != 0.0 || rt.finalSz != 0.0)) anyTimedOut = true;
        if (result.pathCount >= eightball_r4::kMaxBalls) break;
        ForecastTrajectory &path = result.paths[result.pathCount++];
        std::memset(&path, 0, sizeof(path));
        path.number = rt.number;
        path.hasPath = true;
        path.pocketIndex = -1;
        path.scope = eightball_r4::kForecastScopeDirect;
        path.predictedSeconds = rt.points[rt.count - 1].t;
        if (rt.finalState != 1) {
            path.outcome = eightball_r4::kForecastPocketCandidate;
            result.pocketCandidateCount++;
        } else if (rt.finalVx == 0.0 && rt.finalVy == 0.0 && rt.finalSx == 0.0 &&
                   rt.finalSy == 0.0 && rt.finalSz == 0.0) {
            path.outcome = eightball_r4::kForecastStop;
            result.completedPathCount++;
        } else {
            path.outcome = eightball_r4::kForecastTimeLimit;
            result.unresolvedCount++;
        }
        FillPath(rt, &path);
        if (path.pointCount < 2) path.hasPath = false;
    }
    result.steps = simulatedFrames;
    result.simulatedSeconds = simulatedFrames * kStepSeconds;
    result.timedOut = anyTimedOut;
    result.completed = !anyTimedOut && result.pathCount > 0 && result.completedPathCount == result.pathCount;
    if (result.pathCount == 0) {
        gFailure = "no-moving-paths";
        FreeTraces(traces, traceCount);
        return false;
    }
    FreeTraces(traces, traceCount);
    *output = result;
    gFailure = "";
    return true;
}
#endif

}  // namespace eightball_native
#endif  // Apple arm64
