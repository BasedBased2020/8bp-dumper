// v5 control experiment for 8BP 56.36.1.
//
// This is the only translation unit allowed to write game memory. The sole
// target is VisualGuide+0x28 (guideAimAngle), only after the user arms a trial
// from the overlay and only on the first sample of a local-player power pull.
// Every intervention is logged beside the unchanged v4 trace format.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

#include "ProbeLayout.h"

#include <cmath>
#include <cstdint>
#include <cstring>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

static const double kV5Pi = 3.14159265358979323846264338327950288;
static const double kV5QuarterTurnRad = kV5Pi / 4.0;
static const double kV5LaunchSpeedThreshold = 0.5;
static const uint64_t kV5NoLaunchTimeoutNs = 1500ULL * 1000ULL * 1000ULL;
static const CGFloat kV5IconSize = 48.0;

typedef NS_ENUM(NSInteger, EightBallAimTrialKind) {
    EightBallAimTrialKindControl = 0,
    EightBallAimTrialKindMinus45 = 1,
    EightBallAimTrialKindPlus45 = 2,
};

typedef NS_ENUM(NSInteger, EightBallTrialPhase) {
    EightBallTrialPhaseIdle = 0,
    EightBallTrialPhaseArmed = 1,
    EightBallTrialPhaseAwaitingRelease = 2,
    EightBallTrialPhaseAwaitingMotion = 3,
};

static double V5NormalizeRad(double angle) {
    const double twoPi = 2.0 * kV5Pi;
    double wrapped = fmod(angle, twoPi);
    if (wrapped < 0.0) wrapped += twoPi;
    if (wrapped >= twoPi) wrapped -= twoPi;
    return wrapped;
}

// Mode 7 was the play mode in the earlier v4 captures. The first v5 device
// session stayed in mode 5 through every active online turn and shot, so the
// experiment accepts both observed play modes and still rejects menus,
// matchmaking and other states. Traces also observed -1 and 12 in that session.
static bool V5IsAcceptedPlayMode(double gameMode) {
    return gameMode == 5.0 || gameMode == 7.0;
}

static double V5SignedAngleDelta(double from, double to) {
    return atan2(sin(to - from), cos(to - from));
}

static NSString *V5KindName(EightBallAimTrialKind kind) {
    switch (kind) {
        case EightBallAimTrialKindMinus45: return @"write_minus45";
        case EightBallAimTrialKindPlus45: return @"write_plus45";
        default: return @"control";
    }
}

static double V5KindOffsetDegrees(EightBallAimTrialKind kind) {
    switch (kind) {
        case EightBallAimTrialKindMinus45: return -45.0;
        case EightBallAimTrialKindPlus45: return 45.0;
        default: return 0.0;
    }
}

static double V5KindOffsetRadians(EightBallAimTrialKind kind) {
    switch (kind) {
        case EightBallAimTrialKindMinus45: return -kV5QuarterTurnRad;
        case EightBallAimTrialKindPlus45: return kV5QuarterTurnRad;
        default: return 0.0;
    }
}

// ---------------------------------------------------------------------------
// Append-only JSONL evidence log. Main thread only.
// ---------------------------------------------------------------------------

static int gV5EventFd = -1;
static uint64_t gV5EventSeq = 0;
static uint64_t gV5SessionId = 0;
static NSString *gV5Directory = nil;
static NSString *gV5EventFileName = nil;
static NSString *gV5EventPath = nil;

// Same userspace-pointer sanity gate as the sampler in Probe.mm. The helper
// there is translation-unit local, so the experiment carries its own copy.
static inline bool V5IsPlausibleDataPointer(uintptr_t value) {
    return value >= 0x100000000ULL && value < 0x0001000000000000ULL && (value & 7u) == 0;
}

static void V5WriteEvent(NSDictionary *event) {
    if (gV5EventFd < 0) return;
    NSError *error = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:event options:0 error:&error];
    if (!json) {
        NSLog(@"[8bp-v5] event encode failed: %@", error);
        return;
    }
    NSMutableData *line = [NSMutableData dataWithData:json];
    const uint8_t newline = '\n';
    [line appendBytes:&newline length:1];
    const uint8_t *bytes = (const uint8_t *)line.bytes;
    size_t remaining = (size_t)line.length;
    while (remaining > 0) {
        ssize_t written = write(gV5EventFd, bytes, remaining);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) {
            NSLog(@"[8bp-v5] event write failed: %s", std::strerror(errno));
            return;
        }
        bytes += written;
        remaining -= (size_t)written;
    }
    fsync(gV5EventFd);
}

static NSMutableDictionary *V5Event(NSString *name) {
    gV5EventSeq++;
    return [@{@"seq": @(gV5EventSeq),
              @"event": name,
              @"product": @"EightBallDynamicProbe-v5",
              @"sessionIdHex": [NSString stringWithFormat:@"%016llx", (unsigned long long)gV5SessionId]}
            mutableCopy];
}

// ---------------------------------------------------------------------------
// Trial state machine. Main thread only, driven by the same 60 Hz timer that
// snapshots the read-only trace.
// ---------------------------------------------------------------------------

@class EightBallV5Experiment;
@class EightBallV5PanelController;

static EightBallV5Experiment *gV5Experiment = nil;
static EightBallV5PanelController *gV5PanelController = nil;
static UIWindow *gV5OverlayWindow = nil;
static int gV5InstallAttempts = 0;

@interface EightBallV5Experiment : NSObject
@property (nonatomic, assign) BOOL masterEnabled;
@property (nonatomic, assign) BOOL aimTestEnabled;
@property (nonatomic, assign) EightBallAimTrialKind selectedKind;
@property (nonatomic, assign) EightBallTrialPhase phase;
@property (nonatomic, copy) NSString *statusText;
@property (nonatomic, copy) void (^stateChanged)(void);
- (void)selectKind:(EightBallAimTrialKind)kind;
- (void)processRecord:(ProbeRecord &)rec;
@end

@interface EightBallV5Experiment ()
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
@end

@implementation EightBallV5Experiment

- (instancetype)init {
    self = [super init];
    if (self) {
        _masterEnabled = NO;
        _aimTestEnabled = NO;
        _selectedKind = EightBallAimTrialKindControl;
        _phase = EightBallTrialPhaseIdle;
        _statusText = @"OFF - all writes disabled";
    }
    return self;
}

- (void)notifyState {
    void (^changed)(void) = self.stateChanged;
    if (changed) changed();
}

- (void)logSessionConfiguration {
    NSMutableDictionary *event = V5Event(@"session_configured");
    event[@"probeVersion"] = @"5.0.1";
    event[@"eventSchema"] = @1;
    event[@"traceMagic"] = @"8BPTRC04";
    event[@"traceFormatVersion"] = @(kProbeFormatVersion);
    event[@"traceRecordBytes"] = @(sizeof(ProbeRecord));
    event[@"mode"] = @"aim_write_single_step";
    event[@"targetField"] = @"VisualGuide.guideAimAngle";
    event[@"targetFieldOffset"] = @"0x28";
    event[@"allowedGameModes"] = @[@5, @7];
    event[@"requiresLocalPlayerAndTurnEntry"] = @YES;
    event[@"requiresPowerModeRisingEdge"] = @YES;
    event[@"maxWritesPerTrial"] = @1;
    event[@"maxWritesPerArm"] = @1;
    event[@"noLaunchTimeoutNs"] = @(kV5NoLaunchTimeoutNs);
    event[@"launchSpeedThreshold"] = @(kV5LaunchSpeedThreshold);
    event[@"defaultMasterEnabled"] = @NO;
    event[@"defaultAimTestEnabled"] = @NO;
    event[@"directory"] = gV5Directory ?: @"";
    V5WriteEvent(event);
}

- (NSString *)statusForArmedKind {
    switch (self.selectedKind) {
        case EightBallAimTrialKindMinus45:
            return @"ARMED - next player shot: aim -45 deg";
        case EightBallAimTrialKindPlus45:
            return @"ARMED - next player shot: aim +45 deg";
        default:
            return @"ARMED - next player shot: control (no write)";
    }
}

- (void)setMasterEnabled:(BOOL)enabled {
    if (_masterEnabled == enabled) return;
    _masterEnabled = enabled;
    NSMutableDictionary *change = V5Event(@"master_changed");
    change[@"enabled"] = @(enabled);
    change[@"sampleNo"] = @(self.lastSampleNo);
    change[@"monotonicNs"] = @(self.lastMonoNs);
    V5WriteEvent(change);

    if (!enabled) {
        const BOOL wasArmed = (self.phase == EightBallTrialPhaseArmed);
        _aimTestEnabled = NO;
        if (wasArmed) {
            NSMutableDictionary *cancel = V5Event(@"trial_cancelled");
            cancel[@"trialId"] = @(self.trialId);
            cancel[@"kind"] = V5KindName(self.selectedKind);
            cancel[@"stage"] = @"armed";
            cancel[@"reason"] = @"master_disabled";
            cancel[@"sampleNo"] = @(self.lastSampleNo);
            cancel[@"monotonicNs"] = @(self.lastMonoNs);
            cancel[@"writePerformed"] = @NO;
            V5WriteEvent(cancel);
            self.phase = EightBallTrialPhaseIdle;
            self.statusText = @"CANCELLED - master off, no write";
        } else if (self.phase == EightBallTrialPhaseIdle) {
            self.statusText = @"OFF - all writes disabled";
        }
    } else if (self.phase == EightBallTrialPhaseIdle) {
        self.statusText = @"READY - all writes off";
    }
    [self notifyState];
}

- (void)setAimTestEnabled:(BOOL)enabled {
    if (enabled) {
        if (!_masterEnabled || self.phase != EightBallTrialPhaseIdle) {
            [self notifyState];
            return;
        }
        _aimTestEnabled = YES;
        self.phase = EightBallTrialPhaseArmed;
        self.trialId++;
        self.hasRequestedAngle = NO;
        self.statusText = [self statusForArmedKind];
        NSMutableDictionary *armed = V5Event(@"trial_armed");
        armed[@"trialId"] = @(self.trialId);
        armed[@"kind"] = V5KindName(self.selectedKind);
        armed[@"offsetDeg"] = @(V5KindOffsetDegrees(self.selectedKind));
        armed[@"offsetRad"] = @(V5KindOffsetRadians(self.selectedKind));
        armed[@"writeIntent"] = @(self.selectedKind != EightBallAimTrialKindControl);
        armed[@"sampleNo"] = @(self.lastSampleNo);
        armed[@"monotonicNs"] = @(self.lastMonoNs);
        V5WriteEvent(armed);
        [self notifyState];
        return;
    }

    if (self.phase == EightBallTrialPhaseArmed) {
        _aimTestEnabled = NO;
        self.phase = EightBallTrialPhaseIdle;
        self.statusText = @"CANCELLED - no write sent";
        NSMutableDictionary *cancel = V5Event(@"trial_cancelled");
        cancel[@"trialId"] = @(self.trialId);
        cancel[@"kind"] = V5KindName(self.selectedKind);
        cancel[@"stage"] = @"armed";
        cancel[@"reason"] = @"feature_disabled";
        cancel[@"sampleNo"] = @(self.lastSampleNo);
        cancel[@"monotonicNs"] = @(self.lastMonoNs);
        cancel[@"writePerformed"] = @NO;
        V5WriteEvent(cancel);
        [self notifyState];
    } else if (self.phase == EightBallTrialPhaseIdle) {
        _aimTestEnabled = NO;
        [self notifyState];
    }
}

- (void)selectKind:(EightBallAimTrialKind)kind {
    if (self.phase != EightBallTrialPhaseIdle) {
        [self notifyState];
        return;
    }
    if (kind != EightBallAimTrialKindControl &&
        kind != EightBallAimTrialKindMinus45 &&
        kind != EightBallAimTrialKindPlus45) {
        kind = EightBallAimTrialKindControl;
    }
    if (_selectedKind == kind) return;
    _selectedKind = kind;
    self.statusText = _masterEnabled ? @"READY - arm to run selected trial"
                                     : @"OFF - all writes disabled";
    NSMutableDictionary *selection = V5Event(@"target_selected");
    selection[@"kind"] = V5KindName(kind);
    selection[@"offsetDeg"] = @(V5KindOffsetDegrees(kind));
    selection[@"offsetRad"] = @(V5KindOffsetRadians(kind));
    selection[@"sampleNo"] = @(self.lastSampleNo);
    selection[@"monotonicNs"] = @(self.lastMonoNs);
    V5WriteEvent(selection);
    [self notifyState];
}

- (BOOL)isEligibleForWrite:(const ProbeRecord &)rec {
    if (!V5IsAcceptedPlayMode(rec.game.gameMode)) return NO;
    if (rec.playerAddress == 0 || rec.lastPlayerAddress != rec.playerAddress) return NO;
    if (rec.game.hasEnteredPlayerTurn == 0.0) return NO;
    if (!V5IsPlausibleDataPointer(rec.cueAddress) || !V5IsPlausibleDataPointer(rec.guideAddress)) return NO;
    return YES;
}

- (void)abortInvalidAngle:(double)raw {
    _aimTestEnabled = NO;
    self.phase = EightBallTrialPhaseIdle;
    self.statusText = @"ABORTED - aim value not finite";
    NSMutableDictionary *event = V5Event(@"trial_aborted");
    event[@"trialId"] = @(self.trialId);
    event[@"kind"] = V5KindName(self.selectedKind);
    event[@"reason"] = @"non_finite_aim";
    event[@"observedRawRad"] = @"non-finite";
    event[@"sampleNo"] = @(self.lastSampleNo);
    event[@"monotonicNs"] = @(self.lastMonoNs);
    event[@"writePerformed"] = @NO;
    V5WriteEvent(event);
    [self notifyState];
}

- (void)triggerTrialWithRecord:(ProbeRecord &)rec {
    const double raw = rec.guideAimAngle;
    if (!std::isfinite(raw)) {
        [self abortInvalidAngle:raw];
        return;
    }
    const double normalized = V5NormalizeRad(raw);
    const double delta = V5KindOffsetRadians(self.selectedKind);
    const double requested = V5NormalizeRad(raw + delta);
    self.originalRawRad = raw;
    self.originalNormalizedRad = normalized;
    self.requestedRad = requested;
    self.hasRequestedAngle = (self.selectedKind != EightBallAimTrialKindControl);
    self.triggerSample = rec.sampleNo;
    self.triggerMonoNs = rec.monotonicNs;
    self.releaseSample = 0;
    self.releaseMonoNs = 0;

    if (self.selectedKind == EightBallAimTrialKindControl) {
        NSMutableDictionary *event = V5Event(@"trial_triggered_control");
        event[@"trialId"] = @(self.trialId);
        event[@"kind"] = V5KindName(self.selectedKind);
        event[@"offsetDeg"] = @0;
        event[@"sampleNo"] = @(rec.sampleNo);
        event[@"monotonicNs"] = @(rec.monotonicNs);
        event[@"wallclockNs"] = @(rec.wallclockNs);
        event[@"baselineAimRawRad"] = @(raw);
        event[@"baselineAimNormalizedRad"] = @(normalized);
        event[@"gmAddress"] = [NSString stringWithFormat:@"0x%llx", (unsigned long long)rec.gmAddress];
        event[@"cueAddress"] = [NSString stringWithFormat:@"0x%llx", (unsigned long long)rec.cueAddress];
        event[@"guideAddress"] = [NSString stringWithFormat:@"0x%llx", (unsigned long long)rec.guideAddress];
        event[@"writePerformed"] = @NO;
        event[@"trigger"] = @"first_powerMode_sample_after_disarmed_powerMode";
        V5WriteEvent(event);
        _aimTestEnabled = NO;
        self.phase = EightBallTrialPhaseAwaitingRelease;
        self.statusText = @"IN SHOT - control baseline; tracking";
        [self notifyState];
        return;
    }

    // The single authorized game-memory write in the entire product.
    volatile double *slot = (volatile double *)(rec.guideAddress + 0x28);
    const double before = *slot;
    *slot = requested;
    const double after = *slot;
    rec.guideAimAngle = after;

    NSMutableDictionary *event = V5Event(@"trial_triggered_write");
    event[@"trialId"] = @(self.trialId);
    event[@"kind"] = V5KindName(self.selectedKind);
    event[@"offsetDeg"] = @(V5KindOffsetDegrees(self.selectedKind));
    event[@"offsetRad"] = @(delta);
    event[@"sampleNo"] = @(rec.sampleNo);
    event[@"monotonicNs"] = @(rec.monotonicNs);
    event[@"wallclockNs"] = @(rec.wallclockNs);
    event[@"gmAddress"] = [NSString stringWithFormat:@"0x%llx", (unsigned long long)rec.gmAddress];
    event[@"cueAddress"] = [NSString stringWithFormat:@"0x%llx", (unsigned long long)rec.cueAddress];
    event[@"guideAddress"] = [NSString stringWithFormat:@"0x%llx", (unsigned long long)rec.guideAddress];
    event[@"fieldOffset"] = @"0x28";
    event[@"baselineAimRawRad"] = @(raw);
    event[@"baselineAimNormalizedRad"] = @(normalized);
    event[@"requestedAimRad"] = @(requested);
    event[@"preWriteReadbackRad"] = @(before);
    event[@"postWriteReadbackRad"] = @(after);
    event[@"writesIssued"] = @1;
    event[@"writePerformed"] = @YES;
    event[@"trigger"] = @"first_powerMode_sample_after_disarmed_powerMode";
    V5WriteEvent(event);

    _aimTestEnabled = NO;
    self.phase = EightBallTrialPhaseAwaitingRelease;
    self.statusText = @"IN SHOT - one write sent; tracking";
    [self notifyState];
}

- (void)observeReleaseWithRecord:(const ProbeRecord &)rec {
    self.releaseSample = rec.sampleNo;
    self.releaseMonoNs = rec.monotonicNs;
    const double raw = rec.guideAimAngle;
    const double normalized = std::isfinite(raw) ? V5NormalizeRad(raw) : NAN;
    NSMutableDictionary *event = V5Event(@"release_observed");
    event[@"trialId"] = @(self.trialId);
    event[@"kind"] = V5KindName(self.selectedKind);
    event[@"triggerSample"] = @(self.triggerSample);
    event[@"releaseSample"] = @(self.releaseSample);
    event[@"monotonicNs"] = @(rec.monotonicNs);
    event[@"wallclockNs"] = @(rec.wallclockNs);
    event[@"samplesFromTrigger"] = @(self.releaseSample - self.triggerSample);
    event[@"aimAtReleaseRawRad"] = std::isfinite(raw) ? (id)@(raw) : (id)@"non-finite";
    event[@"aimAtReleaseNormalizedRad"] = std::isfinite(normalized) ? (id)@(normalized) : (id)@"non-finite";
    event[@"powerAtRelease"] = @(rec.cue.power);
    event[@"readbackMatchesRequested"] = @(self.hasRequestedAngle && std::isfinite(normalized) &&
                                            fabs(V5SignedAngleDelta(self.requestedRad, normalized)) < 1.0e-4);
    if (self.hasRequestedAngle) {
        event[@"requestedAimRad"] = @(self.requestedRad);
        if (std::isfinite(normalized)) {
            event[@"readbackCircularErrorRad"] = @(V5SignedAngleDelta(self.requestedRad, normalized));
        }
    }
    V5WriteEvent(event);
    self.phase = EightBallTrialPhaseAwaitingMotion;
    self.statusText = @"TRACKING - release seen, waiting for launch";
    [self notifyState];
}

- (BOOL)cueBallSpeed:(const ProbeRecord &)rec speed:(double *)speedOut {
    const uint64_t count = rec.sampledBalls < (uint64_t)kProbeMaxBalls
                               ? rec.sampledBalls
                               : (uint64_t)kProbeMaxBalls;
    for (uint64_t i = 0; i < count; i++) {
        const ProbeBall &ball = rec.balls[i];
        if (ball.number != 0.0) continue;
        if (ball.state != 1.0 && ball.state != 2.0) continue;
        const double speed = hypot(ball.velocityX, ball.velocityY);
        if (speed > kV5LaunchSpeedThreshold) {
            if (speedOut) *speedOut = speed;
            return YES;
        }
    }
    return NO;
}

- (BOOL)observeMotionWithRecord:(const ProbeRecord &)rec {
    double speed = 0.0;
    if (![self cueBallSpeed:rec speed:&speed]) return NO;
    const double raw = rec.guideAimAngle;
    const double normalized = std::isfinite(raw) ? V5NormalizeRad(raw) : NAN;
    NSMutableDictionary *event = V5Event(@"motion_observed");
    event[@"trialId"] = @(self.trialId);
    event[@"kind"] = V5KindName(self.selectedKind);
    event[@"triggerSample"] = @(self.triggerSample);
    event[@"releaseSample"] = @(self.releaseSample);
    event[@"launchSample"] = @(rec.sampleNo);
    event[@"monotonicNs"] = @(rec.monotonicNs);
    event[@"wallclockNs"] = @(rec.wallclockNs);
    event[@"releaseToLaunchMs"] = @(((double)(rec.monotonicNs - self.releaseMonoNs)) / 1000000.0);
    event[@"cueLaunchSpeed"] = @(speed);
    event[@"aimAtLaunchRawRad"] = std::isfinite(raw) ? (id)@(raw) : (id)@"non-finite";
    event[@"aimAtLaunchNormalizedRad"] = std::isfinite(normalized) ? (id)@(normalized) : (id)@"non-finite";
    event[@"readbackMatchesRequestedAtLaunch"] = @(self.hasRequestedAngle && std::isfinite(normalized) &&
                                                    fabs(V5SignedAngleDelta(self.requestedRad, normalized)) < 1.0e-4);
    if (self.hasRequestedAngle) {
        event[@"requestedAimRad"] = @(self.requestedRad);
        if (std::isfinite(normalized)) {
            event[@"readbackCircularErrorAtLaunchRad"] = @(V5SignedAngleDelta(self.requestedRad, normalized));
        }
    }
    V5WriteEvent(event);
    self.phase = EightBallTrialPhaseIdle;
    if (self.hasRequestedAngle) {
        self.statusText = @"DONE - shot tracked; see event log";
    } else {
        self.statusText = @"DONE - control tracked";
    }
    [self notifyState];
    return YES;
}

- (void)timeoutWithoutMotionWithRecord:(const ProbeRecord &)rec {
    NSMutableDictionary *event = V5Event(@"trial_ended_no_launch");
    event[@"trialId"] = @(self.trialId);
    event[@"kind"] = V5KindName(self.selectedKind);
    event[@"triggerSample"] = @(self.triggerSample);
    event[@"releaseSample"] = @(self.releaseSample);
    event[@"lastSample"] = @(rec.sampleNo);
    event[@"monotonicNs"] = @(rec.monotonicNs);
    event[@"reason"] = @"no_cue_ball_motion_within_timeout";
    event[@"timeoutNs"] = @(kV5NoLaunchTimeoutNs);
    event[@"aimAtTimeoutRawRad"] = @(rec.guideAimAngle);
    event[@"writePerformed"] = @(self.hasRequestedAngle);
    V5WriteEvent(event);
    self.phase = EightBallTrialPhaseIdle;
    self.statusText = @"ENDED - no launch detected";
    [self notifyState];
}

- (void)processRecord:(ProbeRecord &)rec {
    self.lastSampleNo = rec.sampleNo;
    self.lastMonoNs = rec.monotonicNs;
    const BOOL powerActive = rec.cue.powerMode != 0.0;
    const BOOL risingEdge = powerActive && !self.previousPowerActive;
    self.previousPowerActive = powerActive;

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
            rec.monotonicNs - self.releaseMonoNs > kV5NoLaunchTimeoutNs) {
            [self timeoutWithoutMotionWithRecord:rec];
        }
    }
}

@end

// ---------------------------------------------------------------------------
// Overlay UI. Only the floating badge and visible panel take part in hit
// testing; every other point falls through to the game.
// ---------------------------------------------------------------------------

static UIColor *V5Color(uint32_t rgb, CGFloat alpha) {
    return [UIColor colorWithRed:(CGFloat)((rgb >> 16) & 0xff) / 255.0
                           green:(CGFloat)((rgb >> 8) & 0xff) / 255.0
                            blue:(CGFloat)(rgb & 0xff) / 255.0
                           alpha:alpha];
}

@interface EightBallV5OverlayWindow : UIWindow
@end

@implementation EightBallV5OverlayWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return hit == self ? nil : hit;
}
@end

@interface EightBallV5PassthroughView : UIView
@end

@implementation EightBallV5PassthroughView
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

@interface EightBallV5PanelController : UIViewController
- (instancetype)initWithExperiment:(EightBallV5Experiment *)experiment;
@end

@interface EightBallV5PanelController ()
@property (nonatomic, strong) EightBallV5Experiment *experiment;
@property (nonatomic, strong) UIButton *iconButton;
@property (nonatomic, strong) UIView *panelView;
@property (nonatomic, strong) UISwitch *masterSwitch;
@property (nonatomic, strong) UISwitch *aimSwitch;
@property (nonatomic, strong) UISegmentedControl *targetControl;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, assign) BOOL panelOpen;
@property (nonatomic, assign) BOOL draggingIcon;
@property (nonatomic, assign) CGPoint panStartCenter;
@property (nonatomic, assign) CGFloat iconNormX;
@property (nonatomic, assign) CGFloat iconNormY;
@end

@implementation EightBallV5PanelController

- (instancetype)initWithExperiment:(EightBallV5Experiment *)experiment {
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
    self.view = [[EightBallV5PassthroughView alloc] initWithFrame:UIScreen.mainScreen.bounds];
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

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    __weak typeof(self) weakSelf = self;
    self.experiment.stateChanged = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf) [strongSelf refreshUI];
    };

    UIButton *icon = [UIButton buttonWithType:UIButtonTypeCustom];
    icon.frame = CGRectMake(0, 0, kV5IconSize, kV5IconSize);
    icon.layer.cornerRadius = kV5IconSize / 2.0;
    icon.backgroundColor = V5Color(0x112331, 0.97);
    icon.layer.borderWidth = 1.5;
    icon.layer.borderColor = V5Color(0x39d6cb, 0.9).CGColor;
    icon.layer.shadowColor = UIColor.blackColor.CGColor;
    icon.layer.shadowOpacity = 0.35f;
    icon.layer.shadowRadius = 5.0;
    icon.layer.shadowOffset = CGSizeMake(0, 2);
    [icon setTitle:@"8" forState:UIControlStateNormal];
    [icon setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    icon.titleLabel.font = [UIFont systemFontOfSize:22 weight:UIFontWeightHeavy];
    icon.accessibilityLabel = @"Open 8BP Control";
    icon.accessibilityIdentifier = @"v5.icon";
    [icon addTarget:self action:@selector(iconTapped:) forControlEvents:UIControlEventTouchUpInside];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(iconPanned:)];
    pan.maximumNumberOfTouches = 1;
    [icon addGestureRecognizer:pan];
    self.iconButton = icon;
    [self.view addSubview:icon];

    UIColor *accent = V5Color(0x39d6cb, 1.0);
    UIColor *primaryText = V5Color(0xf2f6fa, 1.0);
    UIColor *secondaryText = V5Color(0x94a7b5, 1.0);

    UIView *panel = [[UIView alloc] init];
    panel.translatesAutoresizingMaskIntoConstraints = NO;
    panel.backgroundColor = V5Color(0x0c131c, 0.975);
    panel.layer.cornerRadius = 18.0;
    panel.layer.borderWidth = 1.0;
    panel.layer.borderColor = V5Color(0x39d6cb, 0.28).CGColor;
    panel.layer.shadowColor = UIColor.blackColor.CGColor;
    panel.layer.shadowOpacity = 0.45f;
    panel.layer.shadowRadius = 18.0;
    panel.layer.shadowOffset = CGSizeMake(0, 6);
    panel.accessibilityIdentifier = @"v5.panel";
    panel.hidden = YES;
    self.panelView = panel;
    [self.view addSubview:panel];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentFill;
    stack.spacing = 10.0;
    [panel addSubview:stack];

    UIFont *headerFont = [UIFont systemFontOfSize:15 weight:UIFontWeightHeavy];
    UIFont *versionFont = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium];
    UIFont *rowFont = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    UIFont *sectionFont = [UIFont systemFontOfSize:10.5 weight:UIFontWeightBold];
    UIFont *smallFont = [UIFont systemFontOfSize:10.5 weight:UIFontWeightRegular];

    UIStackView *headerRow = [[UIStackView alloc] init];
    headerRow.axis = UILayoutConstraintAxisHorizontal;
    headerRow.alignment = UIStackViewAlignmentCenter;
    headerRow.spacing = 8.0;
    UILabel *title = [self labelWithText:@"8BP CONTROL" font:headerFont color:primaryText];
    [title setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UILabel *version = [self labelWithText:@"v0.5" font:versionFont color:accent];
    [version setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.translatesAutoresizingMaskIntoConstraints = NO;
    [close setTitle:@"Close" forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    [close setTitleColor:accent forState:UIControlStateNormal];
    close.accessibilityIdentifier = @"v5.close";
    [close addTarget:self action:@selector(closeTapped:) forControlEvents:UIControlEventTouchUpInside];
    [close.widthAnchor constraintEqualToConstant:52.0].active = YES;
    [close.heightAnchor constraintEqualToConstant:32.0].active = YES;
    [headerRow addArrangedSubview:title];
    [headerRow addArrangedSubview:version];
    [headerRow addArrangedSubview:close];
    [stack addArrangedSubview:headerRow];

    UIView *divider = [[UIView alloc] init];
    divider.translatesAutoresizingMaskIntoConstraints = NO;
    divider.backgroundColor = V5Color(0x94a7b5, 0.16);
    [divider.heightAnchor constraintEqualToConstant:1.0].active = YES;
    [stack addArrangedSubview:divider];

    UIStackView *masterRow = [[UIStackView alloc] init];
    masterRow.axis = UILayoutConstraintAxisHorizontal;
    masterRow.alignment = UIStackViewAlignmentCenter;
    UILabel *masterLabel = [self labelWithText:@"Master Enable" font:rowFont color:primaryText];
    [masterLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UISwitch *master = [[UISwitch alloc] init];
    master.onTintColor = accent;
    master.accessibilityLabel = @"Master Enable";
    master.accessibilityIdentifier = @"v5.master";
    [master addTarget:self action:@selector(masterChanged:) forControlEvents:UIControlEventValueChanged];
    self.masterSwitch = master;
    [masterRow addArrangedSubview:masterLabel];
    [masterRow addArrangedSubview:master];
    [stack addArrangedSubview:masterRow];

    UILabel *section = [self labelWithText:@"AIM WRITE TEST" font:sectionFont color:accent];
    [stack addArrangedSubview:section];

    UIStackView *aimRow = [[UIStackView alloc] init];
    aimRow.axis = UILayoutConstraintAxisHorizontal;
    aimRow.alignment = UIStackViewAlignmentCenter;
    UILabel *aimLabel = [self labelWithText:@"Arm next player shot" font:rowFont color:primaryText];
    [aimLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UISwitch *aim = [[UISwitch alloc] init];
    aim.onTintColor = accent;
    aim.accessibilityLabel = @"Arm next player shot";
    aim.accessibilityIdentifier = @"v5.arm";
    [aim addTarget:self action:@selector(armChanged:) forControlEvents:UIControlEventValueChanged];
    self.aimSwitch = aim;
    [aimRow addArrangedSubview:aimLabel];
    [aimRow addArrangedSubview:aim];
    [stack addArrangedSubview:aimRow];

    UILabel *targetCaption = [self labelWithText:@"TARGET OFFSET (relative to locked aim)"
                                           font:sectionFont
                                          color:secondaryText];
    [stack addArrangedSubview:targetCaption];

    UISegmentedControl *targets = [[UISegmentedControl alloc] initWithItems:@[@"Control", @"-45\u00b0", @"+45\u00b0"]];
    targets.translatesAutoresizingMaskIntoConstraints = NO;
    targets.selectedSegmentIndex = 0;
    targets.accessibilityLabel = @"Aim target offset";
    targets.accessibilityIdentifier = @"v5.target";
    if (@available(iOS 13.0, *)) {
        targets.selectedSegmentTintColor = V5Color(0x1b6470, 1.0);
        targets.backgroundColor = V5Color(0x111c28, 1.0);
        [targets setTitleTextAttributes:@{NSForegroundColorAttributeName: primaryText,
                                          NSFontAttributeName: [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold]}
                               forState:UIControlStateNormal];
        [targets setTitleTextAttributes:@{NSForegroundColorAttributeName: UIColor.whiteColor,
                                          NSFontAttributeName: [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold]}
                               forState:UIControlStateSelected];
    }
    [targets addTarget:self action:@selector(targetChanged:) forControlEvents:UIControlEventValueChanged];
    [targets.heightAnchor constraintEqualToConstant:32.0].active = YES;
    self.targetControl = targets;
    [stack addArrangedSubview:targets];

    UILabel *hint = [self labelWithText:@"One store to guideAimAngle at the first frame of a power pull. Only mode 7, on the local player's turn. Control performs no write."
                                   font:smallFont
                                  color:secondaryText];
    hint.numberOfLines = 0;
    hint.lineBreakMode = NSLineBreakByWordWrapping;
    [stack addArrangedSubview:hint];

    UIView *statusBox = [[UIView alloc] init];
    statusBox.translatesAutoresizingMaskIntoConstraints = NO;
    statusBox.backgroundColor = V5Color(0x111c28, 1.0);
    statusBox.layer.cornerRadius = 8.0;
    [stack addArrangedSubview:statusBox];
    UILabel *status = [self labelWithText:@"OFF - all writes disabled"
                                     font:[UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium]
                                    color:accent];
    status.numberOfLines = 0;
    status.lineBreakMode = NSLineBreakByWordWrapping;
    status.accessibilityIdentifier = @"v5.status";
    self.statusLabel = status;
    [statusBox addSubview:status];
    [NSLayoutConstraint activateConstraints:@[
        [status.leadingAnchor constraintEqualToAnchor:statusBox.leadingAnchor constant:10.0],
        [status.trailingAnchor constraintEqualToAnchor:statusBox.trailingAnchor constant:-10.0],
        [status.topAnchor constraintEqualToAnchor:statusBox.topAnchor constant:8.0],
        [status.bottomAnchor constraintEqualToAnchor:statusBox.bottomAnchor constant:-8.0],
    ]];

    NSLayoutConstraint *preferredWidth = [panel.widthAnchor constraintEqualToConstant:320.0];
    preferredWidth.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        preferredWidth,
        [panel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [panel.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [panel.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor constant:16.0],
        [panel.trailingAnchor constraintLessThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-16.0],
        [stack.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:16.0],
        [stack.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-16.0],
        [stack.topAnchor constraintEqualToAnchor:panel.topAnchor constant:14.0],
        [stack.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-14.0],
    ]];
    [self refreshUI];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (!self.draggingIcon) [self placeIconAtNormalizedPosition];
}

- (void)refreshUI {
    if (!self.masterSwitch || !self.statusLabel) return;
    EightBallV5Experiment *experiment = self.experiment;
    self.masterSwitch.on = experiment.masterEnabled;
    self.aimSwitch.on = experiment.aimTestEnabled;
    switch (experiment.selectedKind) {
        case EightBallAimTrialKindMinus45: self.targetControl.selectedSegmentIndex = 1; break;
        case EightBallAimTrialKindPlus45: self.targetControl.selectedSegmentIndex = 2; break;
        default: self.targetControl.selectedSegmentIndex = 0; break;
    }
    const BOOL idle = experiment.phase == EightBallTrialPhaseIdle;
    self.aimSwitch.enabled = experiment.masterEnabled && (idle || experiment.aimTestEnabled);
    self.targetControl.enabled = experiment.masterEnabled && idle;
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

- (void)targetChanged:(UISegmentedControl *)sender {
    EightBallAimTrialKind kind = EightBallAimTrialKindControl;
    if (sender.selectedSegmentIndex == 1) kind = EightBallAimTrialKindMinus45;
    if (sender.selectedSegmentIndex == 2) kind = EightBallAimTrialKindPlus45;
    [self.experiment selectKind:kind];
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
    const CGFloat half = kV5IconSize / 2.0;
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
    const CGFloat half = kV5IconSize / 2.0;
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
        const CGFloat half = kV5IconSize / 2.0;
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

static void V5TryInstallOverlay(void) {
    if (gV5OverlayWindow || !gV5Experiment) return;
    UIWindowScene *scene = nil;
    for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes) {
        if (![candidate isKindOfClass:[UIWindowScene class]]) continue;
        if (candidate.activationState == UISceneActivationStateForegroundActive) {
            scene = (UIWindowScene *)candidate;
            break;
        }
    }
    if (!scene) {
        gV5InstallAttempts++;
        if (gV5InstallAttempts <= 200) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ V5TryInstallOverlay(); });
        } else {
            NSLog(@"[8bp-v5] overlay install timed out waiting for an active window scene");
        }
        return;
    }
    EightBallV5OverlayWindow *window = [[EightBallV5OverlayWindow alloc] initWithWindowScene:scene];
    window.frame = scene.coordinateSpace.bounds;
    window.windowLevel = UIWindowLevelAlert - 1.0;
    window.backgroundColor = UIColor.clearColor;
    window.opaque = NO;
    if (@available(iOS 13.0, *)) window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    EightBallV5PanelController *controller = [[EightBallV5PanelController alloc] initWithExperiment:gV5Experiment];
    window.rootViewController = controller;
    window.hidden = NO;
    gV5OverlayWindow = window;
    gV5PanelController = controller;
    NSMutableDictionary *event = V5Event(@"overlay_installed");
    event[@"widthPoints"] = @((double)scene.coordinateSpace.bounds.size.width);
    event[@"heightPoints"] = @((double)scene.coordinateSpace.bounds.size.height);
    event[@"windowLevel"] = @((double)window.windowLevel);
    V5WriteEvent(event);
}

// ---------------------------------------------------------------------------
// Probe-facing C entry points. All are called on the main thread.
// ---------------------------------------------------------------------------

void EightBallV5Configure(NSString *directory, NSString *stamp, uint64_t sessionId) {
    if (gV5EventFd >= 0) {
        close(gV5EventFd);
        gV5EventFd = -1;
    }
    gV5Directory = [directory copy];
    gV5SessionId = sessionId;
    gV5EventFileName = [NSString stringWithFormat:@"8bp_v5_events_%@.jsonl", stamp ?: @"unknown"];
    gV5EventPath = [gV5Directory stringByAppendingPathComponent:gV5EventFileName];
    gV5EventFd = open(gV5EventPath.fileSystemRepresentation,
                      O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0644);
    if (gV5EventFd < 0) {
        NSLog(@"[8bp-v5] event log open failed %@: %s", gV5EventPath, std::strerror(errno));
    }
    if (!gV5Experiment) gV5Experiment = [[EightBallV5Experiment alloc] init];
    gV5EventSeq = 0;
    [gV5Experiment logSessionConfiguration];
}

NSString *EightBallV5EventFileName(void) {
    return gV5EventFileName ?: @"";
}

void EightBallV5InstallOverlay(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        V5TryInstallOverlay();
    });
}

void EightBallV5ProcessRecord(ProbeRecord &rec) {
    EightBallV5Experiment *experiment = gV5Experiment;
    if (experiment) [experiment processRecord:rec];
}
