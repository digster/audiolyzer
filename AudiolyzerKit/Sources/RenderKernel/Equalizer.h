// Filter chain for one set of EQ settings. Internal to the render kernel.
#ifndef RK_EQUALIZER_H
#define RK_EQUALIZER_H

#include "RenderKernel.h"

/// Plain data, so it can be copied between threads without owning anything.
typedef struct {
    double gain;
    uint32_t bandCount;
    RKBiquad bands[RKMaxBands];
} Settings;

typedef struct {
    Settings settings;
    // Two delay values per band and channel (transposed direct form II, which
    // behaves best with double precision and changing coefficients).
    double state[RKMaxBands][2][2];
} Chain;

/// Filters both channels in place.
static inline void chainProcess(Chain *chain, double *const channels[2], uint32_t frames)
    __attribute__((nonblocking)) {
    for (uint32_t c = 0; c < 2; c++) {
        double *samples = channels[c];
        for (uint32_t i = 0; i < frames; i++) samples[i] *= chain->settings.gain;

        for (uint32_t b = 0; b < chain->settings.bandCount; b++) {
            const RKBiquad f = chain->settings.bands[b];
            double z1 = chain->state[b][c][0];
            double z2 = chain->state[b][c][1];
            for (uint32_t i = 0; i < frames; i++) {
                const double x = samples[i];
                const double y = f.b0 * x + z1;
                z1 = f.b1 * x - f.a1 * y + z2;
                z2 = f.b2 * x - f.a2 * y;
                samples[i] = y;
            }
            chain->state[b][c][0] = z1;
            chain->state[b][c][1] = z2;
        }
    }
}

#endif
