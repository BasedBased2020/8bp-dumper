// Engineered Guidelines: pure C++11 pre-shot rollout from the player's current
// aim and power. No game reads, UIKit, allocation, clocks or writes live here.
// The caller supplies a validated, settled Analysis snapshot. This is a
// deterministic approximate physics preview, not a calibrated probability.
#ifndef EIGHTBALL_ENGINEERED_GUIDELINES_H
#define EIGHTBALL_ENGINEERED_GUIDELINES_H

#include "TrajectoryPrediction.h"

namespace eightball_r4 {

enum GuidelineOutcome {
    kGuidelineResting = 5,
    kGuidelineLaunched = 6,
};

// The rolling/sliding coefficients follow three supplied traces. The cushion
// impulse coefficients below were fitted to 58 measured rail impacts across
// those traces and a fourth supplied trace; the multi-ball rollout was then
// checked, not fitted, on one held-out shot from that fourth trace. These are
// empirical values: the game need not run this integrator and the fit is not
// exact. In particular, a grazing ball-ball impact can amplify a small path
// error into a different downstream course and different eventual pockets.
#ifndef EIGHTBALL_EG_LAUNCH_SCALE
#define EIGHTBALL_EG_LAUNCH_SCALE 663.06
#endif
#ifndef EIGHTBALL_EG_LAUNCH_OFFSET
#define EIGHTBALL_EG_LAUNCH_OFFSET 0.0
#endif
#ifndef EIGHTBALL_EG_SLIDE_DECEL
#define EIGHTBALL_EG_SLIDE_DECEL 193.0
#endif
#ifndef EIGHTBALL_EG_ROLL_DECEL
#define EIGHTBALL_EG_ROLL_DECEL 10.9
#endif
#ifndef EIGHTBALL_EG_SPIN_TRANSFER
#define EIGHTBALL_EG_SPIN_TRANSFER 2.5
#endif
#ifndef EIGHTBALL_EG_BALL_RESTITUTION
#define EIGHTBALL_EG_BALL_RESTITUTION 0.97
#endif
#ifndef EIGHTBALL_EG_CUSHION_NORMAL
#define EIGHTBALL_EG_CUSHION_NORMAL 0.79
#endif
#ifndef EIGHTBALL_EG_CUSHION_TANGENT_GAIN
#define EIGHTBALL_EG_CUSHION_TANGENT_GAIN 0.166
#endif
#ifndef EIGHTBALL_EG_CUSHION_FRICTION
#define EIGHTBALL_EG_CUSHION_FRICTION 0.09
#endif
#ifndef EIGHTBALL_EG_CUSHION_ROLL_INERTIA
#define EIGHTBALL_EG_CUSHION_ROLL_INERTIA 6.0
#endif
#ifndef EIGHTBALL_EG_CUSHION_SPIN_COUPLING
#define EIGHTBALL_EG_CUSHION_SPIN_COUPLING -0.533
#endif
#ifndef EIGHTBALL_EG_CUSHION_SPIN_RETENTION
#define EIGHTBALL_EG_CUSHION_SPIN_RETENTION 0.958
#endif
#ifndef EIGHTBALL_EG_POCKET_RADIUS
#define EIGHTBALL_EG_POCKET_RADIUS 8.5
#endif
#ifndef EIGHTBALL_EG_INITIAL_SURFACE_SPEED
#define EIGHTBALL_EG_INITIAL_SURFACE_SPEED 0.0
#endif
#ifndef EIGHTBALL_EG_MAX_LAUNCH_SPEED
#define EIGHTBALL_EG_MAX_LAUNCH_SPEED 663.06
#endif
#ifndef EIGHTBALL_EG_HORIZON
#define EIGHTBALL_EG_HORIZON 15.0
#endif
#ifndef EIGHTBALL_EG_AIM_PREVIEW_POWER
#define EIGHTBALL_EG_AIM_PREVIEW_POWER 0.50
#endif
static const double kGuidelineLaunchScale = EIGHTBALL_EG_LAUNCH_SCALE;
static const double kGuidelineLaunchOffset = EIGHTBALL_EG_LAUNCH_OFFSET;
static const double kGuidelineSlideDecel = EIGHTBALL_EG_SLIDE_DECEL;
static const double kGuidelineRollDecel = EIGHTBALL_EG_ROLL_DECEL;
static const double kGuidelineSpinTransfer = EIGHTBALL_EG_SPIN_TRANSFER;
static const double kGuidelineBallRestitution = EIGHTBALL_EG_BALL_RESTITUTION;
static const double kGuidelineCushionNormal = EIGHTBALL_EG_CUSHION_NORMAL;
static const double kGuidelineCushionTangentGain = EIGHTBALL_EG_CUSHION_TANGENT_GAIN;
static const double kGuidelineCushionFriction = EIGHTBALL_EG_CUSHION_FRICTION;
static const double kGuidelineCushionRollInertia = EIGHTBALL_EG_CUSHION_ROLL_INERTIA;
static const double kGuidelineCushionSpinCoupling = EIGHTBALL_EG_CUSHION_SPIN_COUPLING;
static const double kGuidelineCushionSpinRetention = EIGHTBALL_EG_CUSHION_SPIN_RETENTION;
static const double kGuidelinePocketRadius = EIGHTBALL_EG_POCKET_RADIUS;
static const double kGuidelineInitialSurfaceSpeed = EIGHTBALL_EG_INITIAL_SURFACE_SPEED;
static const double kGuidelineMaxLaunchSpeed = EIGHTBALL_EG_MAX_LAUNCH_SPEED;
static const double kGuidelineHorizon = EIGHTBALL_EG_HORIZON;
static const int kGuidelineMaxSteps = (int)(kGuidelineHorizon / kForecastStepSeconds);
static const double kGuidelineAimOnlyPreviewPower = EIGHTBALL_EG_AIM_PREVIEW_POWER;
static_assert(EIGHTBALL_EG_AIM_PREVIEW_POWER > 0.0 && EIGHTBALL_EG_AIM_PREVIEW_POWER <= 1.0,
              "aim-only preview power must be a positive sampled-power range value");

// Render measurements in UIKit points for the v8.8.0 overlay. They are kept
// here, beside the pure marker policy, so telemetry and drawing share one
// definition. Pocket-zone rings surround the visible pocket opening and never
// imply that a predicted pocket candidate is a guaranteed pot.
static const double kGuidelineEndpointFilledRadiusPoints = 6.2;
static const double kGuidelineEndpointOutlineRadiusPoints = 7.4;
static const double kGuidelineEndpointOutlineStrokePoints = 2.6;
static const double kGuidelinePocketGreenRadiusPoints = 20.5;
static const double kGuidelinePocketGreenWithRedRadiusPoints = 16.5;
static const double kGuidelinePocketRedRadiusPoints = 22.0;
static const double kGuidelinePocketZoneStrokePoints = 3.4;

// The observed first-frame velocities from fifteen shots in the supplied
// v8.6.3 traces follow v = 663.06 * (1 - sqrt(1 - power)), the relation first
// measured on the v6 catalogue. Power reaches 1.0 at 663.06 units/s.
inline double GuidelineLaunchSpeed(double power) {
    if (!(power > 0.0)) return 0.0;
    if (power > 1.0) power = 1.0;
    const double speed = kGuidelineLaunchScale * (1.0 - std::sqrt(1.0 - power)) + kGuidelineLaunchOffset;
    if (!(speed > 0.0)) return 0.0;
    return speed > kGuidelineMaxLaunchSpeed ? kGuidelineMaxLaunchSpeed : speed;
}

// Raw aiming telemetry (four supplied traces) separates two questions that
// v8.8.1 had merged. hasEnteredPlayerTurn is nonzero only for the local
// player's turns; it is zero on opponent turns even when the visual cue is
// driven by the opponent AI. cue.powerMode, by contrast, is zero throughout
// ordinary local aiming and becomes one when the release slider is touched.
// Cue.enabled, cue.aimEnabled and cue.inputActive are all on for local aiming
// before that touch and drop together at launch. Gate on the player's live cue,
// never on the power slider or the power value.
inline bool GuidelinePlayerOneIsUsingCue(double gameMode,
                                         double hasEnteredPlayerTurn,
                                         double cueEnabled,
                                         double aimEnabled,
                                         double inputActive) {
    if (!std::isfinite(gameMode) || (gameMode != 5.0 && gameMode != 7.0)) return false;
    const bool localTurn = std::isfinite(hasEnteredPlayerTurn) && hasEnteredPlayerTurn != 0.0;
    const bool cueEnabledNow = std::isfinite(cueEnabled) && cueEnabled != 0.0;
    const bool aimEnabledNow = std::isfinite(aimEnabled) && aimEnabled != 0.0;
    const bool inputActiveNow = std::isfinite(inputActive) && inputActive != 0.0;
    return localTurn && cueEnabledNow && aimEnabledNow && inputActiveNow;
}

// A potted ball is still sampled in raw state 4 while it sits outside the
// rails in the pocket/tray animation. That is a finished table state, not a
// live transition. Only non-stable balls not yet provably clear of the
// playing area delay a pre-shot rollout; the broader transitionalCount stays
// intact as an analyzer fact and for diagnostics.
inline bool GuidelineTableIsSettledForAim(const Analysis &analysis) {
    return analysis.snapshotValid && analysis.geometryValid &&
        (analysis.warnings & kWarningBallOutsidePlayingArea) == 0 &&
        analysis.movingBallCount == 0 && analysis.inPlayTransitionalCount == 0 &&
        analysis.trackedBallCount > 0;
}

// The analyzer retains a stopped ball's final trail as diagnostic history.
// That is useful evidence, not a line for the live overlay: only a trail whose
// ball is rolling in the current accepted frame may be painted.
inline bool GuidelineShouldPaintObservedTrail(const Track &track) {
    return track.onTable && track.moving && track.trailCount >= 2 &&
        track.trailCount <= kTrailCapacity;
}

// A sampled power of zero really is a zero-speed shot, so the physics rollout
// keeps its exact zero-speed behaviour. The display needs a direction before
// the player touches the release slider, though; it uses this explicitly
// labelled aim-only preview effort until a positive sampled power exists.
// Non-finite and out-of-range inputs pass through unchanged for rejection.
inline double GuidelineRolloutPower(double sampledPower, bool *usesAimOnlyPreview) {
    if (usesAimOnlyPreview) *usesAimOnlyPreview = false;
    if (std::isfinite(sampledPower) && sampledPower == 0.0) {
        if (usesAimOnlyPreview) *usesAimOnlyPreview = true;
        return kGuidelineAimOnlyPreviewPower;
    }
    return sampledPower;
}

struct PreShotForecast {
    bool valid;
    bool completed;
    bool timedOut;
    uint32_t problems;
    uint64_t sampleNo;
    double aimRadians;
    // power is the rollout input (sampled or labelled preview). sampledPower
    // and aimOnlyPreview keep the measured input and the substitution distinct.
    double power;
    double sampledPower;
    bool aimOnlyPreview;
    double launchSpeed;
    int onTableCount;
    int pathCount;
    int movingPathCount;
    int restingCount;
    int completedPathCount;
    int pocketCandidateCount;
    int unresolvedCount;
    int steps;
    double simulatedSeconds;
    ForecastTrajectory paths[kMaxBalls];
    // Rule annotations for the six sampled pockets. These describe predicted
    // pocket candidates, not probabilities. A pocket may carry both bits when
    // the rollout predicts both a legal and an illegal ball entering it.
    int pocketZoneShooterGroup;
    bool pocketZoneRulesEvaluated;
    bool pocketZoneOpenTable;
    bool pocketZoneEightLegal;
    int legalPocketCandidateCount;
    int illegalPocketCandidateCount;
    unsigned char pocketZoneMask[kMaxPockets];
    Vec2 pocketZoneCenters[kMaxPockets];
};

namespace guideline_detail {
using namespace forecast_detail;

inline void EnsureRestingPoint(ForecastTrajectory &path, Vec2 p) {
    if (path.pointCount == 0) {
        path.points[0] = p;
        path.pointSeconds[0] = 0.0;
        path.pointCount = 1;
    }
}

inline void StartMoving(PreShotForecast &out, const Body &body, double seconds) {
    if (body.number < 0 || body.number >= kMaxBalls) return;
    ForecastTrajectory &path = out.paths[body.number];
    if (path.outcome != kGuidelineResting) return;
    path.outcome = kForecastTimeLimit;
    path.predictedSeconds = seconds;
    out.movingPathCount++;
    out.restingCount--;
}

inline void AddPathPoint(ForecastTrajectory &path, Vec2 p, double seconds) {
    // AddPoint drops an unchanged sample; always move the last point for the
    // terminal position so the endpoint and the drawn marker agree.
    if (path.pointCount == 0) {
        path.points[0] = p;
        path.pointSeconds[0] = seconds;
        path.pointCount = 1;
        return;
    }
    const Vec2 last = path.points[path.pointCount - 1];
    if (std::fabs(last.x - p.x) + std::fabs(last.y - p.y) < 1.0e-7) {
        // The terminal point can coincide with the last cadence sample. Move
        // that sample to the exact final time/position so endpoint markers
        // and the last drawn point never disagree by a substep.
        if (seconds >= path.pointSeconds[path.pointCount - 1]) {
            path.points[path.pointCount - 1] = p;
            path.pointSeconds[path.pointCount - 1] = seconds;
        }
        return;
    }
    AddPoint(path, p, seconds);
}

} // namespace guideline_detail

// Clears the previous forecast on every entry, including rejected input.
inline void PredictEngineeredGuidelines(const Analysis &analysis,
                                        double aimRadians,
                                        double power,
                                        PreShotForecast *output) {
    if (!output) return;
    std::memset(output, 0, sizeof(*output));
    output->sampleNo = analysis.sampleNo;
    output->aimRadians = aimRadians;
    output->power = power;
    output->sampledPower = power;
    output->aimOnlyPreview = false;
    uint32_t problems = kForecastProblemNone;
    if (!analysis.snapshotValid) problems |= kForecastProblemSnapshot;
    if (!analysis.geometryValid || !IsValidTableGeometry(analysis.geometry)) {
        problems |= kForecastProblemGeometry;
    }
    if (analysis.snapshotValid &&
        (analysis.warnings & kWarningBallOutsidePlayingArea) != 0) {
        problems |= kForecastProblemUnsettled;
    }
    if (!std::isfinite(aimRadians) || aimRadians < -1.0e-9 ||
        aimRadians > 6.28318530717958647693 + 1.0e-9) {
        problems |= kForecastProblemInput;
    }
    if (!std::isfinite(power) || power < 0.0 || power > 1.0) {
        problems |= kForecastProblemInput;
    }
    for (int i = 0; i < kMaxBalls; i++) output->paths[i].number = i;
    if (problems != kForecastProblemNone) {
        output->problems = problems;
        return;
    }

    using namespace guideline_detail;
    Body bodies[kMaxBalls];
    std::memset(bodies, 0, sizeof(bodies));
    const TableGeometry &g = analysis.geometry;
    for (int i = 0; i < kMaxBalls; i++) {
        const Track &track = analysis.tracks[i];
        output->paths[i].number = i;
        output->paths[i].pocketIndex = -1;
        output->paths[i].outcome = kGuidelineResting;
        const bool available = track.number == i && track.observed && track.onTable;
        if (!available) continue;
        if (!IsFinite(track.x) || !IsFinite(track.y) || !IsFinite(track.vx) ||
            !IsFinite(track.vy) || !IsFinite(track.surfaceVelocity.x) ||
            !IsFinite(track.surfaceVelocity.y) || !IsFinite(track.radius) ||
            track.radius < kMinRadius || track.radius > kMaxRadius ||
            !std::isfinite(track.speed) ||
            std::fabs(track.x) > 100000.0 || std::fabs(track.y) > 100000.0 ||
            track.speed > kMaxPlausibleSpeed) {
            output->problems |= kForecastProblemInput;
            break;
        }
        if (track.moving) {
            output->problems |= kForecastProblemUnsettled;
            break;
        }
        const bool inside = track.x - track.radius >= g.minX - 1.0e-6 &&
                            track.x + track.radius <= g.maxX + 1.0e-6 &&
                            track.y - track.radius >= g.minY - 1.0e-6 &&
                            track.y + track.radius <= g.maxY + 1.0e-6;
        if (!inside) {
            output->problems |= kForecastProblemInput;
            break;
        }
        Body &body = bodies[i];
        body.number = i;
        body.inPlay = true;
        body.mouthPocket = -1;
        body.radius = track.radius;
        body.p.x = track.x;
        body.p.y = track.y;
        body.mode = kStationary;
        ForecastTrajectory &path = output->paths[i];
        path.hasPath = true;
        path.outcome = kGuidelineResting;
        path.scope = kForecastScopeDirect;
        path.predictedSeconds = 0.0;
        path.end = body.p;
        EnsureRestingPoint(path, body.p);
        output->onTableCount++;
        output->pathCount++;
        output->restingCount++;
    }
    if (output->problems != kForecastProblemNone || !bodies[0].inPlay) {
        const uint64_t sampleNo = output->sampleNo;
        const uint32_t bits = output->problems != kForecastProblemNone
            ? output->problems : (uint32_t)kForecastProblemInput;
        std::memset(output, 0, sizeof(*output));
        output->sampleNo = sampleNo;
        output->problems = bits;
        for (int i = 0; i < kMaxBalls; i++) output->paths[i].number = i;
        return;
    }
    output->valid = true;
    output->completed = true;
    const double launchSpeed = GuidelineLaunchSpeed(power);
    output->launchSpeed = launchSpeed;
    if (!(launchSpeed > 0.0)) {
        output->completedPathCount = output->restingCount;
        return;
    }

    Body &cue = bodies[0];
    cue.v.x = std::cos(aimRadians) * launchSpeed;
    cue.v.y = std::sin(aimRadians) * launchSpeed;
    cue.s = Scale(cue.v, kGuidelineInitialSurfaceSpeed / launchSpeed);
    cue.mode = Length(Sub(cue.v, cue.s)) > kForecastSlipEpsilon ? kSliding : kRolling;
    if (cue.mode == kRolling) cue.s = cue.v;
    StartMoving(*output, cue, 0.0);
    output->completed = false;

    int steps = 0;
    double elapsed = 0.0;
    const double dt = kForecastStepSeconds;
    // Vertical-axis spin does not drive table contact, but a cushion's tangent
    // impulse generates it and its next impact reads it back. Measured rails
    // couple translation and sidespin with the opposite sign on facing rails.
    double sidespin[kMaxBalls] = {};
    bool anyMoving = true;
    while (anyMoving && steps < kGuidelineMaxSteps) {
        anyMoving = false;
        const double eventTime = (double)(steps + 1) * dt;
        for (int i = 0; i < kMaxBalls; i++) {
            Body &b = bodies[i];
            if (!b.inPlay || b.mode == kStationary) continue;
            anyMoving = true;
            ForecastTrajectory &path = output->paths[i];
            double remaining = dt;
            int guard = 0;
            while (remaining > 1.0e-12 && guard++ < 8) {
                if (b.mode == kRolling) {
                    const double speed = Length(b.v);
                    if (speed <= 1.0e-10) {
                        b.v.x = b.v.y = b.s.x = b.s.y = 0.0;
                        b.mode = kStationary;
                        path.outcome = kForecastStop;
                        path.predictedSeconds = elapsed + (dt - remaining);
                        path.end = b.p;
                        break;
                    }
                    const double stopTime = speed / kGuidelineRollDecel;
                    const double h = std::min(remaining, stopTime);
                    b.acceleration = Scale(b.v, -kGuidelineRollDecel / speed);
                    b.p = Add(b.p, Add(Scale(b.v, h), Scale(b.acceleration, 0.5 * h * h)));
                    b.v = Add(b.v, Scale(b.acceleration, h));
                    b.s = b.v;
                    remaining -= h;
                    if (h >= stopTime - 1.0e-12) {
                        b.v.x = b.v.y = b.s.x = b.s.y = 0.0;
                        b.mode = kStationary;
                        path.outcome = kForecastStop;
                        path.predictedSeconds = elapsed + (dt - remaining);
                        path.end = b.p;
                        break;
                    }
                } else {
                    const Vec2 slip = Sub(b.v, b.s);
                    const double slipSpeed = Length(slip);
                    if (slipSpeed <= kForecastSlipEpsilon) {
                        b.s = b.v;
                        b.mode = kRolling;
                        continue;
                    }
                    const double releaseTime = slipSpeed /
                        ((1.0 + kGuidelineSpinTransfer) * kGuidelineSlideDecel);
                    const double h = std::min(remaining, releaseTime);
                    b.acceleration = Scale(slip, -kGuidelineSlideDecel / slipSpeed);
                    b.p = Add(b.p, Add(Scale(b.v, h), Scale(b.acceleration, 0.5 * h * h)));
                    b.v = Add(b.v, Scale(b.acceleration, h));
                    b.s = Sub(b.s, Scale(b.acceleration, kGuidelineSpinTransfer * h));
                    remaining -= h;
                    if (h >= releaseTime - 1.0e-12) {
                        b.s = b.v;
                        b.mode = kRolling;
                    }
                }
            }
        }

        // Capture is checked before the rail response because the six live
        // pocket centres lie outside the playing rectangle.
        for (int i = 0; i < kMaxBalls; i++) {
            Body &b = bodies[i];
            if (!b.inPlay) continue;
            int captured = -1;
            for (int p = 0; p < kMaxPockets; p++) {
                if (Length(Sub(b.p, g.pocketCenters[p])) <= kGuidelinePocketRadius) { captured = p; break; }
            }
            if (captured >= 0) {
                if (b.mode == kStationary) continue;
                b.inPlay = false;
                b.mode = kStationary;
                ForecastTrajectory &path = output->paths[i];
                path.outcome = kForecastPocketCandidate;
                path.pocketIndex = captured;
                path.end = b.p;
                path.predictedSeconds = eventTime;
                AddPathPoint(path, b.p, eventTime);
                output->pocketCandidateCount++;
                continue;
            }
            if (b.inPocketMouth) {
                const double distance = Length(Sub(b.p, g.pocketCenters[b.mouthPocket]));
                if (distance > b.mouthPreviousDistance + 1.0e-7) {
                    b.inPlay = false;
                    b.mode = kStationary;
                    ForecastTrajectory &path = output->paths[i];
                    path.outcome = kForecastRailUnresolved;
                    path.scope = kForecastScopeUnresolved;
                    path.end = b.p;
                    path.predictedSeconds = eventTime;
                    AddPathPoint(path, b.p, eventTime);
                    output->unresolvedCount++;
                    continue;
                }
                b.mouthPreviousDistance = distance;
            }
        }

        for (int i = 0; i < kMaxBalls; i++) {
            Body &b = bodies[i];
            if (!b.inPlay || b.inPocketMouth) continue;
            const double lowX = g.minX + b.radius;
            const double highX = g.maxX - b.radius;
            const double lowY = g.minY + b.radius;
            const double highY = g.maxY - b.radius;
            const bool outside = b.p.x < lowX - 1.0e-9 || b.p.x > highX + 1.0e-9 ||
                                 b.p.y < lowY - 1.0e-9 || b.p.y > highY + 1.0e-9;
            if (!outside) continue;
            int mouth = -1;
            const double vv = Dot(b.v, b.v);
            if (vv > 1.0e-12) {
                for (int p = 0; p < kMaxPockets; p++) {
                    const Vec2 d = Sub(g.pocketCenters[p], b.p);
                    const double approach = Dot(d, b.v);
                    if (approach <= 0.0 || Length(d) > 40.0) continue;
                    const double closestSquared = Dot(d, d) - approach * approach / vv;
                    if (closestSquared <= kGuidelinePocketRadius * kGuidelinePocketRadius) {
                        mouth = p;
                        break;
                    }
                }
            }
            if (mouth >= 0) {
                b.inPocketMouth = true;
                b.mouthPocket = mouth;
                b.mouthPreviousDistance = Length(Sub(b.p, g.pocketCenters[mouth]));
                continue;
            }
            bool hit = false;
            if (b.p.x < lowX - 1.0e-9 || b.p.x > highX + 1.0e-9) {
                const bool low = b.p.x < lowX;
                const double incomingX = b.v.x;
                const double incomingY = b.v.y;
                // Friction impulse is bounded by the normal impulse. It
                // reverses the contact slip only while the cone permits it.
                const double orientation = low ? -1.0 : 1.0;
                const double slip = incomingY + orientation * b.radius * sidespin[i];
                const double limit = kGuidelineCushionFriction * (1.0 + kGuidelineCushionNormal) * std::fabs(incomingX);
                double impulse = -kGuidelineCushionTangentGain * slip;
                if (impulse > limit) impulse = limit;
                if (impulse < -limit) impulse = -limit;
                b.p.x = low ? lowX : highX;
                b.v.x = -kGuidelineCushionNormal * incomingX;
                b.v.y = incomingY + impulse;
                sidespin[i] += orientation * (kGuidelineCushionRollInertia / b.radius) * impulse;
                b.s.x = kGuidelineCushionSpinCoupling * incomingX + kGuidelineCushionSpinRetention * b.s.x;
                hit = true;
            }
            if (b.p.y < lowY - 1.0e-9 || b.p.y > highY + 1.0e-9) {
                const bool low = b.p.y < lowY;
                const double incomingY = b.v.y;
                const double incomingX = b.v.x;
                const double orientation = low ? 1.0 : -1.0;
                const double slip = incomingX + orientation * b.radius * sidespin[i];
                const double limit = kGuidelineCushionFriction * (1.0 + kGuidelineCushionNormal) * std::fabs(incomingY);
                double impulse = -kGuidelineCushionTangentGain * slip;
                if (impulse > limit) impulse = limit;
                if (impulse < -limit) impulse = -limit;
                b.p.y = low ? lowY : highY;
                b.v.y = -kGuidelineCushionNormal * incomingY;
                b.v.x = incomingX + impulse;
                sidespin[i] += orientation * (kGuidelineCushionRollInertia / b.radius) * impulse;
                b.s.y = kGuidelineCushionSpinCoupling * incomingY + kGuidelineCushionSpinRetention * b.s.y;
                hit = true;
            }
            if (hit) {
                b.mode = Length(Sub(b.v, b.s)) > kForecastSlipEpsilon ? kSliding : kRolling;
                if (b.mode == kRolling) b.s = b.v;
                if (Length(b.v) <= 1.0e-10) {
                    b.mode = kStationary;
                    b.v = b.s = b.v;
                    output->paths[i].outcome = kForecastStop;
                    output->paths[i].predictedSeconds = eventTime;
                    output->paths[i].end = b.p;
                }
                output->paths[i].railContacts++;
                AddPathPoint(output->paths[i], b.p, eventTime);
            }
        }

        // Equal-mass hard-disk impulses settle a short propagation chain in
        // one step. Spin is unchanged by the impulse; table friction spins the
        // struck object up over the following steps.
        for (int pass = 0; pass < 12; pass++) {
            bool touched = false;
            for (int i = 0; i < kMaxBalls; i++) {
                Body &a = bodies[i];
                if (!a.inPlay) continue;
                for (int j = i + 1; j < kMaxBalls; j++) {
                    Body &b = bodies[j];
                    if (!b.inPlay) continue;
                    Vec2 delta = Sub(b.p, a.p);
                    double distance = Length(delta);
                    const double contact = a.radius + b.radius;
                    if (distance >= contact) continue;
                    Vec2 normal;
                    if (distance > 1.0e-10) {
                        normal = Scale(delta, 1.0 / distance);
                    } else {
                        const Vec2 relative = Sub(a.v, b.v);
                        const double rs = Length(relative);
                        normal = rs > 1.0e-10 ? Scale(relative, 1.0 / rs) : (Vec2){1.0, 0.0};
                        distance = 0.0;
                    }
                    const double approach = Dot(Sub(a.v, b.v), normal);
                    if (approach <= 0.0) continue;
                    StartMoving(*output, a, eventTime);
                    StartMoving(*output, b, eventTime);
                    AddPathPoint(output->paths[i], a.p, eventTime);
                    AddPathPoint(output->paths[j], b.p, eventTime);
                    const double impulse = 0.5 * (1.0 + kGuidelineBallRestitution) * approach;
                    a.v = Sub(a.v, Scale(normal, impulse));
                    b.v = Add(b.v, Scale(normal, impulse));
                    const Vec2 correction = Scale(normal, 0.5 * (contact - distance));
                    a.p = Sub(a.p, correction);
                    b.p = Add(b.p, correction);
                    a.mode = Length(Sub(a.v, a.s)) > kForecastSlipEpsilon ? kSliding : kRolling;
                    b.mode = Length(Sub(b.v, b.s)) > kForecastSlipEpsilon ? kSliding : kRolling;
                    if (a.mode == kRolling) a.s = a.v;
                    if (b.mode == kRolling) b.s = b.v;
                    output->paths[i].ballContacts++;
                    output->paths[j].ballContacts++;
                    touched = true;
                }
            }
            if (!touched) break;
        }

        for (int i = 0; i < kMaxBalls; i++) {
            const Body &b = bodies[i];
            ForecastTrajectory &path = output->paths[i];
            if (!b.inPlay || b.mode == kStationary || path.outcome == kGuidelineResting) continue;
            const double interval = b.mode == kSliding
                ? kForecastSlideSampleSeconds : kForecastRollSampleSeconds;
            if (eventTime - path.pointSeconds[path.pointCount - 1] >= interval - 1.0e-12) {
                AddPathPoint(path, b.p, eventTime);
            }
        }

        steps++;
        elapsed = (double)steps * dt;
        anyMoving = false;
        for (int i = 0; i < kMaxBalls; i++) {
            if (bodies[i].inPlay && bodies[i].mode != kStationary) anyMoving = true;
        }
    }
    output->steps = steps;
    output->simulatedSeconds = elapsed;
    output->timedOut = anyMoving;
    output->completed = !anyMoving && output->unresolvedCount == 0;
    output->completedPathCount = 0;
    for (int i = 0; i < kMaxBalls; i++) {
        const Body &b = bodies[i];
        ForecastTrajectory &path = output->paths[i];
        if (!path.hasPath) continue;
        path.end = b.p;
        if (anyMoving && b.inPlay && b.mode != kStationary) {
            path.outcome = kForecastTimeLimit;
            path.predictedSeconds = elapsed;
            AddPathPoint(path, b.p, elapsed);
        }
        if (path.outcome == kGuidelineResting || path.outcome == kForecastStop ||
            path.outcome == kForecastPocketCandidate || path.outcome == kForecastRailUnresolved) {
            AddPathPoint(path, b.p, path.predictedSeconds);
        }
        if (path.outcome == kForecastRailUnresolved) {
            path.scope = kForecastScopeUnresolved;
        } else if (path.ballContacts > 0) {
            path.scope = kForecastScopeBallContact;
        } else if (path.railContacts > 0) {
            path.scope = kForecastScopeRail;
        } else {
            path.scope = kForecastScopeDirect;
        }
        if (path.outcome == kGuidelineResting || path.outcome == kForecastStop ||
            path.outcome == kForecastPocketCandidate) {
            output->completedPathCount++;
        }
    }
    output->unresolvedCount = 0;
    for (int i = 0; i < kMaxBalls; i++) {
        if (output->paths[i].hasPath && output->paths[i].outcome == kForecastRailUnresolved) {
            output->unresolvedCount++;
        }
    }
    output->completed = !anyMoving && output->unresolvedCount == 0;
}

inline const char *GuidelineOutcomeName(int outcome) {
    switch (outcome) {
        case kGuidelineResting: return "resting";
        case kGuidelineLaunched: return "launched";
        case kForecastStop: return "stop";
        case kForecastPocketCandidate: return "pocket_candidate";
        case kForecastTimeLimit: return "time_limit";
        case kForecastRailUnresolved: return "rail_unresolved";
        default: return "unknown";
    }
}

// Endpoint marker style is a property of ball identity, not of trajectory or
// outcome: cue and solids 1-8 are filled; stripes 9-15 are outline-only.
enum GuidelineMarkerStyle {
    kGuidelineMarkerNone = 0,
    kGuidelineMarkerFilled = 1,
    kGuidelineMarkerOutline = 2,
};

inline int GuidelineMarkerStyleForBall(int number) {
    if (number == 0 || (number >= 1 && number <= 8)) return kGuidelineMarkerFilled;
    if (number >= 9 && number <= 15) return kGuidelineMarkerOutline;
    return kGuidelineMarkerNone;
}

// A terminal circle means a predicted final on-table resting position. Only
// completed stops and already-resting balls have one. A pocket candidate,
// a bounded-horizon time limit, and an unresolved rail exit do not. The
// returned point is the final point of the stroke, and its exact agreement
// with end is required: never paint a circle detached from its own path.
inline bool GuidelineTerminalRestMarker(const ForecastTrajectory &path, Vec2 *position) {
    if (!path.hasPath || path.number < 0 || path.number >= kMaxBalls) return false;
    if (path.outcome != kGuidelineResting && path.outcome != kForecastStop) return false;
    if (path.pointCount < 1 || path.pointCount > kForecastMaxPathPoints) return false;
    const Vec2 last = path.points[path.pointCount - 1];
    if (!IsFinitePoint(last) || !IsFinitePoint(path.end)) return false;
    if (last.x != path.end.x || last.y != path.end.y) return false;
    if (position) *position = last;
    return true;
}

inline const char *GuidelineMarkerStyleName(int style) {
    switch (style) {
        case kGuidelineMarkerFilled: return "filled";
        case kGuidelineMarkerOutline: return "outline";
        default: return "none";
    }
}

// The sampled player/opponent classification values use the same numeric
// vocabulary as ProbeBall.classification: 1 is solids, 2 is stripes. Any other
// value is treated as open/unassigned rather than guessing a private group.
enum GuidelineBallGroup {
    kGuidelineGroupOpenOrUnassigned = 0,
    kGuidelineGroupSolids = 1,
    kGuidelineGroupStripes = 2,
};

enum GuidelinePocketZoneBit {
    kGuidelinePocketZoneNone = 0,
    kGuidelinePocketZoneLegal = 1,
    kGuidelinePocketZoneIllegal = 2,
};

inline int GuidelineGroupFromClassification(double classification) {
    if (classification == 1.0) return kGuidelineGroupSolids;
    if (classification == 2.0) return kGuidelineGroupStripes;
    return kGuidelineGroupOpenOrUnassigned;
}

inline int GuidelineGroupForBallNumber(int number) {
    if (number >= 1 && number <= 7) return kGuidelineGroupSolids;
    if (number >= 9 && number <= 15) return kGuidelineGroupStripes;
    return kGuidelineGroupOpenOrUnassigned;
}

inline const char *GuidelineGroupName(int group) {
    switch (group) {
        case kGuidelineGroupSolids: return "solids";
        case kGuidelineGroupStripes: return "stripes";
        default: return "open_or_unassigned";
    }
}

inline const char *GuidelinePocketZoneName(int bits) {
    switch (bits & (kGuidelinePocketZoneLegal | kGuidelinePocketZoneIllegal)) {
        case kGuidelinePocketZoneLegal: return "legal";
        case kGuidelinePocketZoneIllegal: return "illegal";
        case (kGuidelinePocketZoneLegal | kGuidelinePocketZoneIllegal): return "legal_and_illegal";
        default: return "none";
    }
}

// Replace the displayed forecast as one value. A valid candidate is published
// whole; a rejected or unavailable candidate clears the old display whole.
// There is deliberately no retention path: geometry from a previous aim,
// power or shot must never be drawn as the forecast for the current one.
// The caller passes null when aiming is not active and the snapshot is no
// longer a usable representation of the table.
inline bool CommitValidGuidelineForecast(PreShotForecast *display, const PreShotForecast *candidate) {
    if (!display) return false;
    if (!candidate || !candidate->valid) {
        std::memset(display, 0, sizeof(*display));
        return false;
    }
    std::memcpy(display, candidate, sizeof(*display));
    return true;
}

// Classify the predicted pocket candidates for the shooter. The table is open
// when the sampled group is zero: coloured balls are legal, the eight is not.
// Once assigned, only the shooter's group is legal; the eight becomes legal
// for annotation when none of that group was on table at rollout start. The
// cue ball is always an illegal scratch. This deliberately does not promote
// the eight mid-rollout after a predicted clearance of the last group ball.
// The function is pure, idempotent and clears annotations on invalid output.
inline void AnnotateGuidelinePocketZones(PreShotForecast *forecast,
                                         const TableGeometry &geometry,
                                         int shooterGroup) {
    if (!forecast) return;
    forecast->pocketZoneShooterGroup = kGuidelineGroupOpenOrUnassigned;
    forecast->pocketZoneRulesEvaluated = false;
    forecast->pocketZoneOpenTable = false;
    forecast->pocketZoneEightLegal = false;
    forecast->legalPocketCandidateCount = 0;
    forecast->illegalPocketCandidateCount = 0;
    for (int p = 0; p < kMaxPockets; p++) {
        forecast->pocketZoneMask[p] = kGuidelinePocketZoneNone;
        forecast->pocketZoneCenters[p] = (Vec2){0.0, 0.0};
    }
    if (!forecast->valid) return;
    if (shooterGroup != kGuidelineGroupSolids && shooterGroup != kGuidelineGroupStripes) {
        shooterGroup = kGuidelineGroupOpenOrUnassigned;
    }
    int remaining[kMaxPockets] = {};
    for (int p = 0; p < geometry.pocketCount && p < kMaxPockets; p++) {
        if (!IsFinitePoint(geometry.pocketCenters[p])) return;
    }
    for (int n = 0; n < kMaxBalls; n++) {
        const ForecastTrajectory &path = forecast->paths[n];
        if (!path.hasPath || path.number != n) continue;
        const int group = GuidelineGroupForBallNumber(n);
        if (group == kGuidelineGroupSolids) remaining[kGuidelineGroupSolids]++;
        if (group == kGuidelineGroupStripes) remaining[kGuidelineGroupStripes]++;
    }
    const bool open = shooterGroup == kGuidelineGroupOpenOrUnassigned;
    const bool eightLegal = !open && remaining[shooterGroup] == 0;
    forecast->pocketZoneShooterGroup = shooterGroup;
    forecast->pocketZoneRulesEvaluated = true;
    forecast->pocketZoneOpenTable = open;
    forecast->pocketZoneEightLegal = eightLegal;
    for (int p = 0; p < geometry.pocketCount && p < kMaxPockets; p++) {
        forecast->pocketZoneCenters[p] = geometry.pocketCenters[p];
    }
    for (int n = 0; n < kMaxBalls; n++) {
        const ForecastTrajectory &path = forecast->paths[n];
        if (!path.hasPath || path.number != n || path.outcome != kForecastPocketCandidate) continue;
        if (path.pocketIndex < 0 || path.pocketIndex >= geometry.pocketCount ||
            path.pocketIndex >= kMaxPockets) continue;
        bool legal = false;
        if (n == 0) {
            legal = false;
        } else if (n == 8) {
            legal = eightLegal;
        } else if (open) {
            legal = GuidelineGroupForBallNumber(n) != kGuidelineGroupOpenOrUnassigned;
        } else {
            legal = GuidelineGroupForBallNumber(n) == shooterGroup;
        }
        if (legal) {
            forecast->pocketZoneMask[path.pocketIndex] |= kGuidelinePocketZoneLegal;
            forecast->legalPocketCandidateCount++;
        } else {
            forecast->pocketZoneMask[path.pocketIndex] |= kGuidelinePocketZoneIllegal;
            forecast->illegalPocketCandidateCount++;
        }
    }
}

} // namespace eightball_r4
#endif
