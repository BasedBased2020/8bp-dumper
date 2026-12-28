// R4B read-only trajectory preview. Pure C++11: no game reads, UIKit, I/O,
// allocation, wall-clock calls or writes. The input is a validated Analysis
// snapshot. Output is a forecast in the same topology coordinates as the map;
// it is never projected onto the game view and never fed back into the game.
#ifndef EIGHTBALL_TRAJECTORY_PREDICTION_H
#define EIGHTBALL_TRAJECTORY_PREDICTION_H

#include "TableAnalysis.h"

namespace eightball_r4 {

static const int kForecastMaxPathPoints = 128;
static const double kForecastSlideSampleSeconds = 1.0 / 60.0;
static const double kForecastRollSampleSeconds = 0.125;
// Production uses 15 seconds. The pure host time-limit fixture may compile
// this header with a shorter horizon; the shipped ObjC++ build never does.
#ifndef EIGHTBALL_FORECAST_MAX_SECONDS
#define EIGHTBALL_FORECAST_MAX_SECONDS 15.0
#endif
static const double kForecastMaxSeconds = EIGHTBALL_FORECAST_MAX_SECONDS;
// Fine steps resolve the millisecond-scale propagation through a rack of
// nearly touching balls; coarser steps delivered impulses late and over-sped
// the far corner balls.
static const double kForecastStepSeconds = 1.0 / 2400.0;
static const int kForecastMaxSteps = (int)(kForecastMaxSeconds / kForecastStepSeconds);

// Coefficients estimated from the first device trace (R4B evidence report).
// Sliding deceleration spans 191-196 units/s^2 across the measured sliding
// balls; 193 is an evidence-weighted value, not an exact per-shot constant.
// The 2.5 ratio is the solid-sphere torque constant. These are model
// coefficients, not a claim that the game runs this integrator.
static const double kForecastSlideDecel = 193.0;
static const double kForecastRollDecel = 10.9;
static const double kForecastSpinTransfer = 2.5;
static const double kForecastSlipEpsilon = 0.15;

// Collision and pocket coefficients are initial estimates. A one-dimensional
// sweep of ball restitution over 0.50-0.95 did not remove the rack divergence.
// One trace is not a calibration set; the evidence scorecard measures how far
// these coefficients carry across shots and cushions.
static const double kForecastBallRestitution = 0.85;
static const double kForecastCushionNormalRestitution = 0.79;
static const double kForecastCushionTangentRetention = 0.84;
static const double kForecastCushionSpinNormalRetention = 0.35;
static const double kForecastCushionSpinTangentRetention = 0.95;
static const double kForecastPocketCaptureRadius = 8.5;

enum ForecastProblemBits {
    kForecastProblemNone = 0,
    kForecastProblemSnapshot = 1u << 0,
    kForecastProblemGeometry = 1u << 1,
    kForecastProblemUnsettled = 1u << 2,
    kForecastProblemInput = 1u << 3,
};

enum ForecastOutcome {
    kForecastNotMoving = 0,
    kForecastStop = 1,
    kForecastPocketCandidate = 2,
    kForecastTimeLimit = 3,
    kForecastRailUnresolved = 4,
};

// Descriptive model complexity, not a probability or calibrated confidence.
enum ForecastScope {
    kForecastScopeNone = 0,
    kForecastScopeDirect = 1,
    kForecastScopeRail = 2,
    kForecastScopeBallContact = 3,
    kForecastScopeUnresolved = 4,
};

struct ForecastTrajectory {
    int number;
    bool hasPath;
    int outcome;
    int scope;
    int pocketIndex;
    int ballContacts;
    int railContacts;
    double predictedSeconds;
    Vec2 end;
    int pointCount;
    bool pointsTruncated;
    Vec2 points[kForecastMaxPathPoints];
    double pointSeconds[kForecastMaxPathPoints];
};

struct TrajectoryForecast {
    bool valid;
    bool completed;
    bool timedOut;
    uint32_t problems;
    uint64_t sampleNo;
    int inputMovingCount;
    int pathCount;
    int completedPathCount;
    int pocketCandidateCount;
    int unresolvedCount;
    int steps;
    double simulatedSeconds;
    ForecastTrajectory paths[kMaxBalls];
};

namespace forecast_detail {

enum MotionMode {
    kStationary = 0,
    kSliding = 1,
    kRolling = 2,
};

struct Body {
    int number;
    bool inPlay;
    bool inPocketMouth;
    int mouthPocket;
    double mouthPreviousDistance;
    double radius;
    Vec2 p;
    Vec2 v;
    Vec2 s;
    Vec2 acceleration;
    int mode;
};

inline double Length(Vec2 a) {
    return std::sqrt(a.x * a.x + a.y * a.y);
}

inline Vec2 Scale(Vec2 a, double k) {
    Vec2 r = {a.x * k, a.y * k};
    return r;
}

inline Vec2 Add(Vec2 a, Vec2 b) {
    Vec2 r = {a.x + b.x, a.y + b.y};
    return r;
}

inline Vec2 Sub(Vec2 a, Vec2 b) {
    Vec2 r = {a.x - b.x, a.y - b.y};
    return r;
}

inline double Dot(Vec2 a, Vec2 b) {
    return a.x * b.x + a.y * b.y;
}

inline void AddPoint(ForecastTrajectory &path, Vec2 p, double seconds) {
    if (!path.hasPath) return;
    if (path.pointCount > 0) {
        const Vec2 last = path.points[path.pointCount - 1];
        if (std::fabs(last.x - p.x) + std::fabs(last.y - p.y) < 1.0e-7) return;
    }
    if (path.pointCount < kForecastMaxPathPoints) {
        path.pointSeconds[path.pointCount] = seconds;
        path.points[path.pointCount++] = p;
    } else {
        path.points[kForecastMaxPathPoints - 1] = p;
        path.pointSeconds[kForecastMaxPathPoints - 1] = seconds;
        path.pointsTruncated = true;
    }
}

inline void BeginPath(TrajectoryForecast &forecast, Body &body, double seconds) {
    if (body.number < 0 || body.number >= kMaxBalls) return;
    ForecastTrajectory &path = forecast.paths[body.number];
    if (path.hasPath) return;
    path.hasPath = true;
    path.outcome = kForecastTimeLimit;
    path.pointCount = 1;
    path.points[0] = body.p;
    path.pointSeconds[0] = seconds;
    forecast.pathCount++;
}

} // namespace forecast_detail

// Runs the whole forecast from the supplied snapshot. The previous forecast is
// cleared first, including on rejection, so no old path survives bad input.
inline void PredictTrajectories(const Analysis &analysis, TrajectoryForecast *output) {
    if (!output) return;
    std::memset(output, 0, sizeof(*output));
    output->sampleNo = analysis.sampleNo;
    uint32_t problems = kForecastProblemNone;
    if (!analysis.snapshotValid) problems |= kForecastProblemSnapshot;
    if (!analysis.geometryValid || !IsValidTableGeometry(analysis.geometry)) {
        problems |= kForecastProblemGeometry;
    }
    // State 2/4 objects are sink or rail animations, not rolling obstacles, and
    // are already absent from Track. A stable reading outside the playing rect
    // is inconsistent input, so withhold the whole preview for that interval.
    if (analysis.snapshotValid &&
        (analysis.warnings & kWarningBallOutsidePlayingArea) != 0) {
        problems |= kForecastProblemUnsettled;
    }
    if (problems != kForecastProblemNone) {
        output->problems = problems;
        return;
    }

    forecast_detail::Body bodies[kMaxBalls];
    std::memset(bodies, 0, sizeof(bodies));
    const TableGeometry &g = analysis.geometry;
    int movingInputs = 0;
    for (int i = 0; i < kMaxBalls; i++) {
        const Track &track = analysis.tracks[i];
        output->paths[i].number = i;
        output->paths[i].pocketIndex = -1;
        const bool available = track.number == i && track.observed && track.onTable;
        if (!available) continue;
        if (!IsFinite(track.x) || !IsFinite(track.y) || !IsFinite(track.vx) ||
            !IsFinite(track.vy) || !IsFinite(track.surfaceVelocity.x) ||
            !IsFinite(track.surfaceVelocity.y) || !IsFinite(track.radius) ||
            track.radius < kMinRadius || track.radius > kMaxRadius ||
            std::fabs(track.x) > 100000.0 || std::fabs(track.y) > 100000.0 ||
            track.speed > kMaxPlausibleSpeed) {
            output->problems |= kForecastProblemInput;
            return;
        }
        forecast_detail::Body &body = bodies[i];
        body.number = i;
        body.inPlay = true;
        body.radius = track.radius;
        body.p.x = track.x;
        body.p.y = track.y;
        body.v.x = track.vx;
        body.v.y = track.vy;
        body.s = track.surfaceVelocity;
        const bool inside = track.x - track.radius >= g.minX - 1.0e-6 &&
                            track.x + track.radius <= g.maxX + 1.0e-6 &&
                            track.y - track.radius >= g.minY - 1.0e-6 &&
                            track.y + track.radius <= g.maxY + 1.0e-6;
        if (!inside) {
            output->problems |= kForecastProblemInput;
            return;
        }
        body.mouthPocket = -1;
        const double slip = forecast_detail::Length(
            forecast_detail::Sub(body.v, body.s));
        if (track.moving && track.speed > 0.0) {
            movingInputs++;
            body.mode = slip > kForecastSlipEpsilon
                ? forecast_detail::kSliding : forecast_detail::kRolling;
            if (body.mode == forecast_detail::kRolling) body.s = body.v;
            forecast_detail::BeginPath(*output, body, 0.0);
        } else {
            body.mode = forecast_detail::kStationary;
            body.v.x = 0.0;
            body.v.y = 0.0;
            body.s = body.v;
        }
    }
    if (output->problems != kForecastProblemNone) {
        TrajectoryForecast rejected = *output;
        std::memset(output, 0, sizeof(*output));
        output->sampleNo = rejected.sampleNo;
        output->problems = rejected.problems;
        for (int i = 0; i < kMaxBalls; i++) output->paths[i].number = i;
        return;
    }
    output->valid = true;
    output->inputMovingCount = movingInputs;
    output->completed = true;
    if (movingInputs == 0) {
        for (int i = 0; i < kMaxBalls; i++) output->paths[i].pocketIndex = -1;
        return;
    }

    using namespace forecast_detail;
    int steps = 0;
    double elapsed = 0.0;
    const double dt = kForecastStepSeconds;
    bool anyMoving = true;
    while (anyMoving && steps < kForecastMaxSteps) {
        anyMoving = false;
        const double eventTime = (double)(steps + 1) * dt;
        // Advance every in-play ball. A hit stationary ball starts its path on
        // contact below; stationary balls are still collision obstacles.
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
                        b.v.x = 0.0;
                        b.v.y = 0.0;
                        b.s = b.v;
                        b.mode = kStationary;
                        AddPoint(path, b.p, elapsed);
                        path.outcome = kForecastStop;
                        path.predictedSeconds = elapsed;
                        break;
                    }
                    const double stopTime = speed / kForecastRollDecel;
                    const double h = std::min(remaining, stopTime);
                    b.acceleration = Scale(b.v, -kForecastRollDecel / speed);
                    b.p = Add(b.p, Add(Scale(b.v, h),
                                      Scale(b.acceleration, 0.5 * h * h)));
                    b.v = Add(b.v, Scale(b.acceleration, h));
                    b.s = b.v;
                    remaining -= h;
                    if (h >= stopTime - 1.0e-12) {
                        b.v.x = 0.0;
                        b.v.y = 0.0;
                        b.s = b.v;
                        b.mode = kStationary;
                        AddPoint(path, b.p, elapsed + (dt - remaining));
                        path.outcome = kForecastStop;
                        path.predictedSeconds = elapsed + (dt - remaining);
                        break;
                    }
                } else {
                    const Vec2 slip = Sub(b.v, b.s);
                    const double slipSpeed = Length(slip);
                    if (slipSpeed <= kForecastSlipEpsilon) {
                        b.s = b.v;
                        b.mode = kRolling;
                        AddPoint(path, b.p, elapsed + (dt - remaining));
                        continue;
                    }
                    const double releaseTime = slipSpeed /
                        ((1.0 + kForecastSpinTransfer) * kForecastSlideDecel);
                    const double h = std::min(remaining, releaseTime);
                    b.acceleration = Scale(slip, -kForecastSlideDecel / slipSpeed);
                    b.p = Add(b.p, Add(Scale(b.v, h),
                                      Scale(b.acceleration, 0.5 * h * h)));
                    b.v = Add(b.v, Scale(b.acceleration, h));
                    b.s = Sub(b.s, Scale(b.acceleration, kForecastSpinTransfer * h));
                    remaining -= h;
                    if (h >= releaseTime - 1.0e-12) {
                        b.s = b.v;
                        b.mode = kRolling;
                        AddPoint(path, b.p, elapsed + (dt - remaining));
                    }
                }
            }
        }

        // Pocket capture is checked before cushion response: the live pocket
        // centres lie beyond the playing rectangle, in the rail openings.
        for (int i = 0; i < kMaxBalls; i++) {
            Body &b = bodies[i];
            if (!b.inPlay) continue;
            int captured = -1;
            for (int p = 0; p < kMaxPockets; p++) {
                const Vec2 d = Sub(b.p, g.pocketCenters[p]);
                if (Length(d) <= kForecastPocketCaptureRadius) { captured = p; break; }
            }
            if (captured >= 0) {
                if (b.mode == kStationary) {
                    // A resting ball is never silently removed from the rails.
                    b.mode = kStationary;
                    continue;
                }
                b.inPlay = false;
                b.mode = kStationary;
                ForecastTrajectory &path = output->paths[i];
                path.outcome = kForecastPocketCandidate;
                path.pocketIndex = captured;
                path.end = b.p;
                path.predictedSeconds = eventTime;
                AddPoint(path, b.p, eventTime);
                output->pocketCandidateCount++;
                continue;
            }
            if (b.inPocketMouth) {
                const Vec2 d = Sub(b.p, g.pocketCenters[b.mouthPocket]);
                const double distance = Length(d);
                if (distance > b.mouthPreviousDistance + 1.0e-7) {
                    // It cleared the mouth but missed the capture circle.
                    b.inPlay = false;
                    b.mode = kStationary;
                    ForecastTrajectory &path = output->paths[i];
                    path.outcome = kForecastRailUnresolved;
                    path.end = b.p;
                    path.scope = kForecastScopeUnresolved;
                    path.predictedSeconds = eventTime;
                    AddPoint(path, b.p, eventTime);
                    output->unresolvedCount++;
                    continue;
                }
                b.mouthPreviousDistance = distance;
            }
        }

        // Cushions. A mouth opening is allowed only when the ball's current
        // heading actually enters a pocket capture circle. A miss is marked
        // unresolved instead of inventing a continuing outside-table path.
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
                    if (closestSquared <= kForecastPocketCaptureRadius *
                                         kForecastPocketCaptureRadius) {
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
                b.p.x = b.p.x < lowX ? lowX : highX;
                b.v.x = -kForecastCushionNormalRestitution * b.v.x;
                b.v.y *= kForecastCushionTangentRetention;
                b.s.x *= kForecastCushionSpinNormalRetention;
                b.s.y *= kForecastCushionSpinTangentRetention;
                hit = true;
            }
            if (b.p.y < lowY - 1.0e-9 || b.p.y > highY + 1.0e-9) {
                b.p.y = b.p.y < lowY ? lowY : highY;
                b.v.y = -kForecastCushionNormalRestitution * b.v.y;
                b.v.x *= kForecastCushionTangentRetention;
                b.s.y *= kForecastCushionSpinNormalRetention;
                b.s.x *= kForecastCushionSpinTangentRetention;
                hit = true;
            }
            if (hit) {
                b.mode = Length(Sub(b.v, b.s)) > kForecastSlipEpsilon
                    ? kSliding : kRolling;
                if (b.mode == kRolling) b.s = b.v;
                if (Length(b.v) <= 1.0e-10) {
                    b.mode = kStationary;
                    b.v = b.s = b.v;
                }
                output->paths[i].railContacts++;
                AddPoint(output->paths[i], b.p, eventTime);
            }
        }

        // Equal-mass hard-disk impulses. Twelve passes settle a short contact
        // chain in one step without allocating. Spin is deliberately unchanged
        // by a ball-ball impulse; table friction then spins the object up.
        for (int pass = 0; pass < 12; pass++) {
            bool touched = false;
            for (int i = 0; i < kMaxBalls; i++) {
                Body &a = bodies[i];
                if (!a.inPlay) continue;
                for (int j = i + 1; j < kMaxBalls; j++) {
                    Body &b = bodies[j];
                    if (!b.inPlay) continue;
                    Vec2 delta = forecast_detail::Sub(b.p, a.p);
                    double distance = Length(delta);
                    const double contact = a.radius + b.radius;
                    if (distance >= contact) continue;
                    Vec2 normal;
                    if (distance > 1.0e-10) {
                        normal = forecast_detail::Scale(delta, 1.0 / distance);
                    } else {
                        const Vec2 relative = forecast_detail::Sub(a.v, b.v);
                        const double rs = Length(relative);
                        normal = rs > 1.0e-10
                            ? forecast_detail::Scale(relative, 1.0 / rs)
                            : (Vec2){1.0, 0.0};
                        distance = 0.0;
                    }
                    const double approach = forecast_detail::Dot(
                        forecast_detail::Sub(a.v, b.v), normal);
                    if (approach <= 0.0) continue;
                    BeginPath(*output, a, eventTime);
                    BeginPath(*output, b, eventTime);
                    const Vec2 contactA = a.p;
                    const Vec2 contactB = b.p;
                    AddPoint(output->paths[i], contactA, eventTime);
                    AddPoint(output->paths[j], contactB, eventTime);
                    const double impulse = 0.5 * (1.0 + kForecastBallRestitution) * approach;
                    a.v = forecast_detail::Sub(a.v, forecast_detail::Scale(normal, impulse));
                    b.v = forecast_detail::Add(b.v, forecast_detail::Scale(normal, impulse));
                    const Vec2 correction = forecast_detail::Scale(normal, 0.5 * (contact - distance));
                    a.p = forecast_detail::Sub(a.p, correction);
                    b.p = forecast_detail::Add(b.p, correction);
                    const double slipA = Length(forecast_detail::Sub(a.v, a.s));
                    const double slipB = Length(forecast_detail::Sub(b.v, b.s));
                    a.mode = slipA > kForecastSlipEpsilon ? kSliding : kRolling;
                    b.mode = slipB > kForecastSlipEpsilon ? kSliding : kRolling;
                    if (a.mode == kRolling) a.s = a.v;
                    if (b.mode == kRolling) b.s = b.v;
                    output->paths[i].ballContacts++;
                    output->paths[j].ballContacts++;
                    touched = true;
                }
            }
            if (!touched) break;
        }

        // Keep enough vertices for time interpolation and smooth curves. A
        // sliding path bends while spin catches up; a rolling path is straight
        // but decelerates, so its samples can be farther apart.
        for (int i = 0; i < kMaxBalls; i++) {
            const Body &b = bodies[i];
            ForecastTrajectory &path = output->paths[i];
            if (!b.inPlay || b.mode == kStationary || !path.hasPath || path.pointCount == 0) continue;
            const double interval = b.mode == kSliding
                ? kForecastSlideSampleSeconds : kForecastRollSampleSeconds;
            if (eventTime - path.pointSeconds[path.pointCount - 1] >= interval - 1.0e-12) {
                AddPoint(path, b.p, eventTime);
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
    for (int i = 0; i < kMaxBalls; i++) {
        const Body &b = bodies[i];
        ForecastTrajectory &path = output->paths[i];
        if (!path.hasPath) continue;
        path.end = b.p;
        if (anyMoving && b.inPlay && b.mode != kStationary) {
            path.outcome = kForecastTimeLimit;
            path.predictedSeconds = elapsed;
            AddPoint(path, b.p, elapsed);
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
        if (path.outcome == kForecastStop || path.outcome == kForecastPocketCandidate) {
            output->completedPathCount++;
        }
    }
    // Recount outcome categories here so counters cannot double-count.
    output->unresolvedCount = 0;
    for (int i = 0; i < kMaxBalls; i++) {
        if (output->paths[i].hasPath && output->paths[i].outcome == kForecastRailUnresolved) {
            output->unresolvedCount++;
        }
    }
    output->completed = !anyMoving && output->unresolvedCount == 0;
}

inline const char *ForecastOutcomeName(int outcome) {
    switch (outcome) {
        case kForecastNotMoving: return "not_moving";
        case kForecastStop: return "stop";
        case kForecastPocketCandidate: return "pocket_candidate";
        case kForecastTimeLimit: return "time_limit";
        case kForecastRailUnresolved: return "rail_unresolved";
    }
    return "unknown";
}

} // namespace eightball_r4

#endif
