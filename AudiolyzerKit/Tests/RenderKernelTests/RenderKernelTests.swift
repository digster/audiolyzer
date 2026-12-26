import CoreAudio
import RenderKernel
import Testing

/// Drives the C kernel with hand-built buffers, no audio hardware involved.
@Suite struct RenderKernelTests {
    private static let rate = 48_000.0
    /// Comfortably longer than the 20 ms fade.
    private static let fadeFrames = 1_024
    /// The limiter's look-ahead at 48 kHz, which delays all output.
    private static let delay = 72

    /// Runs one cycle. Each inner array is one buffer of interleaved samples.
    private func render(
        _ kernel: OpaquePointer, input: [[Float]], inputChannels: Int = 2,
        outputBuffers: Int = 1, outputChannels: Int = 2, frames: Int
    ) -> [[Float]] {
        let inList = AudioBufferList.allocate(maximumBuffers: max(input.count, 1))
        let outList = AudioBufferList.allocate(maximumBuffers: outputBuffers)
        inList.unsafeMutablePointer.pointee.mNumberBuffers = UInt32(input.count)
        defer {
            for buffer in inList { buffer.mData?.deallocate() }
            for buffer in outList { buffer.mData?.deallocate() }
            free(inList.unsafeMutablePointer)
            free(outList.unsafeMutablePointer)
        }
        for (index, samples) in input.enumerated() {
            let data = UnsafeMutablePointer<Float>.allocate(capacity: samples.count)
            data.initialize(from: samples, count: samples.count)
            inList[index] = AudioBuffer(
                mNumberChannels: UInt32(inputChannels), mDataByteSize: UInt32(samples.count * 4), mData: data)
        }
        for index in 0..<outputBuffers {
            let count = frames * outputChannels
            let data = UnsafeMutablePointer<Float>.allocate(capacity: count)
            data.initialize(repeating: 99, count: count) // garbage the kernel must overwrite
            outList[index] = AudioBuffer(
                mNumberChannels: UInt32(outputChannels), mDataByteSize: UInt32(count * 4), mData: data)
        }
        RKKernelRender(kernel, inList.unsafePointer, outList.unsafeMutablePointer)
        return outList.map { buffer in
            Array(UnsafeBufferPointer(
                start: buffer.mData!.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / 4))
        }
    }

    /// A kernel in play mode with its fade-in already finished.
    private func playingKernel() throws -> OpaquePointer {
        let kernel = try #require(RKKernelCreate(Self.rate))
        RKKernelSetMode(kernel, .play)
        _ = render(kernel, input: [Array(repeating: 0.5, count: Self.fadeFrames * 2)], frames: Self.fadeFrames)
        return kernel
    }

    @Test func rejectsInvalidSampleRates() {
        #expect(RKKernelCreate(0) == nil)
        #expect(RKKernelCreate(-1) == nil)
        #expect(RKKernelCreate(.nan) == nil)
    }

    @Test func listenModeStaysSilentButDetectsSignal() throws {
        let kernel = try #require(RKKernelCreate(Self.rate))
        defer { RKKernelDestroy(kernel) }
        let output = render(kernel, input: [[0.5, -0.5, 0.5, -0.5]], frames: 2)
        #expect(output == [[0, 0, 0, 0]])
        #expect(RKKernelReadMeters(kernel).signalCycles == 1)
    }

    @Test func zeroInputIsNotSignal() throws {
        let kernel = try #require(RKKernelCreate(Self.rate))
        defer { RKKernelDestroy(kernel) }
        _ = render(kernel, input: [[0, 0, 0, 0]], frames: 2)
        let meters = RKKernelReadMeters(kernel)
        #expect(meters.cycles == 1)
        #expect(meters.signalCycles == 0)
    }

    /// Renders `input`, then enough extra to flush the look-ahead, and returns
    /// what came out once the delay has passed.
    private func renderDelayed(
        _ kernel: OpaquePointer, input: [Float], inputChannels: Int = 2, outputBuffers: Int = 1,
        outputChannels: Int = 2
    ) -> [[Float]] {
        let frames = input.count / inputChannels
        let padded = input + Array(repeating: 0, count: Self.delay * inputChannels)
        return render(
            kernel, input: [padded], inputChannels: inputChannels, outputBuffers: outputBuffers,
            outputChannels: outputChannels, frames: frames + Self.delay
        ).map { Array($0.dropFirst(Self.delay * outputChannels)) }
    }

    @Test func playModeCopiesInputExactly() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        #expect(RKKernelLookaheadFrames(kernel) == UInt32(Self.delay))
        let samples: [Float] = [0.1, -0.2, 0.3, -0.4, 1, -1]
        #expect(renderDelayed(kernel, input: samples) == [samples])
        #expect(RKKernelReadMeters(kernel).limitedCycles == 0)
    }

    @Test func fadesInWithoutJumps() throws {
        let kernel = try #require(RKKernelCreate(Self.rate))
        defer { RKKernelDestroy(kernel) }
        RKKernelSetMode(kernel, .play)
        let output = render(kernel, input: [Array(repeating: 1, count: Self.fadeFrames * 2)], frames: Self.fadeFrames)[0]
        let left = stride(from: 0, to: output.count, by: 2).map { output[$0] }
        #expect(left.first! < 0.01)
        #expect(left.last! == 1)
        // The input itself starts abruptly, so skip the moment it arrives.
        let ramp = left.dropFirst(Self.delay + 1)
        #expect(zip(ramp, ramp.dropFirst()).allSatisfy { $1 >= $0 && $1 - $0 < 0.002 })
    }

    @Test func monoOutputAveragesBothSides() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        #expect(renderDelayed(kernel, input: [1, 0, 0.5, 0.5], outputChannels: 1) == [[0.5, 0.5]])
    }

    @Test func monoInputFeedsBothSides() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        #expect(renderDelayed(kernel, input: [0.25, 0.5], inputChannels: 1) == [[0.25, 0.25, 0.5, 0.5]])
    }

    @Test func handlesSeparateChannelBuffersAndSilencesExtras() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        let output = renderDelayed(kernel, input: [0.1, 0.2, 0.3, 0.4], outputBuffers: 4, outputChannels: 1)
        #expect(output == [[0.1, 0.3], [0.2, 0.4], [0, 0], [0, 0]])
    }

    @Test func missingOrShortInputLeavesTheRestSilent() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        #expect(render(kernel, input: [], frames: 2) == [[0, 0, 0, 0]])
        // Two frames wanted, one supplied: the second stays silent.
        #expect(render(kernel, input: [[0.5, 0.5]], frames: 2)[0].suffix(2) == [0, 0])
    }

    @Test func countsShortGapsButNotPauses() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        func play(_ value: Float, frames: Int) {
            _ = render(kernel, input: [Array(repeating: value, count: frames * 2)], frames: frames)
        }
        play(0, frames: 100); play(0.5, frames: 10)
        #expect(RKKernelReadMeters(kernel).shortGaps == 1)
        play(0, frames: 8); play(0.5, frames: 10) // ordinary zero samples
        play(0, frames: 10_000); play(0.5, frames: 10) // a pause
        #expect(RKKernelReadMeters(kernel).shortGaps == 1)
    }

    @Test func countsClockJumpsAndMeasuresDelay() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        var samples = [Float](repeating: 0.5, count: 1_024)
        func cycle(at sampleTime: Double) {
            samples.withUnsafeMutableBytes { bytes in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
                var output = list // in-place is fine: only timing is under test
                var inTime = AudioTimeStamp(), outTime = AudioTimeStamp()
                inTime.mHostTime = 1_000
                outTime.mHostTime = 1_000 + AudioConvertNanosToHostTime(20_000_000)
                outTime.mSampleTime = sampleTime
                inTime.mFlags = .hostTimeValid
                outTime.mFlags = [.hostTimeValid, .sampleTimeValid]
                _ = RKKernelIOProc(0, &inTime, &list, &inTime, &output, &outTime, UnsafeMutableRawPointer(kernel))
            }
        }
        cycle(at: 0); cycle(at: 512); cycle(at: 1_024)
        #expect(RKKernelReadMeters(kernel).discontinuities == 0)
        cycle(at: 2_048) // one buffer skipped
        cycle(at: 2_560)
        let meters = RKKernelReadMeters(kernel)
        #expect(meters.discontinuities == 1)
        #expect(abs(meters.addedDelaySeconds - (0.02 + Double(Self.delay) / Self.rate)) < 0.0001)
        #expect(meters.renderSecondsPeak > 0)
    }

    // MARK: Equalizer and limiter

    /// Renders any length of interleaved stereo in hardware-sized pieces.
    private func process(_ kernel: OpaquePointer, _ input: [Float], onCycle: (Int) -> Void = { _ in }) -> [Float] {
        stride(from: 0, to: input.count, by: 1_024).flatMap { start in
            onCycle(start / 1_024)
            let piece = Array(input[start..<min(start + 1_024, input.count)])
            return render(kernel, input: [piece], frames: piece.count / 2)[0]
        }
    }
    private func sine(_ frequency: Double, amplitude: Double, seconds: Double) -> [Float] {
        (0..<Int(seconds * Self.rate)).flatMap { frame -> [Float] in
            let value = Float(amplitude * sin(2 * .pi * frequency * Double(frame) / Self.rate))
            return [value, value]
        }
    }

    @Test func gainIsApplied() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        RKKernelSetEqualizer(kernel, 0.5, nil, 0)
        let output = process(kernel, Array(repeating: 0.8, count: 8_192))
        #expect(output.suffix(100).allSatisfy { abs($0 - 0.4) < 1e-6 })
    }

    @Test func neverExceedsFullScale() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        RKKernelSetEqualizer(kernel, 16, nil, 0) // +24 dB
        var generator = SystemRandomNumberGenerator()
        let noise = (0..<200_000).map { _ in Float.random(in: -1...1, using: &generator) }
        let output = process(kernel, noise)
        #expect(output.allSatisfy { abs($0) <= 1 })
        #expect(output.contains { abs($0) > 0.9 }) // limited, not crushed
        #expect(RKKernelReadMeters(kernel).limitedCycles > 0)
    }

    @Test func limiterLetsGoAfterAPeak() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        var input = sine(200, amplitude: 0.5, seconds: 3)
        for index in 9_600..<9_620 { input[index] = 4 }
        let output = process(kernel, input)
        #expect(output.allSatisfy { abs($0) <= 1 })
        let end = Array(output.suffix(9_600))
        let expected = Array(input.dropLast(Self.delay * 2).suffix(9_600))
        #expect(zip(end, expected).allSatisfy { abs($0 - $1) < 1e-4 })
    }

    @Test func changingSettingsWhilePlayingDoesNotClick() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        let input = sine(100, amplitude: 0.25, seconds: 3)
        // Like dragging a slider: a new gain, up to +12 dB, for every buffer.
        let output = process(kernel, input) { cycle in
            let gain = pow(10, (12 * abs(sin(Double(cycle) / 20))) / 20)
            var identity = RKBiquad(b0: gain, b1: 0, b2: 0, a1: 0, a2: 0)
            RKKernelSetEqualizer(kernel, 1, &identity, 1)
        }
        // A click is a jump much steeper than the loudest version of the tone.
        let steepest = 0.25 * 4 * 2 * .pi * 100 / Self.rate
        let left = stride(from: 4_096, to: output.count, by: 2).map { Double(output[$0]) }
        #expect(zip(left, left.dropFirst()).allSatisfy { abs($1 - $0) < steepest * 1.2 })
    }

    @Test func recoversFromInvalidInput() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        var section = RKBiquad(b0: 1, b1: -1.9, b2: 0.95, a1: -1.9, a2: 0.95) // passes sound through, but has memory
        RKKernelSetEqualizer(kernel, 1, &section, 1)
        var input = sine(440, amplitude: 0.5, seconds: 1)
        input[1_000] = .nan
        input[2_001] = .infinity
        input[3_000] = -.infinity
        let output = process(kernel, input)
        #expect(output.allSatisfy { $0.isFinite && abs($0) <= 1 })
        #expect(output.suffix(2_000).contains { abs($0) > 0.4 })
    }

    @Test func recoversFromAnUnstableFilter() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        var runaway = RKBiquad(b0: 1, b1: 0, b2: 0, a1: -3, a2: 0)
        RKKernelSetEqualizer(kernel, 1, &runaway, 1)
        #expect(process(kernel, sine(440, amplitude: 0.5, seconds: 1)).allSatisfy { $0.isFinite && abs($0) <= 1 })
        RKKernelSetEqualizer(kernel, 1, nil, 0)
        let output = process(kernel, sine(440, amplitude: 0.5, seconds: 1))
        #expect(output.suffix(2_000).contains { abs($0) > 0.4 })
    }

    @Test func historyHoldsTheLatestOutput() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        let output = process(kernel, (0..<60_000).map { Float($0 / 2) / 30_000 })
        var recent = [Float](repeating: 9, count: 4_096)
        RKKernelReadHistory(kernel, &recent, 4_096)
        #expect(recent == stride(from: output.count - 8_192, to: output.count, by: 2).map { output[$0] })
    }

    @Test func historyStartsSilent() throws {
        let kernel = try #require(RKKernelCreate(Self.rate))
        defer { RKKernelDestroy(kernel) }
        var recent = [Float](repeating: 9, count: 256)
        RKKernelReadHistory(kernel, &recent, 256)
        #expect(recent.allSatisfy { $0 == 0 })
    }

    @Test func tooManyBandsAreCutOff() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        let halves = [RKBiquad](repeating: RKBiquad(b0: 0.5, b1: 0, b2: 0, a1: 0, a2: 0), count: 100)
        RKKernelSetEqualizer(kernel, pow(2, 32), halves, 100)
        #expect(process(kernel, Array(repeating: 0.5, count: 8_192)).suffix(10).allSatisfy { abs($0 - 0.5) < 1e-6 })
    }

    /// Hammers the hand-off from another thread. Every published setting leaves
    /// the sound unchanged, so any half-written one would show in the output.
    /// Also run with `--sanitize=thread`, which reports the race itself.
    @Test func settingsHandoffIsSafeAcrossThreads() async throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        let handle = UInt(bitPattern: kernel)
        let writer = Task.detached {
            let kernel = OpaquePointer(bitPattern: handle)!
            let identity = [RKBiquad](repeating: RKBiquad(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0), count: 32)
            var turn = 0
            while !Task.isCancelled {
                turn += 1
                RKKernelSetEqualizer(kernel, 1, identity, turn % 2 == 0 ? 32 : 0)
            }
        }
        let output = process(kernel, Array(repeating: 0.5, count: 400_000))
        writer.cancel()
        await writer.value
        #expect(output.dropFirst(200).allSatisfy { $0 == 0.5 })
    }
}
