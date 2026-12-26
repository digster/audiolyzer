import AudioEngine
import Foundation
import Observation

/// Main-actor view of the engine: remembers the settings, mirrors the state.
@Observable
final class EngineModel {
    private(set) var snapshot = EngineSnapshot()

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Key.isEnabled)
            Task { [engine, isEnabled] in await engine.setEnabled(isEnabled) }
        }
    }
    var scope: TapScope {
        didSet {
            defaults.set(scope.rawValue, forKey: Key.scope)
            Task { [engine, scope] in await engine.setScope(scope) }
        }
    }

    private enum Key {
        static let isEnabled = "engineEnabled"
        static let scope = "tapScope"
    }
    private let defaults: UserDefaults
    private let engine: PassthroughEngine

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let scope = defaults.string(forKey: Key.scope).flatMap(TapScope.init) ?? .currentDevice
        let isEnabled = defaults.bool(forKey: Key.isEnabled)
        self.scope = scope
        self.isEnabled = isEnabled
        let engine = PassthroughEngine(hardware: CoreAudioHardware(), scope: scope)
        self.engine = engine

        Task { await engine.run() }
        Task { await engine.setEnabled(isEnabled) }
        Task { [weak self] in
            for await snapshot in engine.snapshots { self?.snapshot = snapshot }
        }
    }
}
