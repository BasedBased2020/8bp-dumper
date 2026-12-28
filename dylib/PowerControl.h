#ifndef EIGHTBALL_POWER_CONTROL_H
#define EIGHTBALL_POWER_CONTROL_H

#include <cmath>
#include <cstdint>

// R2 guard policy. Kept free of Objective-C so the same decisions can be
// exercised on the host. The game stores normalized power in VisualCue+0x3f0
// and recomputes it in -[VisualCue setPower:] with a pointer to binary64.
namespace eightball_power_v8 {

static const int kMinTargetPercent = 35;
static const int kMaxTargetPercent = 100;
static const int kTargetStepPercent = 5;
static const int kDefaultTargetPercent = 65;
static const int kStableSamplesRequired = 5;
static const double kReadbackTolerance = 1.0e-6;

inline bool IsValidTargetPercent(int percent) {
    return percent >= kMinTargetPercent && percent <= kMaxTargetPercent &&
           ((percent - kMinTargetPercent) % kTargetStepPercent) == 0;
}

inline double RequestedPower(int percent) {
    return static_cast<double>(percent) / 100.0;
}

// Input samples are evidence, not commands. Only a finite in-range mPower
// with finite touch coordinates can count toward a stable hold.
inline bool IsReadablePower(bool active, double power) {
    return active && std::isfinite(power) && power >= 0.0 && power <= 1.0;
}

struct StabilitySample {
    bool hasPrevious;
    double power;
    double touchX;
    double touchY;
    int stableCount;

    StabilitySample()
        : hasPrevious(false), power(0.0), touchX(0.0), touchY(0.0), stableCount(0) {}

    void Reset() {
        hasPrevious = false;
        power = 0.0;
        touchX = 0.0;
        touchY = 0.0;
        stableCount = 0;
    }
};

// Count consecutive identical active observations of mPower AND the last
// touch point. Touch evidence matters even when mPower is pinned at a clamp:
// a finger still dragging along a rail must not look like a deliberate hold.
inline int UpdateStability(StabilitySample &sample,
                           bool active,
                           double power,
                           double touchX,
                           double touchY) {
    if (!IsReadablePower(active, power) || !std::isfinite(touchX) || !std::isfinite(touchY)) {
        sample.Reset();
        return 0;
    }
    const bool same = sample.hasPrevious &&
                      sample.power == power &&
                      sample.touchX == touchX &&
                      sample.touchY == touchY;
    sample.stableCount = same ? sample.stableCount + 1 : 1;
    sample.hasPrevious = true;
    sample.power = power;
    sample.touchX = touchX;
    sample.touchY = touchY;
    return sample.stableCount;
}

// The single store is allowed only while the user is still holding the same
// active power pull. It is never a correction loop and never runs on a guess.
inline bool CanWritePower(bool masterEnabled,
                          bool powerFeatureEnabled,
                          bool dryRun,
                          bool aimIdle,
                          bool powerActive,
                          bool cuePointerPlausible,
                          int targetPercent,
                          int stableCount) {
    return masterEnabled && powerFeatureEnabled && !dryRun && aimIdle &&
           powerActive && cuePointerPlausible &&
           IsValidTargetPercent(targetPercent) &&
           stableCount >= kStableSamplesRequired;
}

enum class HeldObservation {
    Unreadable,
    ActiveStillRequested,
    ActiveChanged,
    ReleasedStillRequested,
    ReleasedChanged,
};

// mPower observed while committed is compared with the selected binary64.
// A changed value means the game or the operator overwrote our one write.
inline HeldObservation EvaluateCommitted(bool active, double observed, double requested) {
    const bool readable = std::isfinite(observed) && std::isfinite(requested) &&
                          std::fabs(observed - requested) <= kReadbackTolerance;
    if (active) return readable ? HeldObservation::ActiveStillRequested
                                : HeldObservation::ActiveChanged;
    return readable ? HeldObservation::ReleasedStillRequested
                    : HeldObservation::ReleasedChanged;
}

inline bool IsHeldObservation(HeldObservation observation) {
    return observation == HeldObservation::ActiveStillRequested ||
           observation == HeldObservation::ReleasedStillRequested;
}

// v8.2 guard. After the initial target store, the game's own -setPower: calls
// for this exact VisualCue are redirected to the selected target. Pass-through
// is the default for every other object, every other value and every trial
// that has not reached its guarded commit.
enum class GuardCallDecision {
    PassThrough,
    UseRequestedTarget,
};

inline GuardCallDecision DecideGuardedSetPower(bool engaged,
                                                bool sameCue,
                                                bool targetValid) {
    return engaged && sameCue && targetValid ? GuardCallDecision::UseRequestedTarget
                                             : GuardCallDecision::PassThrough;
}

inline bool IncomingDiffersFromTarget(const double *incomingBits,
                                      uint64_t targetBits) {
    if (!incomingBits) return true;
    uint64_t observedBits = 0;
    static_assert(sizeof(observedBits) == sizeof(*incomingBits), "binary64 expected");
    __builtin_memcpy(&observedBits, incomingBits, sizeof(observedBits));
    return observedBits != targetBits;
}

// The hook stays engaged only while the trial still owns the selected value.
// Master-off, an observed bypass, launch and timeout all release it.
inline bool ShouldDisengageGuard(bool currentlyEngaged,
                                 bool masterEnabled,
                                 bool trustedCommit,
                                 bool bypassObserved) {
    return currentlyEngaged &&
           (!masterEnabled || !trustedCommit || bypassObserved);
}

}  // namespace eightball_power_v8

#endif
