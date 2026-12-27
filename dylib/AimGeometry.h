// Pure geometry for v7 automatic aim. No game addresses, no I/O, no side effects.
//
// Inputs use the table's right-handed physics coordinates and radians. The
// object-ball target is pocketAimPoints[i] from the live table properties
// (TenByFiveTableProperties or TenByFiveNarrowTableProperties):
// Table.isBallOverlappingAnyPocket: reads that same vector, and the confirmed
// 56.36.1 trace's potted-ball positions cluster around those six points.
#ifndef EIGHTBALL_AIM_GEOMETRY_H
#define EIGHTBALL_AIM_GEOMETRY_H

#include <cmath>
#include <cstddef>
#include <limits>

namespace eightball_aim_v7 {

static const double kPi = 3.14159265358979323846264338327950288;
static const double kTwoPi = 2.0 * kPi;
static const double kNoObstacleClearance = 1.0e30;
static const double kBoundsTolerance = 1.0e-6;
static const double kDegenerateEpsilon = 1.0e-9;
static const int kMaxBalls = 16;
static const int kMaxPockets = 6;

struct Vec2 {
    double x;
    double y;
};

struct BallInput {
    int number;       // 0 is the cue ball; 1...15 are object balls.
    int state;        // Observed active/on-table state is 1.
    Vec2 position;
    double radius;
};

struct TableInput {
    // Outer playing rectangle (the game's MCRect origin.x, origin.y, w, h).
    // Ball centres bounce at these limits inset by the ball radius.
    double minX;
    double maxX;
    double minY;
    double maxY;
    int pocketCount;
    Vec2 pocketCenters[kMaxPockets];   // diagnostic / provenance
    Vec2 pocketAimPoints[kMaxPockets]; // solver target, in the game's order
};

enum class Status {
    Ok = 0,
    InvalidTableGeometry,
    InvalidBallData,
    CueNotOnTable,
    TargetOutOfRange,
    TargetNotOnTable,
    PocketOutOfRange,
    CueOutsidePlayingArea,
    TargetOutsidePlayingArea,
    CueOverlapsTarget,
    CoincidentTargetAndAimPoint,
    ZeroGhostDistance,
    GhostOutsidePlayingArea,
    CutNotForward,
    CuePathBlocked,
    ObjectPathBlocked,
};

struct Solution {
    Status status = Status::InvalidTableGeometry;
    Vec2 cue = {0.0, 0.0};
    Vec2 target = {0.0, 0.0};
    Vec2 aimPoint = {0.0, 0.0};
    Vec2 ghost = {0.0, 0.0};
    Vec2 cueDirection = {0.0, 0.0};
    Vec2 objectDirection = {0.0, 0.0};
    double cueRadius = 0.0;
    double targetRadius = 0.0;
    double centerDistance = 0.0;      // cue centre to object-ball centre
    double objectDistance = 0.0;      // object centre to pocket aim point
    double ghostDistance = 0.0;       // cue centre to ghost centre
    double launchHeadingRad = 0.0;    // atan2 result, [-pi, pi]
    double launchHeadingNormalizedRad = 0.0; // [0, 2*pi)
    double cutAngleRad = 0.0;         // 0 = straight; (0, pi/2) = forward cut
    double cueClearance = kNoObstacleClearance;    // minimum surface gap
    double objectClearance = kNoObstacleClearance; // minimum surface gap
    int cueBlockingBall = -1;
    int objectBlockingBall = -1;
};

inline bool IsFinite(double value) {
    return std::isfinite(value) != 0;
}

inline bool IsFinitePoint(Vec2 p) {
    return IsFinite(p.x) && IsFinite(p.y);
}

inline double NormalizeRadians(double angle) {
    if (!IsFinite(angle)) return angle;
    double wrapped = std::fmod(angle, kTwoPi);
    if (wrapped < 0.0) wrapped += kTwoPi;
    if (wrapped >= kTwoPi) wrapped -= kTwoPi;
    return wrapped;
}

// Signed shortest rotation that takes `from` to `to`, in [-pi, pi].
inline double SignedAngleDelta(double from, double to) {
    return std::atan2(std::sin(to - from), std::cos(to - from));
}

inline int NormalizeBallNumber(int number) {
    return number == 0 ? 0 : ((number % 16) + 16) % 16;
}

inline double PointSegmentDistance(Vec2 point, Vec2 a, Vec2 b) {
    const double dx = b.x - a.x;
    const double dy = b.y - a.y;
    const double lengthSquared = dx * dx + dy * dy;
    if (!(lengthSquared > kDegenerateEpsilon * kDegenerateEpsilon)) {
        return std::hypot(point.x - a.x, point.y - a.y);
    }
    double t = ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared;
    if (t < 0.0) t = 0.0;
    if (t > 1.0) t = 1.0;
    return std::hypot(point.x - (a.x + t * dx), point.y - (a.y + t * dy));
}

inline bool BallCentreInside(Vec2 p, double radius, const TableInput &table) {
    return p.x >= table.minX + radius - kBoundsTolerance &&
           p.x <= table.maxX - radius + kBoundsTolerance &&
           p.y >= table.minY + radius - kBoundsTolerance &&
           p.y <= table.maxY - radius + kBoundsTolerance;
}

// Solves one direct pot. `balls` must contain the sampled cue and object balls.
// Only balls whose state is 1 participate; the caller must copy live positions.
inline Solution Solve(const BallInput *balls, int ballCount, int targetNumber,
                      int pocketIndex, const TableInput &table) {
    Solution out;

    // --- Geometry input gates ------------------------------------------------
    if (!IsFinite(table.minX) || !IsFinite(table.maxX) ||
        !IsFinite(table.minY) || !IsFinite(table.maxY) ||
        !(table.maxX > table.minX) || !(table.maxY > table.minY) ||
        table.pocketCount <= 0 || table.pocketCount > kMaxPockets) {
        out.status = Status::InvalidTableGeometry;
        return out;
    }
    for (int i = 0; i < table.pocketCount; i++) {
        if (!IsFinitePoint(table.pocketCenters[i]) ||
            !IsFinitePoint(table.pocketAimPoints[i])) {
            out.status = Status::InvalidTableGeometry;
            return out;
        }
    }
    if (pocketIndex < 0 || pocketIndex >= table.pocketCount) {
        out.status = Status::PocketOutOfRange;
        return out;
    }
    if (targetNumber < 1 || targetNumber > 15) {
        out.status = Status::TargetOutOfRange;
        return out;
    }
    if (!balls || ballCount < 0 || ballCount > kMaxBalls) {
        out.status = Status::InvalidBallData;
        return out;
    }

    const BallInput *cue = nullptr;
    const BallInput *target = nullptr;
    for (int i = 0; i < ballCount; i++) {
        const BallInput &b = balls[i];
        if (b.number < 0 || b.number > 15) {
            out.status = Status::InvalidBallData;
            return out;
        }
        // Off-table/potted states are deliberately ignored for obstruction.
        if (b.state != 1) continue;
        if (!IsFinitePoint(b.position) || !IsFinite(b.radius) ||
            !(b.radius > 0.0)) {
            out.status = Status::InvalidBallData;
            return out;
        }
        if (b.number == 0) {
            if (cue) {
                out.status = Status::InvalidBallData;
                return out;
            }
            cue = &b;
        } else if (b.number == targetNumber) {
            if (target) {
                out.status = Status::InvalidBallData;
                return out;
            }
            target = &b;
        }
    }
    if (!cue) {
        out.status = Status::CueNotOnTable;
        return out;
    }
    if (!target) {
        out.status = Status::TargetNotOnTable;
        return out;
    }
    for (int i = 0; i < ballCount; i++) {
        const BallInput &b = balls[i];
        if (b.state == 1 && !BallCentreInside(b.position, b.radius, table)) {
            if (b.number == 0) out.status = Status::CueOutsidePlayingArea;
            else if (b.number == targetNumber) out.status = Status::TargetOutsidePlayingArea;
            else out.status = Status::InvalidBallData;
            return out;
        }
    }

    out.cue = cue->position;
    out.target = target->position;
    out.aimPoint = table.pocketAimPoints[pocketIndex];
    out.cueRadius = cue->radius;
    out.targetRadius = target->radius;

    const Vec2 c = cue->position;
    const Vec2 o = target->position;
    const Vec2 p = out.aimPoint;
    const double radiusSum = cue->radius + target->radius;
    out.centerDistance = std::hypot(o.x - c.x, o.y - c.y);
    out.objectDistance = std::hypot(p.x - o.x, p.y - o.y);
    if (out.objectDistance <= kDegenerateEpsilon) {
        out.status = Status::CoincidentTargetAndAimPoint;
        return out;
    }
    if (out.centerDistance <= radiusSum - kDegenerateEpsilon) {
        out.status = Status::CueOverlapsTarget;
        return out;
    }

    // --- Ghost-ball construction ---------------------------------------------
    // Object-ball velocity at a frictionless equal-height impact follows its
    // centre line through the cue centre at contact. Put that cue centre one
    // combined radius behind the object ball on the object->pocket line.
    const Vec2 u = {(p.x - o.x) / out.objectDistance,
                    (p.y - o.y) / out.objectDistance};
    const Vec2 g = {o.x - radiusSum * u.x, o.y - radiusSum * u.y};
    out.objectDirection = u;
    out.ghost = g;
    out.ghostDistance = std::hypot(g.x - c.x, g.y - c.y);
    if (out.ghostDistance <= kDegenerateEpsilon) {
        out.status = Status::ZeroGhostDistance;
        return out;
    }
    const Vec2 v = {(g.x - c.x) / out.ghostDistance,
                    (g.y - c.y) / out.ghostDistance};
    out.cueDirection = v;
    out.launchHeadingRad = std::atan2(v.y, v.x);
    out.launchHeadingNormalizedRad = NormalizeRadians(out.launchHeadingRad);

    if (!BallCentreInside(g, cue->radius, table)) {
        out.status = Status::GhostOutsidePlayingArea;
        return out;
    }
    // For two rigid spheres, centre-line contact transfers momentum only when
    // the cue's incoming velocity has a positive component along u. At 90 deg
    // the cut is a zero-energy graze; behind 90 deg the cue cannot push the
    // object ball toward the pocket from this ghost position.
    const double cosCut = v.x * u.x + v.y * u.y;
    if (!(cosCut > kDegenerateEpsilon)) {
        out.status = Status::CutNotForward;
        return out;
    }
    if (cosCut > 1.0) {
        // Only roundoff can put the dot product above one.
        out.cutAngleRad = 0.0;
    } else {
        out.cutAngleRad = std::acos(cosCut);
    }

    // --- Straight-path clearance ---------------------------------------------
    // Cue centre sweeps C -> G. Every other on-table ball is a stationary
    // exclusion disk of radius cue.radius + other.radius. The target is the
    // intended contact at the endpoint and is excluded from this sweep.
    double minCueGap = kNoObstacleClearance;
    double minObjectGap = kNoObstacleClearance;
    int cueBlocker = -1;
    int objectBlocker = -1;
    for (int i = 0; i < ballCount; i++) {
        const BallInput &b = balls[i];
        if (b.state != 1 || b.number == 0 || b.number == targetNumber) continue;
        const double cueGap = PointSegmentDistance(b.position, c, g) -
                              (cue->radius + b.radius);
        if (cueGap < minCueGap) {
            minCueGap = cueGap;
            cueBlocker = cueGap <= 0.0 ? b.number : -1;
        }
        const double objectGap = PointSegmentDistance(b.position, o, p) -
                                 (target->radius + b.radius);
        if (objectGap < minObjectGap) {
            minObjectGap = objectGap;
            objectBlocker = objectGap <= 0.0 ? b.number : -1;
        }
    }
    out.cueClearance = minCueGap;
    out.objectClearance = minObjectGap;
    out.cueBlockingBall = cueBlocker;
    out.objectBlockingBall = objectBlocker;
    if (!(minCueGap > 0.0)) {
        out.status = Status::CuePathBlocked;
        return out;
    }
    if (!(minObjectGap > 0.0)) {
        out.status = Status::ObjectPathBlocked;
        return out;
    }

    out.status = Status::Ok;
    return out;
}

inline const char *StatusName(Status status) {
    switch (status) {
        case Status::Ok: return "ok";
        case Status::InvalidTableGeometry: return "invalid_table_geometry";
        case Status::InvalidBallData: return "invalid_ball_data";
        case Status::CueNotOnTable: return "cue_not_on_table";
        case Status::TargetOutOfRange: return "target_out_of_range";
        case Status::TargetNotOnTable: return "target_not_on_table";
        case Status::PocketOutOfRange: return "pocket_out_of_range";
        case Status::CueOutsidePlayingArea: return "cue_outside_playing_area";
        case Status::TargetOutsidePlayingArea: return "target_outside_playing_area";
        case Status::CueOverlapsTarget: return "cue_overlaps_target";
        case Status::CoincidentTargetAndAimPoint: return "coincident_target_and_aim_point";
        case Status::ZeroGhostDistance: return "zero_ghost_distance";
        case Status::GhostOutsidePlayingArea: return "ghost_outside_playing_area";
        case Status::CutNotForward: return "cut_not_forward";
        case Status::CuePathBlocked: return "cue_path_blocked";
        case Status::ObjectPathBlocked: return "object_path_blocked";
    }
    return "unknown";
}

} // namespace eightball_aim_v7

#endif
