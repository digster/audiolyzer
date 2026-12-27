// Filter chain for one set of EQ settings. Internal to the render kernel.
#ifndef RK_EQUALIZER_H
#define RK_EQUALIZER_H

#include "RenderKernel.h"

/// One left and right sample. A vector, so both are filtered in one go; that is
/// about half the work of filtering them one after the other.
typedef double Frame __attribute__((ext_vector_type(2)));

/// Plain data, so it can be copied between threads without owning anything.
typedef struct {
    double gain;
    uint32_t bandCount;
    RKBiquad bands[RKMaxBands];
} Settings;

typedef struct {
    Settings settings;
    // Two delay values per band (transposed direct form II, which behaves best
    // with double precision and changing coefficients).
    Frame state[RKMaxBands][2];
} Chain;

/// Filters a block in place.
static inline void chainProcess(Chain *chain, Frame *block, uint32_t frames) __attribute__((nonblocking)) {
    for (uint32_t i = 0; i < frames; i++) block[i] *= chain->settings.gain;

    for (uint32_t b = 0; b < chain->settings.bandCount; b++) {
        const RKBiquad f = chain->settings.bands[b];
        Frame z1 = chain->state[b][0];
        Frame z2 = chain->state[b][1];
        for (uint32_t i = 0; i < frames; i++) {
            const Frame x = block[i];
            const Frame y = f.b0 * x + z1;
            z1 = f.b1 * x - f.a1 * y + z2;
            z2 = f.b2 * x - f.a2 * y;
            block[i] = y;
        }
        chain->state[b][0] = z1;
        chain->state[b][1] = z2;
    }
}

#endif
