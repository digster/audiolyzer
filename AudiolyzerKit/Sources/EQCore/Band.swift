import Foundation

public enum FilterKind: String, Codable, CaseIterable, Sendable {
    case peak, lowShelf, highShelf, lowPass, highPass

    /// Pass filters only cut, so their gain has no meaning.
    public var usesGain: Bool {
        switch self {
        case .peak, .lowShelf, .highShelf: true
        case .lowPass, .highPass: false
        }
    }
}

/// One EQ adjustment: where, how much and how wide.
public struct Band: Codable, Equatable, Identifiable, Sendable {
    public static let frequencyRange = 20.0...20_000.0
    public static let gainRange = -24.0...24.0
    public static let qRange = 0.1...20.0

    public var id: UUID
    public var kind: FilterKind
    /// Hz
    public var frequency: Double
    /// dB
    public var gain: Double
    /// Higher is narrower.
    public var q: Double
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(), kind: FilterKind = .peak, frequency: Double, gain: Double = 0, q: Double = 1.41,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.kind = kind
        self.frequency = frequency
        self.gain = gain
        self.q = q
        self.isEnabled = isEnabled
    }

    /// Whether this band leaves the sound alone.
    public var isNeutral: Bool { !isEnabled || (kind.usesGain && gain == 0) }

    /// The same band with every value forced into its allowed range. Files and
    /// typed input can hold anything, including values that are not numbers.
    public var clamped: Band {
        var band = self
        band.frequency = frequency.limited(to: Self.frequencyRange, fallback: 1_000)
        band.gain = gain.limited(to: Self.gainRange, fallback: 0)
        band.q = q.limited(to: Self.qRange, fallback: 1.41)
        return band
    }
}

public enum Preamp: Codable, Equatable, Sendable {
    /// Lowers the volume by exactly as much as the curve's highest point boosts.
    case automatic
    /// dB
    case manual(Double)

    public static let range = -30.0...12.0
}

/// Everything that defines a sound: the bands plus the overall level.
public struct EQSettings: Codable, Equatable, Sendable {
    /// Matches `RKMaxBands` in the render kernel.
    public static let maximumBands = 32
    private static let octaves: [Double] = [31.25, 62.5, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]

    public var bands: [Band]
    public var preamp: Preamp

    public init(bands: [Band], preamp: Preamp = .automatic) {
        self.bands = bands
        self.preamp = preamp
    }

    /// Ten bands, one per octave, all at 0 dB.
    public static let flat = EQSettings(bands: octaves.map { Band(frequency: $0) })

    /// Valid settings the audio thread can use: values in range, bands within the limit.
    public var clamped: EQSettings {
        var settings = self
        settings.bands = bands.prefix(Self.maximumBands).map(\.clamped)
        if case .manual(let level) = preamp { settings.preamp = .manual(level.limited(to: Preamp.range, fallback: 0)) }
        return settings
    }

    /// Whether these settings leave the sound alone.
    public var isFlat: Bool {
        bands.allSatisfy(\.isNeutral) && (preamp == .automatic || preamp == .manual(0))
    }
}

extension Double {
    func limited(to range: ClosedRange<Double>, fallback: Double) -> Double {
        isFinite ? Swift.min(Swift.max(self, range.lowerBound), range.upperBound) : fallback
    }
}
