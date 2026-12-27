#ifndef RENDER_KERNEL_H
#define RENDER_KERNEL_H

#include <CoreAudio/CoreAudio.h>
#include <stdbool.h>
#include <stdint.h>

CF_ASSUME_NONNULL_BEGIN

/// Owns all state touched by the real-time audio thread.
///
/// Threading contract:
///  - `RKKernelCreate` / `RKKernelDestroy` run while no IO is active.
///  - `RKKernelIOProc` / `RKKernelRender` run on the audio thread only.
///  - `RKKernelSetEqualizer` runs on one thread at a time, whichever that is.
///  - Everything else may be called from any thread at any time.
typedef struct RKKernel RKKernel;

typedef CF_CLOSED_ENUM(uint32_t, RKMode) {
    /// Watch the input, output silence. Used until the tap is proven to work.
    RKModeListen = 0,
    /// Play the equalized input, fading in to avoid a click.
    RKModePlay = 1,
};

/// Most bands an equalizer can have.
#define RKMaxBands 32

/// One filter section, normalised so that a0 is 1.
typedef struct {
    double b0, b1, b2, a1, a2;
} RKBiquad;

/// A snapshot of the counters the audio thread publishes. Fields are read one at
/// a time, so they can be a callback apart from each other.
typedef struct {
    /// Callbacks completed.
    uint64_t cycles;
    /// Callbacks whose input held at least one non-zero sample. macOS delivers
    /// exact zeros when the recording permission is missing.
    uint64_t signalCycles;
    /// Times the output clock jumped, meaning audio was skipped.
    uint64_t discontinuities;
    /// Short runs of exact silence inside otherwise continuous sound. Normal
    /// music rarely has these, so they hint at a dropout upstream of us.
    uint64_t shortGaps;
    /// Frames in the most recent callback.
    uint32_t framesPerCycle;
    /// Total and worst-case time spent inside the callback, in seconds.
    double renderSecondsTotal;
    double renderSecondsPeak;
    /// Time between a sample being captured and it reaching the output device,
    /// including the limiter's look-ahead.
    double addedDelaySeconds;
    /// Callbacks in which the limiter had to turn the sound down.
    uint64_t limitedCycles;
} RKMeters;

RKKernel *_Nullable RKKernelCreate(double sampleRate);
void RKKernelDestroy(RKKernel *kernel);

void RKKernelSetMode(RKKernel *kernel, RKMode mode);
RKMeters RKKernelReadMeters(const RKKernel *kernel);

/// Replaces the equalizer. The audio thread picks it up at its next callback and
/// crossfades to it. `gain` is linear and applied before the bands.
void RKKernelSetEqualizer(RKKernel *kernel, double gain, const RKBiquad *_Nullable bands, uint32_t bandCount);

/// Copies the latest `count` output samples, mixed to mono, oldest first. Zeros
/// fill in for sound that has not been played yet. At most RKHistoryFrames / 2.
void RKKernelReadHistory(const RKKernel *kernel, float *samples, uint32_t count);
#define RKHistoryFrames 16384

/// Frames by which the limiter delays the sound.
uint32_t RKKernelLookaheadFrames(const RKKernel *kernel);

/// Renders one cycle of 32-bit float audio: gain, bands, limiter, then the fade
/// for starting and stopping. The first two input channels feed
/// the first two output channels; any further outputs are silenced. A mono
/// output gets the average of left and right.
void RKKernelRender(RKKernel *kernel,
                    const AudioBufferList *_Nullable input,
                    AudioBufferList *output) __attribute__((nonblocking));

/// `AudioDeviceIOProc` entry point. `clientData` must be an `RKKernel *`.
OSStatus RKKernelIOProc(AudioObjectID device,
                        const AudioTimeStamp *now,
                        const AudioBufferList *input,
                        const AudioTimeStamp *inputTime,
                        AudioBufferList *output,
                        const AudioTimeStamp *outputTime,
                        void *_Nullable clientData) __attribute__((nonblocking));

CF_ASSUME_NONNULL_END

#endif
