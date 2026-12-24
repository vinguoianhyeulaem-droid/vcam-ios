#pragma once
#include <math.h>

// The fraction refers to travel available after subtracting the badge size.
static inline double VCBadgeFraction(double value) {
    return isfinite(value) ? fmin(1.0, fmax(0.0, value)) : 0.5;
}

static inline double VCBadgeMove(double fraction, double delta, double travel) {
    return travel > 0 ? VCBadgeFraction(fraction + delta / travel) : fraction;
}
