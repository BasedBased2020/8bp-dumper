// R4 table analysis: read-only classification and short-lived motion tracks.
// No game addresses, I/O, UIKit or allocation live in this file. Prediction is
// a separate pure consumer in TrajectoryPrediction.h.
// Inputs are the sampled ball values already present in ProbeRecord. The table
// rectangle and pocket vectors come from the same 56.36.1 live properties used
// by the v7 geometry reader.
#ifndef EIGHTBALL_TABLE_ANALYSIS_H
#define EIGHTBALL_TABLE_ANALYSIS_H

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>

namespace eightball_r4 {

static const int kMaxBalls = 16;
static const int kMaxPockets = 6;
static const int kTrailCapacity = 24;

// Probe 56.36.1 observed state 1 on resting and rolling balls, state 0 during
// loading, and states 2/4 on objects undergoing a transition. Only state 1 is
// used for tracks; everything else is reported as transitional, never guessed.
static const int kStableState = 1;

// Raw trace velocities are physics units per second. A 1.0 start and 0.5 stop
// give clean motion evidence without treating tiny settling values as rolling.
static const double kMovingStartSpeed = 1.0;
static const double kMovingStopSpeed = 0.5;

// Continuity is deliberately short. The raw v8.3 practice trace contains long
// gaps, a rail re-rack, and position interpolation while velocity is zero.
// None of those are joined into a motion trail.
static const uint64_t kMaxGapSamples = 12;
static const double kMaxGapSeconds = 0.25;
static const double kPositionSlack = 1.0;
static const double kPositionRateFactor = 2.0;
static const double kMaxPlausibleSpeed = 5000.0;
static const double kMinRadius = 0.1;
static const double kMaxRadius = 25.0;
static const int kMaxRawState = 16;

enum class Identity {
    Cue = 0,
    Solid,
    Eight,
    Stripe,
    Unknown,
};

inline Identity IdentityForNumber(int number) {
    if (number == 0) return Identity::Cue;
    if (number >= 1 && number <= 7) return Identity::Solid;
    if (number == 8) return Identity::Eight;
    if (number >= 9 && number <= 15) return Identity::Stripe;
    return Identity::Unknown;
}

inline const char *IdentityName(Identity identity) {
    switch (identity) {
        case Identity::Cue: return "cue";
        case Identity::Solid: return "solid";
        case Identity::Eight: return "eight";
        case Identity::Stripe: return "stripe";
        case Identity::Unknown: return "unknown";
    }
    return "unknown";
}

enum Presence {
    kAbsent = 0,
    kStable = 1,
    kTransitional = 2,
};

enum SnapshotProblemBits {
    kProblemNone = 0,
    kProblemEmpty = 1u << 0,
    kProblemTooMany = 1u << 1,
    kProblemNumber = 1u << 2,
    kProblemDuplicate = 1u << 3,
    kProblemState = 1u << 4,
    kProblemPosition = 1u << 5,
    kProblemVelocity = 1u << 6,
    kProblemRadius = 1u << 7,
    kProblemClock = 1u << 8,
    kProblemSpin = 1u << 9,
};

enum WarningBits {
    kWarningNone = 0,
    kWarningGeometryInvalid = 1u << 0,
    kWarningSnapshotInvalid = 1u << 1,
    kWarningBallOutsidePlayingArea = 1u << 2,
};

struct Vec2 {
    double x;
    double y;
};

struct BallSample {
    int number;
    int state;
    Vec2 position;
    Vec2 velocity;
    double radius;
    // Sampled angular velocity in the probe's coordinate convention. The
    // rolling-surface vector used by the predictor is derived from X/Y spin.
    double spinX;
    double spinY;
    double spinZ;
};

struct Snapshot {
    uint64_t sampleNo;
    uint64_t monotonicNs;
    int sampledCount;
    BallSample balls[kMaxBalls];
};

struct TableGeometry {
    bool valid;
    double minX;
    double maxX;
    double minY;
    double maxY;
    int pocketCount;
    Vec2 pocketCenters[kMaxPockets];
    Vec2 pocketAimPoints[kMaxPockets];
};

inline bool IsFinite(double value) {
    return std::isfinite(value) != 0;
}

inline bool IsFinitePoint(Vec2 value) {
    return IsFinite(value.x) && IsFinite(value.y);
}

inline bool IsValidTableGeometry(const TableGeometry &geometry) {
    if (!geometry.valid || !IsFinite(geometry.minX) || !IsFinite(geometry.maxX) ||
        !IsFinite(geometry.minY) || !IsFinite(geometry.maxY)) return false;
    if (geometry.minX < -1000.0 || geometry.minX > 1000.0 ||
        geometry.minY < -1000.0 || geometry.minY > 1000.0) return false;
    const double width = geometry.maxX - geometry.minX;
    const double height = geometry.maxY - geometry.minY;
    if (!IsFinite(width) || !IsFinite(height) || width < 50.0 || width > 1000.0 ||
        height < 25.0 || height > 1000.0) return false;
    if (geometry.pocketCount != kMaxPockets) return false;
    for (int i = 0; i < kMaxPockets; i++) {
        const Vec2 center = geometry.pocketCenters[i];
        const Vec2 aim = geometry.pocketAimPoints[i];
        if (!IsFinitePoint(center) || !IsFinitePoint(aim)) return false;
        if (std::fabs(center.x) > 1000.0 || std::fabs(center.y) > 1000.0 ||
            std::fabs(aim.x) > 1000.0 || std::fabs(aim.y) > 1000.0) return false;
    }
    return true;
}

// The whole ball is beyond the rails. A non-stable sample in this region is a
// pocket/tray animation or otherwise off the playing surface, never a ball
// whose arrival on the table a rollout still has to wait for.
inline bool IsFullyOutsidePlayingArea(Vec2 position, double radius,
                                      const TableGeometry &geometry) {
    if (!geometry.valid || !IsFinitePoint(position) || !IsFinite(radius)) return false;
    return position.x + radius < geometry.minX || position.x - radius > geometry.maxX ||
           position.y + radius < geometry.minY || position.y - radius > geometry.maxY;
}

struct Track {
    int number;
    Identity identity;
    int presence;
    bool observed;       // The number appeared in the latest accepted snapshot.
    bool onTable;        // Raw state == 1 and all kinematics were valid.
    bool moving;         // Hysteresis on sampled raw velocity magnitude.
    bool outsideBounds;  // Ball surface extends outside the live playing rect.
    double x;
    double y;
    double vx;
    double vy;
    double radius;
    double speed;
    // Radius * ( -spinY, spinX ). On a freely rolling ball this equals velocity;
    // its difference from velocity is the contact slip used by the forecast.
    Vec2 surfaceVelocity;
    int trailCount;
    Vec2 trail[kTrailCapacity];
    bool hasPreviousStable;
    bool previousWasMoving;
    double previousSpeed;
    uint64_t lastStableSampleNo;
    uint64_t lastStableMonoNs;
    uint64_t teleportResets;
    // Raw position/radius of a sampled non-stable ball, retained only so a
    // geometry refresh can reclassify whether it is clear of the playing area.
    Vec2 nonStablePosition;
    double nonStableRadius;
    bool nonStableOutsidePlayingArea;
};

struct Analysis {
    bool snapshotValid;
    uint32_t snapshotProblems;
    uint32_t warnings;
    bool geometryValid;
    TableGeometry geometry;
    uint64_t sampleNo;
    uint64_t monotonicNs;
    uint64_t lastValidSampleNo;
    uint64_t lastValidMonoNs;
    uint64_t acceptedSnapshots;
    uint64_t rejectedSnapshots;
    uint64_t flightGaps;
    uint64_t continuityResets;
    int observedBallCount;   // Numbers present in the accepted snapshot.
    int trackedBallCount;    // Raw state 1.
    int transitionalCount;
    // Non-stable balls that are not yet provably clear of the playing area.
    // Permanently pocketed balls remain sampled in state 4 outside the rails;
    // they must not hold a live table hostage after the shot has finished.
    int inPlayTransitionalCount;
    int absentCount;
    int movingBallCount;
    Track tracks[kMaxBalls];
};

inline bool IsIntegerInRange(double value, int low, int high, int *out) {
    if (!IsFinite(value) || value < (double)low || value > (double)high) return false;
    const double rounded = std::floor(value + 0.5);
    if (std::fabs(value - rounded) > 1.0e-9) return false;
    *out = (int)rounded;
    return true;
}

class Analyzer {
public:
    Analyzer() { Reset(); }

    void Reset() {
        std::memset(&mAnalysis, 0, sizeof(mAnalysis));
        for (int i = 0; i < kMaxBalls; i++) {
            mAnalysis.tracks[i].number = i;
            mAnalysis.tracks[i].identity = IdentityForNumber(i);
        }
        mHasAccepted = false;
        mBridgeBroken = false;
    }

    // A failed geometry read invalidates the previous rectangle. Balls remain
    // trackable as positions, but the renderer must not draw an old table.
    void SetGeometry(const TableGeometry &geometry) {
        const bool valid = IsValidTableGeometry(geometry);
        mAnalysis.geometryValid = valid;
        if (valid) {
            mAnalysis.geometry = geometry;
        } else {
            std::memset(&mAnalysis.geometry, 0, sizeof(mAnalysis.geometry));
        }
        for (int i = 0; i < kMaxBalls; i++) UpdateOutside(mAnalysis.tracks[i]);
        int inPlayTransitional = 0;
        for (int i = 0; i < kMaxBalls; i++) {
            Track &track = mAnalysis.tracks[i];
            if (track.presence != kTransitional) continue;
            track.nonStableOutsidePlayingArea = !valid ? false :
                IsFullyOutsidePlayingArea(track.nonStablePosition,
                                          track.nonStableRadius, mAnalysis.geometry);
            if (!track.nonStableOutsidePlayingArea) inPlayTransitional++;
        }
        mAnalysis.inPlayTransitionalCount = inPlayTransitional;
        RecomputeWarnings();
    }

    // Rejects the whole snapshot on malformed input. A partial or stale view is
    // not published and no continuity can survive the rejected interval.
    bool Ingest(const Snapshot &snapshot) {
        uint32_t problems = Validate(snapshot);
        if (problems == kProblemNone && mHasAccepted) {
            if (snapshot.sampleNo <= mAcceptedSampleNo ||
                snapshot.monotonicNs <= mAcceptedMonoNs) {
                problems |= kProblemClock;
            }
        }
        if (problems != kProblemNone) {
            mAnalysis.rejectedSnapshots++;
            mAnalysis.snapshotProblems = problems;
            mAnalysis.snapshotValid = false;
            mAnalysis.sampleNo = snapshot.sampleNo;
            mAnalysis.monotonicNs = snapshot.monotonicNs;
            mAnalysis.observedBallCount = 0;
            mAnalysis.trackedBallCount = 0;
            mAnalysis.transitionalCount = 0;
            mAnalysis.inPlayTransitionalCount = 0;
            mAnalysis.absentCount = 0;
            mAnalysis.movingBallCount = 0;
            for (int i = 0; i < kMaxBalls; i++) {
                Track &track = mAnalysis.tracks[i];
                track.observed = false;
                track.presence = kAbsent;
                track.onTable = false;
                track.moving = false;
                track.outsideBounds = false;
                track.nonStableOutsidePlayingArea = false;
                track.speed = 0.0;
                track.surfaceVelocity.x = 0.0;
                track.surfaceVelocity.y = 0.0;
                track.trailCount = 0;
                track.hasPreviousStable = false;
                track.previousWasMoving = false;
            }
            mBridgeBroken = true;
            RecomputeWarnings();
            return false;
        }

        const bool hadAccepted = mHasAccepted;
        const uint64_t elapsedNs = hadAccepted ? snapshot.monotonicNs - mAcceptedMonoNs : 0;
        const uint64_t sampleDelta = hadAccepted ? snapshot.sampleNo - mAcceptedSampleNo : 0;
        const bool gap = hadAccepted &&
            ((sampleDelta > kMaxGapSamples) || (elapsedNs > (uint64_t)(kMaxGapSeconds * 1.0e9)));
        if (hadAccepted && gap) mAnalysis.flightGaps++;
        const bool bridge = hadAccepted && !gap && !mBridgeBroken;

        bool seen[kMaxBalls];
        for (int i = 0; i < kMaxBalls; i++) {
            seen[i] = false;
            Track &track = mAnalysis.tracks[i];
            track.observed = false;
            if (gap || mBridgeBroken) {
                track.trailCount = 0;
                track.hasPreviousStable = false;
                track.previousWasMoving = false;
            }
        }
        for (int i = 0; i < snapshot.sampledCount; i++) {
            const BallSample &ball = snapshot.balls[i];
            seen[ball.number] = true;
        }
        for (int n = 0; n < kMaxBalls; n++) {
            Track &track = mAnalysis.tracks[n];
            if (seen[n]) continue;
            track.presence = kAbsent;
            track.onTable = false;
            track.moving = false;
            track.outsideBounds = false;
            track.nonStableOutsidePlayingArea = false;
            track.speed = 0.0;
            track.surfaceVelocity.x = 0.0;
            track.surfaceVelocity.y = 0.0;
            track.trailCount = 0;
            track.hasPreviousStable = false;
            track.previousWasMoving = false;
        }

        int observed = 0;
        int stable = 0;
        int transitional = 0;
        int inPlayTransitional = 0;
        int moving = 0;
        for (int i = 0; i < snapshot.sampledCount; i++) {
            const BallSample &ball = snapshot.balls[i];
            Track &track = mAnalysis.tracks[ball.number];
            track.observed = true;
            observed++;
            if (ball.state != kStableState) {
                track.presence = ball.state == 0 ? kAbsent : kTransitional;
                track.onTable = false;
                track.moving = false;
                track.outsideBounds = false;
                track.nonStableOutsidePlayingArea = false;
                track.speed = 0.0;
                track.vx = 0.0;
                track.vy = 0.0;
                track.surfaceVelocity.x = 0.0;
                track.surfaceVelocity.y = 0.0;
                track.trailCount = 0;
                track.hasPreviousStable = false;
                track.previousWasMoving = false;
                if (ball.state == 0) {
                    track.x = 0.0;
                    track.y = 0.0;
                }
                if (ball.state == 0) {
                    // State zero is sampled before the table is live.
                } else {
                    transitional++;
                    track.nonStablePosition = ball.position;
                    track.nonStableRadius = ball.radius;
                    track.nonStableOutsidePlayingArea = mAnalysis.geometryValid &&
                        IsFullyOutsidePlayingArea(ball.position, ball.radius, mAnalysis.geometry);
                    if (!track.nonStableOutsidePlayingArea) inPlayTransitional++;
                }
                continue;
            }

            stable++;
            const double speed = std::sqrt(ball.velocity.x * ball.velocity.x +
                                           ball.velocity.y * ball.velocity.y);
            const bool wasMoving = track.hasPreviousStable && track.previousWasMoving && bridge;
            const bool isMoving = wasMoving ? speed >= kMovingStopSpeed
                                            : speed >= kMovingStartSpeed;
            if (isMoving) moving++;

            bool reset = false;
            double displacement = 0.0;
            if (track.hasPreviousStable && bridge) {
                const double dt = (double)(snapshot.monotonicNs - track.lastStableMonoNs) * 1.0e-9;
                const double dx = ball.position.x - track.x;
                const double dy = ball.position.y - track.y;
                displacement = std::sqrt(dx * dx + dy * dy);
                const uint64_t stableSampleDelta = snapshot.sampleNo - track.lastStableSampleNo;
                const double faster = std::min(std::max(track.previousSpeed, speed),
                                               kMaxPlausibleSpeed);
                const double expected =
                    faster * dt * kPositionRateFactor + kPositionSlack;
                if (dt <= 0.0 || dt > kMaxGapSeconds || stableSampleDelta > kMaxGapSamples ||
                    displacement > expected) {
                    reset = true;
                }
            }
            if (reset) {
                track.trailCount = 0;
                track.hasPreviousStable = false;
                track.previousWasMoving = false;
                track.teleportResets++;
                mAnalysis.continuityResets++;
            }
            if (!track.hasPreviousStable) track.trailCount = 0;
            // A stopped ball keeps its last trail as historical evidence. The
            // first frame of a new rolling segment replaces it, so a re-rack
            // can never draw a line between two different shots.
            if (isMoving && !track.previousWasMoving) track.trailCount = 0;
            if (isMoving) AppendTrail(track, ball.position.x, ball.position.y);

            track.presence = kStable;
            track.onTable = true;
            track.x = ball.position.x;
            track.y = ball.position.y;
            track.vx = ball.velocity.x;
            track.vy = ball.velocity.y;
            track.radius = ball.radius;
            track.speed = speed;
            track.surfaceVelocity.x = -ball.radius * ball.spinY;
            track.surfaceVelocity.y = ball.radius * ball.spinX;
            track.moving = isMoving;
            track.hasPreviousStable = true;
            track.previousWasMoving = isMoving;
            track.previousSpeed = speed;
            track.lastStableSampleNo = snapshot.sampleNo;
            track.lastStableMonoNs = snapshot.monotonicNs;
            UpdateOutside(track);
        }

        mAnalysis.snapshotProblems = kProblemNone;
        mAnalysis.snapshotValid = true;
        mAnalysis.sampleNo = snapshot.sampleNo;
        mAnalysis.monotonicNs = snapshot.monotonicNs;
        mAnalysis.lastValidSampleNo = snapshot.sampleNo;
        mAnalysis.lastValidMonoNs = snapshot.monotonicNs;
        mAnalysis.acceptedSnapshots++;
        mAnalysis.observedBallCount = observed;
        mAnalysis.trackedBallCount = stable;
        mAnalysis.transitionalCount = transitional;
        mAnalysis.inPlayTransitionalCount = inPlayTransitional;
        mAnalysis.movingBallCount = moving;
        mAnalysis.absentCount = kMaxBalls - stable - transitional;
        mHasAccepted = true;
        mAcceptedSampleNo = snapshot.sampleNo;
        mAcceptedMonoNs = snapshot.monotonicNs;
        mBridgeBroken = false;
        RecomputeWarnings();
        return true;
    }

    const Analysis &analysis() const { return mAnalysis; }

    // Copies a stable snapshot for UI code so drawing cannot race ingestion.
    void CopyAnalysis(Analysis *out) const {
        if (out) std::memcpy(out, &mAnalysis, sizeof(mAnalysis));
    }

private:
    static uint32_t Validate(const Snapshot &snapshot) {
        uint32_t problems = kProblemNone;
        if (snapshot.sampledCount <= 0) problems |= kProblemEmpty;
        if (snapshot.sampledCount > kMaxBalls) problems |= kProblemTooMany;
        if (problems != kProblemNone) return problems;
        if (snapshot.sampleNo == 0) problems |= kProblemClock;
        bool seen[kMaxBalls] = {};
        for (int i = 0; i < snapshot.sampledCount; i++) {
            const BallSample &ball = snapshot.balls[i];
            if (ball.number < 0 || ball.number >= kMaxBalls) {
                problems |= kProblemNumber;
            } else if (seen[ball.number]) {
                problems |= kProblemDuplicate;
            } else {
                seen[ball.number] = true;
            }
            if (ball.state < 0 || ball.state > kMaxRawState) problems |= kProblemState;
            if (!IsFinitePoint(ball.position)) problems |= kProblemPosition;
            if (!IsFinitePoint(ball.velocity)) problems |= kProblemVelocity;
            if (!IsFinite(ball.radius) || ball.radius < kMinRadius || ball.radius > kMaxRadius) {
                problems |= kProblemRadius;
            }
            if (!IsFinite(ball.spinX) || !IsFinite(ball.spinY) || !IsFinite(ball.spinZ)) {
                problems |= kProblemSpin;
            }
        }
        return problems;
    }

    static void AppendTrail(Track &track, double x, double y) {
        if (track.trailCount == kTrailCapacity) {
            for (int i = 1; i < kTrailCapacity; i++) track.trail[i - 1] = track.trail[i];
            track.trailCount--;
        }
        track.trail[track.trailCount].x = x;
        track.trail[track.trailCount].y = y;
        track.trailCount++;
    }

    void UpdateOutside(Track &track) {
        if (!track.onTable || !mAnalysis.geometryValid) {
            track.outsideBounds = false;
            return;
        }
        const TableGeometry &g = mAnalysis.geometry;
        const double radius = track.radius;
        track.outsideBounds = track.x - radius < g.minX || track.x + radius > g.maxX ||
                              track.y - radius < g.minY || track.y + radius > g.maxY;
    }

    void RecomputeWarnings() {
        uint32_t warnings = kWarningNone;
        if (!mAnalysis.geometryValid) warnings |= kWarningGeometryInvalid;
        if (!mAnalysis.snapshotValid) {
            if (mAnalysis.snapshotProblems != kProblemNone || mHasAccepted) {
                warnings |= kWarningSnapshotInvalid;
            }
        } else {
            for (int i = 0; i < kMaxBalls; i++) {
                if (mAnalysis.tracks[i].onTable && mAnalysis.tracks[i].outsideBounds) {
                    warnings |= kWarningBallOutsidePlayingArea;
                }
            }
        }
        mAnalysis.warnings = warnings;
    }

    Analysis mAnalysis;
    bool mHasAccepted;
    bool mBridgeBroken;
    uint64_t mAcceptedSampleNo;
    uint64_t mAcceptedMonoNs;
};

} // namespace eightball_r4

#endif
