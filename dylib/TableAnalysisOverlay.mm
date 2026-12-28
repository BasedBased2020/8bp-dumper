// R4A/R4B: opt-in, read-only table analysis, on-table observed trails and an
// experimental trajectory forecast. This translation unit never stores to game
// memory. It reads the same sampled ball values and live table properties as
// the v7 controller, then hands plain values to the pure headers in
// TableAnalysis.h and TrajectoryPrediction.h.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#include "TableAnalysis.h"
#include "TrajectoryPrediction.h"
#include "NativeForecastBridge.h"
#include "EngineeredGuidelines.h"
#include "TrajectorySurface.h"
#include "ProbeLayout.h"
#include "ProbeIdentity.h"
#include "TableAnalysisOverlay.h"

#include <cmath>
#include <cstring>

// Implemented in AimSolveOverlay.mm so R4 shares the append-only event stream,
// sequence counter, product identity and session id with the existing arms.
void EightBallV7WriteAuxEvent(NSString *eventName, NSDictionary *fields);

static const int kR4GeometryRefreshSamples = 30;
static const int kR4SummaryIntervalSamples = 120;
static const int kR4UiNotifyIntervalSamples = 15;
// A forecast costs several thousand fixed steps. Refresh it at 10 Hz rather
// than on every 60 Hz sample; every forecast still starts from the current state.
static const int kR4ForecastRefreshSamples = 6;
// A visible overlay is valid only for the live sample stream that produced it.
// If sampling stops (for example while leaving a match), withdraw the retained
// bitmap even though no further callback arrives to invalidate it.
static const NSTimeInterval kR4FreshSampleMaxAgeSeconds = 0.5;
static const NSTimeInterval kR4FreshnessTimerIntervalSeconds = 0.1;

// Duplicated from the proven v7 geometry reader on purpose: R3's writer module
// stays untouched, and both readers use only the 56.36.1 offsets below.
static const uint64_t kR4TablePropertiesOffset = 0x3f8;
static const uint64_t kR4TableBoundsOffset = 0x5d0;
// 56.36.1 arm64 visual layout used only to place trajectory strokes over the
// rendered table. Ball positions above remain the unchanged sampled source.
static const uint64_t kR4BallVisualBallOffset = 0x18;
static const uint64_t kR4BallVisualOriginOffset = 0x08;
static const uint64_t kR4CCNodePositionOffset = 0x298;
static const uint64_t kR4CCNodeParentOffset = 0x2e0;

enum {
    kR4ProjectionProblemNoAttachedVisual = 1u << 0,
    kR4ProjectionProblemNoXAxis = 1u << 1,
    kR4ProjectionProblemNoYAxis = 1u << 2,
    kR4ProjectionProblemConversion = 1u << 3,
    kR4ProjectionProblemDegenerate = 1u << 4,
    kR4ProjectionProblemNoSurfaceView = 1u << 5,
};

struct R4PropertiesLayout {
    const char *className;
    uint64_t pocketsOffset;
    uint64_t aimPointsOffset;
};

static const R4PropertiesLayout kR4PropertiesLayouts[] = {
    {"TenByFiveTableProperties", 0x38, 0x50},
    {"TenByFiveNarrowTableProperties", 0x68, 0x80},
};

static eightball_r4::Analyzer gR4Analyzer;
static BOOL gR4Configured = NO;
static BOOL gR4Enabled = NO;
static BOOL gR4PredictionEnabled = NO;
static BOOL gR4LastSampleWasLiveMatch = NO;
static int gR4ForecastCountdown = 0;
static BOOL gR4ForecastWasActive = NO;
static BOOL gR4ForecastNative = NO;
static eightball_r4::TrajectoryForecast gR4Forecast = {};
static eightball_r4::TrajectoryForecast gR4NativeCandidate = {};
static int gR4GuidelinesCountdown = 0;
static BOOL gR4GuidelinesWasValid = NO;
static eightball_r4::PreShotForecast gR4Guidelines = {};
static eightball_r4::PreShotForecast gR4GuidelinesCandidate = {};
static eightball_r4::SurfaceProjection gR4SurfaceProjection = {};
static uint32_t gR4ProjectionProblems = 0;
static int gR4ProjectionLogState = -1;
static int gR4GeometryCountdown = 0;
static int gR4SummaryCounter = 0;
static int gR4UiCounter = 0;
static int gR4LastStatusKey = -1;
static int gR4LastProblemKey = 0;
static BOOL gR4HasGeometryObservation = NO;
static BOOL gR4LastGeometryWasValid = NO;
static NSString *gR4LastGeometryFailure = nil;
static eightball_r4::TableGeometry gR4LastLoggedGeometry = {};
static EightBallR4ChangeHandler gR4ChangeHandler = nil;

@class EightBallR4MapView;
static EightBallR4MapView *gR4MapView = nil;

// ---------------------------------------------------------------------------
// Evidence formatting. Everything here is emitted only while R4 is enabled,
// except the one session capability record written at Configure.
// ---------------------------------------------------------------------------

static NSArray<NSString *> *R4ProblemNames(uint32_t bits) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    if (bits & eightball_r4::kProblemEmpty) [names addObject:@"empty_snapshot"];
    if (bits & eightball_r4::kProblemTooMany) [names addObject:@"too_many_balls"];
    if (bits & eightball_r4::kProblemNumber) [names addObject:@"ball_number_out_of_range_or_non_integral"];
    if (bits & eightball_r4::kProblemDuplicate) [names addObject:@"duplicate_ball_number"];
    if (bits & eightball_r4::kProblemState) [names addObject:@"raw_state_out_of_range_or_non_integral"];
    if (bits & eightball_r4::kProblemPosition) [names addObject:@"position_non_finite"];
    if (bits & eightball_r4::kProblemVelocity) [names addObject:@"velocity_non_finite"];
    if (bits & eightball_r4::kProblemRadius) [names addObject:@"radius_out_of_range_or_non_finite"];
    if (bits & eightball_r4::kProblemClock) [names addObject:@"clock_or_sample_number_not_strictly_increasing"];
    return names;
}

static NSArray<NSString *> *R4WarningNames(uint32_t bits) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    if (bits & eightball_r4::kWarningGeometryInvalid) [names addObject:@"geometry_invalid"];
    if (bits & eightball_r4::kWarningSnapshotInvalid) [names addObject:@"snapshot_invalid"];
    if (bits & eightball_r4::kWarningBallOutsidePlayingArea) [names addObject:@"ball_outside_playing_area"];
    return names;
}

static NSDictionary *R4GeometryFields(const eightball_r4::TableGeometry &g) {
    NSMutableArray *centers = [NSMutableArray arrayWithCapacity:8];
    NSMutableArray *aims = [NSMutableArray arrayWithCapacity:8];
    for (int i = 0; i < 6; i++) {
        [centers addObject:@[@(g.pocketCenters[i].x), @(g.pocketCenters[i].y)]];
        [aims addObject:@[@(g.pocketAimPoints[i].x), @(g.pocketAimPoints[i].y)]];
    }
    return @{
        @"bounds": @{@"minX": @(g.minX), @"maxX": @(g.maxX),
                     @"minY": @(g.minY), @"maxY": @(g.maxY)},
        @"pocketCount": @(g.pocketCount),
        @"pocketCenters": centers,
        @"pocketAimPoints": aims,
    };
}

static NSMutableDictionary *R4SummaryFields(const eightball_r4::Analysis &a,
                                            const eightball_r4::TrajectoryForecast &f,
                                            NSString *kind) {
    NSMutableArray *balls = [NSMutableArray arrayWithCapacity:16];
    for (int n = 0; n < eightball_r4::kMaxBalls; n++) {
        const eightball_r4::Track &t = a.tracks[n];
        if (!t.onTable) continue;
        [balls addObject:@{
            @"number": @(n),
            @"identity": [NSString stringWithUTF8String:eightball_r4::IdentityName(t.identity)],
            @"x": @(t.x),
            @"y": @(t.y),
            @"vx": @(t.vx),
            @"vy": @(t.vy),
            @"speed": @(t.speed),
            @"radius": @(t.radius),
            @"moving": @(t.moving),
            @"trailPoints": @(t.trailCount),
            @"outsideBounds": @(t.outsideBounds),
            @"teleportResets": @(t.teleportResets),
        }];
    }
    NSMutableArray *forecastPaths = [NSMutableArray arrayWithCapacity:16];
    for (int n = 0; n < eightball_r4::kMaxBalls; n++) {
        const eightball_r4::ForecastTrajectory &p = f.paths[n];
        if (!p.hasPath) continue;
        [forecastPaths addObject:@{
            @"number": @(p.number),
            @"outcome": [NSString stringWithUTF8String:eightball_r4::ForecastOutcomeName(p.outcome)],
            @"scope": @(p.scope),
            @"pocketIndex": @(p.pocketIndex),
            @"ballContacts": @(p.ballContacts),
            @"railContacts": @(p.railContacts),
            @"predictedSeconds": @(p.predictedSeconds),
            @"endX": @(p.end.x),
            @"endY": @(p.end.y),
            @"pointCount": @(p.pointCount),
            @"pointsTruncated": @(p.pointsTruncated),
        }];
    }
    NSMutableArray *guidelinePaths = [NSMutableArray arrayWithCapacity:16];
    const eightball_r4::PreShotForecast &pre = gR4Guidelines;
    for (int n = 0; n < eightball_r4::kMaxBalls; n++) {
        const eightball_r4::ForecastTrajectory &p = pre.paths[n];
        if (!p.hasPath) continue;
        [guidelinePaths addObject:@{
            @"number": @(p.number),
            @"outcome": [NSString stringWithUTF8String:eightball_r4::GuidelineOutcomeName(p.outcome)],
            @"scope": @(p.scope),
            @"pocketIndex": @(p.pocketIndex),
            @"ballContacts": @(p.ballContacts),
            @"railContacts": @(p.railContacts),
            @"predictedSeconds": @(p.predictedSeconds),
            @"endX": @(p.end.x),
            @"endY": @(p.end.y),
            @"pointCount": @(p.pointCount),
            @"pointsTruncated": @(p.pointsTruncated),
            @"markerStyle": [NSString stringWithUTF8String:eightball_r4::GuidelineMarkerStyleName(
                eightball_r4::GuidelineMarkerStyleForBall(p.number))],
        }];
    }
    NSMutableArray *pocketZones = [NSMutableArray arrayWithCapacity:eightball_r4::kMaxPockets];
    for (int pocket = 0; pocket < eightball_r4::kMaxPockets; pocket++) {
        const int mask = pre.pocketZoneMask[pocket];
        const bool legal = (mask & eightball_r4::kGuidelinePocketZoneLegal) != 0;
        const bool illegal = (mask & eightball_r4::kGuidelinePocketZoneIllegal) != 0;
        [pocketZones addObject:@{
            @"pocketIndex": @(pocket),
            @"centerX": @(pre.pocketZoneCenters[pocket].x),
            @"centerY": @(pre.pocketZoneCenters[pocket].y),
            @"status": [NSString stringWithUTF8String:eightball_r4::GuidelinePocketZoneName(
                mask & (eightball_r4::kGuidelinePocketZoneLegal | eightball_r4::kGuidelinePocketZoneIllegal))],
            @"legalCandidate": @(legal),
            @"illegalCandidate": @(illegal),
            @"greenRing": @(legal),
            @"redWarningRing": @(illegal),
            @"qualitativeScope": @"pocket_candidate_only_not_probability_or_guarantee",
        }];
    }
    return [@{
        @"summaryKind": kind ?: @"periodic",
        @"sampleNo": @(a.sampleNo),
        @"forecastBackend": gR4ForecastNative ? @"native_experimental_device_unvalidated" : @"fitted_approximate",
        @"nativeBridgeFailure": [NSString stringWithUTF8String:eightball_native::LastFailure()],
        @"monotonicNs": @(a.monotonicNs),
        @"lastValidSampleNo": @(a.lastValidSampleNo),
        @"lastValidMonoNs": @(a.lastValidMonoNs),
        @"acceptedSnapshots": @(a.acceptedSnapshots),
        @"rejectedSnapshots": @(a.rejectedSnapshots),
        @"flightGaps": @(a.flightGaps),
        @"continuityResets": @(a.continuityResets),
        @"snapshotValid": @(a.snapshotValid),
        @"geometryValid": @(a.geometryValid),
        @"warnings": @(a.warnings),
        @"warningNames": R4WarningNames(a.warnings),
        @"observedBallCount": @(a.observedBallCount),
        @"trackedBallCount": @(a.trackedBallCount),
        @"transitionalCount": @(a.transitionalCount),
        @"inPlayTransitionalCount": @(a.inPlayTransitionalCount),
        @"absentCount": @(a.absentCount),
        @"movingBallCount": @(a.movingBallCount),
        @"balls": balls,
        @"forecastEnabled": @(gR4PredictionEnabled),
        @"forecastValid": @(f.valid),
        @"forecastCompleted": @(f.completed),
        @"forecastTimedOut": @(f.timedOut),
        @"forecastProblems": @(f.problems),
        @"forecastSampleNo": @(f.sampleNo),
        @"forecastInputMovingCount": @(f.inputMovingCount),
        @"forecastPathCount": @(f.pathCount),
        @"forecastCompletedPathCount": @(f.completedPathCount),
        @"forecastPocketCandidateCount": @(f.pocketCandidateCount),
        @"forecastUnresolvedCount": @(f.unresolvedCount),
        @"forecastSimulatedSeconds": @(f.simulatedSeconds),
        @"forecastSteps": @(f.steps),
        @"forecastPaths": forecastPaths,
        @"forecastQualitativeScope": @"descriptive model complexity only; no calibrated probability",
        @"guidelinesEnabled": @(gR4PredictionEnabled),
        @"guidelinesValid": @(pre.valid),
        @"guidelinesCompleted": @(pre.completed),
        @"guidelinesTimedOut": @(pre.timedOut),
        @"guidelinesProblems": @(pre.problems),
        @"guidelinesSampleNo": @(pre.sampleNo),
        @"guidelinesAimRadians": @(pre.aimRadians),
        @"guidelinesPower": @(pre.power),
        @"guidelinesSampledPower": @(pre.sampledPower),
        @"guidelinesAimOnlyPreview": @(pre.aimOnlyPreview),
        @"guidelinesLaunchSpeed": @(pre.launchSpeed),
        @"guidelinesOnTableCount": @(pre.onTableCount),
        @"guidelinesPathCount": @(pre.pathCount),
        @"guidelinesMovingPathCount": @(pre.movingPathCount),
        @"guidelinesCompletedPathCount": @(pre.completedPathCount),
        @"guidelinesPocketCandidateCount": @(pre.pocketCandidateCount),
        @"guidelinesUnresolvedCount": @(pre.unresolvedCount),
        @"guidelinesSimulatedSeconds": @(pre.simulatedSeconds),
        @"guidelinesSteps": @(pre.steps),
        @"guidelinesPaths": guidelinePaths,
        @"guidelinesPersistentAcrossReleaseAndTurnChange": @NO,
        @"guidelinesShownOnlyForCurrentAim": @YES,
        @"guidelinesInputSampleNo": @(pre.sampleNo),
        @"guidelinesRulesEvaluated": @(pre.pocketZoneRulesEvaluated),
        @"guidelinesShooterGroup": [NSString stringWithUTF8String:eightball_r4::GuidelineGroupName(
            pre.pocketZoneShooterGroup)],
        @"guidelinesOpenTable": @(pre.pocketZoneOpenTable),
        @"guidelinesEightBallLegalForAnnotation": @(pre.pocketZoneEightLegal),
        @"guidelinesLegalPocketCandidateCount": @(pre.legalPocketCandidateCount),
        @"guidelinesIllegalPocketCandidateCount": @(pre.illegalPocketCandidateCount),
        @"guidelinesPocketZones": pocketZones,
        @"guidelinesQualitativeScope": @"deterministic approximate rollout; long multi-ball cascades are sensitive to small input errors; not a calibrated probability or guarantee",
    } mutableCopy];
}

static void R4Emit(NSString *name, NSDictionary *fields) {
    EightBallV7WriteAuxEvent(name, fields ?: @{});
}

static void R4LogStatus(const eightball_r4::Analysis &a) {
    R4Emit(@"r4_status_changed", @{
        @"sampleNo": @(a.sampleNo),
        @"monotonicNs": @(a.monotonicNs),
        @"snapshotValid": @(a.snapshotValid),
        @"snapshotProblems": @(a.snapshotProblems),
        @"problemNames": R4ProblemNames(a.snapshotProblems),
        @"geometryValid": @(a.geometryValid),
        @"warnings": @(a.warnings),
        @"warningNames": R4WarningNames(a.warnings),
        @"observedBallCount": @(a.observedBallCount),
        @"trackedBallCount": @(a.trackedBallCount),
        @"transitionalCount": @(a.transitionalCount),
        @"inPlayTransitionalCount": @(a.inPlayTransitionalCount),
        @"movingBallCount": @(a.movingBallCount),
        @"rejectedSnapshots": @(a.rejectedSnapshots),
        @"acceptedSnapshots": @(a.acceptedSnapshots),
        @"forecastEnabled": @(gR4PredictionEnabled),
        @"forecastValid": @(gR4Forecast.valid),
        @"forecastPathCount": @(gR4Forecast.pathCount),
        @"forecastPocketCandidateCount": @(gR4Forecast.pocketCandidateCount),
        @"projectionValid": @(gR4SurfaceProjection.valid),
        @"projectionProblems": @(gR4ProjectionProblems),
    });
}

// ---------------------------------------------------------------------------
// Read-only live geometry. The pure analyzer performs a second validation on
// the completed value; a failed read clears the previous rectangle.
// ---------------------------------------------------------------------------

static inline bool R4PlausiblePointer(uintptr_t value) {
    return value >= 0x100000000ULL && value < 0x0001000000000000ULL && (value & 7u) == 0;
}

static bool R4ReadU64(uint64_t address, uint64_t *out) {
    if (!R4PlausiblePointer((uintptr_t)address)) return false;
    *out = *(volatile const uint64_t *)(uintptr_t)address;
    return true;
}

static bool R4ReadDouble(uint64_t address, double *out) {
    if (!R4PlausiblePointer((uintptr_t)address)) return false;
    *out = *(volatile const double *)(uintptr_t)address;
    return true;
}

// Returns nil and fills geometry on success, otherwise a stable reason string.
static NSString *R4ReadTableGeometry(uint64_t tableAddress, eightball_r4::TableGeometry &g) {
    std::memset(&g, 0, sizeof(g));
    if (!R4PlausiblePointer((uintptr_t)tableAddress)) return @"invalid_table_pointer";
    uint64_t properties = 0;
    if (!R4ReadU64(tableAddress + kR4TablePropertiesOffset, &properties) ||
        !R4PlausiblePointer((uintptr_t)properties)) return @"invalid_properties_pointer";
    Class propertiesClass = object_getClass((__bridge id)(void *)(uintptr_t)properties);
    const char *rawName = propertiesClass ? class_getName(propertiesClass) : "unknown";
    if (!rawName) return @"unknown_properties_class";
    const R4PropertiesLayout *layout = NULL;
    for (size_t i = 0; i < sizeof(kR4PropertiesLayouts) / sizeof(kR4PropertiesLayouts[0]); i++) {
        if (std::strcmp(rawName, kR4PropertiesLayouts[i].className) == 0) {
            layout = &kR4PropertiesLayouts[i];
            break;
        }
    }
    if (!layout) return @"unexpected_properties_class";

    uint64_t aimBegin = 0, aimEnd = 0;
    if (!R4ReadU64(properties + layout->aimPointsOffset, &aimBegin) ||
        !R4ReadU64(properties + layout->aimPointsOffset + 8, &aimEnd) ||
        !R4PlausiblePointer((uintptr_t)aimBegin) || !R4PlausiblePointer((uintptr_t)aimEnd) ||
        aimEnd <= aimBegin || ((aimEnd - aimBegin) % 16) != 0 ||
        (aimEnd - aimBegin) / 16 != 6) return @"aim_points_vector_not_six_pairs";
    uint64_t centersBegin = 0, centersEnd = 0;
    if (!R4ReadU64(properties + layout->pocketsOffset, &centersBegin) ||
        !R4ReadU64(properties + layout->pocketsOffset + 8, &centersEnd) ||
        !R4PlausiblePointer((uintptr_t)centersBegin) || !R4PlausiblePointer((uintptr_t)centersEnd) ||
        centersEnd <= centersBegin || ((centersEnd - centersBegin) % 16) != 0 ||
        centersEnd - centersBegin != aimEnd - aimBegin) return @"pocket_centers_vector_not_six_pairs";
    for (uint64_t i = 0; i < 6; i++) {
        double ax = 0.0, ay = 0.0, cx = 0.0, cy = 0.0;
        if (!R4ReadDouble(aimBegin + i * 16, &ax) || !R4ReadDouble(aimBegin + i * 16 + 8, &ay) ||
            !std::isfinite(ax) || !std::isfinite(ay) ||
            std::fabs(ax) > 1000.0 || std::fabs(ay) > 1000.0) return @"pocket_aim_point_value_invalid";
        if (!R4ReadDouble(centersBegin + i * 16, &cx) || !R4ReadDouble(centersBegin + i * 16 + 8, &cy) ||
            !std::isfinite(cx) || !std::isfinite(cy) ||
            std::fabs(cx) > 1000.0 || std::fabs(cy) > 1000.0) return @"pocket_center_value_invalid";
        g.pocketAimPoints[i].x = ax;
        g.pocketAimPoints[i].y = ay;
        g.pocketCenters[i].x = cx;
        g.pocketCenters[i].y = cy;
    }
    double bounds[4] = {0.0, 0.0, 0.0, 0.0};
    for (uint64_t i = 0; i < 4; i++) {
        if (!R4ReadDouble(tableAddress + kR4TableBoundsOffset + i * 8, &bounds[i])) {
            return @"table_bounds_unreadable";
        }
        if (!std::isfinite(bounds[i])) return @"table_bounds_non_finite";
    }
    if (bounds[0] < -1000.0 || bounds[0] > 1000.0 ||
        bounds[1] < -1000.0 || bounds[1] > 1000.0 ||
        bounds[2] < 50.0 || bounds[2] > 1000.0 ||
        bounds[3] < 25.0 || bounds[3] > 1000.0) return @"table_bounds_dimensions_unexpected";
    g.valid = true;
    g.minX = bounds[0];
    g.minY = bounds[1];
    g.maxX = bounds[0] + bounds[2];
    g.maxY = bounds[1] + bounds[3];
    g.pocketCount = 6;
    return nil;
}

static BOOL R4GeometryEqual(const eightball_r4::TableGeometry &a, const eightball_r4::TableGeometry &b) {
    return std::memcmp(&a, &b, sizeof(a)) == 0;
}

static void R4LogGeometryObservation(const eightball_r4::TableGeometry &g,
                                     BOOL valid, NSString *failure, uint64_t sampleNo) {
    NSMutableDictionary *fields = [@{
        @"sampleNo": @(sampleNo),
        @"geometryValid": @(valid),
        @"geometrySource": @"Table+0x3f8 properties selected by runtime class; bounds Table+0x5d0",
    } mutableCopy];
    if (valid) {
        [fields addEntriesFromDictionary:R4GeometryFields(g)];
    } else {
        fields[@"failure"] = failure ?: @"geometry_rejected";
    }
    R4Emit(@"r4_geometry_observed", fields);
}

static void R4RefreshGeometry(uint64_t tableAddress, uint64_t sampleNo) {
    eightball_r4::TableGeometry g = {};
    NSString *failure = R4ReadTableGeometry(tableAddress, g);
    BOOL valid = failure == nil && eightball_r4::IsValidTableGeometry(g);
    if (!valid && failure == nil) failure = @"analyzer_geometry_rejected";
    if (!valid) std::memset(&g, 0, sizeof(g));
    gR4Analyzer.SetGeometry(g);

    const BOOL changed = !gR4HasGeometryObservation || valid != gR4LastGeometryWasValid ||
        (!valid && ![failure isEqualToString:gR4LastGeometryFailure]) ||
        (valid && !R4GeometryEqual(g, gR4LastLoggedGeometry));
    if (changed) R4LogGeometryObservation(g, valid, failure, sampleNo);
    gR4HasGeometryObservation = YES;
    gR4LastGeometryWasValid = valid;
    gR4LastGeometryFailure = valid ? nil : [failure copy];
    if (valid) gR4LastLoggedGeometry = g;
}

// ---------------------------------------------------------------------------
// Renderer. Transparent, display-only full-screen overlay. Physics positions
// are mapped through the game's current ball-node layout, then drawn in the
// overlay's UIKit points. There is no self-scaled plot or fixed card here.
// ---------------------------------------------------------------------------

static UIColor *R4Color(uint32_t rgb, CGFloat alpha) {
    return [UIColor colorWithRed:(CGFloat)((rgb >> 16) & 0xff) / 255.0
                           green:(CGFloat)((rgb >> 8) & 0xff) / 255.0
                            blue:(CGFloat)(rgb & 0xff) / 255.0
                           alpha:alpha];
}

// Both observed trails and forecast paths use the same ball-number identity.
// The projection and style decisions are pure and host-tested; CoreGraphics
// only strokes the resulting point sequence.
static BOOL R4StrokeOnTablePath(CGContextRef context,
                                const eightball_r4::Vec2 *points,
                                int pointCount,
                                const eightball_r4::SurfaceStroke &stroke) {
    if (!context || !points || pointCount < 2) return NO;
    if (stroke.kind == eightball_r4::kSurfaceLineNone) return NO;

    CGContextSaveGState(context);
    CGContextSetShouldAntialias(context, true);
    CGContextSetLineWidth(context, 2.5);
    CGContextSetLineCap(context, kCGLineCapRound);
    CGContextSetLineJoin(context, kCGLineJoinRound);
    CGContextSetStrokeColorWithColor(context, R4Color(stroke.rgb, 1.0).CGColor);
    if (stroke.kind == eightball_r4::kSurfaceLineDashed) {
        const CGFloat dash[] = {7.0, 5.0};
        CGContextSetLineDash(context, 0.0, dash, 2);
    } else {
        CGContextSetLineDash(context, 0.0, NULL, 0);
    }

    CGContextBeginPath(context);
    for (int i = 0; i < pointCount; i++) {
        eightball_r4::SurfacePoint point;
        if (!gR4SurfaceProjection.Map(points[i].x, points[i].y, &point)) {
            // Do not join across a bad sample or paint a partial path.
            CGContextRestoreGState(context);
            return NO;
        }
        if (i == 0) {
            CGContextMoveToPoint(context, (CGFloat)point.x, (CGFloat)point.y);
        } else {
            CGContextAddLineToPoint(context, (CGFloat)point.x, (CGFloat)point.y);
        }
    }
    CGContextStrokePath(context);
    CGContextRestoreGState(context);
    return YES;
}

// Terminal circles use the same calibrated topology-to-surface mapping and the
// same identity palette as the paths. Solids and the cue are filled discs;
// stripes are outline-only rings, never filled or tinted with a white core.
static BOOL R4DrawEndpointMarker(CGContextRef context, int number,
                                 eightball_r4::Vec2 position) {
    const int style = eightball_r4::GuidelineMarkerStyleForBall(number);
    if (!context || style == eightball_r4::kGuidelineMarkerNone) return NO;
    eightball_r4::SurfaceStroke stroke;
    if (!eightball_r4::SurfaceStrokeForBall(number, &stroke)) return NO;
    eightball_r4::SurfacePoint point;
    if (!gR4SurfaceProjection.Map(position.x, position.y, &point)) return NO;
    const CGFloat radius = style == eightball_r4::kGuidelineMarkerFilled
        ? (CGFloat)eightball_r4::kGuidelineEndpointFilledRadiusPoints
        : (CGFloat)eightball_r4::kGuidelineEndpointOutlineRadiusPoints;
    const CGRect box = CGRectMake((CGFloat)point.x - radius, (CGFloat)point.y - radius,
                                  radius * 2.0, radius * 2.0);
    CGContextSaveGState(context);
    CGContextSetShouldAntialias(context, true);
    if (style == eightball_r4::kGuidelineMarkerFilled) {
        CGContextSetFillColorWithColor(context, R4Color(stroke.rgb, 1.0).CGColor);
        CGContextFillEllipseInRect(context, box);
    } else {
        CGContextSetStrokeColorWithColor(context, R4Color(stroke.rgb, 1.0).CGColor);
        CGContextSetLineWidth(context, (CGFloat)eightball_r4::kGuidelineEndpointOutlineStrokePoints);
        CGContextStrokeEllipseInRect(context, box);
    }
    CGContextRestoreGState(context);
    return YES;
}

// Predicted pocket candidates produce a screen-space ring around the pocket
// opening: green for a legal object ball, red for an illegal ball or scratch.
// A pocket with both gets an inner green ring and an outer red warning ring.
// A dark under-stroke keeps the warning legible on rails and on the table.
static BOOL R4DrawPocketZone(CGContextRef context, int pocketIndex,
                             const eightball_r4::PreShotForecast &forecast) {
    if (!context || pocketIndex < 0 || pocketIndex >= eightball_r4::kMaxPockets) return NO;
    const int mask = forecast.pocketZoneMask[pocketIndex];
    const bool legal = (mask & eightball_r4::kGuidelinePocketZoneLegal) != 0;
    const bool illegal = (mask & eightball_r4::kGuidelinePocketZoneIllegal) != 0;
    if (!legal && !illegal) return NO;
    const eightball_r4::Vec2 center = forecast.pocketZoneCenters[pocketIndex];
    eightball_r4::SurfacePoint point;
    if (!gR4SurfaceProjection.Map(center.x, center.y, &point)) return NO;
    CGContextSaveGState(context);
    CGContextSetShouldAntialias(context, true);
    if (legal) {
        const CGFloat radius = (CGFloat)(illegal
            ? eightball_r4::kGuidelinePocketGreenWithRedRadiusPoints
            : eightball_r4::kGuidelinePocketGreenRadiusPoints);
        const CGRect box = CGRectMake((CGFloat)point.x - radius, (CGFloat)point.y - radius,
                                      radius * 2.0, radius * 2.0);
        CGContextSetLineWidth(context, (CGFloat)eightball_r4::kGuidelinePocketZoneStrokePoints + 2.4);
        CGContextSetStrokeColorWithColor(context, R4Color(0x07120e, 0.78).CGColor);
        CGContextStrokeEllipseInRect(context, box);
        CGContextSetLineWidth(context, (CGFloat)eightball_r4::kGuidelinePocketZoneStrokePoints);
        CGContextSetStrokeColorWithColor(context, R4Color(0x35f27f, 1.0).CGColor);
        CGContextStrokeEllipseInRect(context, box);
    }
    if (illegal) {
        const CGFloat radius = (CGFloat)eightball_r4::kGuidelinePocketRedRadiusPoints;
        const CGRect box = CGRectMake((CGFloat)point.x - radius, (CGFloat)point.y - radius,
                                      radius * 2.0, radius * 2.0);
        CGContextSetLineWidth(context, (CGFloat)eightball_r4::kGuidelinePocketZoneStrokePoints + 2.4);
        CGContextSetStrokeColorWithColor(context, R4Color(0x1a0608, 0.80).CGColor);
        CGContextStrokeEllipseInRect(context, box);
        CGContextSetLineWidth(context, (CGFloat)eightball_r4::kGuidelinePocketZoneStrokePoints);
        CGContextSetStrokeColorWithColor(context, R4Color(0xff3b4e, 1.0).CGColor);
        CGContextStrokeEllipseInRect(context, box);
    }
    CGContextRestoreGState(context);
    return YES;
}

@interface EightBallR4MapView : UIView {
    eightball_r4::Analysis _analysis;
    eightball_r4::TrajectoryForecast _forecast;
    eightball_r4::PreShotForecast _guidelines;
    BOOL _enabled;
    BOOL _hasAnalysis;
    BOOL _forecastEnabled;
    BOOL _sampleFresh;
    NSTimeInterval _lastUpdateUptime;
    NSTimer *_freshnessTimer;
}
- (void)updateWithAnalysis:(const eightball_r4::Analysis *)analysis
                  forecast:(const eightball_r4::TrajectoryForecast *)forecast
                guidelines:(const eightball_r4::PreShotForecast *)guidelines
           forecastEnabled:(BOOL)forecastEnabled
                 liveMatch:(BOOL)liveMatch
                   enabled:(BOOL)enabled;
@end

@implementation EightBallR4MapView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.clearsContextBeforeDrawing = YES;
        self.userInteractionEnabled = NO;
        self.contentMode = UIViewContentModeRedraw;
        self.isAccessibilityElement = YES;
        self.accessibilityLabel = @"R4 read-only on-table trajectory overlay";
        self.accessibilityValue = @"Off";
        _enabled = NO;
        _hasAnalysis = NO;
        _forecastEnabled = NO;
        _sampleFresh = NO;
        _lastUpdateUptime = 0.0;
        std::memset(&_analysis, 0, sizeof(_analysis));
        std::memset(&_forecast, 0, sizeof(_forecast));
        std::memset(&_guidelines, 0, sizeof(_guidelines));
        _freshnessTimer = [NSTimer timerWithTimeInterval:kR4FreshnessTimerIntervalSeconds
                                                  target:self
                                                selector:@selector(freshnessTimerFired:)
                                                userInfo:nil
                                                 repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:_freshnessTimer forMode:NSRunLoopCommonModes];
    }
    return self;
}

- (void)updateWithAnalysis:(const eightball_r4::Analysis *)analysis
                  forecast:(const eightball_r4::TrajectoryForecast *)forecast
                guidelines:(const eightball_r4::PreShotForecast *)guidelines
           forecastEnabled:(BOOL)forecastEnabled
                 liveMatch:(BOOL)liveMatch
                   enabled:(BOOL)enabled {
    _lastUpdateUptime = [NSProcessInfo processInfo].systemUptime;
    if (!enabled || !liveMatch) {
        // A retained backing store is not evidence about the current screen.
        // Drop every copied input as well as hiding the view, so returning to
        // the table can only paint data from a new live sample.
        std::memset(&_analysis, 0, sizeof(_analysis));
        std::memset(&_forecast, 0, sizeof(_forecast));
        std::memset(&_guidelines, 0, sizeof(_guidelines));
        _sampleFresh = NO;
        _enabled = NO;
        _hasAnalysis = NO;
        _forecastEnabled = NO;
        self.hidden = YES;
        self.accessibilityValue = @"Off";
        [self setNeedsDisplay];
        return;
    }
    std::memcpy(&_analysis, analysis, sizeof(_analysis));
    std::memcpy(&_forecast, forecast, sizeof(_forecast));
    std::memcpy(&_guidelines, guidelines, sizeof(_guidelines));
    _sampleFresh = YES;
    _hasAnalysis = YES;
    _enabled = enabled;
    _forecastEnabled = forecastEnabled;
    self.hidden = NO;
    self.accessibilityValue = EightBallR4StatusLine();
    [self setNeedsDisplay];
}

- (void)freshnessTimerFired:(NSTimer *)timer {
    (void)timer;
    if (!_sampleFresh) return;
    const NSTimeInterval age = [NSProcessInfo processInfo].systemUptime - _lastUpdateUptime;
    if (age <= kR4FreshSampleMaxAgeSeconds) return;
    std::memset(&_analysis, 0, sizeof(_analysis));
    std::memset(&_forecast, 0, sizeof(_forecast));
    std::memset(&_guidelines, 0, sizeof(_guidelines));
    _sampleFresh = NO;
    _enabled = NO;
    _hasAnalysis = NO;
    _forecastEnabled = NO;
    self.accessibilityValue = @"Off";
    self.hidden = YES;
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    (void)rect;
    CGContextRef context = UIGraphicsGetCurrentContext();
    if (!context) return;
    // clearContextBeforeDrawing is a request, not a guarantee that an opaque
    // backing bitmap from the last shot is gone. Clear explicitly on every
    // draw, before any early return; an empty frame must paint empty.
    CGContextClearRect(context, self.bounds);
    if (!_sampleFresh || !_enabled || !_hasAnalysis || !gR4SurfaceProjection.valid) return;
    const eightball_r4::Analysis &a = _analysis;

    if (a.snapshotValid && a.geometryValid) {
    // Recent observed motion only, and only while that ball is actually
    // rolling. The analyzer keeps the last trail as history for diagnostics;
    // history is not a current frame and must never be painted after a stop.
    // Its segments already break at gaps and resets.
    for (int n = 0; n < eightball_r4::kMaxBalls; n++) {
        const eightball_r4::Track &t = a.tracks[n];
        if (!eightball_r4::GuidelineShouldPaintObservedTrail(t)) continue;
        eightball_r4::SurfaceStroke stroke;
        if (!eightball_r4::SurfaceStrokeForBall(n, &stroke)) continue;
        R4StrokeOnTablePath(context, t.trail, t.trailCount, stroke);
    }

    // Experimental forecast paths are model output from sampled state. They
    // never write to or steer the game. Disabled, stale or invalid forecasts
    // are not painted: R4 clears the forecast on stop, disable and reset.
    if (_forecastEnabled && _forecast.valid) {
        for (int n = 0; n < eightball_r4::kMaxBalls; n++) {
            const eightball_r4::ForecastTrajectory &p = _forecast.paths[n];
            if (!p.hasPath || p.number != n) continue;
            if (p.pointCount < 2 || p.pointCount > eightball_r4::kForecastMaxPathPoints) continue;
            eightball_r4::SurfaceStroke stroke;
            if (!eightball_r4::SurfaceStrokeForBall(p.number, &stroke)) continue;
            R4StrokeOnTablePath(context, p.points, p.pointCount, stroke);
            R4DrawEndpointMarker(context, p.number, p.end);
        }
    }

    // An aiming-only layer. The producer clears _guidelines on release,
    // motion, hold, opponent ownership and turn end, so this never paints an
    // earlier shot.
    if (_forecastEnabled && _guidelines.valid) {
        for (int n = 0; n < eightball_r4::kMaxBalls; n++) {
            const eightball_r4::ForecastTrajectory &p = _guidelines.paths[n];
            if (!p.hasPath || p.number != n) continue;
            if (p.outcome == eightball_r4::kGuidelineResting) continue;
            if (p.pointCount < 2 || p.pointCount > eightball_r4::kForecastMaxPathPoints) continue;
            eightball_r4::SurfaceStroke stroke;
            if (!eightball_r4::SurfaceStrokeForBall(p.number, &stroke)) continue;
            R4StrokeOnTablePath(context, p.points, p.pointCount, stroke);
        }
        // Circles are rest markers only. Their position is the exact final
        // point of the stroke, never a separately estimated endpoint. Pocket
        // candidates use the pocket zones; bounded/unresolved paths have no
        // known final rest and therefore no rest circle.
        for (int n = 0; n < eightball_r4::kMaxBalls; n++) {
            const eightball_r4::ForecastTrajectory &p = _guidelines.paths[n];
            eightball_r4::Vec2 restPoint;
            if (p.number != n ||
                !eightball_r4::GuidelineTerminalRestMarker(p, &restPoint)) continue;
            R4DrawEndpointMarker(context, n, restPoint);
        }
        for (int pocket = 0; pocket < eightball_r4::kMaxPockets; pocket++) {
            R4DrawPocketZone(context, pocket, _guidelines);
        }
    }
    }
}

@end

// ---------------------------------------------------------------------------
// Public entry points.
// ---------------------------------------------------------------------------

UIView *EightBallR4CreateView(void) {
    if (gR4MapView) return gR4MapView;
    EightBallR4MapView *view = [[EightBallR4MapView alloc] initWithFrame:UIScreen.mainScreen.bounds];
    view.hidden = !gR4Enabled;
    gR4MapView = view;
    return view;
}

static void R4ResetRuntimeState(void) {
    gR4Analyzer.Reset();
    gR4LastSampleWasLiveMatch = NO;
    std::memset(&gR4Forecast, 0, sizeof(gR4Forecast));
    std::memset(&gR4NativeCandidate, 0, sizeof(gR4NativeCandidate));
    gR4ForecastNative = NO;
    std::memset(&gR4Guidelines, 0, sizeof(gR4Guidelines));
    std::memset(&gR4GuidelinesCandidate, 0, sizeof(gR4GuidelinesCandidate));
    std::memset(&gR4SurfaceProjection, 0, sizeof(gR4SurfaceProjection));
    gR4ProjectionProblems = 0;
    gR4ProjectionLogState = -1;
    gR4ForecastCountdown = 0;
    gR4ForecastWasActive = NO;
    gR4GuidelinesCountdown = 0;
    gR4GuidelinesWasValid = NO;
    gR4GeometryCountdown = 0;
    gR4SummaryCounter = 0;
    gR4UiCounter = 0;
    gR4LastStatusKey = -1;
    gR4LastProblemKey = 0;
    gR4HasGeometryObservation = NO;
    gR4LastGeometryWasValid = NO;
    gR4LastGeometryFailure = nil;
    std::memset(&gR4LastLoggedGeometry, 0, sizeof(gR4LastLoggedGeometry));
}

static void R4PublishViewAndPanel(BOOL notifyPanel) {
    if (gR4MapView) {
        eightball_r4::Analysis copy;
        gR4Analyzer.CopyAnalysis(&copy);
        [gR4MapView updateWithAnalysis:&copy forecast:&gR4Forecast guidelines:&gR4Guidelines
                     forecastEnabled:(gR4Enabled && gR4PredictionEnabled)
                            liveMatch:gR4LastSampleWasLiveMatch enabled:gR4Enabled];
    }
    if (notifyPanel && gR4ChangeHandler) gR4ChangeHandler();
}

// CCNode's existing instance method. This declaration supplies its Cocos
// signature to the compiler; no method is added or replaced at runtime.
@interface NSObject (R4CocosWindowPoint)
- (CGPoint)convertToWindowSpace:(CGPoint)point;
@end

static NSArray<NSString *> *R4ProjectionProblemNames(uint32_t bits) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    if (bits & kR4ProjectionProblemNoAttachedVisual) [names addObject:@"no_attached_visual_ball"];
    if (bits & kR4ProjectionProblemNoXAxis) [names addObject:@"no_x_axis_scale"];
    if (bits & kR4ProjectionProblemNoYAxis) [names addObject:@"no_y_axis_scale"];
    if (bits & kR4ProjectionProblemConversion) [names addObject:@"window_conversion_failed"];
    if (bits & kR4ProjectionProblemDegenerate) [names addObject:@"degenerate_screen_projection"];
    if (bits & kR4ProjectionProblemNoSurfaceView) [names addObject:@"game_surface_view_unavailable"];
    return names;
}

// 56.36.1 has two unrelated engine surfaces. CCDirector's legacy openGLView is
// the NSObject-derived CCGLView wrapper, not a UIKit view. The object that
// actually backs the window hierarchy and implements UIKit geometry is
// CCGLView_MCPlatform : UIView. Find that live view through UIKit instead of
// asking the legacy Cocos accessor (which can also lazily allocate a blank
// base director rather than the instance the running game uses).
static void R4CollectSurfaceCandidates(UIView *view,
                                       NSUInteger depth,
                                       NSUInteger *visited,
                                       NSMutableArray<UIView *> *candidates) {
    if (!view || depth > 64 || *visited >= 4096 || candidates.count >= 64) return;
    if (view == gR4MapView) return;
    ++*visited;
    Class platformClass = NSClassFromString(@"CCGLView_MCPlatform");
    if (platformClass && [view isKindOfClass:platformClass]) {
        [candidates addObject:view];
    }
    for (UIView *child in view.subviews) {
        R4CollectSurfaceCandidates(child, depth + 1, visited, candidates);
    }
}

// The render surface can sit inside a game container/scene window. Choose the
// largest visible platform view; the probe's own overlay window contains
// EightBallR4MapView, never a game render surface.
static UIView *R4GameSurfaceView(NSMutableArray<NSString *> *candidateDescriptions,
                                  BOOL *outSelectedVisible,
                                  NSUInteger *outWindowCount) {
    NSMutableArray<UIView *> *candidates = [NSMutableArray array];
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    UIApplication *application = [UIApplication sharedApplication];
    for (UIScene *scene in application.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window && ![windows containsObject:window]) [windows addObject:window];
        }
    }
    if (outWindowCount) *outWindowCount = windows.count;
    NSUInteger visited = 0;
    for (UIWindow *window in windows) {
        if (window == gR4MapView.window) continue;
        R4CollectSurfaceCandidates(window, 0, &visited, candidates);
    }
    UIView *bestVisible = nil;
    UIView *bestAny = nil;
    CGFloat bestVisibleArea = -1.0;
    CGFloat bestAnyArea = -1.0;
    for (UIView *candidate in candidates) {
        const CGRect bounds = candidate.bounds;
        const CGFloat area = std::fabs((double)bounds.size.width * (double)bounds.size.height);
        if (candidateDescriptions.count < 64) {
            [candidateDescriptions addObject:[NSString stringWithFormat:@"%@ bounds=%@ frameInWindow=%@ hidden=%d alpha=%.2f window=%@",
                NSStringFromClass([candidate class]), NSStringFromCGRect(bounds),
                NSStringFromCGRect([candidate convertRect:bounds toView:nil]),
                candidate.hidden ? 1 : 0, (double)candidate.alpha,
                candidate.window ? NSStringFromClass([candidate.window class]) : @"<none>"]];
        }
        if (std::isfinite((double)area) && area > bestAnyArea) {
            bestAnyArea = area;
            bestAny = candidate;
        }
        const BOOL visible = candidate.window && candidate.window.hidden == NO &&
            candidate.hidden == NO && candidate.alpha > 0.01 && area > 0.0 &&
            std::isfinite((double)area);
        if (visible && area > bestVisibleArea) {
            bestVisibleArea = area;
            bestVisible = candidate;
        }
    }
    if (outSelectedVisible) *outSelectedVisible = bestVisible != nil;
    return bestVisible ?: bestAny;
}

static bool R4ReadVisualField(uintptr_t address, uint64_t offset, void *out, size_t size) {
    if (address < 0x1000 || !out || size == 0) return false;
    std::memcpy(out, (const void *)(address + (uintptr_t)offset), size);
    return true;
}

// The model and recorded data stay in physics coordinates. The game has
// already placed each ball's visual node at origin + axisScale * physics.
// Read that current layout, then convert the three parent-space basis samples
// through the live Cocos and UIKit transforms. On the supplied v8.6.2 device
// that conversion is finite but still reports the rendered sphere positions
// compressed (measured 13-trail fit: 0.776651 in X, 0.777078 in Y). The
// resulting affine is therefore display-space input to the captured visible-
// ball calibration in TrajectorySurface.h, not the final stroke transform.
// This translation unit still performs no explicit game-memory store.
static uint32_t R4RefreshSurfaceProjection(const ProbeRecord &rec) {
    uint32_t problems = 0;
    NSMutableArray<NSString *> *surfaceCandidates = [NSMutableArray array];
    BOOL surfaceSelectedVisible = NO;
    NSUInteger surfaceWindowCount = 0;
    bool haveOrigin = false;
    bool haveScaleX = false;
    bool haveScaleY = false;
    double originX = 0.0;
    double originY = 0.0;
    double scaleX = 0.0;
    double scaleY = 0.0;
    uintptr_t parentAddress = 0;
    const int copies = rec.sampledBalls > (uint64_t)eightball_r4::kMaxBalls
        ? eightball_r4::kMaxBalls : (int)rec.sampledBalls;

    for (int i = 0; i < copies; i++) {
        const ProbeBall &raw = rec.balls[i];
        uintptr_t visualAddress = 0;
        if (!R4ReadVisualField((uintptr_t)raw.address, kR4BallVisualBallOffset, &visualAddress, sizeof(visualAddress))) continue;
        if (visualAddress < 0x1000) continue;
        uintptr_t candidateParent = 0;
        if (!R4ReadVisualField(visualAddress, kR4CCNodeParentOffset, &candidateParent, sizeof(candidateParent))) continue;
        if (candidateParent < 0x1000) continue;
        double ballOrigin[2] = {0.0, 0.0};
        double visualPosition[2] = {0.0, 0.0};
        if (!R4ReadVisualField((uintptr_t)raw.address, kR4BallVisualOriginOffset, ballOrigin, sizeof(ballOrigin))) continue;
        if (!R4ReadVisualField(visualAddress, kR4CCNodePositionOffset, visualPosition, sizeof(visualPosition))) continue;
        if (!std::isfinite(ballOrigin[0]) || !std::isfinite(ballOrigin[1]) ||
            !std::isfinite(visualPosition[0]) || !std::isfinite(visualPosition[1])) continue;
        if (parentAddress == 0) parentAddress = candidateParent;
        if (!haveOrigin) {
            // Keep one ball's origin as the shared affine anchor. Scales may
            // come from other balls when this ball lies on a zero coordinate.
            originX = ballOrigin[0];
            originY = ballOrigin[1];
            haveOrigin = true;
        }
        if (originX != ballOrigin[0] || originY != ballOrigin[1]) continue;
        if (!haveScaleX && std::fabs(raw.positionX) > 1.0e-6) {
            const double candidate = (visualPosition[0] - originX) / raw.positionX;
            if (std::isfinite(candidate) && std::fabs(candidate) > 1.0e-9) {
                scaleX = candidate;
                haveScaleX = true;
            }
        }
        if (!haveScaleY && std::fabs(raw.positionY) > 1.0e-6) {
            const double candidate = (visualPosition[1] - originY) / raw.positionY;
            if (std::isfinite(candidate) && std::fabs(candidate) > 1.0e-9) {
                scaleY = candidate;
                haveScaleY = true;
            }
        }
    }

    if (!haveOrigin || parentAddress == 0) problems |= kR4ProjectionProblemNoAttachedVisual;
    if (!haveScaleX) problems |= kR4ProjectionProblemNoXAxis;
    if (!haveScaleY) problems |= kR4ProjectionProblemNoYAxis;
    UIView *const surfaceView = R4GameSurfaceView(surfaceCandidates, &surfaceSelectedVisible, &surfaceWindowCount);
    if (!gR4MapView || !surfaceView) problems |= kR4ProjectionProblemNoSurfaceView;
    eightball_r4::SurfaceProjection convertedProjection = {};
    eightball_r4::SurfaceProjection next = {};
    if (problems == 0) {
        id parent = (__bridge id)(void *)parentAddress;
        const CGPoint surfaceZero = [parent convertToWindowSpace:CGPointMake((CGFloat)originX, (CGFloat)originY)];
        const CGPoint surfaceX = [parent convertToWindowSpace:CGPointMake((CGFloat)(originX + scaleX), (CGFloat)originY)];
        const CGPoint surfaceY = [parent convertToWindowSpace:CGPointMake((CGFloat)originX, (CGFloat)(originY + scaleY))];
        const CGPoint windowZero = [surfaceView convertPoint:surfaceZero toView:nil];
        const CGPoint windowX = [surfaceView convertPoint:surfaceX toView:nil];
        const CGPoint windowY = [surfaceView convertPoint:surfaceY toView:nil];
        const CGPoint viewZero = [gR4MapView convertPoint:windowZero fromView:nil];
        const CGPoint viewX = [gR4MapView convertPoint:windowX fromView:nil];
        const CGPoint viewY = [gR4MapView convertPoint:windowY fromView:nil];
        const bool converted = std::isfinite(viewZero.x) && std::isfinite(viewZero.y) &&
            std::isfinite(viewX.x) && std::isfinite(viewX.y) &&
            std::isfinite(viewY.x) && std::isfinite(viewY.y);
        if (!converted) {
            problems |= kR4ProjectionProblemConversion;
        } else if (!eightball_r4::SurfaceProjectionBuilder::FromWindowSamples(
                       {viewZero.x, viewZero.y}, {viewX.x, viewX.y}, {viewY.x, viewY.y},
                       &convertedProjection)) {
            problems |= kR4ProjectionProblemDegenerate;
        } else if (!eightball_r4::CalibrateCapturedRenderProjection(
                       convertedProjection, eightball_r4::CapturedV862RenderCalibration(), &next)) {
            // A finite affine can still overflow the inverse calibration.
            // Keep it out of the renderer rather than drawing partial data.
            problems |= kR4ProjectionProblemDegenerate;
        }
    }

    gR4ProjectionProblems = problems;
    if (problems == 0 && next.valid) {
        gR4SurfaceProjection = next;
    } else {
        std::memset(&gR4SurfaceProjection, 0, sizeof(gR4SurfaceProjection));
        gR4ProjectionProblems = problems;
    }
    const int logState = problems == 0 ? 0 : (int)problems;
    if (gR4ProjectionLogState != logState) {
        gR4ProjectionLogState = logState;
        NSMutableDictionary *fields = [NSMutableDictionary dictionary];
        fields[@"valid"] = @(problems == 0);
        fields[@"problems"] = @(problems);
        fields[@"problemNames"] = R4ProjectionProblemNames(problems);
        fields[@"ballVisualBallOffset"] = @"0x18";
        fields[@"ballVisualOriginOffset"] = @"0x08";
        fields[@"ccNodePositionOffset"] = @"0x298";
        fields[@"ccNodeParentOffset"] = @"0x2e0";
        fields[@"conversion"] = @"existing_CCNode_convertToWindowSpace_surface_bounds_then_UIKit_live_game_surface_to_window_to_overlay";
        fields[@"surfaceLookup"] = @"connected_UIWindowScene_windows_to_CCGLView_MCPlatform_UIView_subviews_largest_visible";
        fields[@"platformViewClassFound"] = @(NSClassFromString(@"CCGLView_MCPlatform") != nil);
        fields[@"surfaceCandidateCount"] = @(surfaceCandidates.count);
        fields[@"surfaceCandidates"] = [surfaceCandidates copy];
        fields[@"scannedWindowCount"] = @(surfaceWindowCount);
        if (surfaceView) {
            fields[@"surfaceSelection"] = surfaceSelectedVisible ? @"largest_visible" : @"largest_fallback";
            fields[@"surfaceViewClass"] = NSStringFromClass([surfaceView class]);
            fields[@"surfaceBounds"] = NSStringFromCGRect(surfaceView.bounds);
            fields[@"surfaceFrameInItsWindow"] = NSStringFromCGRect([surfaceView convertRect:surfaceView.bounds toView:nil]);
            fields[@"surfaceWindowClass"] = surfaceView.window ? NSStringFromClass([surfaceView.window class]) : @"<none>";
            fields[@"surfaceContentScaleFactor"] = @(surfaceView.contentScaleFactor);
        }
        if (problems == 0) {
            fields[@"convertedXx"] = @(convertedProjection.xx);
            fields[@"convertedXy"] = @(convertedProjection.xy);
            fields[@"convertedTx"] = @(convertedProjection.tx);
            fields[@"convertedYx"] = @(convertedProjection.yx);
            fields[@"convertedYy"] = @(convertedProjection.yy);
            fields[@"convertedTy"] = @(convertedProjection.ty);
            fields[@"displayCalibration"] = @"captured_v86_visible_ball_trails_inverse_applied";
            fields[@"displayCalibrationScreenshotPixelsPerOverlayPoint"] = @3.0;
            fields[@"displayCalibrationReportedXPerVisibleX"] = @0.776651;
            fields[@"displayCalibrationReportedXOffsetPixels"] = @5.709;
            fields[@"displayCalibrationReportedYPerVisibleY"] = @0.777078;
            fields[@"displayCalibrationReportedYOffsetPixels"] = @97.120;
            fields[@"displayCalibrationFitResidualRmsXPixels"] = @2.67;
            fields[@"displayCalibrationFitResidualRmsYPixels"] = @5.53;
            fields[@"displayCoordinates"] = @"xx_xy_tx_yx_yy_ty_are_after_calibration_and_are_what_the_renderer_maps";
            // The six established coefficient keys are the calibrated values
            // actually consumed by the renderer. converted* retains the
            // pre-calibration Cocos/UIKit result for device diagnostics.
            fields[@"xx"] = @(next.xx);
            fields[@"xy"] = @(next.xy);
            fields[@"tx"] = @(next.tx);
            fields[@"yx"] = @(next.yx);
            fields[@"yy"] = @(next.yy);
            fields[@"ty"] = @(next.ty);
        }
        R4Emit(@"r4_projection_changed", fields);
    }
    return problems;
}

void EightBallR4Configure(NSString *directory, NSString *stamp, uint64_t sessionId) {
    (void)directory;
    (void)stamp;
    (void)sessionId;
    gR4Enabled = NO;
    gR4PredictionEnabled = NO;
    gR4Configured = YES;
    R4ResetRuntimeState();
    if (gR4MapView) {
        eightball_r4::Analysis copy;
        gR4Analyzer.CopyAnalysis(&copy);
        [gR4MapView updateWithAnalysis:&copy forecast:&gR4Forecast guidelines:&gR4Guidelines
                       forecastEnabled:NO liveMatch:NO enabled:NO];
    }
    R4Emit(@"r4_session_configured", @{
        @"feature": @"EngineeredGuidelines",
        @"mode": @"one_read_only_switch_observed_identity_trails_preshot_all_ball_rollout_and_predicted_endpoints",
        @"enabledByDefault": @NO,
        @"predictionEnabledByDefault": @NO,
        @"predictionArmedWhenGuidelinesEnabled": @YES,
        @"predictionControlIndependent": @NO,
        @"predictionControlLabel": @"Engineered Guidelines",
        @"predictionRequiresTableMapEnabled": @YES,
        @"predictionRefreshEveryEnabledSamples": @(kR4ForecastRefreshSamples),
        @"writesGameMemory": @NO,
        @"readsGameMemory": @"sampled ProbeRecord values plus live table geometry and the rendered ball-node layout only while enabled",
        @"requiresMasterSwitch": @NO,
        @"geometryRefreshEveryEnabledSamples": @(kR4GeometryRefreshSamples),
        @"summaryEveryAcceptedSnapshots": @(kR4SummaryIntervalSamples),
        @"geometrySource": @"Table+0x3f8 properties selected by runtime class; bounds Table+0x5d0",
        @"geometryLayouts": @[
            @{@"className": @"TenByFiveTableProperties", @"pocketCentersVectorOffset": @"0x38",
              @"objectAimPointsVectorOffset": @"0x50"},
            @{@"className": @"TenByFiveNarrowTableProperties", @"pocketCentersVectorOffset": @"0x68",
              @"objectAimPointsVectorOffset": @"0x80"},
        ],
        @"trailCapacity": @(eightball_r4::kTrailCapacity),
        @"movingStartSpeed": @(eightball_r4::kMovingStartSpeed),
        @"movingStopSpeed": @(eightball_r4::kMovingStopSpeed),
        @"maxGapSamples": @((unsigned long long)eightball_r4::kMaxGapSamples),
        @"maxGapSeconds": @(eightball_r4::kMaxGapSeconds),
        @"positionSlack": @(eightball_r4::kPositionSlack),
        @"positionRateFactor": @(eightball_r4::kPositionRateFactor),
        @"identityPolicy": @"sampled ball number only: 0 cue, 1-7 solid, 8 eight, 9-15 stripe",
        @"ownershipLabels": @NO,
        @"statePolicy": @"raw state 1 tracked; other states transitional or absent and never forecast bodies or obstacles; transitionalCount retains every non-stable sample, including potted state-4 balls sampled outside the rails; only inPlayTransitionalCount, the subset not provably fully outside the playing rectangle, holds the aim gate; potted count not used",
        @"motionPolicy": @"hysteresis on sampled velocity magnitude; trail is recent observed movement retained as history; only a currently moving on-table ball has a paintable trail",
        @"prediction": @YES,
        @"predictionMode": @"pre_shot_deterministic_rollout_from_current_aim_power_and_settled_ball_state_then_live_observed_motion_forecast",
        @"predictionExecutesShots": @NO,
        @"predictionWritesGameMemory": @NO,
        @"predictionProbabilities": @NO,
        @"predictionScopeMeaning": @"highest interaction class encountered: unresolved > any ball contact > any rail contact > direct; not calibrated confidence",
        @"predictionOutcomes": @[@"not_moving", @"stop", @"pocket_candidate", @"time_limit", @"rail_unresolved"],
        @"predictionMaxPaths": @16,
        @"predictionMaxPointsPerPath": @(eightball_r4::kForecastMaxPathPoints),
        @"predictionMaxHorizonSeconds": @(eightball_r4::kForecastMaxSeconds),
        @"predictionIntegrationStepSeconds": @(eightball_r4::kForecastStepSeconds),
        @"predictionMaxIntegrationSteps": @(eightball_r4::kForecastMaxSteps),
        @"predictionCoefficients": @{
            @"slidingDeceleration": @(eightball_r4::kForecastSlideDecel),
            @"rollingDeceleration": @(eightball_r4::kForecastRollDecel),
            @"spinTransfer": @(eightball_r4::kForecastSpinTransfer),
            @"slipEpsilon": @(eightball_r4::kForecastSlipEpsilon),
            @"ballRestitution": @(eightball_r4::kForecastBallRestitution),
            @"cushionNormalRestitution": @(eightball_r4::kForecastCushionNormalRestitution),
            @"cushionTangentRetention": @(eightball_r4::kForecastCushionTangentRetention),
            @"cushionSpinNormalRetention": @(eightball_r4::kForecastCushionSpinNormalRetention),
            @"cushionSpinTangentRetention": @(eightball_r4::kForecastCushionSpinTangentRetention),
            @"pocketCaptureRadius": @(eightball_r4::kForecastPocketCaptureRadius),
        },
        @"predictionCalibration": @"one_56.36.1_device_trace_offline_only; experimental_short_horizon_not_calibrated_probabilities",
        @"guidelinesCalibration": @"cushion_impulse_fitted_on_four_56.36.1_traces_offline; held_out_multiball_rollout_still_inaccurate; not_device_verified_precision_or_probability",
        @"guidelinesEnabledByDefault": @NO,
        @"guidelinesLaunchSpeedFormula": @"663.06*(1-sqrt(1-power))",
        @"guidelinesAimOnlyPreviewPower": @(eightball_r4::kGuidelineAimOnlyPreviewPower),
        @"guidelinesAimOnlyPreviewPolicy": @"the physics rollout treats sampled power zero as zero speed; for on-table visibility before the release slider is touched only, the display rolls out a fixed positive aim-only preview effort and labels it as a preview, not as the sampled power or a predicted zero-power shot",
        @"guidelinesCoefficients": @{
            @"ballRestitution": @(eightball_r4::kGuidelineBallRestitution),
            @"slidingDeceleration": @(eightball_r4::kGuidelineSlideDecel),
            @"rollingDeceleration": @(eightball_r4::kGuidelineRollDecel),
            @"spinTransfer": @(eightball_r4::kGuidelineSpinTransfer),
            @"cushionNormalRestitution": @(eightball_r4::kGuidelineCushionNormal),
            @"cushionTangentGain": @(eightball_r4::kGuidelineCushionTangentGain),
            @"cushionFriction": @(eightball_r4::kGuidelineCushionFriction),
            @"cushionRollInertia": @(eightball_r4::kGuidelineCushionRollInertia),
            @"cushionSidespinCoupling": @(eightball_r4::kGuidelineCushionSpinCoupling),
            @"cushionSidespinRetention": @(eightball_r4::kGuidelineCushionSpinRetention),
            @"pocketCaptureRadius": @(eightball_r4::kGuidelinePocketRadius),
            @"initialSurfaceSpeed": @(eightball_r4::kGuidelineInitialSurfaceSpeed),
            @"initialSidespin": @0.0,
        },
        @"guidelinesRefreshEveryEnabledSamples": @(kR4ForecastRefreshSamples),
        @"guidelinesRefreshOnInputChange": @YES,
        @"guidelinesInputPolicy": @"local Player One turn in accepted mode 5 or 7 with cue enabled, aim enabled and input active; settled on-table tracks, valid geometry and projection, no outside-area warnings and no in-play transitions; a non-stable ball wholly outside the playing rectangle (including a potted ball sampled in raw state 4) does not block readiness; neither powerMode nor the slider touch is an eligibility condition; current sampled guide angle and cue power; zero game writes; every aim or power change triggers a new rollout immediately",
        @"guidelineOutcomes": @[@"resting", @"stop", @"pocket_candidate", @"time_limit", @"rail_unresolved"],
        @"guidelineMarkerPolicy": @{
            @"cue0": @"filled", @"solids1to8": @"filled", @"stripes9to15": @"outline_only",
            @"palette": @"same ball identity colour as path", @"occupancy": @"predicted final on-table rest only: completed stop or already resting; pocket candidates, bounded time limits and unresolved exits get no rest marker", @"position": @"exact final point of the same path stroke, required to equal end exactly",
            @"filledRadiusPoints": @(eightball_r4::kGuidelineEndpointFilledRadiusPoints),
            @"outlineRadiusPoints": @(eightball_r4::kGuidelineEndpointOutlineRadiusPoints),
            @"outlineStrokePoints": @(eightball_r4::kGuidelineEndpointOutlineStrokePoints),
            @"identityOwnershipIndependent": @YES,
        },
        @"guidelinesPersistencePolicy": @"current-aim only: visible from the start of the local player's live cue through ordinary aiming and slider pulls until launch; no retention across power or aim changes, release, observed motion, analyzer hold, opponent ownership, turn end, switch off or reset; rejected candidate clears the display; while settled and aiming, unchanged inputs refresh periodically; the renderer also requires a live-mode sampling update no older than 0.5 seconds and withdraws the bitmap when sampling stops",
        @"guidelinePocketZonePolicy": @{
            @"green": @"predicted legal object-ball pocket candidate",
            @"red": @"predicted illegal ball or cue-ball scratch pocket candidate",
            @"bothAtOnePocket": @"inner green ring and outer red warning ring",
            @"radiusGreenPoints": @(eightball_r4::kGuidelinePocketGreenRadiusPoints),
            @"radiusGreenWithRedPoints": @(eightball_r4::kGuidelinePocketGreenWithRedRadiusPoints),
            @"radiusRedPoints": @(eightball_r4::kGuidelinePocketRedRadiusPoints),
            @"strokePoints": @(eightball_r4::kGuidelinePocketZoneStrokePoints),
            @"openTable": @"coloured object balls legal; eight ball and cue scratch illegal",
            @"assignedSolids": @"solids 1-7 legal; stripes and eight illegal until all seven solids are off table; cue scratch illegal",
            @"assignedStripes": @"stripes 9-15 legal; solids and eight illegal until all seven stripes are off table; cue scratch illegal",
            @"shooterSelection": @"hasEnteredPlayerTurn nonzero uses playerClassificationBackup; zero uses opponentClassificationBackup; only sampled values 1 and 2 map to solids/stripes, other values are open_or_unassigned",
            @"scope": @"sampled six-pocket capture candidates from the current approximate rollout, not a probability or guarantee; eight legality uses table state at rollout start",
        },
        @"renderPolicy": @"full_screen_transparent_overlay_on_the_game_table; sampled_physics_projected_through_current_ball_visual_layout_then_CCNode_parent_to_surface_bounds_then_UIKit_view_coordinate_conversion; no_floating_self_scaled_map",
        @"renderObserved": @"only currently moving on-table balls' recent observed trail points; retained stopped-ball history is never painted; segments broken by the existing analyzer on gaps and resets",
        @"renderForecast": @"single-switch output: current pre-shot all-ball paths, enlarged ball-coloured predicted-rest markers and legal/illegal predicted pocket rings for the whole local Player One cue-control interval at rest, including ordinary aiming before the release slider is touched and throughout power pulls; at sampled power zero the paths are an explicitly labelled fixed-effort aim preview; released/motion/hold/opponent states show only current observed trails and the separate live motion forecast; nothing from an ended aim is retained; no probability labels",
        @"renderMeasuredTrailsAndForecastsControlledBy": @"Engineered Guidelines",
        @"renderLineStyles": @{@"cue0": @"solid", @"solids1to7": @"solid", @"eight8": @"solid", @"stripes9to15": @"dashed"},
        @"renderPalette": @{@"cue0": @"0xf4f4ec", @"solidsAndStripes": @[@"0xf2c94c", @"0x3478e5", @"0xe5484d", @"0x9652d1", @"0xf08b32", @"0x2fa35b", @"0x9a3344"], @"eight8": @"0x121820"},
        @"renderProjectionSource": @"sampled Ball+0x18 visualBall; Ball+0x08 rendered origin; visualBall position +0x298; visualBall parent +0x2e0; parent convertToWindowSpace: gives render-surface bounds points; UIKit live CCGLView_MCPlatform UIView converts surface-to-window then overlay-window-to-view",
        @"renderProjectionRefresh": @"every enabled sample; invalid or degenerate conversion suppresses drawing; no pre-shot forecast survives to reappear when the projection returns",
        @"onInvalidSnapshot": @"clear live trails, live forecast and pre-shot forecast including endpoints and pocket zones; never reuse stale tracks or earlier aiming geometry",
        @"onInvalidGeometry": @"clear live trails, live forecast and pre-shot forecast; accept no new rollout until geometry is valid again",
        @"forecastFreshness": @"a valid pre-shot rollout is recomputed immediately on every sampled aim or power change and periodically while those inputs are unchanged, including ordinary powerMode-zero local aiming; launch, opponent ownership, motion, hold, turn end, invalid input, switch off or reset clears paths, endpoints and pocket zones; exiting live modes 5/7 clears every copied frame, every draw begins with an explicit CGContextClearRect even when ineligible, and a main-run-loop watchdog withdraws the bitmap after 0.5 seconds without a live-mode sampling update; no stale frame is displayed",
    });
}

void EightBallR4SetEnabled(BOOL enabled) {
    if (!gR4Configured) enabled = NO;
    if (gR4Enabled == enabled) return;
    if (enabled) {
        R4ResetRuntimeState();
        gR4Enabled = YES;
        // Engineered Guidelines is one switch: enabling it arms observed
        // trails, pre-shot rollout, live forecast and endpoint markers together.
        gR4PredictionEnabled = YES;
        R4Emit(@"r4_enabled_changed", @{
            @"enabled": @YES,
            @"mode": @"engineered_guidelines",
            @"forecastEnabled": @(gR4PredictionEnabled),
            @"writesGameMemory": @NO,
            @"geometryValid": @NO,
            @"liveDataAvailable": @NO,
        });
        R4LogStatus(gR4Analyzer.analysis());
        R4PublishViewAndPanel(YES);
        return;
    }

    const eightball_r4::Analysis &before = gR4Analyzer.analysis();
    BOOL wroteFinal = NO;
    if (before.acceptedSnapshots > 0 || before.rejectedSnapshots > 0) {
        R4Emit(@"r4_summary", R4SummaryFields(before, gR4Forecast, @"disabled"));
        wroteFinal = YES;
    }
    gR4Enabled = NO;
    gR4PredictionEnabled = NO;
    R4ResetRuntimeState();
    R4Emit(@"r4_enabled_changed", @{
        @"enabled": @NO,
        @"mode": @"engineered_guidelines",
        @"forecastEnabled": @(gR4PredictionEnabled),
        @"writesGameMemory": @NO,
        @"finalSummaryWritten": @(wroteFinal),
        @"liveDataAvailable": @NO,
    });
    R4PublishViewAndPanel(YES);
}

BOOL EightBallR4IsEnabled(void) {
    return gR4Enabled;
}

void EightBallR4SetPredictionEnabled(BOOL enabled) {
    // Compatibility spelling only. There is no independent forecast switch:
    // every read-only drawing mode is armed and disarmed together.
    EightBallR4SetEnabled(enabled);
}

BOOL EightBallR4IsPredictionEnabled(void) {
    return gR4PredictionEnabled;
}

void EightBallR4SetChangeHandler(EightBallR4ChangeHandler handler) {
    gR4ChangeHandler = handler ? [handler copy] : nil;
}

// The panel status reports the read-only Engineered Guidelines view. It does
// not reuse the experiment's write-related status text.
NSString *EightBallR4StatusLine(void) {
    if (!gR4Enabled) {
        return @"Engineered Guidelines OFF - no table reads or drawing.";
    }
    const eightball_r4::Analysis &a = gR4Analyzer.analysis();
    if (a.acceptedSnapshots == 0 && a.rejectedSnapshots == 0 && a.sampleNo == 0) {
        return @"Engineered Guidelines WAITING - enabled; no sample yet.";
    }
    if (!a.snapshotValid) {
        return @"Engineered Guidelines HOLD - invalid snapshot rejected. Live trails, pre-shot paths and markers cleared.";
    }
    if (!a.geometryValid) {
        return [NSString stringWithFormat:@"Engineered Guidelines HOLD - table geometry unavailable. Live trails, pre-shot paths and markers cleared; %d balls sampled.", a.trackedBallCount];
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    [parts addObject:[NSString stringWithFormat:@"%d on table", a.trackedBallCount]];
    if (a.inPlayTransitionalCount > 0) {
        [parts addObject:[NSString stringWithFormat:@"%d in transition", a.inPlayTransitionalCount]];
    }
    [parts addObject:[NSString stringWithFormat:@"%d rolling", a.movingBallCount]];
    NSString *body = [parts componentsJoinedByString:@", "];
    int outside = 0;
    for (int n = 0; n < eightball_r4::kMaxBalls; n++) {
        if (a.tracks[n].onTable && a.tracks[n].outsideBounds) outside++;
    }
    if (outside > 0) {
        return [NSString stringWithFormat:@"Engineered Guidelines HOLD - %@; %d outside playing area. Forecast withheld and pre-shot paths cleared.", body, outside];
    }
    if (!gR4SurfaceProjection.valid) {
        return [NSString stringWithFormat:@"Engineered Guidelines HOLD - %@. On-table projection unavailable (mask %u); nothing drawn on the table.",
                body, gR4ProjectionProblems];
    }
    if (a.movingBallCount > 0) {
        const eightball_r4::TrajectoryForecast &f = gR4Forecast;
        if (!f.valid) {
            return [NSString stringWithFormat:@"Engineered Guidelines LIVE - %@. Observed trails shown; live forecast unavailable (mask %u). Pre-shot paths cleared.", body, f.problems];
        }
        if (gR4ForecastNative) {
            return [NSString stringWithFormat:@"Engineered Guidelines LIVE — NATIVE EXPERIMENTAL, device-unvalidated — %@. Native observed-state rollout: %d paths, %d pocket candidate(s), %d unresolved. Pre-shot remains approximate.", body, f.pathCount, f.pocketCandidateCount, f.unresolvedCount];
        }
        return [NSString stringWithFormat:@"Engineered Guidelines LIVE - %@. Fitted APPROXIMATE fallback (%s): %d paths, %d pocket candidate(s), %d unresolved.", body, eightball_native::LastFailure(), f.pathCount, f.pocketCandidateCount, f.unresolvedCount];
    }
    if (gR4Guidelines.valid) {
        if (gR4Guidelines.aimOnlyPreview) {
            return [NSString stringWithFormat:@"Engineered Guidelines AIM PREVIEW - %@. Sampled cue power is zero; paths show a fixed %.0f%% effort preview, not the zero-power shot. %d paths, %d pocket candidate(s), %d unresolved. Approximate: long multi-ball paths can be unreliable; rings mark predicted legal/illegal pocket candidates.",
                    body, gR4Guidelines.power * 100.0, gR4Guidelines.pathCount,
                    gR4Guidelines.pocketCandidateCount, gR4Guidelines.unresolvedCount];
        }
        return [NSString stringWithFormat:@"Engineered Guidelines AIM - %@. Current pre-shot estimate: %d paths, %d pocket candidate(s), %d unresolved. Approximate: long multi-ball paths can be unreliable; rings mark predicted legal/illegal pocket candidates.",
                body, gR4Guidelines.pathCount, gR4Guidelines.pocketCandidateCount, gR4Guidelines.unresolvedCount];
    }
    return [NSString stringWithFormat:@"Engineered Guidelines READY - %@. Pre-shot paths appear for Player One's entire live cue interval at rest, including before the release slider is touched; withheld unless the sampled table state is valid and settled.", body];
}

void EightBallR4ProcessRecord(const ProbeRecord &rec) {
    if (!gR4Enabled) return;
    gR4LastSampleWasLiveMatch = std::isfinite(rec.game.gameMode) &&
        (rec.game.gameMode == 5.0 || rec.game.gameMode == 7.0);

    if (gR4GeometryCountdown <= 0) {
        R4RefreshGeometry(rec.tableAddress, rec.sampleNo);
        gR4GeometryCountdown = kR4GeometryRefreshSamples - 1;
    } else {
        gR4GeometryCountdown--;
    }

    eightball_r4::Snapshot snapshot = {};
    snapshot.sampleNo = rec.sampleNo;
    snapshot.monotonicNs = rec.monotonicNs;
    if (rec.sampledBalls > (uint64_t)eightball_r4::kMaxBalls) {
        snapshot.sampledCount = eightball_r4::kMaxBalls + 1;
    } else {
        snapshot.sampledCount = (int)rec.sampledBalls;
    }
    const int copies = rec.sampledBalls > (uint64_t)eightball_r4::kMaxBalls
        ? eightball_r4::kMaxBalls : (int)rec.sampledBalls;
    for (int i = 0; i < copies; i++) {
        const ProbeBall &raw = rec.balls[i];
        eightball_r4::BallSample &ball = snapshot.balls[i];
        int integer = 0;
        ball.number = eightball_r4::IsIntegerInRange(raw.number, 0, 15, &integer)
            ? integer : eightball_r4::kMaxBalls;
        ball.state = eightball_r4::IsIntegerInRange(raw.state, 0, eightball_r4::kMaxRawState, &integer)
            ? integer : eightball_r4::kMaxRawState + 1;
        ball.position.x = raw.positionX;
        ball.position.y = raw.positionY;
        ball.velocity.x = raw.velocityX;
        ball.velocity.y = raw.velocityY;
        ball.radius = raw.radius;
        ball.spinX = raw.spinX;
        ball.spinY = raw.spinY;
        ball.spinZ = raw.spinZ;
    }
    const BOOL accepted = gR4Analyzer.Ingest(snapshot);
    const eightball_r4::Analysis &a = gR4Analyzer.analysis();
    // Refresh first so the pre-shot layer is gated by this sample's
    // projection. A projection failure clears the forecast rather than letting
    // an earlier frame reappear when the projection returns.
    R4RefreshSurfaceProjection(rec);

    // Pure forecast from the just-ingested snapshot. Never reuse a path across
    // stop, invalid data, overlay disable or a prediction-toggle reset.
    if (gR4PredictionEnabled) {
        const BOOL inputReady = a.snapshotValid && a.geometryValid &&
            (a.warnings & eightball_r4::kWarningBallOutsidePlayingArea) == 0;
        if (!inputReady || a.movingBallCount == 0) {
            std::memset(&gR4Forecast, 0, sizeof(gR4Forecast));
            gR4ForecastNative = NO;
            gR4ForecastCountdown = 0;
            gR4ForecastWasActive = NO;
        } else if (gR4ForecastCountdown <= 0) {
            // Native first for the moving-ball forecast only. The untouched
            // fitted pre-shot engine remains below and is still approximate.
            if (eightball_native::PredictLive(a, snapshot, &gR4NativeCandidate)) {
                gR4Forecast = gR4NativeCandidate;
                gR4ForecastNative = YES;
            } else {
                eightball_r4::PredictTrajectories(a, &gR4Forecast);
                gR4ForecastNative = NO;
            }
            gR4ForecastCountdown = kR4ForecastRefreshSamples - 1;
            if (gR4Forecast.valid && !gR4ForecastWasActive) {
                gR4ForecastWasActive = YES;
                R4Emit(@"r4_forecast_summary", R4SummaryFields(a, gR4Forecast, @"motion_onset"));
            }
        } else {
            gR4ForecastCountdown--;
        }
    } else {
        std::memset(&gR4Forecast, 0, sizeof(gR4Forecast));
        gR4ForecastNative = NO;
        gR4ForecastCountdown = 0;
        gR4ForecastWasActive = NO;
    }
    // Engineered Guidelines: while the normal-game cue is held at rest, roll
    // every on-table ball forward from the sampled aim and power. The display
    // is one current aim, never a history: every input change and every
    // rejection replaces it whole, and leaving aiming clears it whole.
    if (gR4PredictionEnabled) {
        const BOOL inputReady = a.snapshotValid && a.geometryValid &&
            (a.warnings & eightball_r4::kWarningBallOutsidePlayingArea) == 0;
        const BOOL aiming = inputReady && gR4SurfaceProjection.valid &&
            eightball_r4::GuidelinePlayerOneIsUsingCue(
                rec.game.gameMode, rec.game.hasEnteredPlayerTurn,
                rec.cue.enabled, rec.cue.aimEnabled, rec.cue.inputActive);
        const BOOL settled = inputReady &&
            eightball_r4::GuidelineTableIsSettledForAim(a);
        if (!aiming || !settled) {
            eightball_r4::CommitValidGuidelineForecast(&gR4Guidelines, NULL);
            std::memset(&gR4GuidelinesCandidate, 0, sizeof(gR4GuidelinesCandidate));
            gR4GuidelinesCountdown = 0;
            gR4GuidelinesWasValid = NO;
        } else {
            bool aimOnlyPreview = false;
            const double rolloutPower = eightball_r4::GuidelineRolloutPower(rec.cue.power, &aimOnlyPreview);
            const BOOL inputsChanged = !gR4Guidelines.valid ||
                gR4Guidelines.aimRadians != rec.guideAimAngle ||
                gR4Guidelines.sampledPower != rec.cue.power ||
                gR4Guidelines.power != rolloutPower ||
                gR4Guidelines.aimOnlyPreview != aimOnlyPreview;
            if (gR4GuidelinesCountdown <= 0 || inputsChanged) {
                std::memset(&gR4GuidelinesCandidate, 0, sizeof(gR4GuidelinesCandidate));
                eightball_r4::PredictEngineeredGuidelines(a, rec.guideAimAngle, rolloutPower, &gR4GuidelinesCandidate);
                gR4GuidelinesCountdown = kR4ForecastRefreshSamples - 1;
                if (gR4GuidelinesCandidate.valid) {
                    gR4GuidelinesCandidate.sampledPower = rec.cue.power;
                    gR4GuidelinesCandidate.aimOnlyPreview = aimOnlyPreview;
                    const double shooterClassification = rec.game.playerClassificationBackup;
                    const int shooterGroup = eightball_r4::GuidelineGroupFromClassification(shooterClassification);
                    eightball_r4::AnnotateGuidelinePocketZones(&gR4GuidelinesCandidate, a.geometry, shooterGroup);
                }
                const BOOL wasValid = gR4GuidelinesWasValid;
                gR4GuidelinesWasValid = eightball_r4::CommitValidGuidelineForecast(
                    &gR4Guidelines, &gR4GuidelinesCandidate) ? YES : NO;
                if (gR4GuidelinesWasValid && !wasValid) {
                    R4Emit(@"r4_guidelines_summary", R4SummaryFields(a, gR4Forecast, @"preshot_onset"));
                }
            } else {
                gR4GuidelinesCountdown--;
            }
        }
    } else {
        std::memset(&gR4Guidelines, 0, sizeof(gR4Guidelines));
        std::memset(&gR4GuidelinesCandidate, 0, sizeof(gR4GuidelinesCandidate));
        gR4GuidelinesCountdown = 0;
        gR4GuidelinesWasValid = NO;
    }
    // Log only real state changes; the overlay refreshes at the sample rate.
    int statusKey = 0;
    if (a.acceptedSnapshots == 0 && a.rejectedSnapshots == 0 && a.sampleNo == 0) {
        statusKey = 1;
    } else if (!a.snapshotValid) {
        statusKey = 2;
    } else if (!a.geometryValid) {
        statusKey = 3;
    } else if ((a.warnings & eightball_r4::kWarningBallOutsidePlayingArea) != 0) {
        statusKey = 5;
    } else if (!gR4SurfaceProjection.valid) {
        statusKey = 0x100 | (int)gR4ProjectionProblems;
    } else {
        statusKey = 4;
    }
    const int problemKey = (!a.snapshotValid) ? (int)a.snapshotProblems : 0;
    if (statusKey != gR4LastStatusKey || (statusKey == 2 && problemKey != gR4LastProblemKey)) {
        R4LogStatus(a);
        gR4LastStatusKey = statusKey;
        gR4LastProblemKey = problemKey;
    }

    if (accepted) {
        gR4SummaryCounter++;
        if (gR4SummaryCounter >= kR4SummaryIntervalSamples) {
            gR4SummaryCounter = 0;
            R4Emit(@"r4_summary", R4SummaryFields(a, gR4Forecast, @"periodic"));
        }
    }

    BOOL notify = NO;
    gR4UiCounter++;
    if (gR4UiCounter >= kR4UiNotifyIntervalSamples) {
        gR4UiCounter = 0;
        notify = YES;
    }
    R4PublishViewAndPanel(notify);
}
