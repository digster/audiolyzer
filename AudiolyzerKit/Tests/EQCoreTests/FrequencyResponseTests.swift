import Foundation
import Testing

@testable import EQCore

/// AutoEq's published files for the WH-1000XM5, used as reference data.
enum AutoEqReference {
    static func load(_ name: String, _ type: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: type, subdirectory: "Resources"))
        return try String(contentsOf: url, encoding: .utf8)
    }
    static func settings() throws -> EQSettings { try PresetText.parse(load("autoeq-wh-1000xm5", "txt")) }
    /// Frequency and the gain AutoEq calculated for its parametric filters.
    static func curve() throws -> [(frequency: Double, gain: Double)] {
        let rows = try load("autoeq-wh-1000xm5", "csv").split(whereSeparator: \.isNewline).map { $0.split(separator: ",") }
        let column = try #require(rows[0].firstIndex(of: "parametric_eq"))
        return try rows.dropFirst().map { (try #require(Double($0[0])), try #require(Double($0[column]))) }
    }
}

@Suite struct FrequencyResponseTests {
    @Test(arguments: [44_100.0, 48_000, 96_000])
    func matchesAutoEqForTheXM5(sampleRate: Double) throws {
        let response = FrequencyResponse(try AutoEqReference.settings(), sampleRate: sampleRate)
        let curve = try AutoEqReference.curve()
        #expect(curve.count > 500)
        func worst(upTo limit: Double) -> Double {
            curve.filter { $0.frequency <= limit }.map { abs(response.gain(at: $0.frequency) - $0.gain) }.max()!
        }
        // AutoEq works at 44.1 kHz, where filters bend slightly towards the top.
        // At 96 kHz they barely do, so the two really differ in the treble.
        #expect(worst(upTo: 1_000) < 0.1)
        #expect(worst(upTo: 20_000) < (sampleRate == 96_000 ? 0.5 : 0.1))
    }

    @Test func automaticPreampCancelsTheHighestPoint() throws {
        let response = FrequencyResponse(try AutoEqReference.settings(), sampleRate: 44_100)
        #expect(abs(response.peakGain - 6.25) < 0.01)
        #expect(response.preampGain == -response.peakGain)
    }

    @Test func automaticPreampNeverBoosts() {
        let cut = EQSettings(bands: [Band(frequency: 1_000, gain: -12)])
        #expect(FrequencyResponse(cut, sampleRate: 48_000).preampGain > -0.01)
        #expect(FrequencyResponse(cut, sampleRate: 48_000).preampGain <= 0)
    }

    @Test func findsVeryNarrowPeaks() {
        let narrow = EQSettings(bands: [Band(frequency: 3_333, gain: 18, q: 20)])
        #expect(abs(FrequencyResponse(narrow, sampleRate: 48_000).peakGain - 18) < 0.001)
    }

    @Test func countsShelfBoostBelowTheAudibleRange() {
        let shelf = EQSettings(bands: [Band(kind: .lowShelf, frequency: 30, gain: 10, q: 0.7)])
        #expect(FrequencyResponse(shelf, sampleRate: 48_000).preampGain < -9.8)
    }

    @Test func passFiltersCutByThreeDecibelsAtTheCorner() {
        for kind in [FilterKind.lowPass, .highPass] {
            let settings = EQSettings(bands: [Band(kind: kind, frequency: 1_000, q: 0.5.squareRoot())])
            #expect(abs(FrequencyResponse(settings, sampleRate: 48_000).gain(at: 1_000) + 3.01) < 0.01)
        }
    }

    @Test func disabledBandsAreIgnored() {
        let settings = EQSettings(bands: [Band(frequency: 1_000, gain: 12, isEnabled: false)])
        #expect(FrequencyResponse(settings, sampleRate: 48_000).sections.isEmpty)
        #expect(settings.isFlat)
    }

    @Test func bypassMatchesLoudnessWithoutBoosting() throws {
        let flat = FrequencyResponse(.flat, sampleRate: 44_100)
        #expect(abs(flat.matchedBypassGain) < 1e-9)
        // The XM5 curve lowers the overall level by several dB.
        let xm5 = FrequencyResponse(try AutoEqReference.settings(), sampleRate: 44_100)
        #expect((-6.25 ... -1).contains(xm5.matchedBypassGain))
        // An even change across all frequencies must be matched exactly.
        let quieter = EQSettings(bands: [], preamp: .manual(-4))
        #expect(abs(FrequencyResponse(quieter, sampleRate: 48_000).matchedBypassGain + 4) < 1e-9)
        let louder = EQSettings(bands: [], preamp: .manual(6))
        #expect(FrequencyResponse(louder, sampleRate: 48_000).matchedBypassGain == 0)
    }

    @Test func extremeBandsStayStable() {
        for kind in FilterKind.allCases {
            for frequency in [20.0, 1_000, 20_000] {
                for gain in [-24.0, 24] {
                    for q in [0.1, 20] {
                        let band = Band(kind: kind, frequency: frequency, gain: gain, q: q)
                        for rate in [32_000.0, 44_100, 192_000] {
                            let section = Biquad(band, sampleRate: rate)
                            // Both poles inside the unit circle.
                            #expect(abs(section.a2) < 1 && abs(section.a1) < 1 + section.a2, "\(band) at \(rate)")
                        }
                    }
                }
            }
        }
    }
}

@Suite struct EQSettingsTests {
    @Test func clampsWildValues() {
        let wild = EQSettings(
            bands: [Band(frequency: .nan, gain: .infinity, q: -5), Band(frequency: 1e9, gain: -99, q: 1e9)]
                + Array(repeating: Band(frequency: 100), count: 50),
            preamp: .manual(.nan)
        ).clamped
        #expect(wild.bands.count == EQSettings.maximumBands)
        #expect(wild.bands[0].frequency == 1_000 && wild.bands[0].gain == 0 && wild.bands[0].q == 0.1)
        #expect(wild.bands[1].frequency == 20_000 && wild.bands[1].gain == -24 && wild.bands[1].q == 20)
        #expect(wild.preamp == .manual(0))
    }

    @Test func flatIsFlat() {
        #expect(EQSettings.flat.isFlat)
        #expect(!EQSettings(bands: [Band(kind: .highPass, frequency: 20)]).isFlat)
        #expect(!EQSettings(bands: [], preamp: .manual(-3)).isFlat)
    }
}

@Suite struct PresetTextTests {
    @Test func readsAutoEqFiles() throws {
        let settings = try AutoEqReference.settings()
        #expect(settings.bands.count == 10)
        let first = settings.bands[0]
        #expect(first.kind == .lowShelf && first.frequency == 105 && first.gain == -3.2 && first.q == 0.7)
        #expect(settings.preamp == .automatic)
    }

    /// autoeq.app writes slightly different files than the AutoEq repository.
    @Test func readsFilesFromTheAutoEqWebsite() throws {
        let text = "Preamp: -6.25 dB\nFilter 1: ON LSC Fc 105.0 Hz Gain -3.2 dB Q 0.70\n"
            + "Filter 2: ON PK Fc 2448.3 Hz Gain 6.9 dB Q 2.46\nFilter 3: ON HSC Fc 10000.0 Hz Gain 4.9 dB Q 0.70\n"
        let bands = try PresetText.parse(text).bands
        #expect(bands.map(\.kind) == [.lowShelf, .peak, .highShelf])
        #expect(bands.map(\.frequency) == [105, 2_448.3, 10_000])
        #expect(bands.map(\.gain) == [-3.2, 6.9, 4.9])
    }

    @Test func survivesARoundTrip() throws {
        var original = try AutoEqReference.settings()
        original.bands[2].isEnabled = false
        original.bands.append(Band(kind: .highPass, frequency: 25, q: 0.71))
        let copy = try PresetText.parse(PresetText.format(original))
        #expect(copy.bands.map(\.kind) == original.bands.map(\.kind))
        #expect(copy.bands.map(\.frequency) == original.bands.map(\.frequency))
        #expect(copy.bands.map(\.gain) == original.bands.map(\.gain))
        #expect(copy.bands.map(\.isEnabled) == original.bands.map(\.isEnabled))
    }

    @Test func exportedPreampNeverFallsShort() throws {
        let line = try #require(PresetText.format(AutoEqReference.settings()).split(separator: "\n").first)
        #expect(line == "Preamp: -6.3 dB")
    }

    @Test func toleratesMessyFiles() throws {
        let text = "\u{FEFF}# comment\r\nPreamp: -3 dB\r\n\r\n  filter 1: on pk fc 100,5 Hz gain -2 dB q 1\r\n"
            + "Filter 2: ON None\r\nFilter: ON LS Fc 80 Hz Gain 4 dB\r\n"
        let settings = try PresetText.parse(text)
        #expect(settings.bands.count == 2)
        #expect(settings.bands[0].frequency == 100.5)
        #expect(abs(settings.bands[1].q - 0.7071) < 0.0001)
    }

    @Test func clampsOutOfRangeValues() throws {
        let band = try PresetText.parse("Filter 1: ON PK Fc 1 Hz Gain 900 dB Q 0").bands[0]
        #expect(band.frequency == 20 && band.gain == 24 && band.q == 0.1)
    }

    @Test(arguments: ["", "hello", "Preamp: -6 dB", "Filter 1: ON None"])
    func rejectsFilesWithoutFilters(text: String) {
        #expect(throws: PresetText.ParseError.noFilters) { try PresetText.parse(text) }
    }

    /// The website's graphic format is easy to download by mistake.
    @Test func wrongDownloadSaysWhichOneToPick() {
        #expect { try PresetText.parse("GraphicEQ: 20 -3.7; 21 -3.7; 22 -3.6") } throws: { error in
            error.localizedDescription.contains("EqualizerAPO ParametricEq")
        }
    }

    @Test(arguments: [
        "Filter 1: ON XX Fc 100 Hz", "Filter 1: ON PK Fc abc Hz Gain 1 dB", "Filter 1: ON PK Fc 100 Hz", "Filter 1:",
        "Filter 1: ON PK Fc nan Hz Gain 1 dB Q 1",
    ])
    func namesTheLineItCannotRead(text: String) {
        #expect(throws: PresetText.ParseError.unsupported(line: 2, text: text)) { try PresetText.parse("#\n" + text) }
    }

    @Test func rejectsTooManyFilters() {
        let text = (1...33).map { "Filter \($0): ON PK Fc 100 Hz Gain 1 dB Q 1" }.joined(separator: "\n")
        #expect(throws: PresetText.ParseError.tooManyFilters(33)) { try PresetText.parse(text) }
    }
}
