// v6 configurable aim control for 8BP 56.36.1.
//
// This is the only translation unit allowed to write game memory. The sole
// target is VisualGuide+0x28 (guideAimAngle), only after the user arms a shot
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

static const double kV6Pi = 3.14159265358979323846264338327950288;
static const double kV6MinOffsetDegrees = -180.0;
static const double kV6MaxOffsetDegrees = 180.0;
static const double kV6OffsetStepDegrees = 1.0;
static const double kV6LaunchSpeedThreshold = 0.5;
static const uint64_t kV6NoLaunchTimeoutNs = 1500ULL * 1000ULL * 1000ULL;
static const CGFloat kV6IconSize = 48.0;

typedef NS_ENUM(NSInteger, EightBallTrialPhase) {
    EightBallTrialPhaseIdle = 0,
    EightBallTrialPhaseArmed = 1,
    EightBallTrialPhaseAwaitingRelease = 2,
    EightBallTrialPhaseAwaitingMotion = 3,
};

static double V6NormalizeRad(double angle) {
    const double twoPi = 2.0 * kV6Pi;
    double wrapped = fmod(angle, twoPi);
    if (wrapped < 0.0) wrapped += twoPi;
    if (wrapped >= twoPi) wrapped -= twoPi;
    return wrapped;
}

// Mode 7 was observed in earlier full matches; mode 5 was the online play mode
// in the v5.0.1 authority session. Both are accepted. Menus (-1), other states
// and practice variants that report another value remain denied until tested.
static bool V6IsAcceptedPlayMode(double gameMode) {
    return gameMode == 5.0 || gameMode == 7.0;
}

static double V6SignedAngleDelta(double from, double to) {
    return atan2(sin(to - from), cos(to - from));
}

static double V6ClampedRoundedOffset(double degrees) {
    if (!std::isfinite(degrees)) return 0.0;
    double rounded = round(degrees / kV6OffsetStepDegrees) * kV6OffsetStepDegrees;
    if (rounded < kV6MinOffsetDegrees) rounded = kV6MinOffsetDegrees;
    if (rounded > kV6MaxOffsetDegrees) rounded = kV6MaxOffsetDegrees;
    return rounded;
}

static double V6OffsetDegreesToRadians(double degrees) {
    return degrees * kV6Pi / 180.0;
}

// ---------------------------------------------------------------------------
// Append-only JSONL evidence log. Main thread only.
// ---------------------------------------------------------------------------

static int gV6EventFd = -1;
static uint64_t gV6EventSeq = 0;
static uint64_t gV6SessionId = 0;
static NSString *gV6Directory = nil;
static NSString *gV6EventFileName = nil;
static NSString *gV6EventPath = nil;

// Same userspace-pointer sanity gate as the sampler in Probe.mm. The helper
// there is translation-unit local, so the experiment carries its own copy.
static inline bool V6IsPlausibleDataPointer(uintptr_t value) {
    return value >= 0x100000000ULL && value < 0x0001000000000000ULL && (value & 7u) == 0;
}

static void V6WriteEvent(NSDictionary *event) {
    if (gV6EventFd < 0) return;
    NSError *error = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:event options:0 error:&error];
    if (!json) {
        NSLog(@"[8bp-v6] event encode failed: %@", error);
        return;
    }
    NSMutableData *line = [NSMutableData dataWithData:json];
    const uint8_t newline = '\n';
    [line appendBytes:&newline length:1];
    const uint8_t *bytes = (const uint8_t *)line.bytes;
    size_t remaining = (size_t)line.length;
    while (remaining > 0) {
        ssize_t written = write(gV6EventFd, bytes, remaining);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) {
            NSLog(@"[8bp-v6] event write failed: %s", std::strerror(errno));
            return;
        }
        bytes += written;
        remaining -= (size_t)written;
    }
    fsync(gV6EventFd);
}

static NSMutableDictionary *V6Event(NSString *name) {
    gV6EventSeq++;
    return [@{@"seq": @(gV6EventSeq),
              @"event": name,
              @"product": @"EightBallDynamicProbe-v6",
              @"sessionIdHex": [NSString stringWithFormat:@"%016llx", (unsigned long long)gV6SessionId]}
            mutableCopy];
}

// ---------------------------------------------------------------------------
// Trial state machine. Main thread only, driven by the same 60 Hz timer that
// snapshots the read-only trace.
// ---------------------------------------------------------------------------

@class EightBallV6Experiment;
@class EightBallV6PanelController;

static EightBallV6Experiment *gV6Experiment = nil;
static EightBallV6PanelController *gV6PanelController = nil;
static UIWindow *gV6OverlayWindow = nil;
static int gV6InstallAttempts = 0;

@interface EightBallV6Experiment : NSObject
@property (nonatomic, assign) BOOL masterEnabled;
@property (nonatomic, assign) BOOL aimTestEnabled;
@property (nonatomic, assign) double offsetDegrees;
@property (nonatomic, assign) BOOL dryRun;
@property (nonatomic, assign) EightBallTrialPhase phase;
@property (nonatomic, copy) NSString *statusText;
@property (nonatomic, copy) void (^stateChanged)(void);
- (void)selectOffsetDegrees:(double)degrees;
- (void)setDryRun:(BOOL)dryRun;
- (void)processRecord:(ProbeRecord &)rec;
@end

@interface EightBallV6Experiment ()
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

@implementation EightBallV6Experiment

- (instancetype)init {
    self = [super init];
    if (self) {
        _masterEnabled = NO;
        _aimTestEnabled = NO;
        _offsetDegrees = 0.0;
        _dryRun = NO;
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
    NSMutableDictionary *event = V6Event(@"session_configured");
    event[@"probeVersion"] = @"6.0.0";
    event[@"eventSchema"] = @2;
    event[@"traceMagic"] = @"8BPTRC04";
    event[@"traceFormatVersion"] = @(kProbeFormatVersion);
    event[@"traceRecordBytes"] = @(sizeof(ProbeRecord));
    event[@"mode"] = @"aim_control_configurable_offset";
    event[@"targetField"] = @"VisualGuide.guideAimAngle";
    event[@"targetFieldOffset"] = @"0x28";
    event[@"allowedGameModes"] = @[@5, @7];
    event[@"requiresLocalPlayerAndTurnEntry"] = @YES;
    event[@"requiresPowerModeRisingEdge"] = @YES;
    event[@"maxWritesPerTrial"] = @1;
    event[@"maxWritesPerArm"] = @1;
    event[@"maxWritesPerShot"] = @1;
    event[@"minOffsetDeg"] = @(kV6MinOffsetDegrees);
    event[@"maxOffsetDeg"] = @(kV6MaxOffsetDegrees);
    event[@"offsetStepDeg"] = @(kV6OffsetStepDegrees);
    event[@"defaultOffsetDeg"] = @0;
    event[@"noLaunchTimeoutNs"] = @(kV6NoLaunchTimeoutNs);
    event[@"launchSpeedThreshold"] = @(kV6LaunchSpeedThreshold);
    event[@"defaultMasterEnabled"] = @NO;
    event[@"defaultAimTestEnabled"] = @NO;
    event[@"defaultDryRun"] = @NO;
    event[@"directory"] = gV6Directory ?: @"";
    V6WriteEvent(event);
}

- (NSString *)currentKindName {
    return self.dryRun ? @"control" : @"write_offset";
}

- (NSString *)readyStatus {
    if (!_masterEnabled) return @"OFF - all writes disabled";
    if (self.dryRun) return @"READY - CONTROL (no write); arm next shot";
    return [NSString stringWithFormat:@"READY - offset %+d deg; arm next shot", (int)llround(self.offsetDegrees)];
}

- (NSString *)statusForArmedShot {
    if (self.dryRun) return @"ARMED - next shot: CONTROL (no write)";
    return [NSString stringWithFormat:@"ARMED - next shot: aim %+d deg", (int)llround(self.offsetDegrees)];
}

- (void)setMasterEnabled:(BOOL)enabled {
    if (_masterEnabled == enabled) return;
    _masterEnabled = enabled;
    NSMutableDictionary *change = V6Event(@"master_changed");
    change[@"enabled"] = @(enabled);
    change[@"sampleNo"] = @(self.lastSampleNo);
    change[@"monotonicNs"] = @(self.lastMonoNs);
    V6WriteEvent(change);

    if (!enabled) {
        const BOOL wasArmed = (self.phase == EightBallTrialPhaseArmed);
        _aimTestEnabled = NO;
        if (wasArmed) {
            NSMutableDictionary *cancel = V6Event(@"trial_cancelled");
            cancel[@"trialId"] = @(self.trialId);
            cancel[@"kind"] = [self currentKindName];
            cancel[@"offsetDeg"] = @(self.dryRun ? 0.0 : self.offsetDegrees);
            cancel[@"stage"] = @"armed";
            cancel[@"reason"] = @"master_disabled";
            cancel[@"sampleNo"] = @(self.lastSampleNo);
            cancel[@"monotonicNs"] = @(self.lastMonoNs);
            cancel[@"writePerformed"] = @NO;
            V6WriteEvent(cancel);
            self.phase = EightBallTrialPhaseIdle;
            self.statusText = @"CANCELLED - master off, no write";
        } else if (self.phase == EightBallTrialPhaseIdle) {
            self.statusText = @"OFF - all writes disabled";
        }
    } else if (self.phase == EightBallTrialPhaseIdle) {
        self.statusText = @"READY - master on, not armed";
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
        self.statusText = [self statusForArmedShot];
        NSMutableDictionary *armed = V6Event(@"trial_armed");
        armed[@"trialId"] = @(self.trialId);
        armed[@"kind"] = [self currentKindName];
        armed[@"offsetDeg"] = @(self.dryRun ? 0.0 : self.offsetDegrees);
        armed[@"selectedOffsetDeg"] = @(self.offsetDegrees);
        armed[@"offsetRad"] = @(V6OffsetDegreesToRadians(self.dryRun ? 0.0 : self.offsetDegrees));
        armed[@"writeIntent"] = @(!self.dryRun);
        armed[@"sampleNo"] = @(self.lastSampleNo);
        armed[@"monotonicNs"] = @(self.lastMonoNs);
        V6WriteEvent(armed);
        [self notifyState];
        return;
    }

    if (self.phase == EightBallTrialPhaseArmed) {
        _aimTestEnabled = NO;
        self.phase = EightBallTrialPhaseIdle;
        self.statusText = @"CANCELLED - no write sent";
        NSMutableDictionary *cancel = V6Event(@"trial_cancelled");
        cancel[@"trialId"] = @(self.trialId);
        cancel[@"kind"] = [self currentKindName];
        cancel[@"offsetDeg"] = @(self.dryRun ? 0.0 : self.offsetDegrees);
        cancel[@"stage"] = @"armed";
        cancel[@"reason"] = @"feature_disabled";
        cancel[@"sampleNo"] = @(self.lastSampleNo);
        cancel[@"monotonicNs"] = @(self.lastMonoNs);
        cancel[@"writePerformed"] = @NO;
        V6WriteEvent(cancel);
        [self notifyState];
    } else if (self.phase == EightBallTrialPhaseIdle) {
        _aimTestEnabled = NO;
        [self notifyState];
    }
}

- (void)selectOffsetDegrees:(double)degrees {
    if (self.phase != EightBallTrialPhaseIdle) {
        [self notifyState];
        return;
    }
    const double rounded = V6ClampedRoundedOffset(degrees);
    if (_offsetDegrees == rounded) return;
    _offsetDegrees = rounded;
    self.statusText = [self readyStatus];
    NSMutableDictionary *selection = V6Event(@"offset_selected");
    selection[@"offsetDeg"] = @(rounded);
    selection[@"offsetRad"] = @(V6OffsetDegreesToRadians(rounded));
    selection[@"sampleNo"] = @(self.lastSampleNo);
    selection[@"monotonicNs"] = @(self.lastMonoNs);
    V6WriteEvent(selection);
    [self notifyState];
}

- (void)setDryRun:(BOOL)dryRun {
    if (self.phase != EightBallTrialPhaseIdle) {
        [self notifyState];
        return;
    }
    if (_dryRun == dryRun) return;
    _dryRun = dryRun;
    self.statusText = [self readyStatus];
    NSMutableDictionary *change = V6Event(@"mode_selected");
    change[@"kind"] = [self currentKindName];
    change[@"dryRun"] = @(dryRun);
    change[@"sampleNo"] = @(self.lastSampleNo);
    change[@"monotonicNs"] = @(self.lastMonoNs);
    V6WriteEvent(change);
    [self notifyState];
}

- (BOOL)isEligibleForWrite:(const ProbeRecord &)rec {
    if (!V6IsAcceptedPlayMode(rec.game.gameMode)) return NO;
    if (rec.playerAddress == 0 || rec.lastPlayerAddress != rec.playerAddress) return NO;
    if (rec.game.hasEnteredPlayerTurn == 0.0) return NO;
    if (!V6IsPlausibleDataPointer(rec.cueAddress) || !V6IsPlausibleDataPointer(rec.guideAddress)) return NO;
    return YES;
}

- (void)abortInvalidAngle:(double)raw {
    _aimTestEnabled = NO;
    self.phase = EightBallTrialPhaseIdle;
    self.statusText = @"ABORTED - aim value not finite";
    NSMutableDictionary *event = V6Event(@"trial_aborted");
    event[@"trialId"] = @(self.trialId);
    event[@"kind"] = [self currentKindName];
    event[@"offsetDeg"] = @(self.dryRun ? 0.0 : self.offsetDegrees);
    event[@"reason"] = @"non_finite_aim";
    event[@"observedRawRad"] = @"non-finite";
    event[@"sampleNo"] = @(self.lastSampleNo);
    event[@"monotonicNs"] = @(self.lastMonoNs);
    event[@"writePerformed"] = @NO;
    V6WriteEvent(event);
    [self notifyState];
}

- (void)triggerTrialWithRecord:(ProbeRecord &)rec {
    const double raw = rec.guideAimAngle;
    if (!std::isfinite(raw)) {
        [self abortInvalidAngle:raw];
        return;
    }
    const double normalized = V6NormalizeRad(raw);
    const BOOL willWrite = !self.dryRun;
    const double delta = V6OffsetDegreesToRadians(self.offsetDegrees);
    const double requested = V6NormalizeRad(raw + delta);
    self.originalRawRad = raw;
    self.originalNormalizedRad = normalized;
    self.requestedRad = requested;
    self.hasRequestedAngle = willWrite;
    self.triggerSample = rec.sampleNo;
    self.triggerMonoNs = rec.monotonicNs;
    self.releaseSample = 0;
    self.releaseMonoNs = 0;

    if (!willWrite) {
        NSMutableDictionary *event = V6Event(@"trial_triggered_control");
        event[@"trialId"] = @(self.trialId);
        event[@"kind"] = @"control";
        event[@"offsetDeg"] = @0;
        event[@"selectedOffsetDeg"] = @(self.offsetDegrees);
        event[@"sampleNo"] = @(rec.sampleNo);
        event[@"monotonicNs"] = @(rec.monotonicNs);
        event[@"wallclockNs"] = @(rec.wallclockNs);
        event[@"baselineAimRawRad"] = @(raw);
        event[@"baselineAimNormalizedRad"] = @(normalized);
        event[@"gmAddress"] = [NSString stringWithFormat:@"0x%llx", (unsigned long long)rec.gmAddress];
        event[@"cueAddress"] = [NSString stringWithFormat:@"0x%llx", (unsigned long long)rec.cueAddress];
        event[@"guideAddress"] = [NSString stringWithFormat:@"0x%llx", (unsigned long long)rec.guideAddress];
        event[@"writePerformed"] = @NO;
        event[@"observedGameMode"] = @(rec.game.gameMode);
        event[@"trigger"] = @"first_powerMode_sample_after_disarmed_powerMode";
        V6WriteEvent(event);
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

    NSMutableDictionary *event = V6Event(@"trial_triggered_write");
    event[@"trialId"] = @(self.trialId);
    event[@"kind"] = @"write_offset";
    event[@"offsetDeg"] = @(self.offsetDegrees);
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
    event[@"observedGameMode"] = @(rec.game.gameMode);
    event[@"triggerLocalPlayerMatched"] = @(rec.playerAddress != 0 && rec.lastPlayerAddress == rec.playerAddress);
    event[@"triggerEnteredPlayerTurn"] = @(rec.game.hasEnteredPlayerTurn != 0.0);
    event[@"triggerPowerModeActive"] = @(rec.cue.powerMode != 0.0);
    event[@"trigger"] = @"first_powerMode_sample_after_disarmed_powerMode";
    V6WriteEvent(event);

    _aimTestEnabled = NO;
    self.phase = EightBallTrialPhaseAwaitingRelease;
    self.statusText = @"IN SHOT - one write sent; tracking";
    [self notifyState];
}

- (void)observeReleaseWithRecord:(const ProbeRecord &)rec {
    self.releaseSample = rec.sampleNo;
    self.releaseMonoNs = rec.monotonicNs;
    const double raw = rec.guideAimAngle;
    const double normalized = std::isfinite(raw) ? V6NormalizeRad(raw) : NAN;
    NSMutableDictionary *event = V6Event(@"release_observed");
    event[@"trialId"] = @(self.trialId);
    event[@"kind"] = [self currentKindName];
    event[@"offsetDeg"] = @(self.hasRequestedAngle ? self.offsetDegrees : 0.0);
    event[@"triggerSample"] = @(self.triggerSample);
    event[@"releaseSample"] = @(self.releaseSample);
    event[@"monotonicNs"] = @(rec.monotonicNs);
    event[@"wallclockNs"] = @(rec.wallclockNs);
    event[@"samplesFromTrigger"] = @(self.releaseSample - self.triggerSample);
    event[@"aimAtReleaseRawRad"] = std::isfinite(raw) ? (id)@(raw) : (id)@"non-finite";
    event[@"aimAtReleaseNormalizedRad"] = std::isfinite(normalized) ? (id)@(normalized) : (id)@"non-finite";
    event[@"powerAtRelease"] = @(rec.cue.power);
    event[@"writePerformed"] = @(self.hasRequestedAngle);
    event[@"readbackMatchesRequested"] = @(self.hasRequestedAngle && std::isfinite(normalized) &&
                                            fabs(V6SignedAngleDelta(self.requestedRad, normalized)) < 1.0e-4);
    if (self.hasRequestedAngle) {
        event[@"requestedAimRad"] = @(self.requestedRad);
        if (std::isfinite(normalized)) {
            event[@"readbackCircularErrorRad"] = @(V6SignedAngleDelta(self.requestedRad, normalized));
        }
    }
    V6WriteEvent(event);
    self.phase = EightBallTrialPhaseAwaitingMotion;
    self.statusText = @"TRACKING - release seen, waiting for launch";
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
        if (speed > kV6LaunchSpeedThreshold) {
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
    const double normalized = std::isfinite(raw) ? V6NormalizeRad(raw) : NAN;
    const double headingRad = atan2(velocityY, velocityX);
    const double headingNormalized = V6NormalizeRad(headingRad);
    const double launchErrorRad = self.hasRequestedAngle
                                      ? V6SignedAngleDelta(self.requestedRad, headingNormalized)
                                      : NAN;
    const BOOL heldAtLaunch = self.hasRequestedAngle && std::isfinite(normalized) &&
                              fabs(V6SignedAngleDelta(self.requestedRad, normalized)) < 1.0e-4;
    NSMutableDictionary *event = V6Event(@"motion_observed");
    event[@"trialId"] = @(self.trialId);
    event[@"kind"] = [self currentKindName];
    event[@"offsetDeg"] = @(self.hasRequestedAngle ? self.offsetDegrees : 0.0);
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
    event[@"aimAtLaunchRawRad"] = std::isfinite(raw) ? (id)@(raw) : (id)@"non-finite";
    event[@"aimAtLaunchNormalizedRad"] = std::isfinite(normalized) ? (id)@(normalized) : (id)@"non-finite";
    event[@"readbackMatchesRequestedAtLaunch"] = @(heldAtLaunch);
    event[@"writePerformed"] = @(self.hasRequestedAngle);
    if (self.hasRequestedAngle) {
        event[@"requestedAimRad"] = @(self.requestedRad);
        event[@"baselineAimNormalizedRad"] = @(self.originalNormalizedRad);
        event[@"launchVsRequestedErrorDeg"] = @(launchErrorRad * 180.0 / kV6Pi);
        event[@"launchVsBaselineErrorDeg"] = @(V6SignedAngleDelta(self.originalNormalizedRad, headingNormalized) * 180.0 / kV6Pi);
        if (std::isfinite(normalized)) {
            event[@"readbackCircularErrorAtLaunchRad"] = @(V6SignedAngleDelta(self.requestedRad, normalized));
        }
    }
    V6WriteEvent(event);
    self.phase = EightBallTrialPhaseIdle;
    if (self.hasRequestedAngle && std::isfinite(launchErrorRad)) {
        if (!heldAtLaunch) {
            self.statusText = [NSString stringWithFormat:@"DONE - readback NOT held; launch error %+.3f deg",
                               launchErrorRad * 180.0 / kV6Pi];
        } else {
            self.statusText = [NSString stringWithFormat:@"DONE - launch error %+.3f deg from requested",
                               launchErrorRad * 180.0 / kV6Pi];
        }
    } else if (self.hasRequestedAngle) {
        self.statusText = @"DONE - shot tracked; see event log";
    } else {
        self.statusText = @"DONE - control tracked";
    }
    [self notifyState];
    return YES;
}

- (void)timeoutWithoutMotionWithRecord:(const ProbeRecord &)rec {
    NSMutableDictionary *event = V6Event(@"trial_ended_no_launch");
    event[@"trialId"] = @(self.trialId);
    event[@"kind"] = [self currentKindName];
    event[@"offsetDeg"] = @(self.hasRequestedAngle ? self.offsetDegrees : 0.0);
    event[@"triggerSample"] = @(self.triggerSample);
    event[@"releaseSample"] = @(self.releaseSample);
    event[@"lastSample"] = @(rec.sampleNo);
    event[@"monotonicNs"] = @(rec.monotonicNs);
    event[@"reason"] = @"no_cue_ball_motion_within_timeout";
    event[@"timeoutNs"] = @(kV6NoLaunchTimeoutNs);
    event[@"aimAtTimeoutRawRad"] = @(rec.guideAimAngle);
    event[@"writePerformed"] = @(self.hasRequestedAngle);
    V6WriteEvent(event);
    self.phase = EightBallTrialPhaseIdle;
    self.statusText = self.hasRequestedAngle ? @"ENDED - no launch; write had been sent"
                                             : @"ENDED - control no launch; no write was sent";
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
            rec.monotonicNs - self.releaseMonoNs > kV6NoLaunchTimeoutNs) {
            [self timeoutWithoutMotionWithRecord:rec];
        }
    }
}

@end

// ---------------------------------------------------------------------------
// Overlay UI. Only the floating badge and visible panel take part in hit
// testing; every other point falls through to the game.
// ---------------------------------------------------------------------------

static UIColor *V6Color(uint32_t rgb, CGFloat alpha) {
    return [UIColor colorWithRed:(CGFloat)((rgb >> 16) & 0xff) / 255.0
                           green:(CGFloat)((rgb >> 8) & 0xff) / 255.0
                            blue:(CGFloat)(rgb & 0xff) / 255.0
                           alpha:alpha];
}

@interface EightBallV6OverlayWindow : UIWindow
@end

@implementation EightBallV6OverlayWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return hit == self ? nil : hit;
}
@end

@interface EightBallV6PassthroughView : UIView
@end

@implementation EightBallV6PassthroughView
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

@interface EightBallV6PanelController : UIViewController
- (instancetype)initWithExperiment:(EightBallV6Experiment *)experiment;
@end

@interface EightBallV6PanelController ()
@property (nonatomic, strong) EightBallV6Experiment *experiment;
@property (nonatomic, strong) UIButton *iconButton;
@property (nonatomic, strong) UIView *panelView;
@property (nonatomic, strong) UISwitch *masterSwitch;
@property (nonatomic, strong) UISwitch *aimSwitch;
@property (nonatomic, strong) UISwitch *dryRunSwitch;
@property (nonatomic, strong) UISlider *offsetSlider;
@property (nonatomic, strong) UILabel *offsetValueLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, assign) BOOL panelOpen;
@property (nonatomic, assign) BOOL draggingIcon;
@property (nonatomic, assign) CGPoint panStartCenter;
@property (nonatomic, assign) CGFloat iconNormX;
@property (nonatomic, assign) CGFloat iconNormY;
@end

@implementation EightBallV6PanelController

- (instancetype)initWithExperiment:(EightBallV6Experiment *)experiment {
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
    self.view = [[EightBallV6PassthroughView alloc] initWithFrame:UIScreen.mainScreen.bounds];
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
    icon.frame = CGRectMake(0, 0, kV6IconSize, kV6IconSize);
    icon.layer.cornerRadius = kV6IconSize / 2.0;
    icon.backgroundColor = V6Color(0x112331, 0.97);
    icon.layer.borderWidth = 1.5;
    icon.layer.borderColor = V6Color(0x39d6cb, 0.9).CGColor;
    icon.layer.shadowColor = UIColor.blackColor.CGColor;
    icon.layer.shadowOpacity = 0.35f;
    icon.layer.shadowRadius = 5.0;
    icon.layer.shadowOffset = CGSizeMake(0, 2);
    [icon setTitle:@"8" forState:UIControlStateNormal];
    [icon setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    icon.titleLabel.font = [UIFont systemFontOfSize:22 weight:UIFontWeightHeavy];
    icon.accessibilityLabel = @"Open 8BP Control";
    icon.accessibilityIdentifier = @"v6.icon";
    [icon addTarget:self action:@selector(iconTapped:) forControlEvents:UIControlEventTouchUpInside];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(iconPanned:)];
    pan.maximumNumberOfTouches = 1;
    [icon addGestureRecognizer:pan];
    self.iconButton = icon;
    [self.view addSubview:icon];

    UIColor *accent = V6Color(0x39d6cb, 1.0);
    UIColor *primaryText = V6Color(0xf2f6fa, 1.0);
    UIColor *secondaryText = V6Color(0x94a7b5, 1.0);

    UIView *panel = [[UIView alloc] init];
    panel.translatesAutoresizingMaskIntoConstraints = NO;
    panel.backgroundColor = V6Color(0x0c131c, 0.975);
    panel.layer.cornerRadius = 18.0;
    panel.layer.borderWidth = 1.0;
    panel.layer.borderColor = V6Color(0x39d6cb, 0.28).CGColor;
    panel.layer.shadowColor = UIColor.blackColor.CGColor;
    panel.layer.shadowOpacity = 0.45f;
    panel.layer.shadowRadius = 18.0;
    panel.layer.shadowOffset = CGSizeMake(0, 6);
    panel.accessibilityIdentifier = @"v6.panel";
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
    UILabel *version = [self labelWithText:@"v6.0.0" font:versionFont color:accent];
    [version setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.translatesAutoresizingMaskIntoConstraints = NO;
    [close setTitle:@"Close" forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    [close setTitleColor:accent forState:UIControlStateNormal];
    close.accessibilityIdentifier = @"v6.close";
    [close addTarget:self action:@selector(closeTapped:) forControlEvents:UIControlEventTouchUpInside];
    [close.widthAnchor constraintEqualToConstant:52.0].active = YES;
    [close.heightAnchor constraintEqualToConstant:32.0].active = YES;
    [headerRow addArrangedSubview:title];
    [headerRow addArrangedSubview:version];
    [headerRow addArrangedSubview:close];
    [stack addArrangedSubview:headerRow];

    UIView *divider = [[UIView alloc] init];
    divider.translatesAutoresizingMaskIntoConstraints = NO;
    divider.backgroundColor = V6Color(0x94a7b5, 0.16);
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
    master.accessibilityIdentifier = @"v6.master";
    [master addTarget:self action:@selector(masterChanged:) forControlEvents:UIControlEventValueChanged];
    self.masterSwitch = master;
    [masterRow addArrangedSubview:masterLabel];
    [masterRow addArrangedSubview:master];
    [stack addArrangedSubview:masterRow];

    UILabel *section = [self labelWithText:@"ONE-SHOT AIM CONTROL" font:sectionFont color:accent];
    [stack addArrangedSubview:section];

    UIStackView *aimRow = [[UIStackView alloc] init];
    aimRow.axis = UILayoutConstraintAxisHorizontal;
    aimRow.alignment = UIStackViewAlignmentCenter;
    UILabel *aimLabel = [self labelWithText:@"Arm next player shot" font:rowFont color:primaryText];
    [aimLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UISwitch *aim = [[UISwitch alloc] init];
    aim.onTintColor = accent;
    aim.accessibilityLabel = @"Arm next player shot";
    aim.accessibilityIdentifier = @"v6.arm";
    [aim addTarget:self action:@selector(armChanged:) forControlEvents:UIControlEventValueChanged];
    self.aimSwitch = aim;
    [aimRow addArrangedSubview:aimLabel];
    [aimRow addArrangedSubview:aim];
    [stack addArrangedSubview:aimRow];

    UIStackView *offsetHeaderRow = [[UIStackView alloc] init];
    offsetHeaderRow.axis = UILayoutConstraintAxisHorizontal;
    offsetHeaderRow.alignment = UIStackViewAlignmentCenter;
    UILabel *offsetCaption = [self labelWithText:@"AIM OFFSET AT POWER PULL" font:sectionFont color:secondaryText];
    [offsetCaption setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UILabel *offsetValue = [self labelWithText:@"+0\u00b0"
                                          font:[UIFont monospacedSystemFontOfSize:15 weight:UIFontWeightBold]
                                         color:accent];
    offsetValue.textAlignment = NSTextAlignmentRight;
    offsetValue.accessibilityIdentifier = @"v6.offsetValue";
    self.offsetValueLabel = offsetValue;
    [offsetHeaderRow addArrangedSubview:offsetCaption];
    [offsetHeaderRow addArrangedSubview:offsetValue];
    [stack addArrangedSubview:offsetHeaderRow];

    UISlider *slider = [[UISlider alloc] init];
    slider.translatesAutoresizingMaskIntoConstraints = NO;
    slider.minimumValue = (float)kV6MinOffsetDegrees;
    slider.maximumValue = (float)kV6MaxOffsetDegrees;
    slider.value = 0.0f;
    slider.continuous = YES;
    slider.minimumTrackTintColor = accent;
    slider.maximumTrackTintColor = V6Color(0x243746, 1.0);
    slider.thumbTintColor = UIColor.whiteColor;
    slider.accessibilityLabel = @"Aim offset in degrees";
    slider.accessibilityIdentifier = @"v6.offset";
    slider.accessibilityValue = @"+0 degrees";
    [slider addTarget:self action:@selector(offsetChanged:) forControlEvents:UIControlEventValueChanged];
    [slider.heightAnchor constraintEqualToConstant:32.0].active = YES;
    self.offsetSlider = slider;
    [stack addArrangedSubview:slider];

    UIStackView *presets = [[UIStackView alloc] init];
    presets.axis = UILayoutConstraintAxisHorizontal;
    presets.alignment = UIStackViewAlignmentFill;
    presets.distribution = UIStackViewDistributionFillEqually;
    presets.spacing = 5.0;
    NSArray<NSString *> *presetTitles = @[@"-45\u00b0", @"-15\u00b0", @"0\u00b0", @"+15\u00b0", @"+45\u00b0"];
    NSArray<NSNumber *> *presetValues = @[@(-45), @(-15), @0, @15, @45];
    for (NSUInteger index = 0; index < presetTitles.count; index++) {
        UIButton *preset = [UIButton buttonWithType:UIButtonTypeSystem];
        preset.translatesAutoresizingMaskIntoConstraints = NO;
        preset.tag = presetValues[index].integerValue;
        preset.backgroundColor = V6Color(0x111c28, 1.0);
        preset.layer.cornerRadius = 5.0;
        preset.titleLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightSemibold];
        [preset setTitle:presetTitles[index] forState:UIControlStateNormal];
        [preset setTitleColor:accent forState:UIControlStateNormal];
        preset.accessibilityLabel = [NSString stringWithFormat:@"Preset %@", presetTitles[index]];
        preset.accessibilityIdentifier = [NSString stringWithFormat:@"v6.preset.%ld", (long)preset.tag];
        [preset addTarget:self action:@selector(presetTapped:) forControlEvents:UIControlEventTouchUpInside];
        [preset.heightAnchor constraintEqualToConstant:28.0].active = YES;
        [presets addArrangedSubview:preset];
    }
    [stack addArrangedSubview:presets];

    UIStackView *dryRunRow = [[UIStackView alloc] init];
    dryRunRow.axis = UILayoutConstraintAxisHorizontal;
    dryRunRow.alignment = UIStackViewAlignmentCenter;
    UILabel *dryRunLabel = [self labelWithText:@"Control shot (no write)" font:rowFont color:primaryText];
    [dryRunLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UISwitch *dryRun = [[UISwitch alloc] init];
    dryRun.onTintColor = accent;
    dryRun.accessibilityLabel = @"Control shot, no write";
    dryRun.accessibilityIdentifier = @"v6.dryRun";
    [dryRun addTarget:self action:@selector(dryRunChanged:) forControlEvents:UIControlEventValueChanged];
    self.dryRunSwitch = dryRun;
    [dryRunRow addArrangedSubview:dryRunLabel];
    [dryRunRow addArrangedSubview:dryRun];
    [stack addArrangedSubview:dryRunRow];

    UILabel *hint = [self labelWithText:@"Writes guideAimAngle once at the first frame of a power pull. Mode 5 or 7, local player's turn. Positive offsets increase the guide angle; Control sends no write."
                                   font:smallFont
                                  color:secondaryText];
    hint.numberOfLines = 0;
    hint.lineBreakMode = NSLineBreakByWordWrapping;
    [stack addArrangedSubview:hint];

    UIView *statusBox = [[UIView alloc] init];
    statusBox.translatesAutoresizingMaskIntoConstraints = NO;
    statusBox.backgroundColor = V6Color(0x111c28, 1.0);
    statusBox.layer.cornerRadius = 8.0;
    [stack addArrangedSubview:statusBox];
    UILabel *status = [self labelWithText:@"OFF - all writes disabled"
                                     font:[UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium]
                                    color:accent];
    status.numberOfLines = 0;
    status.lineBreakMode = NSLineBreakByWordWrapping;
    status.accessibilityIdentifier = @"v6.status";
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
    EightBallV6Experiment *experiment = self.experiment;
    self.masterSwitch.on = experiment.masterEnabled;
    self.aimSwitch.on = experiment.aimTestEnabled;
    self.dryRunSwitch.on = experiment.dryRun;
    self.offsetSlider.value = (float)experiment.offsetDegrees;
    const int offset = (int)llround(experiment.offsetDegrees);
    self.offsetValueLabel.text = [NSString stringWithFormat:@"%+d\u00b0", offset];
    self.offsetSlider.accessibilityValue = [NSString stringWithFormat:@"%+d degrees", offset];
    const BOOL idle = experiment.phase == EightBallTrialPhaseIdle;
    self.aimSwitch.enabled = experiment.masterEnabled && (idle || experiment.aimTestEnabled);
    self.offsetSlider.enabled = experiment.masterEnabled && idle;
    self.dryRunSwitch.enabled = experiment.masterEnabled && idle;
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

- (void)offsetChanged:(UISlider *)sender {
    const double rounded = round((double)sender.value);
    [sender setValue:(float)rounded animated:NO];
    [self.experiment selectOffsetDegrees:rounded];
    [self refreshUI];
}

- (void)presetTapped:(UIButton *)sender {
    [self.experiment selectOffsetDegrees:(double)sender.tag];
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
    const CGFloat half = kV6IconSize / 2.0;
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
    const CGFloat half = kV6IconSize / 2.0;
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
        const CGFloat half = kV6IconSize / 2.0;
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

static void V6TryInstallOverlay(void) {
    if (gV6OverlayWindow || !gV6Experiment) return;
    UIWindowScene *scene = nil;
    for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes) {
        if (![candidate isKindOfClass:[UIWindowScene class]]) continue;
        if (candidate.activationState == UISceneActivationStateForegroundActive) {
            scene = (UIWindowScene *)candidate;
            break;
        }
    }
    if (!scene) {
        gV6InstallAttempts++;
        if (gV6InstallAttempts <= 200) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ V6TryInstallOverlay(); });
        } else {
            NSLog(@"[8bp-v6] overlay install timed out waiting for an active window scene");
        }
        return;
    }
    EightBallV6OverlayWindow *window = [[EightBallV6OverlayWindow alloc] initWithWindowScene:scene];
    window.frame = scene.coordinateSpace.bounds;
    window.windowLevel = UIWindowLevelAlert - 1.0;
    window.backgroundColor = UIColor.clearColor;
    window.opaque = NO;
    if (@available(iOS 13.0, *)) window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    EightBallV6PanelController *controller = [[EightBallV6PanelController alloc] initWithExperiment:gV6Experiment];
    window.rootViewController = controller;
    window.hidden = NO;
    gV6OverlayWindow = window;
    gV6PanelController = controller;
    NSMutableDictionary *event = V6Event(@"overlay_installed");
    event[@"widthPoints"] = @((double)scene.coordinateSpace.bounds.size.width);
    event[@"heightPoints"] = @((double)scene.coordinateSpace.bounds.size.height);
    event[@"windowLevel"] = @((double)window.windowLevel);
    V6WriteEvent(event);
}

// ---------------------------------------------------------------------------
// Probe-facing C entry points. All are called on the main thread.
// ---------------------------------------------------------------------------

void EightBallV6Configure(NSString *directory, NSString *stamp, uint64_t sessionId) {
    if (gV6EventFd >= 0) {
        close(gV6EventFd);
        gV6EventFd = -1;
    }
    gV6Directory = [directory copy];
    gV6SessionId = sessionId;
    gV6EventFileName = [NSString stringWithFormat:@"8bp_v6_events_%@.jsonl", stamp ?: @"unknown"];
    gV6EventPath = [gV6Directory stringByAppendingPathComponent:gV6EventFileName];
    gV6EventFd = open(gV6EventPath.fileSystemRepresentation,
                      O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0644);
    if (gV6EventFd < 0) {
        NSLog(@"[8bp-v6] event log open failed %@: %s", gV6EventPath, std::strerror(errno));
    }
    if (!gV6Experiment) gV6Experiment = [[EightBallV6Experiment alloc] init];
    gV6EventSeq = 0;
    [gV6Experiment logSessionConfiguration];
}

NSString *EightBallV6EventFileName(void) {
    return gV6EventFileName ?: @"";
}

void EightBallV6InstallOverlay(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        V6TryInstallOverlay();
    });
}

void EightBallV6ProcessRecord(ProbeRecord &rec) {
    EightBallV6Experiment *experiment = gV6Experiment;
    if (experiment) [experiment processRecord:rec];
}
