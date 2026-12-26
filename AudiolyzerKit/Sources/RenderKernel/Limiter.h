// Look-ahead peak limiter. Internal to the render kernel.
#ifndef RK_LIMITER_H
#define RK_LIMITER_H

#include <math.h>
#include <stdbool.h>
#include <stdint.h>

#define LIMITER_CAPACITY 512 // power of two, above the longest look-ahead

/// Keeps every sample at or below full scale without distorting it.
///
/// The sound is delayed by a moment so the volume can come down smoothly before a
/// peak arrives:
///  1. For each sample, find the gain that would bring it to full scale.
///  2. Take the lowest such gain over the look-ahead window.
///  3. Let that recover slowly after a peak (release).
///  4. Average it over the same window, which turns steps into ramps.
/// Every value in step 4's average is low enough for the sample leaving the
/// delay, so the average is too: the output can never exceed full scale.
///
/// Both channels share one gain, so the stereo image does not shift.
typedef struct {
    uint32_t window; // look-ahead + 1
    double releaseStep;

    uint32_t position;
    double delay[2][LIMITER_CAPACITY];

    // Candidates for the window's lowest gain, in rising order (monotonic queue).
    double queueGain[LIMITER_CAPACITY];
    uint32_t queuePosition[LIMITER_CAPACITY];
    uint32_t queueHead, queueTail;

    double envelope;
    double history[LIMITER_CAPACITY];
    double historySum;
    uint32_t steadyFrames; // how long the envelope has been at 1
} Limiter;

static inline void limiterReset(Limiter *limiter) __attribute__((nonblocking)) {
    for (uint32_t i = 0; i < LIMITER_CAPACITY; i++) {
        limiter->delay[0][i] = limiter->delay[1][i] = 0;
        limiter->history[i] = 1;
    }
    limiter->position = 0;
    limiter->queueHead = limiter->queueTail = 0;
    limiter->envelope = 1;
    limiter->historySum = limiter->window;
    limiter->steadyFrames = limiter->window;
}

static inline void limiterSetup(Limiter *limiter, double sampleRate) {
    const double lookahead = fmin(0.0015 * sampleRate, LIMITER_CAPACITY - 2);
    limiter->window = (uint32_t)lookahead + 1;
    limiter->releaseStep = 1 - exp(-1 / (0.1 * sampleRate)); // 100 ms
    limiterReset(limiter);
}

/// Processes both channels in place. Returns whether it turned anything down.
static inline bool limiterProcess(Limiter *limiter, double *const channels[2], uint32_t frames)
    __attribute__((nonblocking)) {
    const uint32_t mask = LIMITER_CAPACITY - 1;
    const uint32_t window = limiter->window;
    bool limited = false;

    for (uint32_t i = 0; i < frames; i++) {
        const uint32_t now = limiter->position++;
        const double left = channels[0][i];
        const double right = channels[1][i];
        const double peak = fmax(fabs(left), fabs(right));
        const double needed = peak > 1 ? 1 / peak : 1;

        // Step 2. Drop candidates that can no longer be the lowest, then expired ones.
        while (limiter->queueTail != limiter->queueHead &&
               limiter->queueGain[(limiter->queueTail - 1) & mask] >= needed) limiter->queueTail--;
        limiter->queueGain[limiter->queueTail & mask] = needed;
        limiter->queuePosition[limiter->queueTail++ & mask] = now;
        while (now - limiter->queuePosition[limiter->queueHead & mask] >= window) limiter->queueHead++;
        const double lowest = limiter->queueGain[limiter->queueHead & mask];

        // Step 3. Down at once, up slowly. Snaps to 1 so silence is not chased forever.
        double envelope = limiter->envelope;
        envelope = lowest < envelope ? lowest : fmin(envelope + (1 - envelope) * limiter->releaseStep, lowest);
        if (envelope > 0.99999 && lowest == 1) envelope = 1;
        limiter->envelope = envelope;

        // Step 4. A running average, rebuilt exactly whenever it has been steady,
        // so rounding errors cannot build up over hours.
        limiter->historySum += envelope - limiter->history[(now - window) & mask];
        limiter->history[now & mask] = envelope;
        limiter->steadyFrames = envelope == 1 ? limiter->steadyFrames + (limiter->steadyFrames < window) : 0;
        if (limiter->steadyFrames == window) limiter->historySum = window;
        const double gain = limiter->historySum / window;
        limited |= gain < 1;

        limiter->delay[0][now & mask] = left;
        limiter->delay[1][now & mask] = right;
        const uint32_t oldest = (now - (window - 1)) & mask;
        // The clamp only catches rounding in the last digit.
        channels[0][i] = fmax(-1, fmin(1, limiter->delay[0][oldest] * gain));
        channels[1][i] = fmax(-1, fmin(1, limiter->delay[1][oldest] * gain));
    }
    return limited;
}

#endif
