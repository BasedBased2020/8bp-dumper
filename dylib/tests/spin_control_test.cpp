#include "SpinControl.h"

#include <cstdio>
#include <limits>

using namespace eightball_spin_v9;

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

static SpinSelection Selection(int side, int vertical) {
    SpinSelection selection;
    selection.sidePercent = side;
    selection.verticalPercent = vertical;
    return selection;
}

static void TestSelectionAndTarget() {
    CHECK(kMinAxisPercent == -100);
    CHECK(kMaxAxisPercent == 100);
    CHECK(kAxisStepPercent == 10);
    CHECK(kDefaultSidePercent == 0 && kDefaultVerticalPercent == 0);
    for (int p = -100; p <= 100; p += 10) CHECK(IsValidAxisPercent(p));
    CHECK(!IsValidAxisPercent(-110));
    CHECK(!IsValidAxisPercent(110));
    CHECK(!IsValidAxisPercent(-101));
    CHECK(!IsValidAxisPercent(1));
    CHECK(!IsValidAxisPercent(15));
    CHECK(!IsValidAxisPercent(1000));

    TargetVector t;
    CHECK(TryMakeTarget(Selection(0, 0), &t));
    CHECK(t.x == 0.0 && t.y == 0.0);
    CHECK(DoubleBits(t.x) == 0 && DoubleBits(t.y) == 0);
    CHECK(TryMakeTarget(Selection(100, 0), &t));
    CHECK(t.x == 1.0 && t.y == 0.0);
    CHECK(TryMakeTarget(Selection(-100, 0), &t));
    CHECK(t.x == -1.0 && t.y == 0.0);
    CHECK(TryMakeTarget(Selection(0, -100), &t));
    CHECK(t.x == 0.0 && t.y == -1.0);
    CHECK(TryMakeTarget(Selection(30, -40), &t));
    CHECK(t.x == 0.3 && t.y == -0.4);
    CHECK(t.x == static_cast<double>(30) / 100.0);
    CHECK(t.y == static_cast<double>(-40) / 100.0);
    CHECK(TryMakeTarget(Selection(60, 80), &t));
    CHECK(IsValidTargetVector(t));
    CHECK(TryMakeTarget(Selection(-60, -80), &t));
    CHECK(IsValidTargetVector(t));
    CHECK(TryMakeTarget(Selection(70, 70), &t));
    CHECK(IsValidTargetVector(t));
    CHECK(!TryMakeTarget(Selection(80, 70), &t));
    CHECK(!TryMakeTarget(Selection(100, 10), &t));
    CHECK(!TryMakeTarget(Selection(-100, -10), &t));
    CHECK(!TryMakeTarget(Selection(100, 100), &t));
    CHECK(!TryMakeTarget(Selection(15, 0), &t));
    CHECK(!TryMakeTarget(Selection(0, 101), &t));
    CHECK(!TryMakeTarget(Selection(0, 0), NULL));
    CHECK(!IsValidSelection(Selection(80, 70)));
    CHECK(IsValidSelection(Selection(-100, 0)));

    TargetVector invalid;
    invalid.x = std::numeric_limits<double>::quiet_NaN();
    invalid.y = 0.0;
    CHECK(!IsValidTargetVector(invalid));
    invalid.x = std::numeric_limits<double>::infinity();
    CHECK(!IsValidTargetVector(invalid));
    invalid.x = 0.5;
    invalid.y = std::numeric_limits<double>::quiet_NaN();
    CHECK(!IsValidTargetVector(invalid));
    invalid.y = -std::numeric_limits<double>::infinity();
    CHECK(!IsValidTargetVector(invalid));
}

static void TestConstrainedStepping() {
    SpinSelection s = Selection(0, 0);
    SpinSelection next = Selection(99, 99);
    CHECK(StepSpinSelection(s, 10, 0, &next) == SpinStepChanged);
    CHECK(next.sidePercent == 10 && next.verticalPercent == 0);
    CHECK(StepSpinSelection(next, 0, -10, &next) == SpinStepChanged);
    CHECK(next.sidePercent == 10 && next.verticalPercent == -10);

    // Both axes stay on the 10% grid, but an outside-disk proposal is refused
    // and leaves the caller's current selection untouched.
    SpinSelection edge = Selection(80, 60);
    SpinSelection kept = Selection(11, 22);
    CHECK(StepSpinSelection(edge, 10, 0, &kept) == SpinStepRejectedMagnitude);
    CHECK(kept.sidePercent == 11 && kept.verticalPercent == 22);
    CHECK(StepSpinSelection(edge, -10, 0, &next) == SpinStepChanged);
    CHECK(next.sidePercent == 70 && next.verticalPercent == 60);
    CHECK(StepSpinSelection(edge, 0, 10, &next) == SpinStepRejectedMagnitude);
    CHECK(next.sidePercent == 70 && next.verticalPercent == 60);
    CHECK(StepSpinSelection(edge, 0, -10, &next) == SpinStepChanged);
    CHECK(next.sidePercent == 80 && next.verticalPercent == 50);

    // A full-strength rim point can move inward or around only by an allowed
    // step; it cannot grow the perpendicular axis while staying at 100%.
    SpinSelection rim = Selection(100, 0);
    CHECK(StepSpinSelection(rim, 10, 0, &next) == SpinStepUnchanged);
    CHECK(StepSpinSelection(rim, 0, 10, &next) == SpinStepRejectedMagnitude);
    CHECK(StepSpinSelection(rim, 0, -10, &next) == SpinStepRejectedMagnitude);
    rim = Selection(-100, 0);
    CHECK(StepSpinSelection(rim, -10, 0, &next) == SpinStepUnchanged);
    CHECK(StepSpinSelection(rim, 0, 10, &next) == SpinStepRejectedMagnitude);
    rim = Selection(0, 100);
    CHECK(StepSpinSelection(rim, 0, 10, &next) == SpinStepUnchanged);
    CHECK(StepSpinSelection(rim, 10, 0, &next) == SpinStepRejectedMagnitude);
    rim = Selection(0, -100);
    CHECK(StepSpinSelection(rim, 0, -10, &next) == SpinStepUnchanged);
    CHECK(StepSpinSelection(rim, 0, 10, &next) == SpinStepChanged);
    CHECK(next.sidePercent == 0 && next.verticalPercent == -90);

    SpinSelection corner = Selection(60, 80);
    CHECK(StepSpinSelection(corner, 10, 0, &next) == SpinStepRejectedMagnitude);
    CHECK(StepSpinSelection(corner, 0, 10, &next) == SpinStepRejectedMagnitude);
    CHECK(StepSpinSelection(corner, -10, 0, &next) == SpinStepChanged);
    CHECK(next.sidePercent == 50 && next.verticalPercent == 80);
    CHECK(StepSpinSelection(corner, 0, -10, &next) == SpinStepChanged);
    CHECK(next.sidePercent == 60 && next.verticalPercent == 70);

    // Reset from any valid selection uses -10 steps on each nonzero axis, or a
    // direct zero selection. Invalid arguments never produce an output.
    CHECK(StepSpinSelection(s, 0, 0, &next) == SpinStepRejectedInvalid);
    CHECK(StepSpinSelection(s, 10, 10, &next) == SpinStepRejectedInvalid);
    CHECK(StepSpinSelection(s, 1, 0, &next) == SpinStepRejectedInvalid);
    CHECK(StepSpinSelection(s, 0, -1, &next) == SpinStepRejectedInvalid);
    CHECK(StepSpinSelection(s, 10, 0, NULL) == SpinStepRejectedInvalid);
    CHECK(StepSpinSelection(Selection(15, 0), 10, 0, &next) == SpinStepRejectedInvalid);
    CHECK(StepSpinSelection(Selection(80, 70), 10, 0, &next) == SpinStepRejectedInvalid);
    CHECK(StepSpinSelection(s, -10, 0, &next) == SpinStepChanged);
    CHECK(next.sidePercent == -10 && next.verticalPercent == 0);
    CHECK(StepSpinSelection(Selection(100, 0), 0, 0, &next) == SpinStepRejectedInvalid);
    CHECK(StepSpinSelection(Selection(-100, 0), 100, 0, &next) == SpinStepChanged);
    CHECK(next.sidePercent == 0 && next.verticalPercent == 0);
}

static void TestGuardPolicy() {
    const TargetVector target = {0.6, -0.8};
    CHECK(DecideSpinGuardAction(true, 0x1000, 0x1000, target.x, target.y, 0.0, 0.0) ==
          SpinGuardInterposeReplacement);
    CHECK(DecideSpinGuardAction(true, 0x1000, 0x1000, target.x, target.y, target.x, target.y) ==
          SpinGuardInterposeSameValue);
    CHECK(DecideSpinGuardAction(false, 0x1000, 0x1000, target.x, target.y, 0.0, 0.0) ==
          SpinGuardPassThrough);
    CHECK(DecideSpinGuardAction(true, 0x2000, 0x1000, target.x, target.y, 0.0, 0.0) ==
          SpinGuardPassThrough);
    CHECK(DecideSpinGuardAction(true, 0x1000, 0, target.x, target.y, 0.0, 0.0) ==
          SpinGuardPassThrough);
    CHECK(DecideSpinGuardAction(true, 0x1000, 0x1000, 0.0, 0.0, 0.0, 0.0) ==
          SpinGuardInterposeSameValue);

    // Bit identity is deliberate: -0.0, a tiny rounding difference, or only
    // one changed component is a replacement call, not an equal-value call.
    CHECK(DoubleBits(0.0) != DoubleBits(-0.0));
    CHECK(DecideSpinGuardAction(true, 0x1000, 0x1000, 0.0, 0.0, -0.0, 0.0) ==
          SpinGuardInterposeReplacement);
    CHECK(DecideSpinGuardAction(true, 0x1000, 0x1000, target.x, target.y,
                                target.x + 1e-15, target.y) == SpinGuardInterposeReplacement);
    CHECK(DecideSpinGuardAction(true, 0x1000, 0x1000, target.x, target.y,
                                target.x, -target.y) == SpinGuardInterposeReplacement);
    CHECK(DecideSpinGuardAction(true, 0x1000, 0x1000, target.x, target.y,
                                std::numeric_limits<double>::quiet_NaN(), 0.0) ==
          SpinGuardInterposeReplacement);

    CHECK(DecideSpinGuardAction(true, 0x1000, 0x1000,
                                std::numeric_limits<double>::quiet_NaN(), 0.0, 0.1, 0.2) ==
          SpinGuardInterposeInvalidTargetPassThrough);
    CHECK(DecideSpinGuardAction(true, 0x1000, 0x1000, 0.8, 0.8, 0.1, 0.2) ==
          SpinGuardInterposeInvalidTargetPassThrough);
    CHECK(DecideSpinGuardAction(true, 0x1000, 0x1000,
                                std::numeric_limits<double>::infinity(), 0.0, 0.1, 0.2) ==
          SpinGuardInterposeInvalidTargetPassThrough);
    CHECK(DecideSpinGuardAction(true, 0x1000, 0x1000, 1.0, 0.0, 0.1, 0.2) ==
          SpinGuardInterposeReplacement);
}

int main() {
    TestSelectionAndTarget();
    TestConstrainedStepping();
    TestGuardPolicy();
    if (gFailures != 0) {
        std::printf("spin_control_test: %d checks, %d failures\n", gChecks, gFailures);
        return 1;
    }
    std::printf("spin_control_test: %d checks passed\n", gChecks);
    return 0;
}
