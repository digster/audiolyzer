import AudioEngine
import EQCore
import Foundation
import Testing

@testable import AudiolyzerUI

private nonisolated struct NoHardware: AudioHardware {
    let events = AsyncStream<HardwareEvent> { _ in }
    func currentOutput() throws -> OutputDevice { throw CancellationError() }
    func watch(_ device: OutputDevice?) {}
    func openSession(on device: OutputDevice, options: CaptureOptions) throws -> any TapSession { throw CancellationError() }
    func isAnyAppPlaying(on device: OutputDevice?, excluding excludedApps: Set<String>) -> Bool { false }
}

@Suite final class EqualizerModelTests { // a class, so that it can clean up after itself
    private let folder = URL.temporaryDirectory.appending(path: "audiolyzer-model-\(UUID().uuidString)")
    private let defaults = MemoryDefaults()

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    private func model(connect device: String? = "WH-1000XM5") -> EqualizerModel {
        let model = EqualizerModel(
            hardware: NoHardware(), file: LibraryFile(url: folder.appending(path: "library.json")),
            defaults: defaults)
        if let device { connect(device, to: model) }
        return model
    }
    private func connect(_ name: String, to model: EqualizerModel) {
        var snapshot = EngineSnapshot()
        snapshot.device = OutputDevice(id: 1, uid: name, name: name, sampleRate: 44_100)
        model.receive(snapshot)
    }
    private func write(_ text: String, as name: String) throws -> URL {
        let url = folder.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func eachDeviceBringsItsOwnSound() {
        let model = model()
        #expect(model.preset?.name == "Sony WH-1000XM5")
        #expect(abs(model.response.peakGain - 6.25) < 0.01)
        connect("Speakers", to: model)
        #expect(model.preset == nil && model.settings.isFlat && model.response.peakGain < 0.001)
        model.settings.bands[0].gain = 5
        connect("WH-1000XM5", to: model)
        #expect(!model.hasUnsavedChanges)
        connect("Speakers", to: model)
        #expect(model.settings.bands[0].gain == 5)
    }

    @Test func editsSurviveARestart() {
        let first = model()
        first.settings.bands[0].gain = -9
        first.isEnabled = true
        first.options.bufferFrames = 256
        first.options.excludedApps = ["us.zoom.xos"]
        first.saveNow()
        let second = model()
        #expect(second.settings.bands[0].gain == -9 && second.hasUnsavedChanges)
        #expect(second.isEnabled && second.options.bufferFrames == 256 && second.options.excludedApps == ["us.zoom.xos"])
        #expect(!second.isBypassed)
    }

    @Test func savingRevertingAndRemoving() {
        let model = model()
        model.settings.bands[0].gain = 1
        model.revert()
        #expect(!model.hasUnsavedChanges && model.settings.bands[0].gain == -3.2)
        model.settings.bands[0].gain = 2
        model.savePreset(as: "Mine")
        #expect(model.preset?.name == "Mine" && !model.hasUnsavedChanges)
        model.settings.bands[0].gain = 3
        model.savePreset()
        #expect(model.preset?.settings.bands[0].gain == 3)
        model.removePreset(model.preset!.id)
        #expect(model.preset == nil && model.settings.isFlat)
    }

    @Test func importsGoodFilesAndReportsBadOnes() throws {
        let model = model()
        let good = try write("Filter 1: ON PK Fc 500 Hz Gain -4 dB Q 1", as: "Sennheiser HD 600 ParametricEQ.txt")
        let bad = try write("nothing here", as: "notes.txt")
        model.importPresets(from: [good, bad, folder.appending(path: "missing.txt")])
        #expect(model.preset?.name == "Sennheiser HD 600")
        #expect(model.settings.bands.count == 1)
        #expect(model.notice?.contains("notes.txt") == true && model.notice?.contains("missing.txt") == true)
    }

    @Test(arguments: [
        ("Sony WH-1000XM5 ParametricEQ.txt", "Sony WH-1000XM5"), ("Sony WH-1000XM5 ParametricEq.txt", "Sony WH-1000XM5"), ("My EQ.txt", "My EQ"), ("a FixedBandEQ.txt", "a"),
        ("bass_parametric_eq.txt", "bass"),
    ])
    func namesPresetsAfterTheirFile(file: String, name: String) {
        #expect(EqualizerModel.presetName(for: URL(filePath: "/tmp/\(file)")) == name)
    }

    @Test func editingWorksWithoutAnyDevice() {
        let model = model(connect: nil)
        model.settings.bands[0].gain = 4
        #expect(model.settings.bands[0].gain == 4)
    }

    @Test func ignoresNonsenseBufferSizes() {
        defaults.set(7, forKey: "bufferFrames")
        #expect(model().options.bufferFrames == 512)
    }

    @Test func saysWhenPresetsCouldNotBeRead() throws {
        _ = try write("broken", as: "library.json")
        #expect(model().notice != nil)
    }
}

@Suite struct DisplayTests {
    @Test func positionsRoundTrip() {
        let scale = CurveScale(size: CGSize(width: 800, height: 300), range: 12)
        for frequency in [20.0, 440, 20_000] { #expect(abs(scale.frequency(scale.x(frequency)) - frequency) < 0.001 * frequency) }
        for gain in [-12.0, 0, 7.5] { #expect(abs(scale.gain(scale.y(gain)) - gain) < 1e-9) }
        #expect(scale.gain(-500) == 12 && scale.frequency(9_999) == 20_000) // dragged outside
    }

    @Test func gainTextNeverShowsMinusZero() {
        #expect(!Format.gain(-0.04).contains("-"))
        #expect(Format.shortFrequency(2_448) == "2.4k" && Format.shortFrequency(63) == "63")
    }

    @Test(arguments: [100.0, 1_000, 8_000])
    func spectrumPeaksAtTheTone(frequency: Double) throws {
        var analyzer = SpectrumAnalyzer()
        let tone = (0..<SpectrumAnalyzer.sampleCount).map { Float(sin(2 * .pi * frequency * Double($0) / 44_100)) }
        analyzer.update(with: tone, sampleRate: 44_100)
        let peak = try #require(analyzer.levels.indices.max { analyzer.levels[$0] < analyzer.levels[$1] })
        let points = FrequencyResponse.frequencies(count: SpectrumAnalyzer.pointCount, from: 20, to: 20_000)
        #expect(abs(log2(points[peak] / frequency)) < 0.15)
        #expect(analyzer.levels[peak] > 0.85)
    }

    @Test func spectrumFadesToSilence() {
        var analyzer = SpectrumAnalyzer()
        analyzer.update(with: [Float](repeating: 0, count: SpectrumAnalyzer.sampleCount), sampleRate: 44_100)
        #expect(analyzer.isSilent)
        analyzer.update(with: (0..<SpectrumAnalyzer.sampleCount).map { sin(Float($0) / 10) }, sampleRate: 44_100)
        #expect(!analyzer.isSilent)
        for _ in 0..<60 { analyzer.fade() }
        #expect(analyzer.isSilent)
    }
}
