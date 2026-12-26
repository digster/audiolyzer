import AppKit
import AudioEngine
import Observation

/// Main-actor view of the engine: remembers the settings, mirrors the state.
@Observable
final class EngineModel {
    private(set) var snapshot = EngineSnapshot()

    @ObservationIgnored private var updatedAt = ContinuousClock.now

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Key.isEnabled)
            Task { [engine, isEnabled] in await engine.setEnabled(isEnabled) }
        }
    }
    var scope: TapScope {
        didSet {
            defaults.set(scope.rawValue, forKey: Key.scope)
            Task { [engine, scope] in await engine.setOptions(CaptureOptions(scope: scope)) }
        }
    }

    private enum Key {
        static let isEnabled = "engineEnabled"
        static let scope = "tapScope"
    }
    private let defaults: UserDefaults
    private let engine: EqualizerEngine

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let scope = defaults.string(forKey: Key.scope).flatMap(TapScope.init) ?? .currentDevice
        let isEnabled = defaults.bool(forKey: Key.isEnabled)
        self.scope = scope
        self.isEnabled = isEnabled
        let engine = EqualizerEngine(hardware: CoreAudioHardware(), options: CaptureOptions(scope: scope))
        self.engine = engine

        Task { await engine.run() }
        Task { await engine.setEnabled(isEnabled) }
        Task { [weak self] in
            for await snapshot in engine.snapshots { self?.receive(snapshot) }
        }
    }

    /// Whether a panel can be seen. `onAppear` is not enough: it also fires for
    /// windows that are hidden, minimized or covered. The menu bar icon has a
    /// window of its own, which never becomes key.
    private var isPanelVisible: Bool {
        NSApp.windows.contains { $0.canBecomeKey && $0.occlusionState.contains(.visible) }
    }

    /// Shows state changes at once. Redrawing the measurements costs far more than
    /// processing the audio, so they update once a second, and only if visible.
    private func receive(_ new: EngineSnapshot) {
        let now = ContinuousClock.now
        let hasChangedState = new.state != snapshot.state || new.device != snapshot.device
        guard hasChangedState || (now - updatedAt >= .seconds(1) && isPanelVisible) else { return }
        updatedAt = now
        snapshot = new
    }
}
