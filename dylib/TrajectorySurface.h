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

}  // namespace eightball_r4

#endif
