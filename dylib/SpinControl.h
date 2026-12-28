#ifndef EIGHTBALL_SPIN_CONTROL_H
#define EIGHTBALL_SPIN_CONTROL_H

#include <cmath>
#include <cstdint>
#include <cstring>

// R3 selection and interposition policy. No UIKit or live game state belongs
// here: every eligibility and bit-exact decision can be exercised on the host.
namespace eightball_spin_v9 {

static const int kMinAxisPercent = -100;
static const int kMaxAxisPercent = 100;
static const int kAxisStepPercent = 10;
static const int kDefaultSidePercent = 0;
static const int kDefaultVerticalPercent = 0;
static const double kUnitDiskSquaredTolerance = 1e-12;

struct SpinSelection {
    int sidePercent;
    int verticalPercent;
};

struct TargetVector {
    double x;
    double y;
};

inline uint64_t DoubleBits(double value) {
    uint64_t bits = 0;
    std::memcpy(&bits, &value, sizeof(bits));
    return bits;
}

inline bool IsValidAxisPercent(int percent) {
    return percent >= kMinAxisPercent && percent <= kMaxAxisPercent &&
           percent % kAxisStepPercent == 0;
}

inline bool IsValidTargetVector(const TargetVector &target) {
    if (!std::isfinite(target.x) || !std::isfinite(target.y)) return false;
    return target.x * target.x + target.y * target.y <= 1.0 + kUnitDiskSquaredTolerance;
}

// The native touch path normalizes every gesture to the unit disk. Keeping the
// overlay's integer grid inside that same disk means the selected components
// are stored unchanged; an outside-disk corner is refused, never weakly
// normalized to a different setting than the one displayed.
inline bool TryMakeTarget(const SpinSelection &selection, TargetVector *target) {
    if (!target) return false;
    if (!IsValidAxisPercent(selection.sidePercent) ||
        !IsValidAxisPercent(selection.verticalPercent)) {
        return false;
    }
    TargetVector candidate;
    candidate.x = static_cast<double>(selection.sidePercent) / 100.0;
    candidate.y = static_cast<double>(selection.verticalPercent) / 100.0;
    if (!IsValidTargetVector(candidate)) return false;
    *target = candidate;
    return true;
}

inline bool IsValidSelection(const SpinSelection &selection) {
    TargetVector target;
    return TryMakeTarget(selection, &target);
}

enum SpinStepResult {
    SpinStepChanged = 0,
    SpinStepUnchanged = 1,
    SpinStepRejectedMagnitude = 2,
    SpinStepRejectedInvalid = 3,
};

// Exactly one axis may be stepped per call. At the rim of the unit disk the
// proposed point is refused rather than silently clipping the other axis.
inline SpinStepResult StepSpinSelection(const SpinSelection &current,
                                        int deltaSidePercent,
                                        int deltaVerticalPercent,
                                        SpinSelection *next) {
    if (!next || !IsValidSelection(current)) return SpinStepRejectedInvalid;
    const bool changesSide = deltaSidePercent != 0;
    const bool changesVertical = deltaVerticalPercent != 0;
    if (changesSide == changesVertical) return SpinStepRejectedInvalid;
    if ((changesSide && deltaSidePercent % kAxisStepPercent != 0) ||
        (changesVertical && deltaVerticalPercent % kAxisStepPercent != 0)) {
        return SpinStepRejectedInvalid;
    }
    SpinSelection proposed = current;
    if (changesSide) {
        proposed.sidePercent += deltaSidePercent;
        if (proposed.sidePercent < kMinAxisPercent) proposed.sidePercent = kMinAxisPercent;
        if (proposed.sidePercent > kMaxAxisPercent) proposed.sidePercent = kMaxAxisPercent;
    } else {
        proposed.verticalPercent += deltaVerticalPercent;
        if (proposed.verticalPercent < kMinAxisPercent) proposed.verticalPercent = kMinAxisPercent;
        if (proposed.verticalPercent > kMaxAxisPercent) proposed.verticalPercent = kMaxAxisPercent;
    }
    if (proposed.sidePercent == current.sidePercent &&
        proposed.verticalPercent == current.verticalPercent) {
        return SpinStepUnchanged;
    }
    if (!IsValidSelection(proposed)) return SpinStepRejectedMagnitude;
    *next = proposed;
    return SpinStepChanged;
}

enum SpinGuardAction {
    SpinGuardPassThrough = 0,
    SpinGuardInterposeSameValue = 1,
    SpinGuardInterposeReplacement = 2,
    SpinGuardInterposeInvalidTargetPassThrough = 3,
};

// Only the exact sampled control under an engaged, valid trial is interposed.
// A matching vector still goes through the original method: the guard owns
// the call, but there was no incoming value to replace.
inline SpinGuardAction DecideSpinGuardAction(bool engaged,
                                              uintptr_t observedControl,
                                              uintptr_t expectedControl,
                                              double targetX,
                                              double targetY,
                                              double incomingX,
                                              double incomingY) {
    if (!engaged || expectedControl == 0 || observedControl != expectedControl) {
        return SpinGuardPassThrough;
    }
    TargetVector target;
    target.x = targetX;
    target.y = targetY;
    if (!IsValidTargetVector(target)) return SpinGuardInterposeInvalidTargetPassThrough;
    if (DoubleBits(incomingX) == DoubleBits(targetX) &&
        DoubleBits(incomingY) == DoubleBits(targetY)) {
        return SpinGuardInterposeSameValue;
    }
    return SpinGuardInterposeReplacement;
}

}  // namespace eightball_spin_v9

#endif
