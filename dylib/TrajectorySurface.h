// Pure display helpers for on-table R4 trajectories. Nothing here reads game
// memory or changes the sampled data and prediction model.
#ifndef EIGHTBALL_TRAJECTORY_SURFACE_H
#define EIGHTBALL_TRAJECTORY_SURFACE_H

#include <cmath>
#include <cstdint>

namespace eightball_r4 {

struct SurfacePoint {
    double x;
    double y;
};

enum SurfaceLineKind {
    kSurfaceLineNone = 0,
    kSurfaceLineSolid = 1,
    kSurfaceLineDashed = 2,
};

struct SurfaceStroke {
    uint32_t rgb;
    SurfaceLineKind kind;
};

// Identity comes only from the sampled ball number. Colours are the same
// identity colours used by the observed R4 ball palette, not the old brighter
// forecast-only palette. Unknown identities draw nothing.
inline bool SurfaceStrokeForBall(int number, SurfaceStroke *out) {
    static const uint32_t colors[8] = {
        0xf4f4ec, 0xf2c94c, 0x3478e5, 0xe5484d, 0x9652d1, 0xf08b32, 0x2fa35b, 0x9a3344,
    };
    if (!out) return false;
    out->rgb = 0;
    out->kind = kSurfaceLineNone;
    if (number == 0) {
        out->rgb = colors[0];
        out->kind = kSurfaceLineSolid;
        return true;
    }
    if (number == 8) {
        out->rgb = 0x121820;
        out->kind = kSurfaceLineSolid;
        return true;
    }
    if (number >= 1 && number <= 7) {
        out->rgb = colors[number];
        out->kind = kSurfaceLineSolid;
        return true;
    }
    if (number >= 9 && number <= 15) {
        out->rgb = colors[number - 8];
        out->kind = kSurfaceLineDashed;
        return true;
    }
    return false;
}

// Screen-space affine mapping from physics coordinates to the overlay's
// points. +Y may point down; the three samples supply orientation, scale and
// translation, so no physics Y-flip is assumed here.
struct SurfaceProjection {
    bool valid;
    double xx;
    double xy;
    double tx;
    double yx;
    double yy;
    double ty;

    bool Map(double physicsX, double physicsY, SurfacePoint *out) const {
        if (!out) return false;
        if (!valid || !std::isfinite(physicsX) || !std::isfinite(physicsY)) return false;
        const double x = xx * physicsX + xy * physicsY + tx;
        const double y = yx * physicsX + yy * physicsY + ty;
        if (!std::isfinite(x) || !std::isfinite(y)) return false;
        out->x = x;
        out->y = y;
        return true;
    }
};

class SurfaceProjectionBuilder {
public:
    // windowZero, windowX and windowY are the converted window points of the
    // physics-space samples (0,0), (1,0) and (0,1) respectively. Conversion
    // stays in the runtime layer; this layer only checks and combines the
    // values. Degenerate or non-finite input fails closed.
    static bool FromWindowSamples(SurfacePoint windowZero, SurfacePoint windowX,
                                  SurfacePoint windowY, SurfaceProjection *out) {
        if (!out) return false;
        SurfaceProjection p;
        p.valid = false;
        p.xx = windowX.x - windowZero.x;
        p.xy = windowY.x - windowZero.x;
        p.tx = windowZero.x;
        p.yx = windowX.y - windowZero.y;
        p.yy = windowY.y - windowZero.y;
        p.ty = windowZero.y;
        const double values[] = {p.xx, p.xy, p.tx, p.yx, p.yy, p.ty};
        for (int i = 0; i < 6; i++) {
            if (!std::isfinite(values[i])) return false;
        }
        const double determinant = p.xx * p.yy - p.xy * p.yx;
        if (!std::isfinite(determinant) || std::fabs(determinant) <= 1.0e-12) return false;
        p.valid = true;
        *out = p;
        return true;
    }
};

// The v8.6.2 device log shows that CCNode -> UIKit returns finite, non-singular
// points, but those points are not where the game's ProjectedSphere balls are
// drawn. Thirteen short trails in the supplied v8.6.0 screenshot gave this
// rendered-to-visible relation in original (3x) screenshot pixels:
//
//   reportedX = 0.776651 * visibleBallX + 5.709
//   reportedY = 0.777078 * visibleBallY + 97.120
//
// These are display measurements, not physics constants. The fit residuals
// were 2.67 pixels in X and 5.53 pixels in Y. They calibrate the captured
// 56.36.1 landscape render path; a different render layout needs a new fit.
struct CapturedRenderCalibration {
    double reportedXPerVisibleX;
    double reportedXOffsetPixels;
    double reportedYPerVisibleY;
    double reportedYOffsetPixels;
    double screenshotPixelsPerOverlayPoint;
};

inline CapturedRenderCalibration CapturedV862RenderCalibration() {
    CapturedRenderCalibration c = {0.776651, 5.709, 0.777078, 97.120, 3.0};
    return c;
}

// Invert the measured render bias on an affine whose outputs are already in
// overlay points. Each output axis is corrected independently; any rotation
// or shear already present in the converted basis is retained. Calibration or
// non-finite arithmetic fails closed without changing *out.
inline bool CalibrateCapturedRenderProjection(const SurfaceProjection &reported,
                                             const CapturedRenderCalibration &calibration,
                                             SurfaceProjection *out) {
    if (!out || !reported.valid) return false;
    const double values[] = {
        reported.xx, reported.xy, reported.tx, reported.yx, reported.yy, reported.ty,
        calibration.reportedXPerVisibleX, calibration.reportedXOffsetPixels,
        calibration.reportedYPerVisibleY, calibration.reportedYOffsetPixels,
        calibration.screenshotPixelsPerOverlayPoint,
    };
    for (int i = 0; i < 11; i++) {
        if (!std::isfinite(values[i])) return false;
    }
    const double sx = calibration.reportedXPerVisibleX;
    const double sy = calibration.reportedYPerVisibleY;
    const double pixelsPerPoint = calibration.screenshotPixelsPerOverlayPoint;
    if (sx <= 0.0 || sy <= 0.0 || pixelsPerPoint <= 0.0) return false;
    SurfaceProjection p;
    p.valid = false;
    p.xx = reported.xx / sx;
    p.xy = reported.xy / sx;
    p.tx = (reported.tx - calibration.reportedXOffsetPixels / pixelsPerPoint) / sx;
    p.yx = reported.yx / sy;
    p.yy = reported.yy / sy;
    p.ty = (reported.ty - calibration.reportedYOffsetPixels / pixelsPerPoint) / sy;
    const double result[] = {p.xx, p.xy, p.tx, p.yx, p.yy, p.ty};
    for (int i = 0; i < 6; i++) {
        if (!std::isfinite(result[i])) return false;
    }
    const double determinant = p.xx * p.yy - p.xy * p.yx;
    if (!std::isfinite(determinant) || std::fabs(determinant) <= 1.0e-12) return false;
    p.valid = true;
    *out = p;
    return true;
}

}  // namespace eightball_r4

#endif
