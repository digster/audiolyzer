import AppKit
import AudioEngine
import EQCore
import Observation
import Synchronization
import os

/// Lets the engine look up a device's sound from its own thread.
private nonisolated final class SharedLibrary: Sendable {
    private let library: Mutex<PresetLibrary>
    init(_ library: PresetLibrary) { self.library = Mutex(library) }
    func set(_ new: PresetLibrary) { library.withLock { $0 = new } }
    func settings(for device: OutputDevice) -> EQSettings {
        library.withLock { $0.profile(uid: device.uid, name: device.name).settings }
    }
}

public struct Measurements: Equatable {
    public var addedDelay = 0.0 // seconds
    public var bufferFrames = 0
    public var skips = 0
    public var lateCallbacks = 0
}

/// Everything the interface shows and changes. Owns the engine and the presets.
@Observable
public final class EqualizerModel {
    // Separate properties, so a view only redraws for the parts it reads.
    public private(set) var state = EngineState.off
    public private(set) var device: OutputDevice?
    public private(set) var measurements = Measurements()
    /// The limiter turned the sound down within the last second.
    public private(set) var isLimiting = false
    public private(set) var library: PresetLibrary
    public private(set) var response: FrequencyResponse
    /// Something the user should know, shown once as an alert.
    public var notice: String?

    public var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Key.isEnabled)
            Task { [engine, isEnabled] in await engine.setEnabled(isEnabled) }
        }
    }
    /// Plays the sound without the EQ for comparison. Not remembered on purpose:
    /// after a restart it would look as if the EQ were broken.
    public var isBypassed = false {
        didSet {
            guard isBypassed != oldValue else { return }
            Task { [engine, isBypassed] in await engine.setBypassed(isBypassed) }
        }
    }
    public var options: CaptureOptions {
        didSet {
            guard options != oldValue else { return }
            defaults.set(options.scope.rawValue, forKey: Key.scope)
            defaults.set(options.bufferFrames, forKey: Key.bufferFrames)
            defaults.set(options.excludedApps.sorted(), forKey: Key.excludedApps)
            Task { [engine, options] in await engine.setOptions(options) }
        }
    }
    public var hasSeenWelcome: Bool {
        didSet { defaults.set(hasSeenWelcome, forKey: Key.hasSeenWelcome) }
    }

    private enum Key {
        static let isEnabled = "engineEnabled"
        static let scope = "tapScope"
        static let bufferFrames = "bufferFrames"
        static let excludedApps = "excludedApps"
        static let hasSeenWelcome = "hasSeenWelcome"
    }

    private let log = Logger(subsystem: "com.digster.audiolyzer", category: "model")
    private let defaults: UserDefaults
    private let file: LibraryFile
    private let shared: SharedLibrary
    private let engine: EqualizerEngine
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var measuredAt = ContinuousClock.now
    @ObservationIgnored private var lastLimitedCycles: UInt64 = 0

    public init(hardware: any AudioHardware, file: LibraryFile = .standard, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.file = file
        let loaded = file.load()
        library = loaded.library
        response = FrequencyResponse(.flat, sampleRate: 48_000)
        let isEnabled = defaults.bool(forKey: Key.isEnabled)
        self.isEnabled = isEnabled
        // Someone who already turned it on doesn't need an introduction.
        hasSeenWelcome = isEnabled || defaults.bool(forKey: Key.hasSeenWelcome)

        let bufferFrames = defaults.integer(forKey: Key.bufferFrames)
        let options = CaptureOptions(
            scope: defaults.string(forKey: Key.scope).flatMap(TapScope.init) ?? .currentDevice,
            bufferFrames: CaptureOptions.bufferSizes.contains(bufferFrames) ? bufferFrames : 512,
            excludedApps: Set(defaults.stringArray(forKey: Key.excludedApps) ?? []))
        self.options = options

        let shared = SharedLibrary(loaded.library)
        self.shared = shared
        engine = EqualizerEngine(hardware: hardware, options: options) { shared.settings(for: $0) }
        if let setAside = loaded.setAside {
            notice = "Your presets couldn't be read, so Audiolyzer started with fresh ones. The old file is still there: \(setAside.path(percentEncoded: false))"
        }
    }

    /// Runs until cancelled. Call once, from the app.
    public func run() async {
        await withTaskGroup { group in
            group.addTask { [engine] in await engine.run() }
            group.addTask { [engine, isEnabled] in await engine.setEnabled(isEnabled) }
            for await snapshot in engine.snapshots { receive(snapshot) }
        }
    }

    // MARK: Current sound

    /// The current device's sound, or flat while no device is known.
    public var profile: DeviceProfile {
        library.profile(uid: device?.uid ?? "", name: device?.name ?? "")
    }
    public var settings: EQSettings {
        get { profile.settings }
        set { change { $0.edit(newValue, uid: $1.uid, name: $1.name) } }
    }
    public var preset: Preset? { library.preset(profile.presetID) }
    public var hasUnsavedChanges: Bool { library.hasUnsavedChanges(profile) }

    public func select(_ presetID: UUID?) { change { $0.select(presetID, uid: $1.uid, name: $1.name) } }
    public func revert() { select(profile.presetID) }

    // MARK: Presets

    /// Writes the edits back to the current preset.
    public func savePreset() {
        guard let preset else { return }
        let settings = settings
        change { library, _ in library.update(preset.id, settings: settings) }
    }

    public func savePreset(as name: String) {
        let settings = settings
        change { library, device in
            let id = library.add(name: name, settings: settings)
            library.select(id, uid: device.uid, name: device.name)
        }
    }

    public func renamePreset(_ id: UUID, to name: String) { change { library, _ in library.rename(id, to: name) } }
    public func removePreset(_ id: UUID) { change { library, _ in library.remove(id) } }

    /// Adds presets from AutoEq or Equalizer APO files and selects the last one.
    public func importPresets(from urls: [URL]) {
        var problems: [String] = []
        for url in urls {
            // Files picked in an open panel may need explicit access.
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                let settings = try PresetText.parse(Self.readText(url))
                change { library, device in
                    let id = library.add(name: Self.presetName(for: url), settings: settings)
                    library.select(id, uid: device.uid, name: device.name)
                }
            } catch {
                problems.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if !problems.isEmpty { notice = problems.joined(separator: "\n") }
    }

    /// "Sony WH-1000XM5 ParametricEQ.txt" becomes "Sony WH-1000XM5".
    static func presetName(for url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
            .replacing(/[ _-]*(Parametric|Fixed ?Band)[ _]?EQ$/.ignoresCase(), with: "")
    }

    /// Refuses files far too large to be a preset, instead of reading them.
    private static func readText(_ url: URL) throws -> String {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size < 1_000_000 else { throw CocoaError(.fileReadTooLarge) }
        return String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }

    // MARK: Changes

    private func change(_ body: (inout PresetLibrary, OutputDevice) -> Void) {
        let device = device ?? OutputDevice(id: 0, uid: "", name: "", sampleRate: 48_000)
        body(&library, device)
        shared.set(library)
        updateResponse()
        Task { [engine] in await engine.settingsChanged() }
        // Dragging a slider changes the library many times a second.
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { self?.saveNow() }
        }
    }

    /// Writes unsaved changes at once. Call before quitting.
    public func saveNow() {
        guard pendingSave != nil else { return }
        pendingSave = nil
        do {
            try file.save(library)
        } catch {
            log.error("Saving presets failed: \(error)")
            notice = "Your presets couldn't be saved. \(error.localizedDescription)"
        }
    }

    private func updateResponse() {
        response = FrequencyResponse(settings, sampleRate: device?.sampleRate ?? 48_000)
    }

    // MARK: Engine updates

    /// Recent output for the spectrum, or nil when nothing plays.
    func recentOutput(count: Int) async -> (samples: [Float], sampleRate: Double)? {
        await engine.recentOutput(count: count)
    }

    /// Whether any window can be seen. `onAppear` is not enough: it also fires for
    /// windows that are hidden, minimized or covered. The menu bar icon has a
    /// window of its own, which never becomes key.
    static var isAnyWindowVisible: Bool {
        NSApp?.windows.contains { $0.canBecomeKey && $0.occlusionState.contains(.visible) } ?? false
    }

    /// Passes on changes at once. Measurements only once a second, and only while
    /// visible, because redrawing costs far more than processing the audio.
    func receive(_ snapshot: EngineSnapshot) {
        if snapshot.state != state { state = snapshot.state }
        if snapshot.device != device {
            device = snapshot.device
            updateResponse()
        }
        let now = ContinuousClock.now
        guard now - measuredAt >= .seconds(1), Self.isAnyWindowVisible else { return }
        measuredAt = now
        let limitedCycles = snapshot.meters.limitedCycles
        let limiting = limitedCycles > lastLimitedCycles
        if limiting != isLimiting { isLimiting = limiting }
        lastLimitedCycles = limitedCycles
        let new = Measurements(
            addedDelay: snapshot.meters.addedDelaySeconds, bufferFrames: snapshot.bufferFrames,
            skips: Int(snapshot.meters.discontinuities), lateCallbacks: snapshot.overloads)
        if new != measurements { measurements = new }
    }
}
