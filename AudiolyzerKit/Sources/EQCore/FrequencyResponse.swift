import Foundation

/// One second-order filter section, normalised so that a0 is 1.
public struct Biquad: Equatable, Sendable {
    public var b0, b1, b2, a1, a2: Double

    /// Coefficients from Robert Bristow-Johnson's Audio EQ Cookbook. AutoEq and
    /// Equalizer APO use the same formulas, so their numbers can be used as is.
    public init(_ band: Band, sampleRate: Double) {
        // Keep clear of half the sample rate, where the formulas break down.
        let frequency = min(band.frequency, sampleRate * 0.49)
        let w = 2 * Double.pi * frequency / sampleRate
        let cosine = cos(w)
        let alpha = sin(w) / (2 * band.q)
        let a = pow(10, band.gain / 40)
        let slope = 2 * a.squareRoot() * alpha

        let (n0, n1, n2, d0, d1, d2): (Double, Double, Double, Double, Double, Double) =
            switch band.kind {
            case .peak:
                (1 + alpha * a, -2 * cosine, 1 - alpha * a, 1 + alpha / a, -2 * cosine, 1 - alpha / a)
            case .lowShelf:
                (
                    a * ((a + 1) - (a - 1) * cosine + slope), 2 * a * ((a - 1) - (a + 1) * cosine),
                    a * ((a + 1) - (a - 1) * cosine - slope), (a + 1) + (a - 1) * cosine + slope,
                    -2 * ((a - 1) + (a + 1) * cosine), (a + 1) + (a - 1) * cosine - slope
                )
            case .highShelf:
                (
                    a * ((a + 1) + (a - 1) * cosine + slope), -2 * a * ((a - 1) + (a + 1) * cosine),
                    a * ((a + 1) + (a - 1) * cosine - slope), (a + 1) - (a - 1) * cosine + slope,
                    2 * ((a - 1) - (a + 1) * cosine), (a + 1) - (a - 1) * cosine - slope
                )
            case .lowPass:
                ((1 - cosine) / 2, 1 - cosine, (1 - cosine) / 2, 1 + alpha, -2 * cosine, 1 - alpha)
            case .highPass:
                ((1 + cosine) / 2, -(1 + cosine), (1 + cosine) / 2, 1 + alpha, -2 * cosine, 1 - alpha)
            }
        (b0, b1, b2, a1, a2) = (n0 / d0, n1 / d0, n2 / d0, d1 / d0, d2 / d0)
    }

    /// Gain as a power ratio. Written in terms of sin²(w/2), which stays accurate
    /// at low frequencies where the textbook cosine form loses precision.
    func powerGain(at frequency: Double, sampleRate: Double) -> Double {
        let half = sin(.pi * min(frequency, sampleRate / 2) / sampleRate)
        let phi = 4 * half * half
        func power(_ x0: Double, _ x1: Double, _ x2: Double) -> Double {
            let sum = x0 + x1 + x2
            return max(sum * sum - phi * (x0 * x1 + 4 * x0 * x2 + x1 * x2) + phi * phi * x0 * x2, 1e-30)
        }
        return power(b0, b1, b2) / power(1, a1, a2)
    }
}

/// What a set of bands does to the sound at a given sample rate. The curve on
/// screen, the automatic preamp and the audio thread all start from here.
public struct FrequencyResponse: Sendable {
    public let sections: [Biquad]
    public let sampleRate: Double
    /// Highest point of the curve in dB, before the preamp.
    public let peakGain: Double
    /// Level change applied before the bands, in dB.
    public let preampGain: Double

    public init(_ settings: EQSettings, sampleRate: Double) {
        let settings = settings.clamped
        let bands = settings.bands.filter(\.isEnabled)
        let sections = bands.map { Biquad($0, sampleRate: sampleRate) }
        self.sections = sections
        self.sampleRate = sampleRate

        // A dense grid, plus every band's own centre so narrow peaks are not missed.
        let candidates = Self.frequencies(count: 600, from: 5, to: sampleRate / 2) + bands.map(\.frequency)
        let peak = candidates.map { Self.gain(of: sections, at: $0, sampleRate: sampleRate) }.max() ?? 0
        peakGain = peak
        preampGain =
            switch settings.preamp {
            case .automatic: -max(peak, 0)
            case .manual(let level): level
            }
    }

    /// Gain of the bands alone at a frequency, in dB.
    public func gain(at frequency: Double) -> Double {
        Self.gain(of: sections, at: frequency, sampleRate: sampleRate)
    }

    /// Volume that makes unprocessed sound as loud as the equalized sound, in dB,
    /// so that switching between them compares tone instead of loudness.
    ///
    /// Averages the curve over pink noise (equal energy per octave, close to
    /// music), weighted by the ITU-R BS.1770 model of how loud we hear each
    /// frequency.
    public var matchedBypassGain: Double {
        var total = 0.0
        var weights = 0.0
        for frequency in Self.frequencies(count: 200, from: 20, to: min(20_000, sampleRate / 2)) {
            let weight = Self.loudnessWeight(at: frequency)
            total += weight * sections.reduce(1) { $0 * $1.powerGain(at: frequency, sampleRate: sampleRate) }
            weights += weight
        }
        // Never boosts: unprocessed sound may already be at full scale.
        return min(preampGain + 10 * log10(total / weights), 0)
    }

    /// Evenly spaced on a logarithmic scale, the way pitch is heard.
    public static func frequencies(count: Int, from low: Double, to high: Double) -> [Double] {
        (0..<count).map { low * pow(high / low, Double($0) / Double(count - 1)) }
    }

    private static func gain(of sections: [Biquad], at frequency: Double, sampleRate: Double) -> Double {
        sections.reduce(0) { $0 + 10 * log10($1.powerGain(at: frequency, sampleRate: sampleRate)) }
    }

    /// The two BS.1770 filters, whose coefficients are published for 48 kHz.
    private static func loudnessWeight(at frequency: Double) -> Double {
        loudnessFilters.reduce(1) { $0 * $1.powerGain(at: frequency, sampleRate: 48_000) }
    }
    private static let loudnessFilters = [
        Biquad(
            b0: 1.53512485958697, b1: -2.69169618940638, b2: 1.19839281085285,
            a1: -1.69065929318241, a2: 0.73248077421585),
        Biquad(b0: 1, b1: -2, b2: 1, a1: -1.99004745483398, a2: 0.99007225036621),
    ]
}

extension Biquad {
    init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        (self.b0, self.b1, self.b2, self.a1, self.a2) = (b0, b1, b2, a1, a2)
    }
}
