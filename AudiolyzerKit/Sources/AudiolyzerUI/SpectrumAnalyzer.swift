import Accelerate
import EQCore

/// Turns recent output into levels for display, one per point on the graph.
struct SpectrumAnalyzer {
    static let sampleCount = 4_096
    static let pointCount = 120
    /// Quietest level that is still drawn, in dB below full scale.
    private static let floor: Float = -78
    /// Music has less energy the higher you go. Tilting the display by this much
    /// per octave makes typical music look roughly level.
    private static let tilt: Float = 3
    /// How much of the previous level remains per update when sound gets quieter.
    private static let decay: Float = 0.82

    private let transform = vDSP.FFT(log2n: 12, radix: .radix2, ofType: DSPSplitComplex.self)!
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: sampleCount, isHalfWindow: false)
    private let frequencies = FrequencyResponse.frequencies(count: pointCount, from: 20, to: 20_000)

    /// 0 (silent) to 1 (full scale) for each point.
    private(set) var levels = [Float](repeating: 0, count: pointCount)
    var isSilent: Bool { levels.allSatisfy { $0 == 0 } }

    /// Lets the display fall back to zero when nothing plays.
    mutating func fade() { levels = levels.map { $0 < 0.01 ? 0 : $0 * Self.decay } }

    mutating func update(with samples: [Float], sampleRate: Double) {
        guard samples.count == Self.sampleCount else { return }
        let magnitudes = magnitudes(of: samples)
        let binWidth = sampleRate / Double(Self.sampleCount)
        let halfStep = pow(1_000, 0.5 / Double(Self.pointCount - 1))

        for (index, frequency) in frequencies.enumerated() {
            let low = frequency / halfStep / binWidth
            let high = min(frequency * halfStep / binWidth, Double(magnitudes.count - 1))
            guard low < Double(magnitudes.count - 1) else { levels[index] = 0; continue }
            // Low points fall between two bins, high ones cover many.
            let magnitude: Float
            if high - low < 1 {
                let position = frequency / binWidth
                let bin = Int(position)
                let fraction = Float(position - Double(bin))
                magnitude = magnitudes[bin] * (1 - fraction) + magnitudes[min(bin + 1, magnitudes.count - 1)] * fraction
            } else {
                magnitude = magnitudes[Int(low.rounded())...Int(high.rounded(.down))].max() ?? 0
            }
            let decibels = 20 * log10(max(magnitude, 1e-9)) + Self.tilt * Float(log2(frequency / 1_000))
            let level = min(max((decibels - Self.floor) / -Self.floor, 0), 1)
            // Rises at once and falls gently, which is easier to follow.
            levels[index] = max(level, levels[index] * Self.decay)
            if levels[index] < 0.01 { levels[index] = 0 }
        }
    }

    /// Amplitude per frequency bin, where a full-scale tone reads as 1.
    private func magnitudes(of samples: [Float]) -> [Float] {
        let half = Self.sampleCount / 2
        let windowed = vDSP.multiply(samples, window)
        var real = [Float](repeating: 0, count: half)
        var imaginary = [Float](repeating: 0, count: half)
        var result = [Float](repeating: 0, count: half)
        real.withUnsafeMutableBufferPointer { real in
            imaginary.withUnsafeMutableBufferPointer { imaginary in
                var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                windowed.withUnsafeBytes {
                    vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half))
                }
                transform.forward(input: split, output: &split)
                split.imagp[0] = 0 // packs the highest frequency next to 0 Hz
                vDSP.absolute(split, result: &result)
            }
        }
        // The transform doubles its values, and the window halves a tone's height.
        return vDSP.multiply(2 / Float(Self.sampleCount), result)
    }
}
