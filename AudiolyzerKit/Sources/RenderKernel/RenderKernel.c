#include "RenderKernel.h"

#include <mach/mach_time.h>
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

// Turn "this function might block" into a build failure. Anything marked
// `nonblocking` below may not allocate, lock or call unknown code.
#pragma clang diagnostic error "-Wfunction-effects"

#include "Equalizer.h"
#include "Limiter.h"

static const double kFadeSeconds = 0.02;
// Exact silence shorter than kMinGapFrames is ordinary (zero crossings, quiet
// 16-bit audio); longer than kMaxGapSeconds is a pause between sounds.
static const uint32_t kMinGapFrames = 32;
static const double kMaxGapSeconds = 0.1;
// Audio is processed in small blocks so scratch space fits on the stack.
#define BLOCK_FRAMES 64u
// Set in `shared` while it points at settings the audio thread has not seen.
#define FRESH 4u

struct RKKernel {
    // Set once at creation, then read-only.
    double secondsPerTick;
    double sampleRate;
    double fadeStep;
    uint32_t maxGapFrames;

    // Audio thread only.
    double fade; // start/stop volume, 0 to 1
    double expectedOutputSample; // < 0 until the first callback
    uint32_t zeroRun;
    bool sawSignal;
    Chain chains[2];
    uint32_t currentChain;
    double crossfade; // progress towards currentChain, 1 when finished
    Limiter limiter;

    // Settings hand-off (triple buffer). Each side owns one slot outright and
    // they trade through `shared`, so neither ever waits or sees a half-written
    // slot. If settings arrive faster than callbacks, only the latest counts.
    Settings slots[3];
    uint32_t writerSlot; // control side only
    uint32_t readerSlot; // audio thread only
    _Atomic uint32_t shared;

    // Written by the control side, read by the audio thread.
    _Atomic uint32_t mode;

    // Written by the audio thread only, read by anyone.
    _Atomic uint64_t cycles;
    _Atomic uint64_t signalCycles;
    _Atomic uint64_t discontinuities;
    _Atomic uint64_t shortGaps;
    _Atomic uint64_t limitedCycles;
    _Atomic uint32_t framesPerCycle;
    _Atomic double renderSecondsTotal;
    _Atomic double renderSecondsPeak;
    _Atomic double addedDelaySeconds;
    // Recent output for the spectrum. Readers use at most half of it, so the
    // writer needs many callbacks to catch up with a read in progress.
    _Atomic uint64_t historyCount;
    _Atomic float history[RKHistoryFrames];
};

// The audio thread is the only writer of the counters, so a relaxed load and
// store is enough and avoids a read-modify-write instruction.
#define LOAD(field) atomic_load_explicit(&(field), memory_order_relaxed)
#define STORE(field, value) atomic_store_explicit(&(field), (value), memory_order_relaxed)
#define INCREMENT(field) STORE(field, LOAD(field) + 1)

// MARK: - Control side

RKKernel *RKKernelCreate(double sampleRate) {
    if (!(sampleRate > 0)) return NULL;
    RKKernel *kernel = calloc(1, sizeof(RKKernel));
    if (!kernel) return NULL;

    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    kernel->secondsPerTick = 1e-9 * timebase.numer / timebase.denom;
    kernel->sampleRate = sampleRate;
    kernel->fadeStep = 1 / (kFadeSeconds * sampleRate);
    kernel->maxGapFrames = (uint32_t)(kMaxGapSeconds * sampleRate);
    kernel->expectedOutputSample = -1;
    kernel->chains[0].settings.gain = 1;
    kernel->crossfade = 1;
    kernel->writerSlot = 0;
    kernel->readerSlot = 1;
    atomic_init(&kernel->shared, 2);
    limiterSetup(&kernel->limiter, sampleRate);
    return kernel;
}

void RKKernelDestroy(RKKernel *kernel) { free(kernel); }

void RKKernelSetMode(RKKernel *kernel, RKMode mode) { STORE(kernel->mode, (uint32_t)mode); }

void RKKernelSetEqualizer(RKKernel *kernel, double gain, const RKBiquad *bands, uint32_t bandCount) {
    Settings *slot = &kernel->slots[kernel->writerSlot];
    slot->gain = gain;
    slot->bandCount = bandCount < RKMaxBands ? bandCount : RKMaxBands;
    if (bands) memcpy(slot->bands, bands, slot->bandCount * sizeof(RKBiquad));
    else slot->bandCount = 0;
    // Publish the slot and take back whichever one is free.
    kernel->writerSlot =
        atomic_exchange_explicit(&kernel->shared, kernel->writerSlot | FRESH, memory_order_acq_rel) & ~FRESH;
}

void RKKernelReadHistory(const RKKernel *kernel, float *samples, uint32_t count) {
    const uint64_t end = atomic_load_explicit(&kernel->historyCount, memory_order_acquire);
    for (uint32_t i = 0; i < count; i++) {
        const uint64_t age = count - i;
        samples[i] = age <= end && age <= RKHistoryFrames / 2 ? LOAD(kernel->history[(end - age) % RKHistoryFrames]) : 0;
    }
}

uint32_t RKKernelLookaheadFrames(const RKKernel *kernel) { return kernel->limiter.window - 1; }

RKMeters RKKernelReadMeters(const RKKernel *kernel) {
    return (RKMeters){
        .cycles = LOAD(kernel->cycles),
        .signalCycles = LOAD(kernel->signalCycles),
        .discontinuities = LOAD(kernel->discontinuities),
        .shortGaps = LOAD(kernel->shortGaps),
        .framesPerCycle = LOAD(kernel->framesPerCycle),
        .renderSecondsTotal = LOAD(kernel->renderSecondsTotal),
        .renderSecondsPeak = LOAD(kernel->renderSecondsPeak),
        .addedDelaySeconds = LOAD(kernel->addedDelaySeconds),
        .limitedCycles = LOAD(kernel->limitedCycles),
    };
}

// MARK: - Audio thread

/// One channel inside an AudioBufferList, whatever its interleaving.
typedef struct {
    float *samples;
    uint32_t stride;
    uint32_t frames;
} Channel;

/// Finds channel `index`, counting across all buffers in the list.
static Channel channelAt(const AudioBufferList *list, uint32_t index) __attribute__((nonblocking)) {
    for (uint32_t b = 0; list && b < list->mNumberBuffers; b++) {
        const AudioBuffer *buffer = &list->mBuffers[b];
        if (index >= buffer->mNumberChannels) {
            index -= buffer->mNumberChannels;
            continue;
        }
        if (!buffer->mData) break;
        return (Channel){
            .samples = (float *)buffer->mData + index,
            .stride = buffer->mNumberChannels,
            .frames = buffer->mDataByteSize / (uint32_t)(sizeof(float) * buffer->mNumberChannels),
        };
    }
    return (Channel){0};
}

/// Starts a crossfade to newly published settings. Waits for a running fade to
/// finish first, so dragging a slider becomes a chain of smooth steps.
static void adoptSettings(RKKernel *kernel) __attribute__((nonblocking)) {
    if (kernel->crossfade < 1 || !(LOAD(kernel->shared) & FRESH)) return;
    kernel->readerSlot =
        atomic_exchange_explicit(&kernel->shared, kernel->readerSlot, memory_order_acq_rel) & ~FRESH;

    const Chain *old = &kernel->chains[kernel->currentChain];
    kernel->currentChain ^= 1;
    Chain *new = &kernel->chains[kernel->currentChain];
    new->settings = kernel->slots[kernel->readerSlot];
    // The same bands with slightly different values carry on from where the old
    // ones are. A different set of bands starts from rest.
    if (new->settings.bandCount == old->settings.bandCount) memcpy(new->state, old->state, sizeof(new->state));
    else memset(new->state, 0, sizeof(new->state));
    kernel->crossfade = 0;
}

/// Runs the equalizer over one block, blending old and new settings if needed.
static void equalize(RKKernel *kernel, double *const block[2], uint32_t frames) __attribute__((nonblocking)) {
    Chain *current = &kernel->chains[kernel->currentChain];
    if (kernel->crossfade >= 1) {
        chainProcess(current, block, frames);
        return;
    }

    double oldLeft[BLOCK_FRAMES], oldRight[BLOCK_FRAMES];
    double *const oldBlock[2] = {oldLeft, oldRight};
    memcpy(oldLeft, block[0], frames * sizeof(double));
    memcpy(oldRight, block[1], frames * sizeof(double));
    chainProcess(&kernel->chains[kernel->currentChain ^ 1], oldBlock, frames);
    chainProcess(current, block, frames);

    double mix = kernel->crossfade;
    for (uint32_t i = 0; i < frames; i++) {
        mix = fmin(mix + kernel->fadeStep, 1);
        block[0][i] = oldLeft[i] + (block[0][i] - oldLeft[i]) * mix;
        block[1][i] = oldRight[i] + (block[1][i] - oldRight[i]) * mix;
    }
    kernel->crossfade = mix;
}

/// Clears everything that remembers past sound.
static void resetProcessing(RKKernel *kernel) __attribute__((nonblocking)) {
    memset(kernel->chains[0].state, 0, sizeof(kernel->chains[0].state));
    memset(kernel->chains[1].state, 0, sizeof(kernel->chains[1].state));
    limiterReset(&kernel->limiter);
}

void RKKernelRender(RKKernel *kernel, const AudioBufferList *input, AudioBufferList *output)
    __attribute__((nonblocking)) {
    // Start from silence, so any early exit or unused channel stays quiet.
    for (uint32_t b = 0; b < output->mNumberBuffers; b++) {
        if (output->mBuffers[b].mData) memset(output->mBuffers[b].mData, 0, output->mBuffers[b].mDataByteSize);
    }

    const Channel inLeft = channelAt(input, 0);
    Channel inRight = channelAt(input, 1);
    if (!inRight.samples) inRight = inLeft; // mono source
    const Channel outLeft = channelAt(output, 0);
    const Channel outRight = channelAt(output, 1);

    INCREMENT(kernel->cycles);
    STORE(kernel->framesPerCycle, outLeft.frames);
    if (!inLeft.samples || !outLeft.samples) return;

    uint32_t frames = inLeft.frames < outLeft.frames ? inLeft.frames : outLeft.frames;
    if (inRight.frames < frames) frames = inRight.frames;
    if (outRight.samples && outRight.frames < frames) frames = outRight.frames;

    const double target = LOAD(kernel->mode) == RKModePlay ? 1 : 0;
    double fade = kernel->fade;
    uint32_t zeroRun = kernel->zeroRun;
    bool signal = false, limited = false, broken = false;

    double left[BLOCK_FRAMES], right[BLOCK_FRAMES];
    double *const block[2] = {left, right};
    const uint64_t played = LOAD(kernel->historyCount);

    for (uint32_t start = 0; start < frames; start += BLOCK_FRAMES) {
        const uint32_t count = frames - start < BLOCK_FRAMES ? frames - start : BLOCK_FRAMES;
        adoptSettings(kernel);

        for (uint32_t i = 0; i < count; i++) {
            const float l = inLeft.samples[(start + i) * inLeft.stride];
            const float r = inRight.samples[(start + i) * inRight.stride];
            if (l != 0.0f || r != 0.0f) {
                if (kernel->sawSignal && zeroRun >= kMinGapFrames && zeroRun <= kernel->maxGapFrames) {
                    INCREMENT(kernel->shortGaps);
                }
                signal = kernel->sawSignal = true;
                zeroRun = 0;
            } else if (zeroRun < UINT32_MAX) {
                zeroRun++;
            }
            // A misbehaving app can send infinities or NaN. One of those would
            // stay in the filters forever, so it is dropped here.
            left[i] = isfinite(l) ? l : 0;
            right[i] = isfinite(r) ? r : 0;
        }

        equalize(kernel, block, count);
        for (uint32_t i = 0; i < count; i++) broken |= !isfinite(left[i]) || !isfinite(right[i]);
        if (broken) break;
        limited |= limiterProcess(&kernel->limiter, block, count);

        for (uint32_t i = 0; i < count; i++) {
            // Linear ramp towards the target; lands on it exactly.
            if (fade < target) fade = fmin(fade + kernel->fadeStep, target);
            else if (fade > target) fade = fmax(fade - kernel->fadeStep, target);

            const uint32_t o = start + i;
            STORE(kernel->history[(played + o) % RKHistoryFrames], (float)(0.5 * (left[i] + right[i]) * fade));
            if (outRight.samples) {
                outLeft.samples[o * outLeft.stride] = (float)(left[i] * fade);
                outRight.samples[o * outRight.stride] = (float)(right[i] * fade);
            } else {
                outLeft.samples[o * outLeft.stride] = (float)(0.5 * (left[i] + right[i]) * fade);
            }
        }
    }

    // Should be impossible with valid settings, but a stuck filter would mean
    // permanent silence or noise, so recover instead.
    if (broken) resetProcessing(kernel);

    atomic_store_explicit(&kernel->historyCount, played + frames, memory_order_release);
    kernel->fade = fade;
    kernel->zeroRun = zeroRun;
    if (signal) INCREMENT(kernel->signalCycles);
    if (limited) INCREMENT(kernel->limitedCycles);
}

/// `mach_absolute_time` reads a CPU counter and is safe here, but the SDK does
/// not annotate it, so the check is relaxed for this one call.
static uint64_t currentTicks(void) __attribute__((nonblocking)) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wfunction-effects"
    return mach_absolute_time();
#pragma clang diagnostic pop
}

OSStatus RKKernelIOProc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                        const AudioTimeStamp *inputTime, AudioBufferList *output,
                        const AudioTimeStamp *outputTime, void *clientData) __attribute__((nonblocking)) {
    (void)device;
    (void)now;
    RKKernel *kernel = clientData;
    const uint64_t start = currentTicks();

    RKKernelRender(kernel, input, output);

    // The output clock should advance by exactly one buffer per callback.
    if (outputTime->mFlags & kAudioTimeStampSampleTimeValid) {
        if (kernel->expectedOutputSample >= 0 &&
            fabs(outputTime->mSampleTime - kernel->expectedOutputSample) > 0.5) {
            INCREMENT(kernel->discontinuities);
        }
        kernel->expectedOutputSample = outputTime->mSampleTime + LOAD(kernel->framesPerCycle);
    }

    if ((inputTime->mFlags & kAudioTimeStampHostTimeValid) && (outputTime->mFlags & kAudioTimeStampHostTimeValid) &&
        outputTime->mHostTime > inputTime->mHostTime) {
        const double lookahead = (kernel->limiter.window - 1) / kernel->sampleRate;
        STORE(kernel->addedDelaySeconds,
              (double)(outputTime->mHostTime - inputTime->mHostTime) * kernel->secondsPerTick + lookahead);
    }

    const double elapsed = (double)(currentTicks() - start) * kernel->secondsPerTick;
    STORE(kernel->renderSecondsTotal, LOAD(kernel->renderSecondsTotal) + elapsed);
    if (elapsed > LOAD(kernel->renderSecondsPeak)) STORE(kernel->renderSecondsPeak, elapsed);
    return noErr;
}
