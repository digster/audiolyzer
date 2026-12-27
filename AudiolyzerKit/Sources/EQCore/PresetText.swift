import Foundation

/// Reads and writes the Equalizer APO text format, which AutoEq also uses:
///
///     Preamp: -6.2 dB
///     Filter 1: ON PK Fc 2448 Hz Gain 6.9 dB Q 2.46
public enum PresetText {
    /// What to do on AutoEq's website to get a file in this format. The site lists
    /// it under the name of a Windows app, next to one that doesn't work here.
    public static let downloadHint = "On autoeq.app, choose “EqualizerAPO ParametricEq”."

    public enum ParseError: Error, Equatable, LocalizedError {
        case noFilters
        case tooManyFilters(Int)
        case unsupported(line: Int, text: String)

        public var errorDescription: String? {
            switch self {
            case .noFilters: "This file has no EQ filters in it. \(downloadHint)"
            case .tooManyFilters(let count):
                "This file has \(count) filters. Audiolyzer supports up to \(EQSettings.maximumBands)."
            case .unsupported(let line, let text): "Line \(line) isn't supported: \(text)"
            }
        }
    }

    /// The preamp in the file is ignored on purpose. Published values are rounded
    /// and can fall slightly short of the real peak, so it is calculated instead.
    public static func parse(_ text: String) throws -> EQSettings {
        var bands: [Band] = []
        for (index, rawLine) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.lowercased().hasPrefix("filter") else { continue } // comments, preamp, channel lines
            guard let band = try band(from: line, number: index + 1) else { continue }
            bands.append(band.clamped)
        }
        guard !bands.isEmpty else { throw ParseError.noFilters }
        guard bands.count <= EQSettings.maximumBands else { throw ParseError.tooManyFilters(bands.count) }
        return EQSettings(bands: bands)
    }

    public static func format(_ settings: EQSettings) -> String {
        let settings = settings.clamped
        let preamp = FrequencyResponse(settings, sampleRate: 48_000).preampGain
        // Rounded down, so that rounding can never cause clipping.
        var lines = ["Preamp: \(number((preamp * 10).rounded(.down) / 10, digits: 1)) dB"]
        for (index, band) in settings.bands.enumerated() {
            let gain = band.kind.usesGain ? " Gain \(number(band.gain, digits: 1)) dB" : ""
            lines.append(
                "Filter \(index + 1): \(band.isEnabled ? "ON" : "OFF") \(band.kind.code) "
                    + "Fc \(number(band.frequency, digits: 1)) Hz\(gain) Q \(number(band.q, digits: 2))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Parsing one line

    /// Returns nil for a filter that does nothing, such as "Filter 9: ON None".
    private static func band(from line: String, number: Int) throws -> Band? {
        let words = (line.split(separator: ":", maxSplits: 1).last ?? "").split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard words.count >= 2 else { throw ParseError.unsupported(line: number, text: line) }
        let code = words[1].uppercased()
        if code == "NONE" { return nil }

        func value(after label: String) -> Double? {
            guard let index = words.firstIndex(where: { $0.caseInsensitiveCompare(label) == .orderedSame }),
                words.indices.contains(index + 1)
            else { return nil }
            return Double(words[index + 1].replacingOccurrences(of: ",", with: ".")).flatMap { $0.isFinite ? $0 : nil }
        }
        guard let kind = FilterKind(code: code), let frequency = value(after: "Fc"),
            let gain = kind.usesGain ? value(after: "Gain") : 0
        else { throw ParseError.unsupported(line: number, text: line) }
        // Equalizer APO's shorthand types leave Q out and mean 0.707.
        let q = value(after: "Q") ?? 0.5.squareRoot()
        return Band(
            kind: kind, frequency: frequency, gain: gain, q: q, isEnabled: words[0].uppercased() == "ON")
    }

    /// Always uses a decimal point, whatever the Mac's region.
    private static func number(_ value: Double, digits: Int) -> String {
        String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

extension FilterKind {
    fileprivate init?(code: String) {
        switch code {
        case "PK", "PEQ", "MODAL": self = .peak
        case "LS", "LSC", "LSQ": self = .lowShelf
        case "HS", "HSC", "HSQ": self = .highShelf
        case "LP", "LPQ": self = .lowPass
        case "HP", "HPQ": self = .highPass
        default: return nil
        }
    }
    fileprivate var code: String {
        switch self {
        case .peak: "PK"
        case .lowShelf: "LSC"
        case .highShelf: "HSC"
        case .lowPass: "LPQ"
        case .highPass: "HPQ"
        }
    }
}
