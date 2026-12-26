// Draws every screen to PNG files, in light and dark, without opening a window
// or touching the audio system.
//
//   swift run render-ui <folder>
//   swift run render-ui --icon <path to AppIcon.appiconset>
import AppKit
import EQCore
import Foundation
import SwiftUI

@testable import AudioEngine
@testable import AudiolyzerUI

/// Never opens anything. Screens are put into a state directly instead.
private nonisolated struct NoHardware: AudioHardware {
    let events = AsyncStream<HardwareEvent> { _ in }
    func currentOutput() throws -> OutputDevice { throw CancellationError() }
    func watch(_ device: OutputDevice?) {}
    func openSession(on device: OutputDevice, options: CaptureOptions) throws -> any TapSession { throw CancellationError() }
    func isAnyAppPlaying(on device: OutputDevice?, excluding excludedApps: Set<String>) -> Bool { false }
}

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--icon" {
    try AppIcon.write(to: URL(filePath: CommandLine.arguments[2], directoryHint: .isDirectory))
    exit(0)
}

private let output = URL(filePath: CommandLine.arguments.dropFirst().first ?? "screens", directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
NSApplication.shared.setActivationPolicy(.prohibited)

/// A model in a given state, backed by throwaway storage.
private func model(_ state: EngineState, device name: String = "WH-1000XM5", configure: (EqualizerModel) -> Void = { _ in }) -> EqualizerModel {
    let id = UUID().uuidString
    let defaults = UserDefaults(suiteName: "render-ui-\(id)")!
    defer { defaults.removePersistentDomain(forName: "render-ui-\(id)") }
    defaults.set(true, forKey: "hasSeenWelcome")
    defaults.set(state != .off, forKey: "engineEnabled")
    let model = EqualizerModel(
        hardware: NoHardware(), file: LibraryFile(url: .temporaryDirectory.appending(path: "render-ui-\(id).json")), defaults: defaults)
    var snapshot = EngineSnapshot()
    snapshot.state = state
    snapshot.device = OutputDevice(id: 1, uid: "demo", name: name, sampleRate: 44_100)
    model.receive(snapshot)
    configure(model)
    return model
}

private func editor(_ mode: EqualizerView.Mode) -> UserDefaults {
    let defaults = UserDefaults(suiteName: "render-ui-\(mode.rawValue)")!
    defaults.set(mode.rawValue, forKey: "editorMode")
    return defaults
}

private func draw(_ name: String, size: CGSize? = nil, _ content: some View) throws {
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        let view = NSHostingView(rootView: AnyView(content.background(Color(nsColor: .windowBackgroundColor))))
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = view
        window.setContentSize(size ?? view.fittingSize)
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: .now + 0.3) // lets SwiftUI finish its first updates
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
        view.cacheDisplay(in: view.bounds, to: image)
        let file = output.appending(path: "\(name)-\(appearance == .aqua ? "light" : "dark").png")
        try image.representation(using: .png, properties: [:])?.write(to: file)
    }
}

/// Something that looks like music: noise with less energy higher up, plus notes.
private func musicSpectrum() -> SpectrumAnalyzer {
    var generator = SystemRandomNumberGenerator()
    var low: Float = 0
    let samples = (0..<SpectrumAnalyzer.sampleCount).map { index -> Float in
        low = low * 0.96 + Float.random(in: -0.05...0.05, using: &generator)
        let time = Double(index) / 44_100
        return low + Float([82.0, 247, 494, 1_480, 3_100].reduce(0) { $0 + 0.12 * sin(2 * .pi * $1 * time) / ($1 / 200 + 1) })
    }
    var analyzer = SpectrumAnalyzer()
    analyzer.update(with: samples, sampleRate: 44_100)
    return analyzer
}

private let mainSize = CGSize(width: 860, height: 680)
private let icons = AppIconSettings(defaults: UserDefaults(suiteName: "render-ui-icons")!) { _ in }

try draw("main-simple", size: mainSize, EqualizerView(model: model(.playing), defaults: editor(.simple), spectrum: musicSpectrum()))
try draw("main-advanced", size: mainSize, EqualizerView(model: model(.playing) { $0.settings.bands[1].gain = 9 }, defaults: editor(.advanced)))
try draw("main-flat", size: mainSize, EqualizerView(model: model(.idle, device: "MacBook Pro Speakers"), defaults: editor(.simple)))
try draw("main-no-permission", size: mainSize, EqualizerView(model: model(.listening(missingAudio: true)), defaults: editor(.simple)))
try draw("main-smallest", size: CGSize(width: 720, height: 600), EqualizerView(model: model(.failed("Creating the tap failed ('nope')")), defaults: editor(.advanced)))
try draw("menu-bar", MenuBarPanel(model: model(.playing), openMainWindow: {}, openSettings: {}))
try draw("menu-bar-off", MenuBarPanel(model: model(.off), openMainWindow: {}, openSettings: {}))
try draw("welcome", WelcomeView(model: model(.off)))
try draw("settings-general", GeneralSettings(icons: icons).frame(width: 480))
try draw("settings-audio", AudioSettings(model: model(.playing)).frame(width: 480))
try draw("settings-apps", AppsSettings(model: model(.playing) { $0.options.excludedApps = ["com.apple.FaceTime", "com.apple.garageband10"] }).frame(width: 480))
print("Drew \(try FileManager.default.contentsOfDirectory(atPath: output.path()).count) images into \(output.path())")
