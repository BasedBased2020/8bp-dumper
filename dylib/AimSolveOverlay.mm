// v8.2: guarded R2 configurable power beside the retained v7 automatic aim
// for 8BP 56.36.1. This is the only translation unit allowed to write game
// memory, and aim/power cannot be armed together.
//
// v7 aim: one VisualGuide+0x28 write on the first eligible power pull, after
// solving the selected ball/pocket. Invalid geometry or a blocked path writes
// nothing. R2 power: after a stable active hold, store the selected binary64
// once through the game's original -[VisualCue setPower:]. That method is then
// guarded for this exact cue until release/launch: the game's later touch
// recomputations become requests for the selected target instead of
// overwriting it. The guard is disengaged on master-off, bypass, launch or
// timeout. Every calculation, intervention, readback and launch observation is
// logged beside the unchanged v4 raw trace format.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#include "ProbeLayout.h"
#include "AimGeometry.h"
#include "PowerControl.h"

#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

static const double kV7Pi = 3.14159265358979323846264338327950288;
static const double kV7LaunchSpeedThreshold = 0.5;
static const uint64_t kV7NoLaunchTimeoutNs = 1500ULL * 1000ULL * 1000ULL;
static const CGFloat kV7IconSize = 48.0;
static const uint64_t kV7TablePropertiesOffset = 0x3f8;
static const uint64_t kV7TableBoundsOffset = 0x5d0;

// Both concrete classes own their pocket vectors at different offsets. The
// runtime class of the object at Table+0x3f8 selects the layout; never probe
// one class's offsets against the other. Values are the 56.36.1 ivar dump.
struct V7TablePropertiesLayout {
    const char *className;
    uint64_t pocketsOffset;
    uint64_t aimPointsOffset;
};
static const V7TablePropertiesLayout kV7TablePropertiesLayouts[] = {
    {"TenByFiveTableProperties", 0x38, 0x50},
    {"TenByFiveNarrowTableProperties", 0x68, 0x80},
};

typedef NS_ENUM(NSInteger, EightBallTrialPhase) {
    EightBallTrialPhaseIdle = 0,
    EightBallTrialPhaseArmed = 1,
    EightBallTrialPhaseAwaitingRelease = 2,
    EightBallTrialPhaseAwaitingMotion = 3,
};

typedef NS_ENUM(NSInteger, EightBallPowerPhase) {
    EightBallPowerPhaseIdle = 0,
    EightBallPowerPhaseArmed = 1,
    EightBallPowerPhaseWatching = 2,
    EightBallPowerPhaseCommitted = 3,
    EightBallPowerPhaseAwaitingMotion = 4,
};

static const uint64_t kV8VisualCuePowerOffset = 0x3f0;

// ---------------------------------------------------------------------------
// v8.2 power guard.
//
// Static analysis of 56.36.1 and the v8.0.1 release trace agree on the path:
// delayed touch actions call -[VisualCue setPower:] with x2 pointing to the
// natural binary64. The original method clamps/stores mPower and recomputes
// mCurrentPowerOffset. Replacing this one method IMP lets the selected target
// survive the game's own release recomputation without racing its shot code.
// Only the exact VisualCue under an engaged trial is redirected; all other
// calls enter the original IMP with the original pointer unchanged.
// ---------------------------------------------------------------------------

typedef void (*V82SetPowerFunction)(void *, void *, const double *);
static V82SetPowerFunction gV82OriginalSetPower = NULL;
static std::atomic<bool> gV82PowerGuardEngaged(false);
static std::atomic<uintptr_t> gV82PowerGuardCue(0);
static std::atomic<uint64_t> gV82PowerGuardTargetBits(0);
static std::atomic<uint64_t> gV82PowerGuardCallsSeen(0);
static std::atomic<uint64_t> gV82PowerGuardInputsReplaced(0);
static std::atomic<uint64_t> gV82PowerGuardLastInputBits(0);
static std::atomic<uint64_t> gV82PowerGuardFirstDifferentBits(~0ULL);

static uint64_t V82DoubleBits(double value) {
    uint64_t bits = 0;
    std::memcpy(&bits, &value, sizeof(bits));
    return bits;
}

static double V82DoubleFromBits(uint64_t bits) {
    double value = 0.0;
    std::memcpy(&value, &bits, sizeof(value));
    return value;
}

static void V82GuardedSetPower(void *object, void *selector, const double *incoming) {
    using namespace eightball_power_v8;
    V82SetPowerFunction original = gV82OriginalSetPower;
    if (!original) return;
    const bool engaged = gV82PowerGuardEngaged.load(std::memory_order_acquire);
    const bool sameCue = engaged && object == (void *)gV82PowerGuardCue.load(std::memory_order_relaxed);
    const uint64_t targetBits = sameCue ? gV82PowerGuardTargetBits.load(std::memory_order_relaxed) : 0;
    const double target = V82DoubleFromBits(targetBits);
    const bool targetValid = sameCue && std::isfinite(target) && target >= 0.0 && target <= 1.0;
    if (DecideGuardedSetPower(engaged, sameCue, targetValid) == GuardCallDecision::UseRequestedTarget) {
        gV82PowerGuardCallsSeen.fetch_add(1, std::memory_order_relaxed);
        if (incoming) {
            uint64_t incomingBits = 0;
            std::memcpy(&incomingBits, incoming, sizeof(incomingBits));
            gV82PowerGuardLastInputBits.store(incomingBits, std::memory_order_relaxed);
            if (IncomingDiffersFromTarget(incoming, targetBits)) {
                uint64_t expected = ~0ULL;
                gV82PowerGuardFirstDifferentBits.compare_exchange_strong(
                    expected, incomingBits, std::memory_order_relaxed);
                gV82PowerGuardInputsReplaced.fetch_add(1, std::memory_order_relaxed);
            }
        } else {
            gV82PowerGuardInputsReplaced.fetch_add(1, std::memory_order_relaxed);
        }
        original(object, selector, &target);
        return;
    }
    original(object, selector, incoming);
}

static BOOL V82EnsurePowerGuardInstalled(void) {
    static BOOL attempted = NO;
    static BOOL ready = NO;
    if (attempted) return ready;
    attempted = YES;
    Class cls = objc_getClass("VisualCue");
    SEL selector = sel_registerName("setPower:");
    Method method = cls ? class_getInstanceMethod(cls, selector) : NULL;
    IMP original = method ? method_getImplementation(method) : NULL;
    IMP replacement = reinterpret_cast<IMP>(&V82GuardedSetPower);
    if (!original || original == replacement) return NO;
    gV82OriginalSetPower = reinterpret_cast<V82SetPowerFunction>(original);
    method_setImplementation(method, replacement);
    ready = method_getImplementation(method) == replacement;
    if (!ready) gV82OriginalSetPower = NULL;
    return ready;
}

struct V82PowerGuardSnapshot {
    bool engaged;
    uint64_t callsSeen;
    uint64_t inputsReplaced;
    uint64_t lastInputBits;
    uint64_t firstDifferentBits;
};

static V82PowerGuardSnapshot V82SnapshotPowerGuard(void) {
    V82PowerGuardSnapshot snapshot;
    snapshot.engaged = gV82PowerGuardEngaged.load(std::memory_order_acquire);
    snapshot.callsSeen = gV82PowerGuardCallsSeen.load(std::memory_order_relaxed);
    snapshot.inputsReplaced = gV82PowerGuardInputsReplaced.load(std::memory_order_relaxed);
    snapshot.lastInputBits = gV82PowerGuardLastInputBits.load(std::memory_order_relaxed);
    snapshot.firstDifferentBits = gV82PowerGuardFirstDifferentBits.load(std::memory_order_relaxed);
    return snapshot;
}

static void V82EngagePowerGuard(uintptr_t cueAddress, double target) {
    gV82PowerGuardCallsSeen.store(0, std::memory_order_relaxed);
    gV82PowerGuardInputsReplaced.store(0, std::memory_order_relaxed);
    gV82PowerGuardLastInputBits.store(0, std::memory_order_relaxed);
    gV82PowerGuardFirstDifferentBits.store(~0ULL, std::memory_order_relaxed);
    gV82PowerGuardTargetBits.store(V82DoubleBits(target), std::memory_order_relaxed);
    gV82PowerGuardCue.store(cueAddress, std::memory_order_relaxed);
    gV82PowerGuardEngaged.store(true, std::memory_order_release);
}

static BOOL V82DisengagePowerGuard(void) {
    return gV82PowerGuardEngaged.exchange(false, std::memory_order_acq_rel) ? YES : NO;
}

static double V7NormalizeRad(double angle) {
    return eightball_aim_v7::NormalizeRadians(angle);
}

// Mode 7 was observed in earlier full matches; mode 5 was the online play mode
// in the v5.0.1 authority session. Both are accepted. Menus (-1), other states
// and practice variants that report another value remain denied until tested.
static bool V7IsAcceptedPlayMode(double gameMode) {
    return gameMode == 5.0 || gameMode == 7.0;
}

static double V7SignedAngleDelta(double from, double to) {
    return eightball_aim_v7::SignedAngleDelta(from, to);
}

// ---------------------------------------------------------------------------
// Append-only JSONL evidence log. Main thread only.
// ---------------------------------------------------------------------------

static int gV7EventFd = -1;
static uint64_t gV7EventSeq = 0;
static uint64_t gV7SessionId = 0;
static NSString *gV7Directory = nil;
static NSString *gV7EventFileName = nil;
static NSString *gV7EventPath = nil;

// Same userspace-pointer sanity gate as the sampler in Probe.mm. The helper
// there is translation-unit local, so the experiment carries its own copy.
static inline bool V7IsPlausibleDataPointer(uintptr_t value) {
    return value >= 0x100000000ULL && value < 0x0001000000000000ULL && (value & 7u) == 0;
}

static void V7WriteEvent(NSDictionary *event) {
    if (gV7EventFd < 0) return;
    NSError *error = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:event options:0 error:&error];
    if (!json) {
        NSLog(@"[8bp-v7] event encode failed: %@", error);
        return;
    }
    NSMutableData *line = [NSMutableData dataWithData:json];
    const uint8_t newline = '\n';
    [line appendBytes:&newline length:1];
    const uint8_t *bytes = (const uint8_t *)line.bytes;
    size_t remaining = (size_t)line.length;
    while (remaining > 0) {
        ssize_t written = write(gV7EventFd, bytes, remaining);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) {
            NSLog(@"[8bp-v7] event write failed: %s", std::strerror(errno));
            return;
        }
        bytes += written;
        remaining -= (size_t)written;
    }
    fsync(gV7EventFd);
}

static NSMutableDictionary *V7Event(NSString *name) {
    gV7EventSeq++;
    return [@{@"seq": @(gV7EventSeq),
              @"event": name,
              @"product": @"EightBallDynamicProbe-v8.2.0-PowerAim",
              @"sessionIdHex": [NSString stringWithFormat:@"%016llx", (unsigned long long)gV7SessionId]}
            mutableCopy];
}

// ---------------------------------------------------------------------------
// Trial state machine. Main thread only, driven by the same 60 Hz timer that
// snapshots the read-only trace.
// ---------------------------------------------------------------------------

@class EightBallV7Experiment;
@class EightBallV7PanelController;

static EightBallV7Experiment *gV7Experiment = nil;
static EightBallV7PanelController *gV7PanelController = nil;
static UIWindow *gV7OverlayWindow = nil;
static int gV7InstallAttempts = 0;

static id V7JSONDouble(double value) {
    return std::isfinite(value) ? (id)@(value) : (id)@"non-finite";
}

static NSString *V7Hex(uint64_t value) {
    return [NSString stringWithFormat:@"0x%llx", (unsigned long long)value];
}

static void V82AddPowerGuardFields(NSMutableDictionary *event, V82PowerGuardSnapshot snapshot) {
    event[@"powerGuardEngaged"] = @(snapshot.engaged);
    event[@"powerGuardCallsSeen"] = @(snapshot.callsSeen);
    event[@"powerGuardInputsReplaced"] = @(snapshot.inputsReplaced);
    if (snapshot.callsSeen > 0) {
        event[@"powerGuardLastInput"] = V7JSONDouble(V82DoubleFromBits(snapshot.lastInputBits));
    }
    if (snapshot.firstDifferentBits != ~0ULL) {
        event[@"powerGuardFirstReplacedInput"] = V7JSONDouble(V82DoubleFromBits(snapshot.firstDifferentBits));
    }
}

static NSString *V7PocketName(int index) {
    switch (index) {
        case 0: return @"Bottom Left";
        case 1: return @"Bottom Middle";
        case 2: return @"Bottom Right";
        case 3: return @"Top Right";
        case 4: return @"Top Middle";
        case 5: return @"Top Left";
        default: return @"Invalid";
    }
}

static NSDictionary *V7Vec2Dictionary(eightball_aim_v7::Vec2 p) {
    return @{@"x": @(p.x), @"y": @(p.y)};
}

static NSDictionary *V7SolutionDictionary(const eightball_aim_v7::Solution &s) {
    return @{
        @"status": [NSString stringWithUTF8String:eightball_aim_v7::StatusName(s.status)],
        @"cuePosition": V7Vec2Dictionary(s.cue),
        @"targetPosition": V7Vec2Dictionary(s.target),
        @"pocketAimPoint": V7Vec2Dictionary(s.aimPoint),
        @"ghostBallCentre": V7Vec2Dictionary(s.ghost),
        @"cueLaunchDirection": V7Vec2Dictionary(s.cueDirection),
        @"objectTravelDirection": V7Vec2Dictionary(s.objectDirection),
        @"cueRadius": @(s.cueRadius),
        @"targetRadius": @(s.targetRadius),
        @"combinedRadius": @(s.cueRadius + s.targetRadius),
        @"cueToTargetDistance": @(s.centerDistance),
        @"targetToPocketAimDistance": @(s.objectDistance),
        @"cueToGhostDistance": @(s.ghostDistance),
        @"launchHeadingRad": @(s.launchHeadingRad),
        @"launchHeadingNormalizedRad": @(s.launchHeadingNormalizedRad),
        @"launchHeadingDeg": @(s.launchHeadingNormalizedRad * 180.0 / kV7Pi),
        @"cutAngleRad": @(s.cutAngleRad),
        @"cutAngleDeg": @(s.cutAngleRad * 180.0 / kV7Pi),
        @"cuePathClearance": @(s.cueClearance),
        @"objectPathClearance": @(s.objectClearance),
        @"cueBlockingBall": @(s.cueBlockingBall),
        @"objectBlockingBall": @(s.objectBlockingBall),
        @"hasCueObstacle": @(s.cueBlockingBall != -1 || s.cueClearance < eightball_aim_v7::kNoObstacleClearance),
        @"hasObjectObstacle": @(s.objectBlockingBall != -1 || s.objectClearance < eightball_aim_v7::kNoObstacleClearance),
    };
}

// ---------------------------------------------------------------------------
// Live geometry read. Only the addresses already present in the sampled
// ProbeRecord are followed. Every length, class and value is checked before
// the solver sees anything; a failed read is an event, never a guessed aim.
// ---------------------------------------------------------------------------

static bool V7ReadMemoryU64(uint64_t address, uint64_t *out) {
    if (!V7IsPlausibleDataPointer((uintptr_t)address)) return false;
    *out = *(volatile const uint64_t *)(uintptr_t)address;
    return true;
}

static bool V7ReadMemoryDouble(uint64_t address, double *out) {
    if (!V7IsPlausibleDataPointer((uintptr_t)address)) return false;
    *out = *(volatile const double *)(uintptr_t)address;
    return true;
}

static BOOL V7ReadTableGeometry(uint64_t tableAddress,
                                eightball_aim_v7::TableInput &table,
                                NSMutableDictionary *diag) {
    std::memset(&table, 0, sizeof(table));
    diag[@"tableAddress"] = V7Hex(tableAddress);
    if (!V7IsPlausibleDataPointer((uintptr_t)tableAddress)) {
        diag[@"failure"] = @"invalid_table_pointer";
        return NO;
    }

    uint64_t propertiesAddress = 0;
    if (!V7ReadMemoryU64(tableAddress + kV7TablePropertiesOffset, &propertiesAddress) ||
        !V7IsPlausibleDataPointer((uintptr_t)propertiesAddress)) {
        diag[@"failure"] = @"invalid_properties_pointer";
        return NO;
    }
    diag[@"tablePropertiesAddress"] = V7Hex(propertiesAddress);

    Class propertiesClass = object_getClass((__bridge id)(void *)(uintptr_t)propertiesAddress);
    const char *rawClassName = propertiesClass ? class_getName(propertiesClass) : "unknown";
    NSString *className = [NSString stringWithUTF8String:rawClassName] ?: @"unknown";
    diag[@"tablePropertiesClassName"] = className;
    const V7TablePropertiesLayout *layout = NULL;
    for (size_t i = 0; i < sizeof(kV7TablePropertiesLayouts) / sizeof(kV7TablePropertiesLayouts[0]); i++) {
        if (rawClassName && std::strcmp(rawClassName, kV7TablePropertiesLayouts[i].className) == 0) {
            layout = &kV7TablePropertiesLayouts[i];
            break;
        }
    }
    if (!layout) {
        diag[@"failure"] = @"unexpected_table_properties_class";
        return NO;
    }
    diag[@"layout"] = [NSString stringWithUTF8String:layout->className];
    diag[@"pocketCentersVectorOffset"] =
        [NSString stringWithFormat:@"0x%llx", (unsigned long long)layout->pocketsOffset];
    diag[@"objectAimPointsVectorOffset"] =
        [NSString stringWithFormat:@"0x%llx", (unsigned long long)layout->aimPointsOffset];

    uint64_t aimBegin = 0;
    uint64_t aimEnd = 0;
    if (!V7ReadMemoryU64(propertiesAddress + layout->aimPointsOffset, &aimBegin) ||
        !V7ReadMemoryU64(propertiesAddress + layout->aimPointsOffset + 8, &aimEnd) ||
        !V7IsPlausibleDataPointer((uintptr_t)aimBegin) ||
        !V7IsPlausibleDataPointer((uintptr_t)aimEnd)) {
        diag[@"failure"] = @"pocket_aim_points_pointer_invalid";
        return NO;
    }
    diag[@"pocketAimPointsBegin"] = V7Hex(aimBegin);
    diag[@"pocketAimPointsEnd"] = V7Hex(aimEnd);
    if (aimEnd <= aimBegin || ((aimEnd - aimBegin) % 16) != 0) {
        diag[@"failure"] = @"pocket_aim_points_span_invalid";
        return NO;
    }
    const uint64_t aimCount = (aimEnd - aimBegin) / 16;
    diag[@"pocketAimPointCount"] = @(aimCount);
    if (aimCount != (uint64_t)eightball_aim_v7::kMaxPockets) {
        diag[@"failure"] = @"pocket_aim_points_count_not_six";
        return NO;
    }
    for (uint64_t i = 0; i < aimCount; i++) {
        double x = 0.0;
        double y = 0.0;
        if (!V7ReadMemoryDouble(aimBegin + i * 16, &x) ||
            !V7ReadMemoryDouble(aimBegin + i * 16 + 8, &y) ||
            !std::isfinite(x) || !std::isfinite(y) ||
            std::fabs(x) > 1000.0 || std::fabs(y) > 1000.0) {
            diag[@"failure"] = @"pocket_aim_point_value_invalid";
            return NO;
        }
        table.pocketAimPoints[i] = {x, y};
    }

    uint64_t centersBegin = 0;
    uint64_t centersEnd = 0;
    if (!V7ReadMemoryU64(propertiesAddress + layout->pocketsOffset, &centersBegin) ||
        !V7ReadMemoryU64(propertiesAddress + layout->pocketsOffset + 8, &centersEnd) ||
        !V7IsPlausibleDataPointer((uintptr_t)centersBegin) ||
        !V7IsPlausibleDataPointer((uintptr_t)centersEnd)) {
        diag[@"failure"] = @"pocket_centers_pointer_invalid";
        return NO;
    }
    diag[@"pocketCentersBegin"] = V7Hex(centersBegin);
    diag[@"pocketCentersEnd"] = V7Hex(centersEnd);
    if (centersEnd <= centersBegin || ((centersEnd - centersBegin) % 16) != 0 ||
        (centersEnd - centersBegin) / 16 != aimCount) {
        diag[@"failure"] = @"pocket_centers_span_invalid";
        return NO;
    }
    for (uint64_t i = 0; i < aimCount; i++) {
        double x = 0.0;
        double y = 0.0;
        if (!V7ReadMemoryDouble(centersBegin + i * 16, &x) ||
            !V7ReadMemoryDouble(centersBegin + i * 16 + 8, &y) ||
            !std::isfinite(x) || !std::isfinite(y) ||
            std::fabs(x) > 1000.0 || std::fabs(y) > 1000.0) {
            diag[@"failure"] = @"pocket_center_value_invalid";
            return NO;
        }
        table.pocketCenters[i] = {x, y};
    }

    // MCRect is four doubles: origin.x, origin.y, size.width, size.height.
    double bounds[4] = {0.0, 0.0, 0.0, 0.0};
    for (uint64_t i = 0; i < 4; i++) {
        if (!V7ReadMemoryDouble(tableAddress + kV7TableBoundsOffset + i * 8, &bounds[i])) {
            diag[@"failure"] = @"table_bounds_unreadable";
            return NO;
        }
        diag[[NSString stringWithFormat:@"tableBoundsRawD%llu", (unsigned long long)i]] =
            V7JSONDouble(bounds[i]);
        if (!std::isfinite(bounds[i])) {
            diag[@"failure"] = @"table_bounds_non_finite";
            return NO;
        }
    }
    if (bounds[0] < -1000.0 || bounds[0] > 1000.0 ||
        bounds[1] < -1000.0 || bounds[1] > 1000.0 ||
        bounds[2] < 50.0 || bounds[2] > 1000.0 ||
        bounds[3] < 25.0 || bounds[3] > 1000.0) {
        diag[@"failure"] = @"table_bounds_dimensions_unexpected";
        return NO;
    }
    table.minX = bounds[0];
    table.minY = bounds[1];
    table.maxX = bounds[0] + bounds[2];
    table.maxY = bounds[1] + bounds[3];
    table.pocketCount = (int)aimCount;
    return YES;
}

static BOOL V7BallsFromRecord(const ProbeRecord &rec,
                              eightball_aim_v7::BallInput *balls,
                              int *countOut,
                              NSString **failure) {
    if (rec.sampledBalls > (uint64_t)kProbeMaxBalls) {
        *failure = @"sampled_ball_count_exceeds_schema";
        return NO;
    }
    if (rec.sampledBalls == 0) {
        *failure = @"no_sampled_balls";
        return NO;
    }
    for (uint64_t i = 0; i < rec.sampledBalls; i++) {
        const ProbeBall &pb = rec.balls[i];
        if (!std::isfinite(pb.number) || pb.number < 0.0 || pb.number > 16.0 ||
            std::fabs(pb.number - nearbyint(pb.number)) > 1.0e-9) {
            *failure = @"invalid_sampled_ball_number";
            return NO;
        }
        if (!std::isfinite(pb.state) ||
            std::fabs(pb.state - nearbyint(pb.state)) > 1.0e-9) {
            *failure = @"invalid_sampled_ball_state";
            return NO;
        }
        eightball_aim_v7::BallInput &out = balls[i];
        out.number = (int)nearbyint(pb.number);
        out.state = (int)nearbyint(pb.state);
        out.position = {pb.positionX, pb.positionY};
        out.radius = pb.radius;
    }
    *countOut = (int)rec.sampledBalls;
    return YES;
}

@interface EightBallV7Experiment : NSObject
@property (nonatomic, assign) BOOL masterEnabled;
@property (nonatomic, assign) BOOL aimTestEnabled;
@property (nonatomic, assign) BOOL powerTestEnabled;
@property (nonatomic, assign) BOOL dryRun;
@property (nonatomic, assign) int targetBallNumber;
@property (nonatomic, assign) int pocketIndex;
@property (nonatomic, assign) int powerTargetPercent;
@property (nonatomic, assign) EightBallTrialPhase phase;
@property (nonatomic, assign) EightBallPowerPhase powerPhase;
@property (nonatomic, copy) NSString *statusText;
@property (nonatomic, copy) void (^stateChanged)(void);
- (void)cycleTargetBallBy:(int)delta;
- (void)cyclePocketBy:(int)delta;
- (void)stepPowerTargetBy:(int)deltaSteps;
- (void)setDryRun:(BOOL)dryRun;
- (void)processRecord:(ProbeRecord &)rec;
@end

@interface EightBallV7Experiment ()
@property (nonatomic, assign) BOOL previousPowerActive;
@property (nonatomic, assign) uint64_t lastSampleNo;
@property (nonatomic, assign) uint64_t lastMonoNs;
@property (nonatomic, assign) uint64_t trialId;
@property (nonatomic, assign) uint64_t triggerSample;
@property (nonatomic, assign) uint64_t triggerMonoNs;
@property (nonatomic, assign) uint64_t releaseSample;
@property (nonatomic, assign) uint64_t releaseMonoNs;
@property (nonatomic, assign) double originalRawRad;
@property (nonatomic, assign) double originalNormalizedRad;
@property (nonatomic, assign) double requestedRad;
@property (nonatomic, assign) BOOL hasRequestedAngle;
@property (nonatomic, assign) BOOL previousPowerSampleActive;
@property (nonatomic, assign) uint64_t powerTrialId;
@property (nonatomic, assign) uint64_t powerTriggerSample;
@property (nonatomic, assign) uint64_t powerTriggerMonoNs;
@property (nonatomic, assign) uint64_t powerCommitSample;
@property (nonatomic, assign) uint64_t powerCommitMonoNs;
@property (nonatomic, assign) uint64_t powerReleaseSample;
@property (nonatomic, assign) uint64_t powerReleaseMonoNs;
@property (nonatomic, assign) double powerAtCommitBefore;
@property (nonatomic, assign) double powerAtCommitAfter;
@property (nonatomic, assign) double requestedPower;
@property (nonatomic, assign) double powerAtRelease;
@property (nonatomic, assign) BOOL powerWriteIssued;
@property (nonatomic, assign) BOOL powerDriftObserved;
@property (nonatomic, assign) BOOL powerCommittedWasDryRun;
@property (nonatomic, assign) BOOL powerDriftEventSent;
@property (nonatomic, assign) int powerStableCount;
@property (nonatomic, assign) double powerStableLastPower;
@property (nonatomic, assign) double powerStableTouchX;
@property (nonatomic, assign) double powerStableTouchY;
@end

@implementation EightBallV7Experiment

- (instancetype)init {
    self = [super init];
    if (self) {
        _masterEnabled = NO;
        _aimTestEnabled = NO;
        _powerTestEnabled = NO;
        _dryRun = NO;
        _targetBallNumber = 1;
        _pocketIndex = 0;
        _powerTargetPercent = eightball_power_v8::kDefaultTargetPercent;
        _phase = EightBallTrialPhaseIdle;
        _powerPhase = EightBallPowerPhaseIdle;
        _statusText = @"OFF - all writes disabled";
    }
    return self;
}

- (void)notifyState {
    void (^changed)(void) = self.stateChanged;
    if (changed) changed();
}

- (void)logSessionConfiguration {
    NSMutableDictionary *event = V7Event(@"session_configured");
    event[@"probeVersion"] = @"8.2.0";
    event[@"eventSchema"] = @6;
    event[@"traceMagic"] = @"8BPTRC04";
    event[@"traceFormatVersion"] = @(kProbeFormatVersion);
    event[@"traceRecordBytes"] = @(sizeof(ProbeRecord));
    event[@"mode"] = @"automatic_direct_pot_aim_and_guarded_r2_configurable_power";
    event[@"solverVersion"] = @"ghost_ball_centerline_v1";
    event[@"targetField"] = @"VisualGuide.guideAimAngle";
    event[@"targetFieldOffset"] = @"0x28";
    event[@"allowedGameModes"] = @[@5, @7];
    event[@"requiresLocalPlayerAndTurnEntry"] = @YES;
    event[@"requiresPowerModeRisingEdge"] = @YES;
    event[@"maxDirectWritesPerAimTrial"] = @1;
    event[@"maxDirectWritesPerArm"] = @1;
    event[@"maxDirectWritesPerShot"] = @1;
    event[@"writeValue"] = @"exact_calculated_heading_binary64";
    event[@"manualOffsetRoundingApplied"] = @NO;
    event[@"defaultTargetBall"] = @1;
    event[@"defaultPocketIndex"] = @0;
    event[@"pocketNames"] = @[@"Bottom Left", @"Bottom Middle", @"Bottom Right",
                              @"Top Right", @"Top Middle", @"Top Left"];
    event[@"objectTarget"] = @"mPocketAimPoints (layout selected by runtime class)";
    event[@"geometrySource"] = @"Table.mTableProperties; exact class selects mPockets and mPocketAimPoints vector offsets";
    event[@"tablePropertiesOffset"] = @"0x3f8";
    event[@"geometryLayouts"] = @[
        @{@"className": @"TenByFiveTableProperties", @"pocketCentersVectorOffset": @"0x38",
          @"objectAimPointsVectorOffset": @"0x50"},
        @{@"className": @"TenByFiveNarrowTableProperties", @"pocketCentersVectorOffset": @"0x68",
          @"objectAimPointsVectorOffset": @"0x80"},
    ];
    event[@"tableBoundsOffset"] = @"0x5d0";
    event[@"geometrySampled"] = @"live_at_power_rising_edge";
    event[@"requiresClearCueAndObjectPaths"] = @YES;
    event[@"noLaunchTimeoutNs"] = @(kV7NoLaunchTimeoutNs);
    event[@"launchSpeedThreshold"] = @(kV7LaunchSpeedThreshold);
    event[@"defaultMasterEnabled"] = @NO;
    event[@"defaultAimTestEnabled"] = @NO;
    event[@"defaultDryRun"] = @NO;
    event[@"runtimeFeatures"] = @[@"v7_1_automatic_aim", @"r2_guarded_configurable_power"];
    event[@"powerMode"] = @"r2_guarded_configurable_power_normalized";
    event[@"powerTargetField"] = @"VisualCue.mPower";
    event[@"powerTargetFieldOffset"] = @"0x3f0";
    event[@"powerTargetMinPercent"] = @(eightball_power_v8::kMinTargetPercent);
    event[@"powerTargetMaxPercent"] = @(eightball_power_v8::kMaxTargetPercent);
    event[@"powerTargetStepPercent"] = @(eightball_power_v8::kTargetStepPercent);
    event[@"defaultPowerTargetPercent"] = @(eightball_power_v8::kDefaultTargetPercent);
    event[@"powerWriteEncoding"] = @"binary64_target_percent_divided_by_100";
    event[@"powerCommitStableActiveSamples"] = @(eightball_power_v8::kStableSamplesRequired);
    event[@"powerStabilitySignals"] = @[@"cue.power", @"cue.previousTouchPointX", @"cue.previousTouchPointY"];
    event[@"powerReadbackTolerance"] = @(eightball_power_v8::kReadbackTolerance);
    event[@"maxDirectPowerStoresPerTrial"] = @1;
    event[@"maxDirectPowerStoresPerArm"] = @1;
    event[@"maxDirectPowerStoresPerShot"] = @1;
    event[@"powerGuardPolicy"] = @"guard_original_VisualCue_setPower_for_exact_cue_after_commit";
    event[@"powerGuardSubstitutionScope"] = @"engaged_trial_only_exact_cue_only_original_IMP_terminates_at_launch_or_timeout";
    event[@"powerGuardInstallPolicy"] = @"lazy_on_first_real_power_arm";
    event[@"powerTargetsObservedInV6"] = @[@"0.3403", @"1.0"];
    event[@"powerCommitPolicy"] = @"one_initial_store_after_identical_hold_then_guard_until_launch";
    event[@"powerLaunchMetric"] = @"hypot(cueBall.velocityX, cueBall.velocityY) first sampled speed above launchSpeedThreshold";
    event[@"panelLayout"] = @"v8_0_1_fixed_width_pinned_header_and_status_scrolling_controls";
    event[@"directory"] = gV7Directory ?: @"";
    V7WriteEvent(event);
}

- (NSString *)currentKindName {
    return self.dryRun ? @"control_no_write" : @"auto_aim_write";
}

- (NSString *)readyStatus {
    if (!_masterEnabled) return @"OFF - all writes disabled";
    if (self.dryRun) {
        return [NSString stringWithFormat:@"READY - CONTROL ball %d -> %@; arm next shot",
                self.targetBallNumber, V7PocketName(self.pocketIndex)];
    }
    return [NSString stringWithFormat:@"READY - ball %d -> %@; arm next shot",
            self.targetBallNumber, V7PocketName(self.pocketIndex)];
}

- (NSString *)statusForArmedShot {
    if (self.dryRun) {
        return [NSString stringWithFormat:@"ARMED - CONTROL ball %d -> %@; no write",
                self.targetBallNumber, V7PocketName(self.pocketIndex)];
    }
    return [NSString stringWithFormat:@"ARMED - ball %d -> %@; pulling power computes the aim",
            self.targetBallNumber, V7PocketName(self.pocketIndex)];
}

- (void)setMasterEnabled:(BOOL)enabled {
    if (_masterEnabled == enabled) return;
    _masterEnabled = enabled;
    const BOOL guardWasEngaged = !enabled && V82DisengagePowerGuard();
    NSMutableDictionary *change = V7Event(@"master_changed");
    change[@"enabled"] = @(enabled);
    change[@"powerGuardWasEngaged"] = @(guardWasEngaged);
    change[@"sampleNo"] = @(self.lastSampleNo);
    change[@"monotonicNs"] = @(self.lastMonoNs);
    V7WriteEvent(change);

    if (!enabled) {
        if (self.powerPhase == EightBallPowerPhaseArmed ||
            self.powerPhase == EightBallPowerPhaseWatching) {
            const BOOL wasCommitted = self.powerWriteIssued;
            _powerTestEnabled = NO;
            self.powerPhase = EightBallPowerPhaseIdle;
            NSMutableDictionary *cancel = V7Event(@"power_trial_cancelled");
            cancel[@"powerTrialId"] = @(self.powerTrialId);
            cancel[@"stage"] = wasCommitted ? @"committed" : @"before_commit";
            cancel[@"reason"] = @"master_disabled";
            cancel[@"sampleNo"] = @(self.lastSampleNo);
            cancel[@"monotonicNs"] = @(self.lastMonoNs);
            cancel[@"writePerformed"] = @(self.powerWriteIssued);
            cancel[@"writesIssued"] = @(self.powerWriteIssued ? 1 : 0);
            V7WriteEvent(cancel);
            self.statusText = @"CANCELLED - master off; no power write";
        } else if (guardWasEngaged) {
            _powerTestEnabled = NO;
            self.powerPhase = EightBallPowerPhaseIdle;
            NSMutableDictionary *disarmed = V7Event(@"power_guard_disarmed");
            disarmed[@"powerTrialId"] = @(self.powerTrialId);
            disarmed[@"targetPercent"] = @(self.powerTargetPercent);
            disarmed[@"reason"] = @"master_disabled";
            disarmed[@"sampleNo"] = @(self.lastSampleNo);
            disarmed[@"monotonicNs"] = @(self.lastMonoNs);
            disarmed[@"powerGuardWasEngaged"] = @(guardWasEngaged);
            V82AddPowerGuardFields(disarmed, V82SnapshotPowerGuard());
            V7WriteEvent(disarmed);
            self.statusText = @"CANCELLED - master off; power guard released";
        }
        const BOOL wasArmed = (self.phase == EightBallTrialPhaseArmed);
        _aimTestEnabled = NO;
        if (wasArmed) {
            NSMutableDictionary *cancel = V7Event(@"trial_cancelled");
            cancel[@"trialId"] = @(self.trialId);
            cancel[@"kind"] = [self currentKindName];
            cancel[@"targetBallNumber"] = @(self.targetBallNumber);
            cancel[@"pocketIndex"] = @(self.pocketIndex);
            cancel[@"stage"] = @"armed";
            cancel[@"reason"] = @"master_disabled";
            cancel[@"sampleNo"] = @(self.lastSampleNo);
            cancel[@"monotonicNs"] = @(self.lastMonoNs);
            cancel[@"writePerformed"] = @NO;
            cancel[@"writesIssued"] = @0;
            V7WriteEvent(cancel);
            self.phase = EightBallTrialPhaseIdle;
            self.statusText = @"CANCELLED - master off, no write";
        } else if (self.phase == EightBallTrialPhaseIdle) {
            self.statusText = @"OFF - all writes disabled";
        }
    } else if (self.phase == EightBallTrialPhaseIdle && self.powerPhase == EightBallPowerPhaseIdle) {
        self.statusText = @"READY - master on, not armed";
    }
    [self notifyState];
}

- (void)setAimTestEnabled:(BOOL)enabled {
    if (enabled) {
        if (!_masterEnabled || self.phase != EightBallTrialPhaseIdle ||
            self.powerPhase != EightBallPowerPhaseIdle) {
            [self notifyState];
            return;
        }
        _aimTestEnabled = YES;
        self.phase = EightBallTrialPhaseArmed;
        self.trialId++;
        self.hasRequestedAngle = NO;
        self.statusText = [self statusForArmedShot];
        NSMutableDictionary *armed = V7Event(@"trial_armed");
        armed[@"trialId"] = @(self.trialId);
        armed[@"kind"] = [self currentKindName];
        armed[@"targetBallNumber"] = @(self.targetBallNumber);
        armed[@"pocketIndex"] = @(self.pocketIndex);
        armed[@"pocketName"] = V7PocketName(self.pocketIndex);
        armed[@"writeIntent"] = @(!self.dryRun);
        armed[@"calculation"] = @"live_ghost_ball_at_first_power_pull_sample";
        armed[@"sampleNo"] = @(self.lastSampleNo);
        armed[@"monotonicNs"] = @(self.lastMonoNs);
        V7WriteEvent(armed);
        [self notifyState];
        return;
    }

    if (self.phase == EightBallTrialPhaseArmed) {
        _aimTestEnabled = NO;
        self.phase = EightBallTrialPhaseIdle;
        self.statusText = @"CANCELLED - no write sent";
        NSMutableDictionary *cancel = V7Event(@"trial_cancelled");
        cancel[@"trialId"] = @(self.trialId);
        cancel[@"kind"] = [self currentKindName];
        cancel[@"targetBallNumber"] = @(self.targetBallNumber);
        cancel[@"pocketIndex"] = @(self.pocketIndex);
        cancel[@"stage"] = @"armed";
        cancel[@"reason"] = @"feature_disabled";
        cancel[@"sampleNo"] = @(self.lastSampleNo);
        cancel[@"monotonicNs"] = @(self.lastMonoNs);
        cancel[@"writePerformed"] = @NO;
        cancel[@"writesIssued"] = @0;
        V7WriteEvent(cancel);
        [self notifyState];
    } else if (self.phase == EightBallTrialPhaseIdle) {
        _aimTestEnabled = NO;
        [self notifyState];
    }
}

- (void)cycleTargetBallBy:(int)delta {
    if (self.phase != EightBallTrialPhaseIdle || self.powerPhase != EightBallPowerPhaseIdle) {
        [self notifyState];
        return;
    }
    const int next = ((self.targetBallNumber - 1 + delta) % 15 + 15) % 15 + 1;
    if (next == self.targetBallNumber) return;
    self.targetBallNumber = next;
    self.statusText = [self readyStatus];
    NSMutableDictionary *selection = V7Event(@"target_selected");
    selection[@"targetBallNumber"] = @(next);
    selection[@"pocketIndex"] = @(self.pocketIndex);
    selection[@"sampleNo"] = @(self.lastSampleNo);
    selection[@"monotonicNs"] = @(self.lastMonoNs);
    V7WriteEvent(selection);
    [self notifyState];
}

- (void)cyclePocketBy:(int)delta {
    if (self.phase != EightBallTrialPhaseIdle || self.powerPhase != EightBallPowerPhaseIdle) {
        [self notifyState];
        return;
    }
    const int next = ((self.pocketIndex + delta) % 6 + 6) % 6;
    if (next == self.pocketIndex) return;
    self.pocketIndex = next;
    self.statusText = [self readyStatus];
    NSMutableDictionary *selection = V7Event(@"pocket_selected");
    selection[@"targetBallNumber"] = @(self.targetBallNumber);
    selection[@"pocketIndex"] = @(next);
    selection[@"pocketName"] = V7PocketName(next);
    selection[@"sampleNo"] = @(self.lastSampleNo);
    selection[@"monotonicNs"] = @(self.lastMonoNs);
    V7WriteEvent(selection);
    [self notifyState];
}

- (void)setDryRun:(BOOL)dryRun {
    if (self.phase != EightBallTrialPhaseIdle || self.powerPhase != EightBallPowerPhaseIdle) {
        [self notifyState];
        return;
    }
    if (_dryRun == dryRun) return;
    _dryRun = dryRun;
    self.statusText = [self readyStatus];
    NSMutableDictionary *change = V7Event(@"mode_selected");
    change[@"kind"] = [self currentKindName];
    change[@"dryRun"] = @(dryRun);
    change[@"sampleNo"] = @(self.lastSampleNo);
    change[@"monotonicNs"] = @(self.lastMonoNs);
    V7WriteEvent(change);
    [self notifyState];
}

- (void)stepPowerTargetBy:(int)deltaSteps {
    using namespace eightball_power_v8;
    if (self.phase != EightBallTrialPhaseIdle || self.powerPhase != EightBallPowerPhaseIdle) {
        [self notifyState];
        return;
    }
    int next = self.powerTargetPercent + deltaSteps * kTargetStepPercent;
    if (next < kMinTargetPercent) next = kMinTargetPercent;
    if (next > kMaxTargetPercent) next = kMaxTargetPercent;
    if (!IsValidTargetPercent(next) || next == self.powerTargetPercent) {
        [self notifyState];
        return;
    }
    self.powerTargetPercent = next;
    self.statusText = [NSString stringWithFormat:@"POWER READY - %d%% selected; arm when ready", next];
    NSMutableDictionary *selection = V7Event(@"power_target_selected");
    selection[@"targetPercent"] = @(next);
    selection[@"targetNormalized"] = @(RequestedPower(next));
    selection[@"minimumObservedV6Power"] = @0.3403;
    selection[@"maximumObservedV6Power"] = @1.0;
    selection[@"sampleNo"] = @(self.lastSampleNo);
    selection[@"monotonicNs"] = @(self.lastMonoNs);
    V7WriteEvent(selection);
    [self notifyState];
}

- (void)setPowerTestEnabled:(BOOL)enabled {
    using namespace eightball_power_v8;
    if (enabled) {
        if (!_masterEnabled || self.phase != EightBallTrialPhaseIdle ||
            self.powerPhase != EightBallPowerPhaseIdle ||
            !IsValidTargetPercent(self.powerTargetPercent)) {
            [self notifyState];
            return;
        }
        const BOOL needsGuard = !self.dryRun;
        if (needsGuard && !V82EnsurePowerGuardInstalled()) {
            self.statusText = @"PWR UNAVAILABLE - game setter could not be guarded; no write";
            NSMutableDictionary *refused = V7Event(@"power_guard_unavailable");
            refused[@"targetPercent"] = @(self.powerTargetPercent);
            refused[@"reason"] = @"VisualCue_setPower_method_not_found";
            refused[@"writePerformed"] = @NO;
            refused[@"writesIssued"] = @0;
            refused[@"sampleNo"] = @(self.lastSampleNo);
            refused[@"monotonicNs"] = @(self.lastMonoNs);
            V7WriteEvent(refused);
            [self notifyState];
            return;
        }
        (void)V82DisengagePowerGuard();
        _powerTestEnabled = YES;
        self.powerPhase = EightBallPowerPhaseArmed;
        self.powerTrialId++;
        self.powerTriggerSample = 0;
        self.powerTriggerMonoNs = 0;
        self.powerCommitSample = 0;
        self.powerCommitMonoNs = 0;
        self.powerReleaseSample = 0;
        self.powerReleaseMonoNs = 0;
        self.powerAtCommitBefore = NAN;
        self.powerAtCommitAfter = NAN;
        self.powerAtRelease = NAN;
        self.requestedPower = RequestedPower(self.powerTargetPercent);
        self.powerWriteIssued = NO;
        self.powerDriftObserved = NO;
        self.powerCommittedWasDryRun = self.dryRun;
        self.powerDriftEventSent = NO;
        self.powerStableCount = 0;
        self.powerStableLastPower = NAN;
        self.powerStableTouchX = NAN;
        self.powerStableTouchY = NAN;
        self.statusText = [NSString stringWithFormat:@"PWR ARMED %d%% - pull power and HOLD STILL",
                           self.powerTargetPercent];
        NSMutableDictionary *armed = V7Event(@"power_trial_armed");
        armed[@"powerTrialId"] = @(self.powerTrialId);
        armed[@"targetPercent"] = @(self.powerTargetPercent);
        armed[@"targetNormalized"] = @(self.requestedPower);
        armed[@"writeIntent"] = @(!self.dryRun);
        armed[@"mode"] = self.dryRun ? @"power_control_no_write" : @"r2_guarded_power";
        armed[@"powerGuardRequired"] = @(needsGuard);
        armed[@"powerGuardInstalled"] = @(needsGuard);
        armed[@"requiresStableActiveSamples"] = @(kStableSamplesRequired);
        armed[@"stabilitySignals"] = @[@"cue.power", @"cue.previousTouchPointX", @"cue.previousTouchPointY"];
        armed[@"sampleNo"] = @(self.lastSampleNo);
        armed[@"monotonicNs"] = @(self.lastMonoNs);
        V7WriteEvent(armed);
        [self notifyState];
        return;
    }

    if (self.powerPhase == EightBallPowerPhaseArmed ||
        self.powerPhase == EightBallPowerPhaseWatching) {
        NSString *stage = self.powerPhase == EightBallPowerPhaseArmed ? @"armed" : @"watching";
        _powerTestEnabled = NO;
        self.powerPhase = EightBallPowerPhaseIdle;
        self.statusText = @"CANCELLED - power trial off; no write";
        NSMutableDictionary *cancel = V7Event(@"power_trial_cancelled");
        cancel[@"powerTrialId"] = @(self.powerTrialId);
        cancel[@"targetPercent"] = @(self.powerTargetPercent);
        cancel[@"stage"] = stage;
        cancel[@"reason"] = @"feature_disabled";
        cancel[@"sampleNo"] = @(self.lastSampleNo);
        cancel[@"monotonicNs"] = @(self.lastMonoNs);
        cancel[@"writePerformed"] = @NO;
        cancel[@"writesIssued"] = @0;
        V7WriteEvent(cancel);
        [self notifyState];
    } else if (self.powerPhase == EightBallPowerPhaseIdle) {
        _powerTestEnabled = NO;
        [self notifyState];
    }
}

- (BOOL)isEligibleForPower:(const ProbeRecord &)rec {
    if (!V7IsAcceptedPlayMode(rec.game.gameMode)) return NO;
    if (rec.playerAddress == 0 || rec.lastPlayerAddress != rec.playerAddress) return NO;
    if (rec.game.hasEnteredPlayerTurn == 0.0) return NO;
    if (!V7IsPlausibleDataPointer(rec.cueAddress)) return NO;
    return YES;
}

- (void)cancelPowerBeforeCommitWithReason:(NSString *)reason record:(const ProbeRecord &)rec {
    _powerTestEnabled = NO;
    self.powerPhase = EightBallPowerPhaseIdle;
    self.statusText = [NSString stringWithFormat:@"NO POWER WRITE - %@", reason];
    NSMutableDictionary *cancel = V7Event(@"power_trial_cancelled");
    cancel[@"powerTrialId"] = @(self.powerTrialId);
    cancel[@"targetPercent"] = @(self.powerTargetPercent);
    cancel[@"stage"] = @"watching_before_commit";
    cancel[@"reason"] = reason;
    cancel[@"sampleNo"] = @(rec.sampleNo);
    cancel[@"monotonicNs"] = @(rec.monotonicNs);
    cancel[@"observedPower"] = V7JSONDouble(rec.cue.power);
    cancel[@"observedPowerMode"] = V7JSONDouble(rec.cue.powerMode);
    cancel[@"writePerformed"] = @NO;
    cancel[@"writesIssued"] = @0;
    V7WriteEvent(cancel);
    [self notifyState];
}

- (void)beginPowerWatchingWithRecord:(const ProbeRecord &)rec {
    using namespace eightball_power_v8;
    self.powerTriggerSample = rec.sampleNo;
    self.powerTriggerMonoNs = rec.monotonicNs;
    self.powerReleaseSample = 0;
    self.powerReleaseMonoNs = 0;
    self.powerWriteIssued = NO;
    self.powerDriftObserved = NO;
    self.powerDriftEventSent = NO;
    StabilitySample sample;
    self.powerStableCount = UpdateStability(sample, true, rec.cue.power,
                                             rec.cue.previousTouchPointX,
                                             rec.cue.previousTouchPointY);
    self.powerStableLastPower = self.powerStableCount > 0 ? rec.cue.power : NAN;
    self.powerStableTouchX = rec.cue.previousTouchPointX;
    self.powerStableTouchY = rec.cue.previousTouchPointY;
    NSMutableDictionary *event = V7Event(self.powerCommittedWasDryRun
                                          ? @"power_control_tracking_started"
                                          : @"power_watch_started");
    event[@"powerTrialId"] = @(self.powerTrialId);
    event[@"targetPercent"] = @(self.powerTargetPercent);
    event[@"targetNormalized"] = @(self.requestedPower);
    event[@"mode"] = self.powerCommittedWasDryRun ? @"power_control_no_write" : @"r2_guarded_power";
    event[@"trigger"] = @"powerMode_rising_edge_while_local_player_eligible";
    event[@"baselinePower"] = V7JSONDouble(rec.cue.power);
    event[@"baselinePreviousTouchX"] = V7JSONDouble(rec.cue.previousTouchPointX);
    event[@"baselinePreviousTouchY"] = V7JSONDouble(rec.cue.previousTouchPointY);
    event[@"triggerSample"] = @(rec.sampleNo);
    event[@"monotonicNs"] = @(rec.monotonicNs);
    event[@"wallclockNs"] = @(rec.wallclockNs);
    event[@"gmAddress"] = V7Hex(rec.gmAddress);
    event[@"cueAddress"] = V7Hex(rec.cueAddress);
    event[@"gameMode"] = V7JSONDouble(rec.game.gameMode);
    event[@"writePerformed"] = @NO;
    event[@"writesIssued"] = @0;
    if (self.powerCommittedWasDryRun) {
        _powerTestEnabled = NO;
        self.powerPhase = EightBallPowerPhaseWatching;
        event[@"requiresStableActiveSamples"] = @0;
        event[@"note"] = @"control tracks natural gesture power; no stable-hold gate and no write";
        self.statusText = [NSString stringWithFormat:@"PWR CONTROL %d%% - natural power tracked; no write",
                           self.powerTargetPercent];
    } else {
        self.powerPhase = EightBallPowerPhaseWatching;
        event[@"requiresStableActiveSamples"] = @(kStableSamplesRequired);
        event[@"initialStableCount"] = @(self.powerStableCount);
        self.statusText = [NSString stringWithFormat:@"PWR PULL %d%% target - hold finger still for commit",
                           self.powerTargetPercent];
    }
    V7WriteEvent(event);
    [self notifyState];
}

- (void)commitPowerWithRecord:(ProbeRecord &)rec {
    using namespace eightball_power_v8;
    const double requested = self.requestedPower;
    if (!std::isfinite(rec.cue.powerMode) || rec.cue.powerMode == 0.0 ||
        !CanWritePower(_masterEnabled, _powerTestEnabled, self.dryRun,
                       self.phase == EightBallTrialPhaseIdle, rec.cue.powerMode != 0.0,
                       V7IsPlausibleDataPointer(rec.cueAddress), self.powerTargetPercent,
                       self.powerStableCount)) {
        [self cancelPowerBeforeCommitWithReason:@"write_gate_rejected" record:rec];
        return;
    }
    V82SetPowerFunction original = gV82OriginalSetPower;
    if (!original) {
        [self cancelPowerBeforeCommitWithReason:@"power_guard_not_installed" record:rec];
        return;
    }
    const double beforeSample = rec.cue.power;
    volatile double *slot = (volatile double *)(rec.cueAddress + kV8VisualCuePowerOffset);
    const double before = *slot;
    // The one explicit target store goes through the game's original method:
    // it clamps and also updates the derived power-gauge offset at +0x458.
    original((void *)rec.cueAddress, (void *)sel_registerName("setPower:"), &requested);
    const double after = *slot;
    const BOOL matches = std::isfinite(after) && std::fabs(after - requested) <= kReadbackTolerance;
    if (matches) V82EngagePowerGuard(rec.cueAddress, requested);
    const V82PowerGuardSnapshot guard = V82SnapshotPowerGuard();
    rec.cue.power = after;
    self.powerAtCommitBefore = before;
    self.powerAtCommitAfter = after;
    self.powerCommitSample = rec.sampleNo;
    self.powerCommitMonoNs = rec.monotonicNs;
    self.powerWriteIssued = YES;
    self.powerPhase = EightBallPowerPhaseCommitted;
    _powerTestEnabled = NO;
    self.statusText = matches
        ? [NSString stringWithFormat:@"PWR COMMITTED %d%% - guard active; RELEASE to shoot", self.powerTargetPercent]
        : @"PWR WRITE READBACK FAILED - guard not engaged; tracking";

    NSMutableDictionary *event = V7Event(@"power_committed");
    event[@"powerTrialId"] = @(self.powerTrialId);
    event[@"targetPercent"] = @(self.powerTargetPercent);
    event[@"requestedNormalizedPower"] = @(requested);
    event[@"field"] = @"VisualCue.mPower";
    event[@"fieldOffset"] = @"0x3f0";
    event[@"gmAddress"] = V7Hex(rec.gmAddress);
    event[@"cueAddress"] = V7Hex(rec.cueAddress);
    event[@"sampleNo"] = @(rec.sampleNo);
    event[@"monotonicNs"] = @(rec.monotonicNs);
    event[@"wallclockNs"] = @(rec.wallclockNs);
    event[@"triggerSample"] = @(self.powerTriggerSample);
    event[@"stableActiveSamples"] = @(self.powerStableCount);
    event[@"stableTouchX"] = V7JSONDouble(self.powerStableTouchX);
    event[@"stableTouchY"] = V7JSONDouble(self.powerStableTouchY);
    event[@"sampledPowerAtCommit"] = V7JSONDouble(beforeSample);
    event[@"preWriteReadback"] = @(before);
    event[@"postWriteReadback"] = @(after);
    event[@"readbackError"] = @(after - requested);
    event[@"readbackMatchesRequested"] = @(matches);
    event[@"binary64ExactReadback"] = @(after == requested);
    event[@"writePerformed"] = @YES;
    event[@"writesIssued"] = @1;
    event[@"directStoresThisTrial"] = @1;
    event[@"maxDirectStoresForThisTrial"] = @1;
    event[@"powerGuardPolicy"] = @"original_VisualCue_setPower_interposed_for_exact_cue_after_commit";
    event[@"automaticGuardSubstitutionsPermitted"] = @YES;
    V82AddPowerGuardFields(event, guard);
    event[@"gameMode"] = V7JSONDouble(rec.game.gameMode);
    event[@"powerModeActive"] = @(rec.cue.powerMode != 0.0);
    V7WriteEvent(event);
    [self notifyState];
}

- (void)observePowerReleaseWithRecord:(const ProbeRecord &)rec {
    using namespace eightball_power_v8;
    self.powerReleaseSample = rec.sampleNo;
    self.powerReleaseMonoNs = rec.monotonicNs;
    self.powerAtRelease = rec.cue.power;
    const HeldObservation releaseObservation = EvaluateCommitted(false, rec.cue.power, self.requestedPower);
    const BOOL readable = std::isfinite(rec.cue.power);
    const double error = readable ? rec.cue.power - self.requestedPower : NAN;
    const BOOL matched = readable && std::fabs(error) <= kReadbackTolerance;
    const V82PowerGuardSnapshot guard = V82SnapshotPowerGuard();
    const BOOL guardOwnedRelease = self.powerCommittedWasDryRun || guard.engaged;
    const BOOL held = self.powerWriteIssued && !self.powerDriftObserved &&
                      releaseObservation == HeldObservation::ReleasedStillRequested &&
                      guardOwnedRelease;
    NSMutableDictionary *event = V7Event(@"power_released");
    event[@"powerTrialId"] = @(self.powerTrialId);
    event[@"targetPercent"] = @(self.powerTargetPercent);
    event[@"requestedNormalizedPower"] = @(self.requestedPower);
    event[@"mode"] = self.powerCommittedWasDryRun ? @"power_control_no_write" : @"r2_guarded_power";
    event[@"triggerSample"] = @(self.powerTriggerSample);
    event[@"commitSample"] = self.powerCommitSample ? (id)@(self.powerCommitSample) : (id)[NSNull null];
    event[@"releaseSample"] = @(rec.sampleNo);
    event[@"monotonicNs"] = @(rec.monotonicNs);
    event[@"wallclockNs"] = @(rec.wallclockNs);
    event[@"cueAddress"] = V7Hex(rec.cueAddress);
    event[@"powerAtRelease"] = V7JSONDouble(rec.cue.power);
    event[@"releasePowerError"] = V7JSONDouble(error);
    event[@"releasePowerMatchesRequested"] = @(matched);
    event[@"writePerformed"] = @(self.powerWriteIssued);
    event[@"writesIssued"] = @(self.powerWriteIssued ? 1 : 0);
    event[@"directStoresIssued"] = @(self.powerWriteIssued ? 1 : 0);
    event[@"driftObservedAfterWrite"] = @(self.powerDriftObserved);
    event[@"powerHeldAtRelease"] = @(held);
    if (self.powerWriteIssued) V82AddPowerGuardFields(event, guard);
    if (self.powerWriteIssued) {
        event[@"samplesFromCommit"] = @(rec.sampleNo - self.powerCommitSample);
        event[@"nsFromCommit"] = @(rec.monotonicNs - self.powerCommitMonoNs);
    }
    V7WriteEvent(event);
    self.powerPhase = EightBallPowerPhaseAwaitingMotion;
    NSString *releaseStatus = nil;
    if (self.powerWriteIssued) {
        releaseStatus = held ? @"PWR TRACKING - target held at release; waiting launch"
                             : @"PWR TRACKING - target not held at release; natural launch tracked";
    } else if (self.powerCommittedWasDryRun) {
        releaseStatus = @"PWR CONTROL - natural power released; waiting launch";
    } else {
        releaseStatus = @"PWR MISSED - released before commit; no write";
    }
    self.statusText = releaseStatus;
    [self notifyState];
}

- (BOOL)observePowerMotionWithRecord:(const ProbeRecord &)rec {
    using namespace eightball_power_v8;
    double speed = 0.0;
    double velocityX = 0.0;
    double velocityY = 0.0;
    if (![self cueBallLaunch:rec speed:&speed velocityX:&velocityX velocityY:&velocityY]) return NO;
    const BOOL readable = std::isfinite(rec.cue.power);
    const double powerError = readable ? rec.cue.power - self.requestedPower : NAN;
    const BOOL matched = readable && std::fabs(powerError) <= kReadbackTolerance;
    const V82PowerGuardSnapshot guard = V82SnapshotPowerGuard();
    const BOOL guardOwnedLaunch = self.powerCommittedWasDryRun || guard.engaged;
    const BOOL heldAtLaunch = self.powerWriteIssued && !self.powerDriftObserved &&
                              EvaluateCommitted(false, rec.cue.power, self.requestedPower) ==
                                  HeldObservation::ReleasedStillRequested &&
                              guardOwnedLaunch;
    NSMutableDictionary *event = V7Event(@"power_launch_observed");
    event[@"powerTrialId"] = @(self.powerTrialId);
    event[@"targetPercent"] = @(self.powerTargetPercent);
    event[@"requestedNormalizedPower"] = @(self.requestedPower);
    event[@"mode"] = self.powerCommittedWasDryRun ? @"power_control_no_write" : @"r2_guarded_power";
    event[@"triggerSample"] = @(self.powerTriggerSample);
    event[@"commitSample"] = self.powerCommitSample ? (id)@(self.powerCommitSample) : (id)[NSNull null];
    event[@"releaseSample"] = @(self.powerReleaseSample);
    event[@"launchSample"] = @(rec.sampleNo);
    event[@"monotonicNs"] = @(rec.monotonicNs);
    event[@"wallclockNs"] = @(rec.wallclockNs);
    event[@"samplesFromRelease"] = @(rec.sampleNo - self.powerReleaseSample);
    event[@"nsFromRelease"] = @(rec.monotonicNs - self.powerReleaseMonoNs);
    event[@"powerAtLaunch"] = V7JSONDouble(rec.cue.power);
    event[@"launchPowerError"] = V7JSONDouble(powerError);
    event[@"launchPowerMatchesRequested"] = @(matched);
    event[@"writePerformed"] = @(self.powerWriteIssued);
    event[@"writesIssued"] = @(self.powerWriteIssued ? 1 : 0);
    event[@"directStoresIssued"] = @(self.powerWriteIssued ? 1 : 0);
    event[@"driftObservedAfterWrite"] = @(self.powerDriftObserved);
    event[@"powerHeldAtLaunch"] = @(heldAtLaunch);
    if (self.powerWriteIssued) V82AddPowerGuardFields(event, guard);
    event[@"powerGuardReleasedAtLaunch"] = @(V82DisengagePowerGuard());
    event[@"launchSpeed"] = @(speed);
    event[@"launchSpeedSquared"] = @(speed * speed);
    event[@"cueVelocityX"] = @(velocityX);
    event[@"cueVelocityY"] = @(velocityY);
    event[@"speedMetric"] = @"hypot(cueBall.velocityX,cueBall.velocityY)";
    event[@"launchSpeedThreshold"] = @(kV7LaunchSpeedThreshold);
    event[@"gameMode"] = V7JSONDouble(rec.game.gameMode);
    V7WriteEvent(event);
    self.statusText = [NSString stringWithFormat:@"PWR DONE %d%% - %@ launch %.2f (writes %d)",
                       self.powerTargetPercent,
                       self.powerWriteIssued ? (heldAtLaunch ? @"held" : @"NOT HELD") : @"natural",
                       speed, self.powerWriteIssued ? 1 : 0];
    self.powerPhase = EightBallPowerPhaseIdle;
    _powerTestEnabled = NO;
    [self notifyState];
    return YES;
}

- (void)timeoutPowerWithoutMotionWithRecord:(const ProbeRecord &)rec {
    const V82PowerGuardSnapshot guard = V82SnapshotPowerGuard();
    NSMutableDictionary *event = V7Event(@"power_trial_ended_no_launch");
    event[@"powerTrialId"] = @(self.powerTrialId);
    event[@"targetPercent"] = @(self.powerTargetPercent);
    event[@"requestedNormalizedPower"] = @(self.requestedPower);
    event[@"mode"] = self.powerCommittedWasDryRun ? @"power_control_no_write" : @"r2_guarded_power";
    event[@"triggerSample"] = @(self.powerTriggerSample);
    event[@"commitSample"] = self.powerCommitSample ? (id)@(self.powerCommitSample) : (id)[NSNull null];
    event[@"releaseSample"] = @(self.powerReleaseSample);
    event[@"lastSample"] = @(rec.sampleNo);
    event[@"monotonicNs"] = @(rec.monotonicNs);
    event[@"reason"] = @"no_cue_ball_launch_within_timeout";
    event[@"timeoutNs"] = @(kV7NoLaunchTimeoutNs);
    event[@"powerAtTimeout"] = V7JSONDouble(rec.cue.power);
    event[@"writePerformed"] = @(self.powerWriteIssued);
    event[@"writesIssued"] = @(self.powerWriteIssued ? 1 : 0);
    event[@"directStoresIssued"] = @(self.powerWriteIssued ? 1 : 0);
    event[@"driftObservedAfterWrite"] = @(self.powerDriftObserved);
    if (self.powerWriteIssued) V82AddPowerGuardFields(event, guard);
    event[@"powerGuardReleasedAtTimeout"] = @(V82DisengagePowerGuard());
    V7WriteEvent(event);
    self.powerPhase = EightBallPowerPhaseIdle;
    _powerTestEnabled = NO;
    self.statusText = self.powerWriteIssued ? @"PWR ENDED - no launch after write"
                                             : @"PWR ENDED - no launch; no write";
    [self notifyState];
}

- (void)processPowerRecord:(ProbeRecord &)rec {
    using namespace eightball_power_v8;
    const BOOL active = rec.cue.powerMode != 0.0;
    const BOOL rising = active && !self.previousPowerSampleActive;
    self.previousPowerSampleActive = active;

    if (self.powerPhase == EightBallPowerPhaseIdle) return;

    if (self.powerPhase == EightBallPowerPhaseArmed) {
        if (!_masterEnabled || !_powerTestEnabled) {
            self.powerPhase = EightBallPowerPhaseIdle;
            _powerTestEnabled = NO;
            [self notifyState];
            return;
        }
        if (!rising) return;
        if (![self isEligibleForPower:rec]) {
            _powerTestEnabled = NO;
            self.powerPhase = EightBallPowerPhaseIdle;
            self.statusText = @"NO POWER WRITE - not local player's eligible turn";
            NSMutableDictionary *refused = V7Event(@"power_trial_refused");
            refused[@"powerTrialId"] = @(self.powerTrialId);
            refused[@"targetPercent"] = @(self.powerTargetPercent);
            refused[@"reason"] = @"local_player_turn_or_pointer_not_eligible";
            refused[@"sampleNo"] = @(rec.sampleNo);
            refused[@"monotonicNs"] = @(rec.monotonicNs);
            refused[@"gameMode"] = V7JSONDouble(rec.game.gameMode);
            refused[@"writePerformed"] = @NO;
            refused[@"writesIssued"] = @0;
            V7WriteEvent(refused);
            [self notifyState];
            return;
        }
        [self beginPowerWatchingWithRecord:rec];
        return;
    }

    if (self.powerPhase == EightBallPowerPhaseWatching) {
        if (!self.powerCommittedWasDryRun) {
            if (!_masterEnabled || !_powerTestEnabled) {
                [self cancelPowerBeforeCommitWithReason:@"gate_disabled_before_commit" record:rec];
                return;
            }
            if (![self isEligibleForPower:rec]) {
                [self cancelPowerBeforeCommitWithReason:@"eligibility_lost_before_commit" record:rec];
                return;
            }
        }
        if (active) {
            if (!self.powerCommittedWasDryRun) {
                StabilitySample sample;
                sample.hasPrevious = self.powerStableCount > 0 &&
                                     std::isfinite(self.powerStableLastPower);
                sample.power = self.powerStableLastPower;
                sample.touchX = self.powerStableTouchX;
                sample.touchY = self.powerStableTouchY;
                sample.stableCount = self.powerStableCount;
                self.powerStableCount = UpdateStability(sample, true, rec.cue.power,
                                                         rec.cue.previousTouchPointX,
                                                         rec.cue.previousTouchPointY);
                self.powerStableLastPower = self.powerStableCount > 0 ? rec.cue.power : NAN;
                self.powerStableTouchX = rec.cue.previousTouchPointX;
                self.powerStableTouchY = rec.cue.previousTouchPointY;
                if (CanWritePower(_masterEnabled, _powerTestEnabled, self.dryRun,
                                  self.phase == EightBallTrialPhaseIdle, active,
                                  V7IsPlausibleDataPointer(rec.cueAddress), self.powerTargetPercent,
                                  self.powerStableCount)) {
                    [self commitPowerWithRecord:rec];
                }
            }
            return;
        }
        if (!self.powerCommittedWasDryRun) {
            self.powerReleaseSample = rec.sampleNo;
            self.powerReleaseMonoNs = rec.monotonicNs;
            self.powerAtRelease = rec.cue.power;
            _powerTestEnabled = NO;
            self.powerPhase = EightBallPowerPhaseAwaitingMotion;
            NSMutableDictionary *missed = V7Event(@"power_released_before_commit");
            missed[@"powerTrialId"] = @(self.powerTrialId);
            missed[@"targetPercent"] = @(self.powerTargetPercent);
            missed[@"requestedNormalizedPower"] = @(self.requestedPower);
            missed[@"reason"] = @"released_before_stable_hold_commit";
            missed[@"triggerSample"] = @(self.powerTriggerSample);
            missed[@"releaseSample"] = @(rec.sampleNo);
            missed[@"monotonicNs"] = @(rec.monotonicNs);
            missed[@"stableActiveSamplesObserved"] = @(self.powerStableCount);
            missed[@"requiredStableActiveSamples"] = @(kStableSamplesRequired);
            missed[@"powerAtRelease"] = V7JSONDouble(rec.cue.power);
            missed[@"writePerformed"] = @NO;
            missed[@"writesIssued"] = @0;
            V7WriteEvent(missed);
            self.statusText = @"PWR MISSED - released before commit; no write";
            [self notifyState];
            (void)[self observePowerMotionWithRecord:rec];
            return;
        }
        [self observePowerReleaseWithRecord:rec];
        (void)[self observePowerMotionWithRecord:rec];
        return;
    }

    if (self.powerPhase == EightBallPowerPhaseCommitted) {
        const HeldObservation observation = EvaluateCommitted(active, rec.cue.power, self.requestedPower);
        if (!IsHeldObservation(observation)) {
            self.powerDriftObserved = YES;
            if (!self.powerDriftEventSent) {
                self.powerDriftEventSent = YES;
                const V82PowerGuardSnapshot guard = V82SnapshotPowerGuard();
                const BOOL guardWasEngaged = V82DisengagePowerGuard();
                NSMutableDictionary *drift = V7Event(@"power_write_not_held");
                drift[@"powerTrialId"] = @(self.powerTrialId);
                drift[@"targetPercent"] = @(self.powerTargetPercent);
                drift[@"requestedNormalizedPower"] = @(self.requestedPower);
                drift[@"sampleNo"] = @(rec.sampleNo);
                drift[@"monotonicNs"] = @(rec.monotonicNs);
                drift[@"powerModeActive"] = @(active);
                drift[@"observedPower"] = V7JSONDouble(rec.cue.power);
                drift[@"observedError"] = V7JSONDouble(rec.cue.power - self.requestedPower);
                drift[@"writePerformed"] = @YES;
                drift[@"writesIssued"] = @1;
                drift[@"directStoresIssued"] = @1;
                drift[@"guardWasEngagedAtBypass"] = @(guardWasEngaged);
                V82AddPowerGuardFields(drift, guard);
                drift[@"reason"] = active ? @"mPower_changed_while_power_mode_active"
                                          : @"mPower_not_requested_at_release";
                V7WriteEvent(drift);
                self.statusText = @"PWR BYPASSED GUARD - natural power tracked; guard off";
                [self notifyState];
            }
        }
        if (active) return;
        [self observePowerReleaseWithRecord:rec];
        (void)[self observePowerMotionWithRecord:rec];
        return;
    }

    if (self.powerPhase == EightBallPowerPhaseAwaitingMotion) {
        if ([self observePowerMotionWithRecord:rec]) return;
        if (rec.monotonicNs > self.powerReleaseMonoNs &&
            rec.monotonicNs - self.powerReleaseMonoNs > kV7NoLaunchTimeoutNs) {
            [self timeoutPowerWithoutMotionWithRecord:rec];
        }
    }
}

- (BOOL)isEligibleForWrite:(const ProbeRecord &)rec {
    if (!V7IsAcceptedPlayMode(rec.game.gameMode)) return NO;
    if (rec.playerAddress == 0 || rec.lastPlayerAddress != rec.playerAddress) return NO;
    if (rec.game.hasEnteredPlayerTurn == 0.0) return NO;
    if (!V7IsPlausibleDataPointer(rec.cueAddress) || !V7IsPlausibleDataPointer(rec.guideAddress)) return NO;
    return YES;
}

- (void)abortCalculationWithReason:(NSString *)reason
                          solution:(const eightball_aim_v7::Solution *)solution
                          geometry:(NSDictionary *)geometry
                             record:(const ProbeRecord &)rec {
    _aimTestEnabled = NO;
    self.phase = EightBallTrialPhaseIdle;
    self.hasRequestedAngle = NO;
    self.requestedRad = 0.0;
    self.statusText = [NSString stringWithFormat:@"NO WRITE - %@", reason];
    NSMutableDictionary *event = V7Event(@"calculation_failed");
    event[@"trialId"] = @(self.trialId);
    event[@"kind"] = [self currentKindName];
    event[@"targetBallNumber"] = @(self.targetBallNumber);
    event[@"pocketIndex"] = @(self.pocketIndex);
    event[@"pocketName"] = V7PocketName(self.pocketIndex);
    event[@"reason"] = reason;
    event[@"sampleNo"] = @(rec.sampleNo);
    event[@"monotonicNs"] = @(rec.monotonicNs);
    event[@"wallclockNs"] = @(rec.wallclockNs);
    event[@"gmAddress"] = V7Hex(rec.gmAddress);
    event[@"cueAddress"] = V7Hex(rec.cueAddress);
    event[@"guideAddress"] = V7Hex(rec.guideAddress);
    event[@"tableAddress"] = V7Hex(rec.tableAddress);
    event[@"baselineAimRawRad"] = V7JSONDouble(rec.guideAimAngle);
    event[@"observedGameMode"] = V7JSONDouble(rec.game.gameMode);
    event[@"trigger"] = @"first_powerMode_sample_after_disarmed_powerMode";
    event[@"writePerformed"] = @NO;
    event[@"writesIssued"] = @0;
    if (solution) event[@"calculation"] = V7SolutionDictionary(*solution);
    if (geometry) event[@"geometry"] = geometry;
    V7WriteEvent(event);
    [self notifyState];
}

- (void)triggerTrialWithRecord:(ProbeRecord &)rec {
    const double raw = rec.guideAimAngle;
    if (!std::isfinite(raw)) {
        [self abortCalculationWithReason:@"non_finite_guide_aim" solution:nullptr geometry:nil record:rec];
        return;
    }
    const double normalized = V7NormalizeRad(raw);
    const BOOL willWrite = !self.dryRun;
    self.originalRawRad = raw;
    self.originalNormalizedRad = normalized;
    self.hasRequestedAngle = NO;
    self.triggerSample = rec.sampleNo;
    self.triggerMonoNs = rec.monotonicNs;
    self.releaseSample = 0;
    self.releaseMonoNs = 0;

    NSMutableDictionary *geometry = [NSMutableDictionary dictionary];
    eightball_aim_v7::TableInput table;
    if (!V7ReadTableGeometry(rec.tableAddress, table, geometry)) {
        NSString *why = geometry[@"failure"] ?: @"table_geometry_unavailable";
        [self abortCalculationWithReason:why solution:nullptr geometry:geometry record:rec];
        return;
    }

    eightball_aim_v7::BallInput balls[eightball_aim_v7::kMaxBalls];
    int ballCount = 0;
    NSString *ballFailure = nil;
    if (!V7BallsFromRecord(rec, balls, &ballCount, &ballFailure)) {
        geometry[@"ballExtractionFailure"] = ballFailure ?: @"unknown";
        [self abortCalculationWithReason:(ballFailure ?: @"ball_extraction_failed")
                                solution:nullptr geometry:geometry record:rec];
        return;
    }

    const eightball_aim_v7::Solution solution =
        eightball_aim_v7::Solve(balls, ballCount, self.targetBallNumber, self.pocketIndex, table);
    if (solution.status != eightball_aim_v7::Status::Ok) {
        NSString *why = [NSString stringWithUTF8String:eightball_aim_v7::StatusName(solution.status)];
        [self abortCalculationWithReason:why solution:&solution geometry:geometry record:rec];
        return;
    }
    const double requested = solution.launchHeadingNormalizedRad;
    if (!std::isfinite(requested) || requested < 0.0 || requested >= 2.0 * kV7Pi) {
        [self abortCalculationWithReason:@"non_finite_calculated_heading"
                                solution:&solution geometry:geometry record:rec];
        return;
    }
    self.requestedRad = requested;
    const double delta = V7SignedAngleDelta(normalized, requested);
    NSDictionary *calculation = V7SolutionDictionary(solution);

    NSMutableDictionary *common = V7Event(willWrite ? @"trial_triggered_write" : @"trial_triggered_control");
    common[@"trialId"] = @(self.trialId);
    common[@"kind"] = [self currentKindName];
    common[@"targetBallNumber"] = @(self.targetBallNumber);
    common[@"pocketIndex"] = @(self.pocketIndex);
    common[@"pocketName"] = V7PocketName(self.pocketIndex);
    common[@"sampleNo"] = @(rec.sampleNo);
    common[@"monotonicNs"] = @(rec.monotonicNs);
    common[@"wallclockNs"] = @(rec.wallclockNs);
    common[@"gmAddress"] = V7Hex(rec.gmAddress);
    common[@"cueAddress"] = V7Hex(rec.cueAddress);
    common[@"guideAddress"] = V7Hex(rec.guideAddress);
    common[@"tableAddress"] = V7Hex(rec.tableAddress);
    common[@"baselineAimRawRad"] = @(raw);
    common[@"baselineAimNormalizedRad"] = @(normalized);
    common[@"calculatedLaunchHeadingRad"] = @(solution.launchHeadingRad);
    common[@"calculatedLaunchHeadingNormalizedRad"] = @(requested);
    common[@"calculatedLaunchHeadingDeg"] = @(requested * 180.0 / kV7Pi);
    common[@"signedAimDeltaRad"] = @(delta);
    common[@"signedAimDeltaDeg"] = @(delta * 180.0 / kV7Pi);
    common[@"calculation"] = calculation;
    common[@"geometry"] = geometry;
    common[@"observedGameMode"] = @(rec.game.gameMode);
    common[@"triggerLocalPlayerMatched"] = @(rec.playerAddress != 0 && rec.lastPlayerAddress == rec.playerAddress);
    common[@"triggerEnteredPlayerTurn"] = @(rec.game.hasEnteredPlayerTurn != 0.0);
    common[@"triggerPowerModeActive"] = @(rec.cue.powerMode != 0.0);
    common[@"trigger"] = @"first_powerMode_sample_after_disarmed_powerMode";

    if (!willWrite) {
        common[@"writePerformed"] = @NO;
        common[@"writesIssued"] = @0;
        V7WriteEvent(common);
        self.phase = EightBallTrialPhaseAwaitingRelease;
        self.statusText = @"IN SHOT - CONTROL no write; tracking baseline";
        [self notifyState];
        return;
    }

    self.hasRequestedAngle = YES;
    // The single authorized game-memory write in the entire product. The
    // binary64 value is the calculated normalized heading with no rounding.
    volatile double *slot = (volatile double *)(rec.guideAddress + 0x28);
    const double before = *slot;
    *slot = requested;
    const double after = *slot;
    rec.guideAimAngle = after;
    common[@"fieldOffset"] = @"0x28";
    common[@"requestedAimRad"] = @(requested);
    common[@"requestedPrecision"] = @"exact_binary64_calculated_heading";
    common[@"manualOffsetDegreesApplied"] = @NO;
    common[@"preWriteReadbackRad"] = V7JSONDouble(before);
    common[@"postWriteReadbackRad"] = V7JSONDouble(after);
    common[@"readbackCircularErrorRad"] = V7JSONDouble(V7SignedAngleDelta(requested, after));
    common[@"readbackMatchesRequested"] = @(std::isfinite(after) &&
                                            std::fabs(V7SignedAngleDelta(requested, after)) < 1.0e-4);
    common[@"writePerformed"] = @YES;
    common[@"writesIssued"] = @1;
    V7WriteEvent(common);
    _aimTestEnabled = NO;
    self.phase = EightBallTrialPhaseAwaitingRelease;
    self.statusText = @"IN SHOT - calculated aim written once; tracking";
    [self notifyState];
}

- (void)observeReleaseWithRecord:(const ProbeRecord &)rec {
    self.releaseSample = rec.sampleNo;
    self.releaseMonoNs = rec.monotonicNs;
    const double raw = rec.guideAimAngle;
    const double normalized = std::isfinite(raw) ? V7NormalizeRad(raw) : NAN;
    NSMutableDictionary *event = V7Event(@"release_observed");
    event[@"trialId"] = @(self.trialId);
    event[@"kind"] = [self currentKindName];
    event[@"targetBallNumber"] = @(self.targetBallNumber);
    event[@"pocketIndex"] = @(self.pocketIndex);
    event[@"pocketName"] = V7PocketName(self.pocketIndex);
    event[@"triggerSample"] = @(self.triggerSample);
    event[@"releaseSample"] = @(self.releaseSample);
    event[@"monotonicNs"] = @(rec.monotonicNs);
    event[@"wallclockNs"] = @(rec.wallclockNs);
    event[@"samplesFromTrigger"] = @(self.releaseSample - self.triggerSample);
    event[@"aimAtReleaseRawRad"] = V7JSONDouble(raw);
    event[@"aimAtReleaseNormalizedRad"] = V7JSONDouble(normalized);
    event[@"powerAtRelease"] = @(rec.cue.power);
    event[@"calculatedLaunchHeadingNormalizedRad"] = @(self.requestedRad);
    event[@"baselineAimNormalizedRad"] = @(self.originalNormalizedRad);
    event[@"calculatedDeltaFromBaselineDeg"] =
        @(V7SignedAngleDelta(self.originalNormalizedRad, self.requestedRad) * 180.0 / kV7Pi);
    event[@"writePerformed"] = @(self.hasRequestedAngle);
    event[@"writesIssued"] = @(self.hasRequestedAngle ? 1 : 0);
    event[@"readbackMatchesRequested"] = @(self.hasRequestedAngle && std::isfinite(normalized) &&
                                            std::fabs(V7SignedAngleDelta(self.requestedRad, normalized)) < 1.0e-4);
    if (std::isfinite(normalized)) {
        event[@"readbackVsCalculatedHeadingRad"] = V7JSONDouble(V7SignedAngleDelta(self.requestedRad, normalized));
        event[@"releaseAimVsBaselineRad"] = V7JSONDouble(V7SignedAngleDelta(self.originalNormalizedRad, normalized));
    }
    V7WriteEvent(event);
    self.phase = EightBallTrialPhaseAwaitingMotion;
    self.statusText = self.hasRequestedAngle
                          ? @"TRACKING - calculated aim released; waiting for launch"
                          : @"TRACKING - CONTROL released; waiting for launch";
    [self notifyState];
}

- (BOOL)cueBallLaunch:(const ProbeRecord &)rec
                 speed:(double *)speedOut
             velocityX:(double *)velocityXOut
             velocityY:(double *)velocityYOut {
    const uint64_t count = rec.sampledBalls < (uint64_t)kProbeMaxBalls
                               ? rec.sampledBalls
                               : (uint64_t)kProbeMaxBalls;
    for (uint64_t i = 0; i < count; i++) {
        const ProbeBall &ball = rec.balls[i];
        if (ball.number != 0.0) continue;
        if (ball.state != 1.0 && ball.state != 2.0) continue;
        const double speed = hypot(ball.velocityX, ball.velocityY);
        if (std::isfinite(speed) && speed > kV7LaunchSpeedThreshold) {
            if (speedOut) *speedOut = speed;
            if (velocityXOut) *velocityXOut = ball.velocityX;
            if (velocityYOut) *velocityYOut = ball.velocityY;
            return YES;
        }
    }
    return NO;
}

- (BOOL)observeMotionWithRecord:(const ProbeRecord &)rec {
    double speed = 0.0;
    double velocityX = 0.0;
    double velocityY = 0.0;
    if (![self cueBallLaunch:rec speed:&speed velocityX:&velocityX velocityY:&velocityY]) return NO;
    const double raw = rec.guideAimAngle;
    const double normalized = std::isfinite(raw) ? V7NormalizeRad(raw) : NAN;
    const double headingRad = atan2(velocityY, velocityX);
    const double headingNormalized = V7NormalizeRad(headingRad);
    const double predictedFromBaselineRad = V7SignedAngleDelta(self.originalNormalizedRad, self.requestedRad);
    const double measuredFromBaselineRad = V7SignedAngleDelta(self.originalNormalizedRad, headingNormalized);
    const double headingErrorRad = V7SignedAngleDelta(self.requestedRad, headingNormalized);
    const BOOL heldAtLaunch = self.hasRequestedAngle && std::isfinite(normalized) &&
                              std::fabs(V7SignedAngleDelta(self.requestedRad, normalized)) < 1.0e-4;
    NSMutableDictionary *event = V7Event(@"motion_observed");
    event[@"trialId"] = @(self.trialId);
    event[@"kind"] = [self currentKindName];
    event[@"targetBallNumber"] = @(self.targetBallNumber);
    event[@"pocketIndex"] = @(self.pocketIndex);
    event[@"pocketName"] = V7PocketName(self.pocketIndex);
    event[@"triggerSample"] = @(self.triggerSample);
    event[@"releaseSample"] = @(self.releaseSample);
    event[@"launchSample"] = @(rec.sampleNo);
    event[@"monotonicNs"] = @(rec.monotonicNs);
    event[@"wallclockNs"] = @(rec.wallclockNs);
    event[@"releaseToLaunchMs"] = @(((double)(rec.monotonicNs - self.releaseMonoNs)) / 1000000.0);
    event[@"cueLaunchSpeed"] = @(speed);
    event[@"cueLaunchVelocityX"] = @(velocityX);
    event[@"cueLaunchVelocityY"] = @(velocityY);
    event[@"measuredLaunchHeadingRad"] = @(headingRad);
    event[@"measuredLaunchHeadingNormalizedRad"] = @(headingNormalized);
    event[@"measuredLaunchHeadingDeg"] = @(headingNormalized * 180.0 / kV7Pi);
    event[@"aimAtLaunchRawRad"] = V7JSONDouble(raw);
    event[@"aimAtLaunchNormalizedRad"] = V7JSONDouble(normalized);
    event[@"baselineAimNormalizedRad"] = @(self.originalNormalizedRad);
    event[@"predictedHeadingRad"] = @(self.requestedRad);
    event[@"predictedDeltaFromBaselineRad"] = @(predictedFromBaselineRad);
    event[@"predictedDeltaFromBaselineDeg"] = @(predictedFromBaselineRad * 180.0 / kV7Pi);
    event[@"measuredDeltaFromBaselineRad"] = @(measuredFromBaselineRad);
    event[@"measuredDeltaFromBaselineDeg"] = @(measuredFromBaselineRad * 180.0 / kV7Pi);
    event[@"launchVsPredictedHeadingErrorDeg"] = @(headingErrorRad * 180.0 / kV7Pi);
    event[@"launchVsBaselineErrorDeg"] = @(measuredFromBaselineRad * 180.0 / kV7Pi);
    event[@"readbackMatchesRequestedAtLaunch"] = @(heldAtLaunch);
    event[@"writePerformed"] = @(self.hasRequestedAngle);
    event[@"writesIssued"] = @(self.hasRequestedAngle ? 1 : 0);
    if (self.hasRequestedAngle) {
        event[@"requestedAimRad"] = @(self.requestedRad);
        event[@"launchVsRequestedErrorDeg"] = @(headingErrorRad * 180.0 / kV7Pi);
    }
    if (std::isfinite(normalized)) {
        event[@"readbackCircularErrorAtLaunchRad"] = V7JSONDouble(V7SignedAngleDelta(self.requestedRad, normalized));
    }
    V7WriteEvent(event);
    self.phase = EightBallTrialPhaseIdle;
    if (self.hasRequestedAngle) {
        if (!std::isfinite(normalized)) {
            self.statusText = @"DONE - launch tracked; launch readback unavailable";
        } else if (!heldAtLaunch) {
            self.statusText = [NSString stringWithFormat:@"DONE - readback NOT held; launch error %+.3f deg",
                               headingErrorRad * 180.0 / kV7Pi];
        } else {
            self.statusText = [NSString stringWithFormat:@"DONE - launch error %+.3f deg from calculated",
                               headingErrorRad * 180.0 / kV7Pi];
        }
    } else {
        self.statusText = [NSString stringWithFormat:@"DONE - CONTROL no write; predicted delta %+.3f deg",
                           predictedFromBaselineRad * 180.0 / kV7Pi];
    }
    [self notifyState];
    return YES;
}

- (void)timeoutWithoutMotionWithRecord:(const ProbeRecord &)rec {
    NSMutableDictionary *event = V7Event(@"trial_ended_no_launch");
    event[@"trialId"] = @(self.trialId);
    event[@"kind"] = [self currentKindName];
    event[@"targetBallNumber"] = @(self.targetBallNumber);
    event[@"pocketIndex"] = @(self.pocketIndex);
    event[@"pocketName"] = V7PocketName(self.pocketIndex);
    event[@"triggerSample"] = @(self.triggerSample);
    event[@"releaseSample"] = @(self.releaseSample);
    event[@"lastSample"] = @(rec.sampleNo);
    event[@"monotonicNs"] = @(rec.monotonicNs);
    event[@"reason"] = @"no_cue_ball_motion_within_timeout";
    event[@"timeoutNs"] = @(kV7NoLaunchTimeoutNs);
    event[@"aimAtTimeoutRawRad"] = V7JSONDouble(rec.guideAimAngle);
    event[@"writePerformed"] = @(self.hasRequestedAngle);
    event[@"writesIssued"] = @(self.hasRequestedAngle ? 1 : 0);
    V7WriteEvent(event);
    self.phase = EightBallTrialPhaseIdle;
    self.statusText = self.hasRequestedAngle ? @"ENDED - no launch; write had been sent"
                                             : @"ENDED - CONTROL no launch; no write was sent";
    [self notifyState];
}

- (void)processRecord:(ProbeRecord &)rec {
    self.lastSampleNo = rec.sampleNo;
    self.lastMonoNs = rec.monotonicNs;
    const BOOL powerActive = rec.cue.powerMode != 0.0;
    const BOOL risingEdge = powerActive && !self.previousPowerActive;
    self.previousPowerActive = powerActive;
    [self processPowerRecord:rec];

    if (self.phase == EightBallTrialPhaseIdle) return;

    if (self.phase == EightBallTrialPhaseArmed) {
        if (!_masterEnabled || !_aimTestEnabled) {
            self.phase = EightBallTrialPhaseIdle;
            [self notifyState];
            return;
        }
        if (!risingEdge) return;
        if (![self isEligibleForWrite:rec]) return;
        [self triggerTrialWithRecord:rec];
        return;
    }

    if (self.phase == EightBallTrialPhaseAwaitingRelease) {
        if (powerActive) return;
        [self observeReleaseWithRecord:rec];
        if (self.phase == EightBallTrialPhaseAwaitingMotion) {
            [self observeMotionWithRecord:rec];
        }
        return;
    }

    if (self.phase == EightBallTrialPhaseAwaitingMotion) {
        if ([self observeMotionWithRecord:rec]) return;
        if (rec.monotonicNs > self.releaseMonoNs &&
            rec.monotonicNs - self.releaseMonoNs > kV7NoLaunchTimeoutNs) {
            [self timeoutWithoutMotionWithRecord:rec];
        }
    }
}

@end

// ---------------------------------------------------------------------------
// Overlay UI. Only the floating badge and visible panel take part in hit
// testing; every other point falls through to the game.
// ---------------------------------------------------------------------------

static UIColor *V7Color(uint32_t rgb, CGFloat alpha) {
    return [UIColor colorWithRed:(CGFloat)((rgb >> 16) & 0xff) / 255.0
                           green:(CGFloat)((rgb >> 8) & 0xff) / 255.0
                            blue:(CGFloat)(rgb & 0xff) / 255.0
                           alpha:alpha];
}

@interface EightBallV7OverlayWindow : UIWindow
@end

@implementation EightBallV7OverlayWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return hit == self ? nil : hit;
}
@end

@interface EightBallV7PassthroughView : UIView
@end

@implementation EightBallV7PassthroughView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || !self.userInteractionEnabled || self.alpha <= 0.01) return nil;
    for (UIView *subview in [self.subviews reverseObjectEnumerator]) {
        if (subview.hidden || !subview.userInteractionEnabled || subview.alpha <= 0.01) continue;
        const CGPoint local = [subview convertPoint:point fromView:self];
        UIView *hit = [subview hitTest:local withEvent:event];
        if (hit) return hit;
    }
    return nil;
}
@end

@interface EightBallV7PanelController : UIViewController
- (instancetype)initWithExperiment:(EightBallV7Experiment *)experiment;
@end

@interface EightBallV7PanelController ()
@property (nonatomic, strong) EightBallV7Experiment *experiment;
@property (nonatomic, strong) UIButton *iconButton;
@property (nonatomic, strong) UIView *panelView;
@property (nonatomic, strong) UISwitch *masterSwitch;
@property (nonatomic, strong) UISwitch *aimSwitch;
@property (nonatomic, strong) UISwitch *powerSwitch;
@property (nonatomic, strong) UISwitch *dryRunSwitch;
@property (nonatomic, strong) UIButton *powerDownButton;
@property (nonatomic, strong) UIButton *powerUpButton;
@property (nonatomic, strong) UILabel *powerValueLabel;
@property (nonatomic, strong) UIButton *targetPrevButton;
@property (nonatomic, strong) UIButton *targetNextButton;
@property (nonatomic, strong) UIButton *pocketPrevButton;
@property (nonatomic, strong) UIButton *pocketNextButton;
@property (nonatomic, strong) UILabel *targetValueLabel;
@property (nonatomic, strong) UILabel *pocketValueLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, assign) BOOL panelOpen;
@property (nonatomic, assign) BOOL draggingIcon;
@property (nonatomic, assign) CGPoint panStartCenter;
@property (nonatomic, assign) CGFloat iconNormX;
@property (nonatomic, assign) CGFloat iconNormY;
@end

@implementation EightBallV7PanelController

- (instancetype)initWithExperiment:(EightBallV7Experiment *)experiment {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _experiment = experiment;
        _panelOpen = NO;
        _draggingIcon = NO;
        _iconNormX = 1.0;
        _iconNormY = 0.38;
    }
    return self;
}

- (void)loadView {
    self.view = [[EightBallV7PassthroughView alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.view.backgroundColor = UIColor.clearColor;
    self.view.opaque = NO;
}

- (UILabel *)labelWithText:(NSString *)text font:(UIFont *)font color:(UIColor *)color {
    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = text;
    label.font = font;
    label.textColor = color;
    label.adjustsFontSizeToFitWidth = NO;
    return label;
}

- (UIButton *)stepButtonWithTitle:(NSString *)title
               accessibilityLabel:(NSString *)accessibilityLabel
                       identifier:(NSString *)identifier
                           action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.backgroundColor = V7Color(0x111c28, 1.0);
    button.layer.cornerRadius = 8.0;
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:V7Color(0x39d6cb, 1.0) forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont monospacedSystemFontOfSize:18 weight:UIFontWeightHeavy];
    button.accessibilityLabel = accessibilityLabel;
    button.accessibilityIdentifier = identifier;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [button.widthAnchor constraintEqualToConstant:44.0].active = YES;
    [button.heightAnchor constraintEqualToConstant:32.0].active = YES;
    return button;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    __weak typeof(self) weakSelf = self;
    self.experiment.stateChanged = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf) [strongSelf refreshUI];
    };

    UIButton *icon = [UIButton buttonWithType:UIButtonTypeCustom];
    icon.frame = CGRectMake(0, 0, kV7IconSize, kV7IconSize);
    icon.layer.cornerRadius = kV7IconSize / 2.0;
    icon.backgroundColor = V7Color(0x112331, 0.97);
    icon.layer.borderWidth = 1.5;
    icon.layer.borderColor = V7Color(0x39d6cb, 0.9).CGColor;
    icon.layer.shadowColor = UIColor.blackColor.CGColor;
    icon.layer.shadowOpacity = 0.35f;
    icon.layer.shadowRadius = 5.0;
    icon.layer.shadowOffset = CGSizeMake(0, 2);
    [icon setTitle:@"8" forState:UIControlStateNormal];
    [icon setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    icon.titleLabel.font = [UIFont systemFontOfSize:22 weight:UIFontWeightHeavy];
    icon.accessibilityLabel = @"Open 8BP Control";
    icon.accessibilityIdentifier = @"v7.icon";
    [icon addTarget:self action:@selector(iconTapped:) forControlEvents:UIControlEventTouchUpInside];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(iconPanned:)];
    pan.maximumNumberOfTouches = 1;
    [icon addGestureRecognizer:pan];
    self.iconButton = icon;
    [self.view addSubview:icon];

    UIColor *accent = V7Color(0x39d6cb, 1.0);
    UIColor *primaryText = V7Color(0xf2f6fa, 1.0);
    UIColor *secondaryText = V7Color(0x94a7b5, 1.0);

    UIView *panel = [[UIView alloc] init];
    panel.translatesAutoresizingMaskIntoConstraints = NO;
    panel.backgroundColor = V7Color(0x0c131c, 0.975);
    panel.layer.cornerRadius = 18.0;
    panel.layer.borderWidth = 1.0;
    panel.layer.borderColor = V7Color(0x39d6cb, 0.28).CGColor;
    panel.layer.shadowColor = UIColor.blackColor.CGColor;
    panel.layer.shadowOpacity = 0.45f;
    panel.layer.shadowRadius = 18.0;
    panel.layer.shadowOffset = CGSizeMake(0, 6);
    panel.accessibilityIdentifier = @"v7.panel";
    panel.hidden = YES;
    self.panelView = panel;
    [self.view addSubview:panel];

    // The full v7+v8 form is taller than a landscape phone. Keep the header
    // and live status pinned, and scroll only the controls between them so
    // PWR COMMITTED / PWR OVERWRITTEN is always visible during a pull.
    UIStackView *rootStack = [[UIStackView alloc] init];
    rootStack.translatesAutoresizingMaskIntoConstraints = NO;
    rootStack.axis = UILayoutConstraintAxisVertical;
    rootStack.alignment = UIStackViewAlignmentFill;
    rootStack.spacing = 7.0;
    [panel addSubview:rootStack];

    UIScrollView *controlsScroll = [[UIScrollView alloc] init];
    controlsScroll.translatesAutoresizingMaskIntoConstraints = NO;
    controlsScroll.alwaysBounceVertical = YES;
    controlsScroll.showsVerticalScrollIndicator = YES;
    controlsScroll.backgroundColor = UIColor.clearColor;

    UIStackView *stack = [[UIStackView alloc] init];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentFill;
    stack.spacing = 7.0;
    [controlsScroll addSubview:stack];

    UIFont *headerFont = [UIFont systemFontOfSize:15 weight:UIFontWeightHeavy];
    UIFont *versionFont = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium];
    UIFont *rowFont = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    UIFont *sectionFont = [UIFont systemFontOfSize:10.5 weight:UIFontWeightBold];
    UIFont *smallFont = [UIFont systemFontOfSize:10.5 weight:UIFontWeightRegular];

    UIStackView *headerRow = [[UIStackView alloc] init];
    headerRow.axis = UILayoutConstraintAxisHorizontal;
    headerRow.alignment = UIStackViewAlignmentCenter;
    headerRow.spacing = 8.0;
    UILabel *title = [self labelWithText:@"8BP POWER + AIM" font:headerFont color:primaryText];
    [title setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UILabel *version = [self labelWithText:@"v8.2.0" font:versionFont color:accent];
    [version setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.translatesAutoresizingMaskIntoConstraints = NO;
    [close setTitle:@"Close" forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    [close setTitleColor:accent forState:UIControlStateNormal];
    close.accessibilityIdentifier = @"v7.close";
    [close addTarget:self action:@selector(closeTapped:) forControlEvents:UIControlEventTouchUpInside];
    [close.widthAnchor constraintEqualToConstant:52.0].active = YES;
    [close.heightAnchor constraintEqualToConstant:32.0].active = YES;
    [headerRow addArrangedSubview:title];
    [headerRow addArrangedSubview:version];
    [headerRow addArrangedSubview:close];
    [rootStack addArrangedSubview:headerRow];

    UIView *divider = [[UIView alloc] init];
    divider.translatesAutoresizingMaskIntoConstraints = NO;
    divider.backgroundColor = V7Color(0x94a7b5, 0.16);
    [divider.heightAnchor constraintEqualToConstant:1.0].active = YES;
    [rootStack addArrangedSubview:divider];
    [rootStack addArrangedSubview:controlsScroll];

    UIStackView *masterRow = [[UIStackView alloc] init];
    masterRow.axis = UILayoutConstraintAxisHorizontal;
    masterRow.alignment = UIStackViewAlignmentCenter;
    UILabel *masterLabel = [self labelWithText:@"Master Enable" font:rowFont color:primaryText];
    [masterLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UISwitch *master = [[UISwitch alloc] init];
    master.onTintColor = accent;
    master.accessibilityLabel = @"Master Enable";
    master.accessibilityIdentifier = @"v7.master";
    [master addTarget:self action:@selector(masterChanged:) forControlEvents:UIControlEventValueChanged];
    self.masterSwitch = master;
    [masterRow addArrangedSubview:masterLabel];
    [masterRow addArrangedSubview:master];
    [stack addArrangedSubview:masterRow];

    UILabel *powerSection = [self labelWithText:@"R2 CONFIGURABLE POWER" font:sectionFont color:accent];
    [stack addArrangedSubview:powerSection];

    UIStackView *powerArmRow = [[UIStackView alloc] init];
    powerArmRow.axis = UILayoutConstraintAxisHorizontal;
    powerArmRow.alignment = UIStackViewAlignmentCenter;
    UILabel *powerArmLabel = [self labelWithText:@"Arm next power test" font:rowFont color:primaryText];
    [powerArmLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UISwitch *powerArm = [[UISwitch alloc] init];
    powerArm.onTintColor = accent;
    powerArm.accessibilityLabel = @"Arm next power test";
    powerArm.accessibilityIdentifier = @"v8.power.arm";
    [powerArm addTarget:self action:@selector(powerArmChanged:) forControlEvents:UIControlEventValueChanged];
    self.powerSwitch = powerArm;
    [powerArmRow addArrangedSubview:powerArmLabel];
    [powerArmRow addArrangedSubview:powerArm];
    [stack addArrangedSubview:powerArmRow];

    UILabel *powerCaption = [self labelWithText:@"TARGET POWER (35-100%, 5% STEPS)" font:sectionFont color:secondaryText];
    [stack addArrangedSubview:powerCaption];

    UIStackView *powerRow = [[UIStackView alloc] init];
    powerRow.axis = UILayoutConstraintAxisHorizontal;
    powerRow.alignment = UIStackViewAlignmentCenter;
    powerRow.spacing = 6.0;
    self.powerDownButton = [self stepButtonWithTitle:@"<"
                                    accessibilityLabel:@"Lower target power by five percent"
                                            identifier:@"v8.power.down"
                                                action:@selector(powerDownTapped:)];
    self.powerUpButton = [self stepButtonWithTitle:@">"
                                  accessibilityLabel:@"Raise target power by five percent"
                                          identifier:@"v8.power.up"
                                              action:@selector(powerUpTapped:)];
    UILabel *powerValue = [self labelWithText:@"65%"
                                        font:[UIFont monospacedSystemFontOfSize:16 weight:UIFontWeightHeavy]
                                       color:accent];
    powerValue.textAlignment = NSTextAlignmentCenter;
    powerValue.accessibilityIdentifier = @"v8.power.value";
    self.powerValueLabel = powerValue;
    [powerRow addArrangedSubview:self.powerDownButton];
    [powerRow addArrangedSubview:powerValue];
    [powerRow addArrangedSubview:self.powerUpButton];
    [stack addArrangedSubview:powerRow];

    UILabel *powerHint = [self labelWithText:@"R2 GUARD: choose power, Arm, pull down, and HOLD STILL until status says PWR COMMITTED. Release when ready. One initial write; the guard keeps the selected power through release. Control logs natural pulls without writing."
                                       font:smallFont
                                      color:secondaryText];
    powerHint.numberOfLines = 0;
    powerHint.lineBreakMode = NSLineBreakByWordWrapping;
    [stack addArrangedSubview:powerHint];

    UIStackView *dryRunRow = [[UIStackView alloc] init];
    dryRunRow.axis = UILayoutConstraintAxisHorizontal;
    dryRunRow.alignment = UIStackViewAlignmentCenter;
    UILabel *dryRunLabel = [self labelWithText:@"Control shot (no write)" font:rowFont color:primaryText];
    [dryRunLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UISwitch *dryRun = [[UISwitch alloc] init];
    dryRun.onTintColor = accent;
    dryRun.accessibilityLabel = @"Control shot, no write";
    dryRun.accessibilityIdentifier = @"v7.dryRun";
    [dryRun addTarget:self action:@selector(dryRunChanged:) forControlEvents:UIControlEventValueChanged];
    self.dryRunSwitch = dryRun;
    [dryRunRow addArrangedSubview:dryRunLabel];
    [dryRunRow addArrangedSubview:dryRun];
    [stack addArrangedSubview:dryRunRow];

    UILabel *section = [self labelWithText:@"AUTOMATIC DIRECT POT" font:sectionFont color:accent];
    [stack addArrangedSubview:section];

    UIStackView *aimRow = [[UIStackView alloc] init];
    aimRow.axis = UILayoutConstraintAxisHorizontal;
    aimRow.alignment = UIStackViewAlignmentCenter;
    UILabel *aimLabel = [self labelWithText:@"Arm next player shot" font:rowFont color:primaryText];
    [aimLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UISwitch *aim = [[UISwitch alloc] init];
    aim.onTintColor = accent;
    aim.accessibilityLabel = @"Arm next player shot";
    aim.accessibilityIdentifier = @"v7.arm";
    [aim addTarget:self action:@selector(armChanged:) forControlEvents:UIControlEventValueChanged];
    self.aimSwitch = aim;
    [aimRow addArrangedSubview:aimLabel];
    [aimRow addArrangedSubview:aim];
    [stack addArrangedSubview:aimRow];

    UILabel *targetCaption = [self labelWithText:@"OBJECT BALL" font:sectionFont color:secondaryText];
    [stack addArrangedSubview:targetCaption];

    UIStackView *targetRow = [[UIStackView alloc] init];
    targetRow.axis = UILayoutConstraintAxisHorizontal;
    targetRow.alignment = UIStackViewAlignmentCenter;
    targetRow.spacing = 6.0;
    self.targetPrevButton = [self stepButtonWithTitle:@"<"
                                   accessibilityLabel:@"Previous object ball"
                                           identifier:@"v7.target.prev"
                                               action:@selector(targetPrevTapped:)];
    self.targetNextButton = [self stepButtonWithTitle:@">"
                                   accessibilityLabel:@"Next object ball"
                                           identifier:@"v7.target.next"
                                               action:@selector(targetNextTapped:)];
    UILabel *targetValue = [self labelWithText:@"BALL 1"
                                         font:[UIFont monospacedSystemFontOfSize:16 weight:UIFontWeightHeavy]
                                        color:accent];
    targetValue.textAlignment = NSTextAlignmentCenter;
    targetValue.accessibilityIdentifier = @"v7.target.value";
    self.targetValueLabel = targetValue;
    [targetRow addArrangedSubview:self.targetPrevButton];
    [targetRow addArrangedSubview:targetValue];
    [targetRow addArrangedSubview:self.targetNextButton];
    [stack addArrangedSubview:targetRow];

    UILabel *pocketCaption = [self labelWithText:@"POCKET" font:sectionFont color:secondaryText];
    [stack addArrangedSubview:pocketCaption];

    UIStackView *pocketRow = [[UIStackView alloc] init];
    pocketRow.axis = UILayoutConstraintAxisHorizontal;
    pocketRow.alignment = UIStackViewAlignmentCenter;
    pocketRow.spacing = 6.0;
    self.pocketPrevButton = [self stepButtonWithTitle:@"<"
                                   accessibilityLabel:@"Previous pocket"
                                           identifier:@"v7.pocket.prev"
                                               action:@selector(pocketPrevTapped:)];
    self.pocketNextButton = [self stepButtonWithTitle:@">"
                                   accessibilityLabel:@"Next pocket"
                                           identifier:@"v7.pocket.next"
                                               action:@selector(pocketNextTapped:)];
    UILabel *pocketValue = [self labelWithText:@"Bottom Left"
                                          font:[UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightHeavy]
                                         color:accent];
    pocketValue.textAlignment = NSTextAlignmentCenter;
    pocketValue.accessibilityIdentifier = @"v7.pocket.value";
    self.pocketValueLabel = pocketValue;
    [pocketRow addArrangedSubview:self.pocketPrevButton];
    [pocketRow addArrangedSubview:pocketValue];
    [pocketRow addArrangedSubview:self.pocketNextButton];
    [stack addArrangedSubview:pocketRow];

    UILabel *hint = [self labelWithText:@"Aim (v7 behavior kept): pick ball and pocket, enable its Arm, then pull. One guide-angle write for an unobstructed direct pot. Aim and power cannot be armed together. Mode 5 or 7, your turn."
                                   font:smallFont
                                  color:secondaryText];
    hint.numberOfLines = 0;
    hint.lineBreakMode = NSLineBreakByWordWrapping;
    [stack addArrangedSubview:hint];

    UIView *statusBox = [[UIView alloc] init];
    statusBox.translatesAutoresizingMaskIntoConstraints = NO;
    statusBox.backgroundColor = V7Color(0x111c28, 1.0);
    statusBox.layer.cornerRadius = 8.0;
    [rootStack addArrangedSubview:statusBox];
    UILabel *status = [self labelWithText:@"OFF - all writes disabled"
                                     font:[UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium]
                                    color:accent];
    status.numberOfLines = 0;
    status.lineBreakMode = NSLineBreakByWordWrapping;
    status.accessibilityIdentifier = @"v7.status";
    self.statusLabel = status;
    [statusBox addSubview:status];
    [NSLayoutConstraint activateConstraints:@[
        [status.leadingAnchor constraintEqualToAnchor:statusBox.leadingAnchor constant:10.0],
        [status.trailingAnchor constraintEqualToAnchor:statusBox.trailingAnchor constant:-10.0],
        [status.topAnchor constraintEqualToAnchor:statusBox.topAnchor constant:8.0],
        [status.bottomAnchor constraintEqualToAnchor:statusBox.bottomAnchor constant:-8.0],
    ]];

    NSLayoutConstraint *preferredWidth = [panel.widthAnchor constraintEqualToConstant:320.0];
    preferredWidth.priority = 999.0;
    NSLayoutConstraint *preferredControlsHeight = [controlsScroll.heightAnchor constraintEqualToConstant:250.0];
    preferredControlsHeight.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        preferredWidth,
        preferredControlsHeight,
        [controlsScroll.heightAnchor constraintGreaterThanOrEqualToConstant:150.0],
        [stack.leadingAnchor constraintEqualToAnchor:controlsScroll.contentLayoutGuide.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:controlsScroll.contentLayoutGuide.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:controlsScroll.contentLayoutGuide.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:controlsScroll.contentLayoutGuide.bottomAnchor],
        [stack.widthAnchor constraintEqualToAnchor:controlsScroll.frameLayoutGuide.widthAnchor],
        [panel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [panel.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [panel.topAnchor constraintGreaterThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:8.0],
        [panel.bottomAnchor constraintLessThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-8.0],
        [panel.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor constant:16.0],
        [panel.trailingAnchor constraintLessThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-16.0],
        [rootStack.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:14.0],
        [rootStack.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-14.0],
        [rootStack.topAnchor constraintEqualToAnchor:panel.topAnchor constant:14.0],
        [rootStack.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-14.0],
    ]];
    [self refreshUI];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (!self.draggingIcon) [self placeIconAtNormalizedPosition];
}

- (void)refreshUI {
    if (!self.masterSwitch || !self.statusLabel) return;
    EightBallV7Experiment *experiment = self.experiment;
    self.masterSwitch.on = experiment.masterEnabled;
    self.aimSwitch.on = experiment.aimTestEnabled;
    self.powerSwitch.on = experiment.powerTestEnabled;
    self.dryRunSwitch.on = experiment.dryRun;
    self.powerValueLabel.text = [NSString stringWithFormat:@"%d%%", experiment.powerTargetPercent];
    self.powerValueLabel.accessibilityValue = [NSString stringWithFormat:@"%d percent power", experiment.powerTargetPercent];
    self.targetValueLabel.text = [NSString stringWithFormat:@"BALL %d", experiment.targetBallNumber];
    self.targetValueLabel.accessibilityValue = [NSString stringWithFormat:@"Ball %d of 15", experiment.targetBallNumber];
    self.pocketValueLabel.text = V7PocketName(experiment.pocketIndex);
    self.pocketValueLabel.accessibilityValue = [NSString stringWithFormat:@"%@, pocket %d of 6",
                                               V7PocketName(experiment.pocketIndex), experiment.pocketIndex + 1];
    const BOOL idle = experiment.phase == EightBallTrialPhaseIdle;
    const BOOL powerIdle = experiment.powerPhase == EightBallPowerPhaseIdle;
    const BOOL bothIdle = idle && powerIdle;
    self.aimSwitch.enabled = experiment.masterEnabled && powerIdle && (idle || experiment.aimTestEnabled);
    self.powerSwitch.enabled = experiment.masterEnabled && idle && (powerIdle || experiment.powerTestEnabled);
    const BOOL selectionEnabled = experiment.masterEnabled && bothIdle;
    self.powerDownButton.enabled = selectionEnabled && experiment.powerTargetPercent > eightball_power_v8::kMinTargetPercent;
    self.powerUpButton.enabled = selectionEnabled && experiment.powerTargetPercent < eightball_power_v8::kMaxTargetPercent;
    self.targetPrevButton.enabled = selectionEnabled;
    self.targetNextButton.enabled = selectionEnabled;
    self.pocketPrevButton.enabled = selectionEnabled;
    self.pocketNextButton.enabled = selectionEnabled;
    self.dryRunSwitch.enabled = experiment.masterEnabled && bothIdle;
    self.statusLabel.text = experiment.statusText ?: @"";
}

- (void)masterChanged:(UISwitch *)sender {
    self.experiment.masterEnabled = sender.isOn;
    [self refreshUI];
}

- (void)armChanged:(UISwitch *)sender {
    self.experiment.aimTestEnabled = sender.isOn;
    [self refreshUI];
}

- (void)powerArmChanged:(UISwitch *)sender {
    self.experiment.powerTestEnabled = sender.isOn;
    [self refreshUI];
}

- (void)powerDownTapped:(UIButton *)sender {
    (void)sender;
    [self.experiment stepPowerTargetBy:-1];
    [self refreshUI];
}

- (void)powerUpTapped:(UIButton *)sender {
    (void)sender;
    [self.experiment stepPowerTargetBy:1];
    [self refreshUI];
}

- (void)targetPrevTapped:(UIButton *)sender {
    (void)sender;
    [self.experiment cycleTargetBallBy:-1];
    [self refreshUI];
}

- (void)targetNextTapped:(UIButton *)sender {
    (void)sender;
    [self.experiment cycleTargetBallBy:1];
    [self refreshUI];
}

- (void)pocketPrevTapped:(UIButton *)sender {
    (void)sender;
    [self.experiment cyclePocketBy:-1];
    [self refreshUI];
}

- (void)pocketNextTapped:(UIButton *)sender {
    (void)sender;
    [self.experiment cyclePocketBy:1];
    [self refreshUI];
}

- (void)dryRunChanged:(UISwitch *)sender {
    self.experiment.dryRun = sender.isOn;
    [self refreshUI];
}

- (void)iconTapped:(UIButton *)sender {
    (void)sender;
    if (self.panelOpen || self.draggingIcon) return;
    self.panelOpen = YES;
    self.iconButton.hidden = YES;
    self.panelView.hidden = NO;
    [self refreshUI];
}

- (void)closeTapped:(UIButton *)sender {
    (void)sender;
    self.panelOpen = NO;
    self.panelView.hidden = YES;
    self.iconButton.hidden = NO;
    [self placeIconAtNormalizedPosition];
}

- (UIEdgeInsets)safeInsets {
    UIEdgeInsets insets = self.view.safeAreaInsets;
    if (insets.left == 0.0 && insets.right == 0.0) {
        if (@available(iOS 11.0, *)) {
            insets = self.view.window.safeAreaInsets;
        }
    }
    return insets;
}

- (CGPoint)iconCenterForNormX:(CGFloat)nx normY:(CGFloat)ny {
    const CGRect bounds = self.view.bounds;
    const UIEdgeInsets safe = [self safeInsets];
    const CGFloat half = kV7IconSize / 2.0;
    const CGFloat margin = 12.0;
    const CGFloat left = safe.left + margin + half;
    const CGFloat right = bounds.size.width - safe.right - margin - half;
    const CGFloat top = safe.top + margin + half;
    const CGFloat bottom = bounds.size.height - safe.bottom - margin - half;
    const CGFloat maxX = MAX(left, right);
    const CGFloat maxY = MAX(top, bottom);
    const CGFloat x = left + nx * (maxX - left);
    const CGFloat y = top + ny * (maxY - top);
    return CGPointMake(x, y);
}

- (void)placeIconAtNormalizedPosition {
    if (self.view.bounds.size.width <= 0.0 || self.view.bounds.size.height <= 0.0) return;
    self.iconButton.center = [self iconCenterForNormX:MAX(0.0, MIN(1.0, self.iconNormX))
                                                normY:MAX(0.0, MIN(1.0, self.iconNormY))];
}

- (CGPoint)clampedIconCenter:(CGPoint)candidate {
    const CGRect bounds = self.view.bounds;
    const UIEdgeInsets safe = [self safeInsets];
    const CGFloat half = kV7IconSize / 2.0;
    const CGFloat margin = 6.0;
    const CGFloat minX = safe.left + margin + half;
    const CGFloat maxX = MAX(minX, bounds.size.width - safe.right - margin - half);
    const CGFloat minY = safe.top + margin + half;
    const CGFloat maxY = MAX(minY, bounds.size.height - safe.bottom - margin - half);
    return CGPointMake(MAX(minX, MIN(maxX, candidate.x)), MAX(minY, MIN(maxY, candidate.y)));
}

- (void)iconPanned:(UIPanGestureRecognizer *)pan {
    if (self.panelOpen) return;
    if (pan.state == UIGestureRecognizerStateBegan) {
        self.draggingIcon = YES;
        self.panStartCenter = self.iconButton.center;
        return;
    }
    if (pan.state == UIGestureRecognizerStateChanged) {
        const CGPoint translation = [pan translationInView:self.view];
        const CGPoint proposed = CGPointMake(self.panStartCenter.x + translation.x,
                                             self.panStartCenter.y + translation.y);
        self.iconButton.center = [self clampedIconCenter:proposed];
        return;
    }
    if (pan.state == UIGestureRecognizerStateEnded ||
        pan.state == UIGestureRecognizerStateCancelled ||
        pan.state == UIGestureRecognizerStateFailed) {
        self.draggingIcon = NO;
        const CGPoint current = [self clampedIconCenter:self.iconButton.center];
        const UIEdgeInsets safe = [self safeInsets];
        const CGFloat half = kV7IconSize / 2.0;
        const CGFloat margin = 12.0;
        const CGFloat top = safe.top + margin + half;
        const CGFloat bottom = MAX(top, self.view.bounds.size.height - safe.bottom - margin - half);
        const CGFloat ny = bottom > top ? (current.y - top) / (bottom - top) : 0.0;
        const CGRect bounds = self.view.bounds;
        const BOOL snapLeft = current.x < bounds.origin.x + bounds.size.width * 0.5;
        self.iconNormX = snapLeft ? 0.0 : 1.0;
        self.iconNormY = MAX(0.0, MIN(1.0, ny));
        const CGPoint target = [self iconCenterForNormX:self.iconNormX normY:self.iconNormY];
        [UIView animateWithDuration:0.18
                              delay:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut
                         animations:^{
                             self.iconButton.center = target;
                         }
                         completion:nil];
    }
}

@end

static void V7TryInstallOverlay(void) {
    if (gV7OverlayWindow || !gV7Experiment) return;
    UIWindowScene *scene = nil;
    for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes) {
        if (![candidate isKindOfClass:[UIWindowScene class]]) continue;
        if (candidate.activationState == UISceneActivationStateForegroundActive) {
            scene = (UIWindowScene *)candidate;
            break;
        }
    }
    if (!scene) {
        gV7InstallAttempts++;
        if (gV7InstallAttempts <= 200) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ V7TryInstallOverlay(); });
        } else {
            NSLog(@"[8bp-v7] overlay install timed out waiting for an active window scene");
        }
        return;
    }
    EightBallV7OverlayWindow *window = [[EightBallV7OverlayWindow alloc] initWithWindowScene:scene];
    window.frame = scene.coordinateSpace.bounds;
    window.windowLevel = UIWindowLevelAlert - 1.0;
    window.backgroundColor = UIColor.clearColor;
    window.opaque = NO;
    if (@available(iOS 13.0, *)) window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    EightBallV7PanelController *controller = [[EightBallV7PanelController alloc] initWithExperiment:gV7Experiment];
    window.rootViewController = controller;
    window.hidden = NO;
    gV7OverlayWindow = window;
    gV7PanelController = controller;
    NSMutableDictionary *event = V7Event(@"overlay_installed");
    event[@"widthPoints"] = @((double)scene.coordinateSpace.bounds.size.width);
    event[@"heightPoints"] = @((double)scene.coordinateSpace.bounds.size.height);
    event[@"windowLevel"] = @((double)window.windowLevel);
    V7WriteEvent(event);
}

// ---------------------------------------------------------------------------
// Probe-facing C entry points. All are called on the main thread.
// ---------------------------------------------------------------------------

void EightBallV7Configure(NSString *directory, NSString *stamp, uint64_t sessionId) {
    if (gV7EventFd >= 0) {
        close(gV7EventFd);
        gV7EventFd = -1;
    }
    gV7Directory = [directory copy];
    gV7SessionId = sessionId;
    gV7EventFileName = [NSString stringWithFormat:@"8bp_v8_events_%@.jsonl", stamp ?: @"unknown"];
    gV7EventPath = [gV7Directory stringByAppendingPathComponent:gV7EventFileName];
    gV7EventFd = open(gV7EventPath.fileSystemRepresentation,
                      O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0644);
    if (gV7EventFd < 0) {
        NSLog(@"[8bp-v7] event log open failed %@: %s", gV7EventPath, std::strerror(errno));
    }
    if (!gV7Experiment) gV7Experiment = [[EightBallV7Experiment alloc] init];
    gV7EventSeq = 0;
    [gV7Experiment logSessionConfiguration];
}

NSString *EightBallV7EventFileName(void) {
    return gV7EventFileName ?: @"";
}

void EightBallV7InstallOverlay(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        V7TryInstallOverlay();
    });
}

void EightBallV7ProcessRecord(ProbeRecord &rec) {
    EightBallV7Experiment *experiment = gV7Experiment;
    if (experiment) [experiment processRecord:rec];
}
