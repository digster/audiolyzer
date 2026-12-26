import CoreAudio
import EQCore
import Foundation
import RenderKernel
import Testing

@testable import AudioEngine

/// Plays tones through the real render kernel and checks that what comes out
/// matches the curve that EQCore calculates and the app draws.
@Suite struct EqualizedSoundTests {
    private static let settings = EQSettings(bands: [
        Band(kind: .lowShelf, frequency: 105, gain: -3.2, q: 0.7), Band(frequency: 2_448, gain: 6.9, q: 2.46),
        Band(frequency: 173, gain: -5.6, q: 0.96), Band(kind: .highShelf, frequency: 10_000, gain: 4.9, q: 0.7),
        Band(kind: .highPass, frequency: 30, q: 0.7),
    ])

    private func level(of frequency: Double, with render: RenderSettings, sampleRate: Double) throws -> Double {
        let kernel = try #require(RKKernelCreate(sampleRate))
        defer { RKKernelDestroy(kernel) }
        RKKernelSetMode(kernel, .play)
        let sections = render.sections.map { RKBiquad(b0: $0.b0, b1: $0.b1, b2: $0.b2, a1: $0.a1, a2: $0.a2) }
        RKKernelSetEqualizer(kernel, render.gain, sections, UInt32(sections.count))

        // A quarter of full scale, so the limiter stays out of it.
        let frames = Int(sampleRate)
        var input = (0..<frames).flatMap { frame -> [Float] in
            let value = Float(0.25 * sin(2 * .pi * frequency * Double(frame) / sampleRate))
            return [value, value]
        }
        var output = [Float](repeating: 0, count: input.count)
        input.withUnsafeMutableBytes { inBytes in
            output.withUnsafeMutableBytes { outBytes in
                func list(_ bytes: UnsafeMutableRawBufferPointer) -> AudioBufferList {
                    AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                        mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
                }
                var source = list(inBytes)
                var target = list(outBytes)
                RKKernelRender(kernel, &source, &target)
            }
        }
        // Skip the start, where filters and fades are still settling.
        func power(_ samples: [Float]) -> Double {
            samples.suffix(frames).reduce(0) { $0 + Double($1) * Double($1) }
        }
        return 10 * log10(power(output) / power(input))
    }

    @Test(arguments: [44_100.0, 48_000, 96_000], [40.0, 105, 173, 1_000, 2_448, 10_000, 16_000])
    func followsTheCurve(sampleRate: Double, frequency: Double) throws {
        let response = FrequencyResponse(Self.settings, sampleRate: sampleRate)
        let measured = try level(
            of: frequency, with: RenderSettings(Self.settings, bypassed: false, sampleRate: sampleRate),
            sampleRate: sampleRate)
        #expect(abs(measured - (response.gain(at: frequency) + response.preampGain)) < 0.05)
    }

    @Test func bypassIsEvenAcrossFrequencies() throws {
        let render = RenderSettings(Self.settings, bypassed: true, sampleRate: 48_000)
        let low = try level(of: 100, with: render, sampleRate: 48_000)
        let high = try level(of: 5_000, with: render, sampleRate: 48_000)
        #expect(abs(low - high) < 0.01)
        #expect(low < 0)
    }
}
