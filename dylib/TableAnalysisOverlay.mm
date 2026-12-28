// R4A/R4B: opt-in, read-only table analysis, top-down observed map and an
// experimental trajectory forecast. This translation unit never stores to game
// memory. It reads the same sampled ball values and live table properties as
// the v7 controller, then hands plain values to the pure headers in
// TableAnalysis.h and TrajectoryPrediction.h.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#include "TableAnalysis.h"
#include "TrajectoryPrediction.h"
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
// than on every 60 Hz sample; every forecast still starts from the current map.
static const int kR4ForecastRefreshSamples = 6;

// Duplicated from the proven v7 geometry reader on purpose: R3's writer module
// stays untouched, and both readers use only the 56.36.1 offsets below.
static const uint64_t kR4TablePropertiesOffset = 0x3f8;
static const uint64_t kR4TableBoundsOffset = 0x5d0;
static const double kR4MapWidthPoints = 300.0;
static const double kR4MapHeightPoints = 176.0;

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
static int gR4ForecastCountdown = 0;
static BOOL gR4ForecastWasActive = NO;
static eightball_r4::TrajectoryForecast gR4Forecast = {};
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
    return [@{
        @"summaryKind": kind ?: @"periodic",
        @"sampleNo": @(a.sampleNo),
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
        @"movingBallCount": @(a.movingBallCount),
        @"rejectedSnapshots": @(a.rejectedSnapshots),
        @"acceptedSnapshots": @(a.acceptedSnapshots),
        @"forecastEnabled": @(gR4PredictionEnabled),
        @"forecastValid": @(gR4Forecast.valid),
        @"forecastPathCount": @(gR4Forecast.pathCount),
        @"forecastPocketCandidateCount": @(gR4Forecast.pocketCandidateCount),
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
// Renderer. A compact floating card at the top-left. It is not projected onto
// the game table: positions are plotted in physics coordinates with +Y up.
// ---------------------------------------------------------------------------

static UIColor *R4Color(uint32_t rgb, CGFloat alpha) {
    return [UIColor colorWithRed:(CGFloat)((rgb >> 16) & 0xff) / 255.0
                           green:(CGFloat)((rgb >> 8) & 0xff) / 255.0
                            blue:(CGFloat)(rgb & 0xff) / 255.0
                           alpha:alpha];
}

static UIColor *R4BallColor(int number) {
    static const uint32_t solidColors[8] = {
        0xf4f4ec, 0xf2c94c, 0x3478e5, 0xe5484d, 0x9652d1, 0xf08b32, 0x2fa35b, 0x9a3344,
    };
    if (number < 0 || number > 15) return R4Color(0x9aa8b2, 1.0);
    if (number == 0) return R4Color(solidColors[0], 1.0);
    if (number == 8) return R4Color(0x121820, 1.0);
    if (number >= 1 && number <= 7) return R4Color(solidColors[number], 1.0);
    return R4Color(solidColors[number - 8], 1.0);
}

static UIColor *R4NumberColor(int number) {
    static const BOOL darkText[8] = {YES, YES, NO, NO, NO, YES, NO, NO};
    if (number == 0) return R4Color(0x13212a, 1.0);
    if (number == 8) return R4Color(0xf4f7f8, 1.0);
    if (number >= 1 && number <= 7) {
        return (number == 6) ? R4Color(0xf4f7f8, 1.0) : (darkText[number] ? R4Color(0x10202a, 1.0) : R4Color(0xf4f7f8, 1.0));
    }
    if (number >= 9 && number <= 15) {
        return darkText[number - 8] ? R4Color(0x10202a, 1.0) : R4Color(0xf4f7f8, 1.0);
    }
    return R4Color(0x10202a, 1.0);
}

// Brighter identity palette reserved for dashed forecasts so they stay
// distinguishable from the solid observed trails and the dark 8 ball.
static UIColor *R4ForecastColor(int number) {
    static const uint32_t colors[16] = {
        0xffffff, 0xffd54f, 0x6ca8ff, 0xff6b70, 0xcf8cff, 0xffa040, 0x50e08a, 0xff7ca0,
        0xe2e8ec, 0xffd54f, 0x6ca8ff, 0xff6b70, 0xcf8cff, 0xffa040, 0x50e08a, 0xff7ca0,
    };
    if (number < 0 || number >= 16) return R4Color(0xb8c4cc, 1.0);
    return R4Color(colors[number], 1.0);
}

static UIColor *R4SpeedColor(double speed) {
    if (speed < 50.0) return R4Color(0x39d6cb, 1.0);
    if (speed < 250.0) return R4Color(0xffd166, 1.0);
    return R4Color(0xff6b6b, 1.0);
}

@interface EightBallR4MapView : UIView {
    eightball_r4::Analysis _analysis;
    eightball_r4::TrajectoryForecast _forecast;
    BOOL _enabled;
    BOOL _hasAnalysis;
    BOOL _forecastEnabled;
}
- (void)updateWithAnalysis:(const eightball_r4::Analysis *)analysis
                  forecast:(const eightball_r4::TrajectoryForecast *)forecast
           forecastEnabled:(BOOL)forecastEnabled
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
        self.accessibilityLabel = @"R4 read-only table analysis map";
        self.accessibilityValue = @"Off";
        _enabled = NO;
        _hasAnalysis = NO;
        _forecastEnabled = NO;
        std::memset(&_analysis, 0, sizeof(_analysis));
        std::memset(&_forecast, 0, sizeof(_forecast));
    }
    return self;
}

- (void)updateWithAnalysis:(const eightball_r4::Analysis *)analysis
                  forecast:(const eightball_r4::TrajectoryForecast *)forecast
           forecastEnabled:(BOOL)forecastEnabled
                   enabled:(BOOL)enabled {
    std::memcpy(&_analysis, analysis, sizeof(_analysis));
    std::memcpy(&_forecast, forecast, sizeof(_forecast));
    _hasAnalysis = YES;
    _enabled = enabled;
    _forecastEnabled = forecastEnabled;
    self.accessibilityLabel = forecastEnabled
        ? @"R4 read-only table map with experimental trajectory forecast"
        : @"R4 read-only table analysis map";
    self.hidden = !enabled;
    self.accessibilityValue = EightBallR4StatusLine();
    [self setNeedsDisplay];
}

- (void)drawCenteredText:(NSString *)text y:(CGFloat)y font:(UIFont *)font color:(UIColor *)color {
    NSDictionary *attributes = @{NSFontAttributeName: font, NSForegroundColorAttributeName: color};
    const CGSize size = [text sizeWithAttributes:attributes];
    [text drawAtPoint:CGPointMake((self.bounds.size.width - size.width) * 0.5, y) withAttributes:attributes];
}

- (void)drawHoldCard:(NSString *)headline
               detail:(NSString *)detail
               border:(uint32_t)borderRGB
               footer:(NSString *)footer {
    const CGRect bounds = self.bounds;
    UIBezierPath *card = [UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:12.0];
    [R4Color(0x0c131c, 0.965) setFill];
    [card fill];
    [R4Color(borderRGB, 0.78) setStroke];
    card.lineWidth = 1.2;
    [card stroke];

    [@"R4 TABLE / READ ONLY" drawAtPoint:CGPointMake(11.0, 8.0) withAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:9.5 weight:UIFontWeightHeavy],
        NSForegroundColorAttributeName: R4Color(0x39d6cb, 1.0),
    }];
    [self drawCenteredText:headline y:bounds.size.height * 0.5 - 17.0
                      font:[UIFont monospacedSystemFontOfSize:12.0 weight:UIFontWeightBold]
                     color: R4Color(borderRGB, 1.0)];
    [self drawCenteredText:detail y:bounds.size.height * 0.5 + 3.0
                      font:[UIFont monospacedSystemFontOfSize:9.0 weight:UIFontWeightRegular]
                     color: R4Color(0x94a7b5, 1.0)];
    [self drawCenteredText:footer y:bounds.size.height - 22.0
                      font:[UIFont systemFontOfSize:8.0 weight:UIFontWeightSemibold]
                     color: R4Color(0x94a7b5, 0.9)];
}

- (void)drawRect:(CGRect)rect {
    (void)rect;
    if (!_enabled || !_hasAnalysis) return;
    const eightball_r4::Analysis &a = _analysis;
    if (a.acceptedSnapshots == 0 && a.rejectedSnapshots == 0 && a.sampleNo == 0) {
        [self drawHoldCard:@"WAITING FOR FIRST SAMPLE"
                     detail:@"READ-ONLY TABLE MAP ENABLED"
                     border:0x39d6cb
                     footer:@"GEOMETRY AND BALLS ARE READ ONLY"];
        return;
    }
    if (!a.snapshotValid) {
        NSString *detail = [NSString stringWithFormat:@"REASON MASK 0x%x  /  %llu REJECTED",
                            a.snapshotProblems, (unsigned long long)a.rejectedSnapshots];
        [self drawHoldCard:@"NO VALID SNAPSHOT" detail:detail border:0xffb454
                    footer:@"MAP AND TRACKS HIDDEN - FAIL CLOSED"];
        return;
    }
    if (!a.geometryValid) {
        NSString *detail = [NSString stringWithFormat:@"%d BALLS SAMPLED  /  NO STALE TABLE DRAWN", a.trackedBallCount];
        [self drawHoldCard:@"TABLE GEOMETRY UNAVAILABLE" detail:detail border:0xffb454
                    footer:@"MAP AND TRACKS HIDDEN - FAIL CLOSED"];
        return;
    }

    const eightball_r4::TableGeometry &g = a.geometry;
    const CGRect bounds = self.bounds;
    UIBezierPath *card = [UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:12.0];
    int outside = 0;
    for (int n = 0; n < eightball_r4::kMaxBalls; n++) {
        if (a.tracks[n].onTable && a.tracks[n].outsideBounds) outside++;
    }
    const uint32_t accentRGB = outside > 0 ? 0xffb454 : 0x39d6cb;
    [R4Color(0x0c131c, 0.965) setFill];
    [card fill];
    [R4Color(accentRGB, 0.48) setStroke];
    card.lineWidth = 1.0;
    [card stroke];

    NSString *mapTitle = (_forecastEnabled && _forecast.valid)
        ? @"R4 FORECAST / EXPERIMENTAL" : @"R4 TABLE / READ ONLY";
    [mapTitle drawAtPoint:CGPointMake(11.0, 7.0) withAttributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:9.5 weight:UIFontWeightHeavy],
        NSForegroundColorAttributeName: R4Color(accentRGB, 1.0),
    }];
    NSString *counts = outside > 0
        ? [NSString stringWithFormat:@"%d BALLS  /  CHECK %d", a.trackedBallCount, outside]
        : [NSString stringWithFormat:@"%d BALLS  /  %d MOVING", a.trackedBallCount, a.movingBallCount];
    NSDictionary *countAttributes = @{
        NSFontAttributeName: [UIFont monospacedSystemFontOfSize:9.0 weight:UIFontWeightMedium],
        NSForegroundColorAttributeName: R4Color(outside > 0 ? 0xffb454 : 0x94a7b5, 1.0),
    };
    const CGSize countSize = [counts sizeWithAttributes:countAttributes];
    [counts drawAtPoint:CGPointMake(bounds.size.width - 11.0 - countSize.width, 8.0)
         withAttributes:countAttributes];

    // Fit the live physics rectangle inside the card, preserving aspect ratio.
    const CGFloat availableX = 8.0;
    const CGFloat availableY = 27.0;
    const CGFloat availableW = bounds.size.width - 16.0;
    const CGFloat availableH = bounds.size.height - availableY - 7.0;
    const double physicsW = g.maxX - g.minX;
    const double physicsH = g.maxY - g.minY;
    const CGFloat scale = (CGFloat)std::min(availableW / physicsW, availableH / physicsH);
    const CGFloat mappedW = (CGFloat)physicsW * scale;
    const CGFloat mappedH = (CGFloat)physicsH * scale;
    const CGFloat originX = availableX + (availableW - mappedW) * 0.5;
    const CGFloat originY = availableY + (availableH - mappedH) * 0.5;
    const CGFloat midPhysicsX = (CGFloat)((g.minX + g.maxX) * 0.5);
    const CGFloat midPhysicsY = (CGFloat)((g.minY + g.maxY) * 0.5);
    const CGFloat midMapY = originY + mappedH * 0.5;
    // Physics +Y points up in this plot; UIKit's view coordinates point down.
    #define R4MAPX(px) (originX + mappedW * 0.5 + ((CGFloat)(px) - midPhysicsX) * scale)
    #define R4MAPY(py) (midMapY - ((CGFloat)(py) - midPhysicsY) * scale)

    const CGRect tableRect = CGRectMake(originX, originY, mappedW, mappedH);
    UIBezierPath *felt = [UIBezierPath bezierPathWithRoundedRect:tableRect cornerRadius:4.0];
    [R4Color(0x0e3130, 1.0) setFill];
    [felt fill];
    [R4Color(0x2f9f91, 0.88) setStroke];
    felt.lineWidth = 1.25;
    [felt stroke];

    // Six live pocket centers. Marker size is a display symbol, not a claim
    // about the pocket's physical radius.
    for (int i = 0; i < g.pocketCount; i++) {
        const CGFloat px = R4MAPX(g.pocketCenters[i].x);
        const CGFloat py = R4MAPY(g.pocketCenters[i].y);
        UIBezierPath *pocket = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(px - 3.15, py - 3.15, 6.3, 6.3)];
        [R4Color(0x05090d, 1.0) setFill];
        [pocket fill];
        [R4Color(0xf5b94f, 0.95) setStroke];
        pocket.lineWidth = 1.1;
        [pocket stroke];
    }

    // Recent sampled motion trails. No line is drawn across a gap, teleport,
    // transition, or between separate rolling segments.
    for (int n = 0; n < eightball_r4::kMaxBalls; n++) {
        const eightball_r4::Track &t = a.tracks[n];
        if (!t.onTable || t.trailCount < 2) continue;
        UIBezierPath *trail = [UIBezierPath bezierPath];
        for (int i = 0; i < t.trailCount; i++) {
            const CGPoint point = CGPointMake(R4MAPX(t.trail[i].x), R4MAPY(t.trail[i].y));
            if (i == 0) [trail moveToPoint:point]; else [trail addLineToPoint:point];
        }
        trail.lineWidth = 1.65;
        trail.lineCapStyle = kCGLineCapRound;
        trail.lineJoinStyle = kCGLineJoinRound;
        const BOOL rolling = t.moving;
        [(rolling ? R4SpeedColor(t.speed) : R4BallColor(n)) setStroke];
        [trail stroke];
    }

    // R4B forecast overlay. These are model outputs from the sampled state, not
    // observed history and never a command to the game. Dashed identity-coloured
    // lines end in a small ring; an amber outer ring marks a pocket candidate.
    if (_forecastEnabled && _forecast.valid) {
        CGFloat dash[] = {3.0, 2.4};
        for (int n = 0; n < eightball_r4::kMaxBalls; n++) {
            const eightball_r4::ForecastTrajectory &p = _forecast.paths[n];
            if (!p.hasPath || p.pointCount == 0) continue;
            UIColor *color = R4ForecastColor(n);
            if (p.pointCount >= 2) {
                UIBezierPath *line = [UIBezierPath bezierPath];
                for (int i = 0; i < p.pointCount; i++) {
                    const CGPoint point = CGPointMake(R4MAPX(p.points[i].x), R4MAPY(p.points[i].y));
                    if (i == 0) [line moveToPoint:point]; else [line addLineToPoint:point];
                }
                [line setLineDash:dash count:2 phase:0.0];
                line.lineWidth = 1.35;
                line.lineCapStyle = kCGLineCapRound;
                line.lineJoinStyle = kCGLineJoinRound;
                [color setStroke];
                [line stroke];
            }
            const CGFloat ex = R4MAPX(p.end.x);
            const CGFloat ey = R4MAPY(p.end.y);
            const BOOL pocket = p.outcome == eightball_r4::kForecastPocketCandidate;
            if (pocket) {
                UIBezierPath *halo = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(ex - 3.4, ey - 3.4, 6.8, 6.8)];
                halo.lineWidth = 1.3;
                [R4Color(0xf5b94f, 0.98) setStroke];
                [halo stroke];
            }
            const CGFloat marker = pocket ? 1.55 : 2.1;
            UIBezierPath *terminal = [UIBezierPath bezierPathWithOvalInRect:
                CGRectMake(ex - marker, ey - marker, marker * 2.0, marker * 2.0)];
            terminal.lineWidth = 1.25;
            [color setStroke];
            [terminal stroke];
        }
    }

    // Stable sampled balls, identified only from their number.
    for (int n = 0; n < eightball_r4::kMaxBalls; n++) {
        const eightball_r4::Track &t = a.tracks[n];
        if (!t.onTable) continue;
        const CGFloat px = R4MAPX(t.x);
        const CGFloat py = R4MAPY(t.y);
        const CGFloat radius = std::max((CGFloat)1.9, (CGFloat)t.radius * scale);
        const CGRect oval = CGRectMake(px - radius, py - radius, radius * 2.0, radius * 2.0);
        const BOOL stripe = n >= 9 && n <= 15;

        CGContextRef context = UIGraphicsGetCurrentContext();
        if (context) {
            CGContextSaveGState(context);
            CGContextAddEllipseInRect(context, oval);
            CGContextClip(context);
            if (stripe) {
                [R4Color(0xf1f2ea, 1.0) setFill];
                CGContextFillRect(context, oval);
                [R4BallColor(n) setFill];
                CGContextFillRect(context, CGRectMake(oval.origin.x, py - radius * 0.57, radius * 2.0, radius * 1.14));
            } else {
                [R4BallColor(n) setFill];
                CGContextFillRect(context, oval);
            }
            CGContextRestoreGState(context);
        }

        UIBezierPath *outline = [UIBezierPath bezierPathWithOvalInRect:CGRectInset(oval, 0.35, 0.35)];
        [R4Color(n == 8 ? 0x50616d : 0x061016, n == 8 ? 0.95 : 0.72) setStroke];
        outline.lineWidth = 0.7;
        [outline stroke];

        if (t.moving) {
            const CGFloat ringRadius = radius + 1.45;
            UIBezierPath *ring = [UIBezierPath bezierPathWithOvalInRect:
                CGRectMake(px - ringRadius, py - ringRadius, ringRadius * 2.0, ringRadius * 2.0)];
            [R4SpeedColor(t.speed) setStroke];
            ring.lineWidth = 1.15;
            [ring stroke];
        }
        if (t.outsideBounds) {
            const CGFloat warnRadius = radius + 2.45;
            UIBezierPath *ring = [UIBezierPath bezierPathWithOvalInRect:
                CGRectMake(px - warnRadius, py - warnRadius, warnRadius * 2.0, warnRadius * 2.0)];
            [R4Color(0xff5d5d, 1.0) setStroke];
            ring.lineWidth = 1.55;
            [ring stroke];
        }

        NSString *label = [NSString stringWithFormat:@"%d", n];
        NSDictionary *textAttributes = @{
            NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:std::max((CGFloat)5.2, radius * 1.29)
                                                                     weight:UIFontWeightHeavy],
            NSForegroundColorAttributeName: R4NumberColor(n),
        };
        const CGSize textSize = [label sizeWithAttributes:textAttributes];
        [label drawAtPoint:CGPointMake(px - textSize.width * 0.5, py - textSize.height * 0.5)
            withAttributes:textAttributes];
    }
    #undef R4MAPX
    #undef R4MAPY
}

@end

// ---------------------------------------------------------------------------
// Public entry points.
// ---------------------------------------------------------------------------

UIView *EightBallR4CreateView(void) {
    if (gR4MapView) return gR4MapView;
    EightBallR4MapView *view = [[EightBallR4MapView alloc] initWithFrame:
        CGRectMake(0.0, 0.0, kR4MapWidthPoints, kR4MapHeightPoints)];
    view.hidden = !gR4Enabled;
    gR4MapView = view;
    return view;
}

static void R4ResetRuntimeState(void) {
    gR4Analyzer.Reset();
    std::memset(&gR4Forecast, 0, sizeof(gR4Forecast));
    gR4ForecastCountdown = 0;
    gR4ForecastWasActive = NO;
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
        [gR4MapView updateWithAnalysis:&copy forecast:&gR4Forecast
                     forecastEnabled:(gR4Enabled && gR4PredictionEnabled) enabled:gR4Enabled];
    }
    if (notifyPanel && gR4ChangeHandler) gR4ChangeHandler();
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
        [gR4MapView updateWithAnalysis:&copy forecast:&gR4Forecast forecastEnabled:NO enabled:NO];
    }
    R4Emit(@"r4_session_configured", @{
        @"feature": @"r4a_read_only_table_analysis_with_r4b_experimental_trajectory_forecast",
        @"mode": @"read_only_top_down_table_map_plus_opt_in_deterministic_trajectory_forecast",
        @"enabledByDefault": @NO,
        @"predictionEnabledByDefault": @NO,
        @"predictionControlIndependent": @YES,
        @"predictionRequiresTableMapEnabled": @YES,
        @"predictionRefreshEveryEnabledSamples": @(kR4ForecastRefreshSamples),
        @"writesGameMemory": @NO,
        @"readsGameMemory": @"sampled ProbeRecord values plus live table geometry only while enabled",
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
        @"statePolicy": @"raw state 1 tracked; other states transitional or absent and never forecast bodies or obstacles; potted count not used",
        @"motionPolicy": @"hysteresis on sampled velocity magnitude; trail is recent observed movement",
        @"prediction": @YES,
        @"predictionMode": @"experimental_deterministic_physics_forecast_from_sampled_state_only",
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
        @"renderPolicy": @"top_down_physics_coordinate_plot_plus_Y_up_not_projected_onto_game_screen; solid_observed_trails_dashed_identity_forecast",
        @"onInvalidSnapshot": @"hide map; erase live tracks and forecast; no stale positions",
        @"onInvalidGeometry": @"hide map; erase forecast; do not reuse previous rectangle",
        @"forecastFreshness": @"refreshed from current sampled state at the configured cadence; cleared at stop, disable, invalid input and reset",
    });
}

void EightBallR4SetEnabled(BOOL enabled) {
    if (!gR4Configured) enabled = NO;
    if (gR4Enabled == enabled) return;
    if (enabled) {
        R4ResetRuntimeState();
        gR4Enabled = YES;
        R4Emit(@"r4_enabled_changed", @{
            @"enabled": @YES,
            @"mode": @"read_only_top_down_table_map",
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
    R4ResetRuntimeState();
    R4Emit(@"r4_enabled_changed", @{
        @"enabled": @NO,
        @"mode": @"read_only_top_down_table_map",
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
    if (!gR4Configured) enabled = NO;
    if (gR4PredictionEnabled == enabled) return;
    gR4PredictionEnabled = enabled;
    std::memset(&gR4Forecast, 0, sizeof(gR4Forecast));
    gR4ForecastCountdown = 0;
    gR4ForecastWasActive = NO;
    R4Emit(@"r4_forecast_config_changed", @{
        @"enabled": @(enabled),
        @"enabledByDefault": @NO,
        @"requiresTableMapEnabled": @YES,
        @"executesShots": @NO,
        @"writesGameMemory": @NO,
        @"probabilities": @NO,
    });
    R4PublishViewAndPanel(YES);
}

BOOL EightBallR4IsPredictionEnabled(void) {
    return gR4PredictionEnabled;
}

void EightBallR4SetChangeHandler(EightBallR4ChangeHandler handler) {
    gR4ChangeHandler = handler ? [handler copy] : nil;
}

// The panel status reflects only the R4 analyzer. It does not reuse the
// experiment's write-related status text.
NSString *EightBallR4StatusLine(void) {
    if (!gR4Enabled) {
        if (gR4PredictionEnabled) {
            return @"R4 OFF - forecast armed but idle; enable table map to run it. No reads or drawing.";
        }
        return @"R4 OFF - no table reads or drawing";
    }
    const eightball_r4::Analysis &a = gR4Analyzer.analysis();
    if (a.acceptedSnapshots == 0 && a.rejectedSnapshots == 0 && a.sampleNo == 0) {
        if (gR4PredictionEnabled) return @"R4 WAITING - map and experimental forecast enabled; no sample yet";
        return @"R4 WAITING - enabled; no sample processed yet";
    }
    if (!a.snapshotValid) {
        return @"R4 HOLD - invalid snapshot rejected. Map hidden; live tracks cleared.";
    }
    if (!a.geometryValid) {
        return [NSString stringWithFormat:@"R4 HOLD - table geometry unavailable. Map hidden; %d balls sampled.",
                a.trackedBallCount];
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    [parts addObject:[NSString stringWithFormat:@"%d on table", a.trackedBallCount]];
    if (a.transitionalCount > 0) {
        [parts addObject:[NSString stringWithFormat:@"%d in transition", a.transitionalCount]];
    }
    [parts addObject:[NSString stringWithFormat:@"%d rolling", a.movingBallCount]];
    NSString *body = [parts componentsJoinedByString:@", "];
    int outside = 0;
    for (int n = 0; n < eightball_r4::kMaxBalls; n++) {
        if (a.tracks[n].onTable && a.tracks[n].outsideBounds) outside++;
    }
    if (outside > 0) {
        if (gR4PredictionEnabled) {
            return [NSString stringWithFormat:@"R4 CHECK - %@; %d outside playing area. Forecast withheld.", body, outside];
        }
        return [NSString stringWithFormat:@"R4 CHECK - %@; %d outside playing area.", body, outside];
    }
    if (gR4PredictionEnabled) {
        const eightball_r4::TrajectoryForecast &f = gR4Forecast;
        if (!f.valid) {
            return [NSString stringWithFormat:@"R4 LIVE - %@. Forecast unavailable (mask %u).", body, f.problems];
        }
        if (f.inputMovingCount == 0) {
            return [NSString stringWithFormat:@"R4 LIVE - %@. Experimental forecast idle - no rolling ball.", body];
        }
        return [NSString stringWithFormat:@"R4 LIVE - %@. Experimental forecast: %d paths, %d pocket candidate(s), %d unresolved.",
                body, f.pathCount, f.pocketCandidateCount, f.unresolvedCount];
    }
    return [NSString stringWithFormat:@"R4 LIVE - %@. Geometry read-only.", body];
}

void EightBallR4ProcessRecord(const ProbeRecord &rec) {
    if (!gR4Enabled) return;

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

    // Pure forecast from the just-ingested snapshot. Never reuse a path across
    // stop, invalid data, map disable or a prediction-toggle reset.
    if (gR4PredictionEnabled) {
        const BOOL inputReady = a.snapshotValid && a.geometryValid &&
            (a.warnings & eightball_r4::kWarningBallOutsidePlayingArea) == 0;
        if (!inputReady || a.movingBallCount == 0) {
            std::memset(&gR4Forecast, 0, sizeof(gR4Forecast));
            gR4ForecastCountdown = 0;
            gR4ForecastWasActive = NO;
        } else if (gR4ForecastCountdown <= 0) {
            eightball_r4::PredictTrajectories(a, &gR4Forecast);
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
        gR4ForecastCountdown = 0;
        gR4ForecastWasActive = NO;
    }

    // Log only real state changes; the map itself refreshes at the sample rate.
    int statusKey = 0;
    if (a.acceptedSnapshots == 0 && a.rejectedSnapshots == 0 && a.sampleNo == 0) {
        statusKey = 1;
    } else if (!a.snapshotValid) {
        statusKey = 2;
    } else if (!a.geometryValid) {
        statusKey = 3;
    } else if ((a.warnings & eightball_r4::kWarningBallOutsidePlayingArea) != 0) {
        statusKey = 5;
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
