import CoreAudio
import RenderKernel
import Testing

/// Drives the C kernel with hand-built buffers, no audio hardware involved.
@Suite struct RenderKernelTests {
    private static let rate = 48_000.0
    /// Comfortably longer than the 20 ms fade.
    private static let fadeFrames = 1_024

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

    @Test func playModeCopiesInputExactly() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        let samples: [Float] = [0.1, -0.2, 0.3, -0.4, 1, -1]
        #expect(render(kernel, input: [samples], frames: 3) == [samples])
    }

    @Test func fadesInWithoutJumps() throws {
        let kernel = try #require(RKKernelCreate(Self.rate))
        defer { RKKernelDestroy(kernel) }
        RKKernelSetMode(kernel, .play)
        let output = render(kernel, input: [Array(repeating: 1, count: Self.fadeFrames * 2)], frames: Self.fadeFrames)[0]
        let left = stride(from: 0, to: output.count, by: 2).map { output[$0] }
        #expect(left.first! < 0.01)
        #expect(left.last! == 1)
        #expect(zip(left, left.dropFirst()).allSatisfy { $1 >= $0 && $1 - $0 < 0.002 })
    }

    @Test func monoOutputAveragesBothSides() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        #expect(render(kernel, input: [[1, 0, 0.5, 0.5]], outputChannels: 1, frames: 2) == [[0.5, 0.5]])
    }

    @Test func monoInputFeedsBothSides() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        #expect(render(kernel, input: [[0.25, 0.5]], inputChannels: 1, frames: 2) == [[0.25, 0.25, 0.5, 0.5]])
    }

    @Test func handlesSeparateChannelBuffersAndSilencesExtras() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        let output = render(kernel, input: [[0.1, 0.2, 0.3, 0.4]], outputBuffers: 4, outputChannels: 1, frames: 2)
        #expect(output == [[0.1, 0.3], [0.2, 0.4], [0, 0], [0, 0]])
    }

    @Test func missingOrShortInputLeavesTheRestSilent() throws {
        let kernel = try playingKernel()
        defer { RKKernelDestroy(kernel) }
        #expect(render(kernel, input: [], frames: 2) == [[0, 0, 0, 0]])
        #expect(render(kernel, input: [[0.5, 0.5]], frames: 2) == [[0.5, 0.5, 0, 0]])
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
        #expect(abs(meters.addedDelaySeconds - 0.02) < 0.0001)
        #expect(meters.renderSecondsPeak > 0)
    }
}
