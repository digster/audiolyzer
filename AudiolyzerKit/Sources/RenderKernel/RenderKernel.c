#include "RenderKernel.h"

#include <mach/mach_time.h>
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

// Turn "this function might block" into a build failure. Anything marked
// `nonblocking` below may not allocate, lock or call unknown code.
#pragma clang diagnostic error "-Wfunction-effects"

static const double kFadeSeconds = 0.02;
// Exact silence shorter than kMinGapFrames is ordinary (zero crossings, quiet
// 16-bit audio); longer than kMaxGapSeconds is a pause between sounds.
static const uint32_t kMinGapFrames = 32;
static const double kMaxGapSeconds = 0.1;

struct RKKernel {
    // Set once at creation, then read-only.
    double secondsPerTick;
    float gainStep;
    uint32_t maxGapFrames;

    // Audio thread only.
    float gain;
    double expectedOutputSample; // < 0 until the first callback
    uint32_t zeroRun;
    bool sawSignal;

    // Written by the control side, read by the audio thread.
    _Atomic uint32_t mode;

    // Written by the audio thread only, read by anyone.
    _Atomic uint64_t cycles;
    _Atomic uint64_t signalCycles;
    _Atomic uint64_t discontinuities;
    _Atomic uint64_t shortGaps;
    _Atomic uint32_t framesPerCycle;
    _Atomic double renderSecondsTotal;
    _Atomic double renderSecondsPeak;
    _Atomic double addedDelaySeconds;
};

// The audio thread is the only writer of the counters, so a relaxed load and
// store is enough and avoids a read-modify-write instruction.
#define LOAD(field) atomic_load_explicit(&(field), memory_order_relaxed)
#define STORE(field, value) atomic_store_explicit(&(field), (value), memory_order_relaxed)
#define INCREMENT(field) STORE(field, LOAD(field) + 1)

RKKernel *RKKernelCreate(double sampleRate) {
    if (!(sampleRate > 0)) return NULL;
    RKKernel *kernel = calloc(1, sizeof(RKKernel));
    if (!kernel) return NULL;

    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    kernel->secondsPerTick = 1e-9 * timebase.numer / timebase.denom;
    kernel->gainStep = (float)(1.0 / (kFadeSeconds * sampleRate));
    kernel->maxGapFrames = (uint32_t)(kMaxGapSeconds * sampleRate);
    kernel->expectedOutputSample = -1;
    return kernel;
}

void RKKernelDestroy(RKKernel *kernel) { free(kernel); }

void RKKernelSetMode(RKKernel *kernel, RKMode mode) { STORE(kernel->mode, (uint32_t)mode); }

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

    const float target = LOAD(kernel->mode) == RKModePlay ? 1.0f : 0.0f;
    float gain = kernel->gain;
    uint32_t zeroRun = kernel->zeroRun;
    bool signal = false;

    for (uint32_t i = 0; i < frames; i++) {
        const float left = inLeft.samples[i * inLeft.stride];
        const float right = inRight.samples[i * inRight.stride];

        if (left != 0.0f || right != 0.0f) {
            if (kernel->sawSignal && zeroRun >= kMinGapFrames && zeroRun <= kernel->maxGapFrames) {
                INCREMENT(kernel->shortGaps);
            }
            signal = kernel->sawSignal = true;
            zeroRun = 0;
        } else if (zeroRun < UINT32_MAX) {
            zeroRun++;
        }

        // Linear ramp towards the target; lands on it exactly.
        if (gain < target) gain = fminf(gain + kernel->gainStep, target);
        else if (gain > target) gain = fmaxf(gain - kernel->gainStep, target);

        if (outRight.samples) {
            outLeft.samples[i * outLeft.stride] = left * gain;
            outRight.samples[i * outRight.stride] = right * gain;
        } else {
            outLeft.samples[i * outLeft.stride] = 0.5f * (left + right) * gain;
        }
    }

    kernel->gain = gain;
    kernel->zeroRun = zeroRun;
    if (signal) INCREMENT(kernel->signalCycles);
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
        STORE(kernel->addedDelaySeconds,
              (double)(outputTime->mHostTime - inputTime->mHostTime) * kernel->secondsPerTick);
    }

    const double elapsed = (double)(currentTicks() - start) * kernel->secondsPerTick;
    STORE(kernel->renderSecondsTotal, LOAD(kernel->renderSecondsTotal) + elapsed);
    if (elapsed > LOAD(kernel->renderSecondsPeak)) STORE(kernel->renderSecondsPeak, elapsed);
    return noErr;
}
