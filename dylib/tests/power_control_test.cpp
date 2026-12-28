#include "PowerControl.h"

#include <cmath>
#include <cstdio>
#include <cstring>
#include <limits>

using namespace eightball_power_v8;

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

static void TestTargetSelection() {
    CHECK(kMinTargetPercent == 35);
    CHECK(kMaxTargetPercent == 100);
    CHECK(kTargetStepPercent == 5);
    CHECK(kDefaultTargetPercent == 65);
    CHECK(IsValidTargetPercent(kDefaultTargetPercent));
    CHECK(!IsValidTargetPercent(34));
    CHECK(IsValidTargetPercent(35));
    CHECK(IsValidTargetPercent(100));
    CHECK(!IsValidTargetPercent(101));
    CHECK(!IsValidTargetPercent(0));
    CHECK(!IsValidTargetPercent(-35));
    CHECK(!IsValidTargetPercent(36));
    CHECK(!IsValidTargetPercent(99));
    for (int p = 35; p <= 100; p += 5) {
        CHECK(IsValidTargetPercent(p));
        const double target = RequestedPower(p);
        CHECK(std::isfinite(target));
        CHECK(target >= 0.35 && target <= 1.0);
        CHECK(target == static_cast<double>(p) / 100.0);
        // The shot routine rounds power to 1/10000 with round-to-nearest
        // (frinta) and writes it back. Every selectable percent is already on
        // that grid, so the game's quantization must be the identity for it.
        const double quantized = std::round(target * 10000.0) / 10000.0;
        CHECK(quantized == target);
    }
    CHECK(RequestedPower(35) == 0.35);
    CHECK(RequestedPower(65) == 0.65);
    CHECK(RequestedPower(100) == 1.0);
}

static void TestStableHoldCounting() {
    StabilitySample s;
    CHECK(s.stableCount == 0 && !s.hasPrevious);
    CHECK(UpdateStability(s, true, 0.666444, 12.5, -4.25) == 1);
    CHECK(UpdateStability(s, true, 0.666444, 12.5, -4.25) == 2);
    CHECK(UpdateStability(s, true, 0.666444, 12.5, -4.25) == 3);
    CHECK(UpdateStability(s, true, 0.666444, 12.5, -4.25) == 4);
    CHECK(UpdateStability(s, true, 0.666444, 12.5, -4.25) == 5);

    // Any change restarts the run, including a tiny power or touch change.
    CHECK(UpdateStability(s, true, 0.666445, 12.5, -4.25) == 1);
    CHECK(UpdateStability(s, true, 0.666445, 12.5, -4.25) == 2);
    CHECK(UpdateStability(s, true, 0.666445, 12.6, -4.25) == 1);
    CHECK(UpdateStability(s, true, 0.666445, 12.6, -4.24) == 1);

    // Releasing or invalid observations erase all accumulated evidence.
    const double nan = std::numeric_limits<double>::quiet_NaN();
    const double inf = std::numeric_limits<double>::infinity();
    CHECK(UpdateStability(s, true, 0.666445, 12.6, -4.24) == 2);
    CHECK(UpdateStability(s, false, 0.666445, 12.6, -4.24) == 0);
    CHECK(!s.hasPrevious && s.stableCount == 0);
    CHECK(UpdateStability(s, true, nan, 1.0, 1.0) == 0);
    CHECK(UpdateStability(s, true, inf, 1.0, 1.0) == 0);
    CHECK(UpdateStability(s, true, -0.001, 1.0, 1.0) == 0);
    CHECK(UpdateStability(s, true, 1.000001, 1.0, 1.0) == 0);
    CHECK(UpdateStability(s, true, 0.5, nan, 1.0) == 0);
    CHECK(UpdateStability(s, true, 0.5, 1.0, inf) == 0);
    CHECK(UpdateStability(s, true, 0.5, 1.0, 1.0) == 1);

    // Pinned at the rail: identical mPower alone is not a hold.
    StabilitySample rail;
    for (int i = 0; i < 9; i++) CHECK(UpdateStability(rail, true, 1.0, 2.0 + i, 3.0) == 1);
    CHECK(UpdateStability(rail, true, 1.0, 10.0, 3.0) == 2);
    CHECK(UpdateStability(rail, true, 1.0, 10.0, 3.0) == 3);
}

static void TestSingleWriteGate() {
    const int valid = 65;
    CHECK(CanWritePower(true, true, false, true, true, true, valid, kStableSamplesRequired));
    CHECK(!CanWritePower(false, true, false, true, true, true, valid, 5));
    CHECK(!CanWritePower(true, false, false, true, true, true, valid, 5));
    CHECK(!CanWritePower(true, true, true, true, true, true, valid, 5));
    CHECK(!CanWritePower(true, true, false, false, true, true, valid, 5));
    CHECK(!CanWritePower(true, true, false, true, false, true, valid, 5));
    CHECK(!CanWritePower(true, true, false, true, true, false, valid, 5));
    CHECK(!CanWritePower(true, true, false, true, true, true, 34, 5));
    CHECK(!CanWritePower(true, true, false, true, true, true, 36, 5));
    CHECK(!CanWritePower(true, true, false, true, true, true, 101, 5));
    CHECK(!CanWritePower(true, true, false, true, true, true, valid, 0));
    CHECK(!CanWritePower(true, true, false, true, true, true, valid, 4));
    CHECK(CanWritePower(true, true, false, true, true, true, 35, 5));
    CHECK(CanWritePower(true, true, false, true, true, true, 100, 6));
}

static void TestCommittedReadback() {
    const double requested = RequestedPower(65);
    CHECK(EvaluateCommitted(true, requested, requested) == HeldObservation::ActiveStillRequested);
    CHECK(EvaluateCommitted(false, requested, requested) == HeldObservation::ReleasedStillRequested);
    CHECK(IsHeldObservation(EvaluateCommitted(true, requested, requested)));
    CHECK(IsHeldObservation(EvaluateCommitted(false, requested, requested)));

    // Released mPower is quantized by the game; a tolerance below one game
    // quantum absorbs only binary rounding noise, not a different setting.
    CHECK(EvaluateCommitted(false, requested + 0.4e-6, requested) == HeldObservation::ReleasedStillRequested);
    CHECK(EvaluateCommitted(false, requested - 0.4e-6, requested) == HeldObservation::ReleasedStillRequested);
    CHECK(EvaluateCommitted(true, requested + 2.0e-6, requested) == HeldObservation::ActiveChanged);
    CHECK(EvaluateCommitted(true, requested - 2.0e-6, requested) == HeldObservation::ActiveChanged);
    CHECK(EvaluateCommitted(true, 0.6682, requested) == HeldObservation::ActiveChanged);
    CHECK(EvaluateCommitted(false, 0.6682, requested) == HeldObservation::ReleasedChanged);
    CHECK(EvaluateCommitted(false, 1.0, requested) == HeldObservation::ReleasedChanged);
    CHECK(!IsHeldObservation(EvaluateCommitted(false, 0.66, requested)));

    const double nan = std::numeric_limits<double>::quiet_NaN();
    const double inf = std::numeric_limits<double>::infinity();
    CHECK(EvaluateCommitted(true, nan, requested) == HeldObservation::ActiveChanged);
    CHECK(EvaluateCommitted(false, inf, requested) == HeldObservation::ReleasedChanged);
    CHECK(EvaluateCommitted(false, requested, nan) == HeldObservation::ReleasedChanged);
}

static uint64_t V82DoubleBitsForTest(double value) {
    uint64_t bits = 0;
    std::memcpy(&bits, &value, sizeof(bits));
    return bits;
}

static void TestGuardPolicy() {
    using eightball_power_v8::GuardCallDecision;
    CHECK(DecideGuardedSetPower(true, true, true) == GuardCallDecision::UseRequestedTarget);
    CHECK(DecideGuardedSetPower(false, true, true) == GuardCallDecision::PassThrough);
    CHECK(DecideGuardedSetPower(true, false, true) == GuardCallDecision::PassThrough);
    CHECK(DecideGuardedSetPower(true, true, false) == GuardCallDecision::PassThrough);

    const double target = RequestedPower(45);
    const uint64_t targetBits = 0x3fdccccccccccccdULL;
    CHECK(V82DoubleBitsForTest(target) == targetBits);
    const double same = 0.45;
    const double naturalRelease = 0.4464;
    const double naturalActive = 0.4517819339281892;
    CHECK(same == target);
    CHECK(!IncomingDiffersFromTarget(&same, targetBits));
    CHECK(IncomingDiffersFromTarget(&naturalRelease, targetBits));
    CHECK(IncomingDiffersFromTarget(&naturalActive, targetBits));
    CHECK(IncomingDiffersFromTarget(NULL, targetBits));
    const double nan = std::numeric_limits<double>::quiet_NaN();
    const double inf = std::numeric_limits<double>::infinity();
    CHECK(IncomingDiffersFromTarget(&nan, targetBits));
    CHECK(IncomingDiffersFromTarget(&inf, targetBits));
    CHECK(IncomingDiffersFromTarget(&target, 0x3fe0000000000000ULL));  // target is not 0.5
    CHECK(IncomingDiffersFromTarget(&target, 0x3fdcccccccccccc0ULL));   // neighboring binary64 target

    CHECK(!ShouldDisengageGuard(false, true, true, false));
    CHECK(!ShouldDisengageGuard(true, true, true, false));
    CHECK(ShouldDisengageGuard(true, false, true, false));
    CHECK(ShouldDisengageGuard(true, true, false, false));
    CHECK(ShouldDisengageGuard(true, true, true, true));
    CHECK(ShouldDisengageGuard(false, false, false, true) == false);
}

int main() {
    TestTargetSelection();
    TestStableHoldCounting();
    TestSingleWriteGate();
    TestCommittedReadback();
    TestGuardPolicy();
    std::printf("%d checks, %d failures\n", gChecks, gFailures);
    return gFailures == 0 ? 0 : 1;
}
