import AppKit
import CoreAudio
import Foundation
import Synchronization

/// The real implementation, backed by Core Audio's hardware layer (HAL).
public final class CoreAudioHardware: AudioHardware {
    public let events: AsyncStream<HardwareEvent>

    private struct Listeners {
        var system: [PropertyListener] = []
        var device: [PropertyListener] = []
    }

    private let continuation: AsyncStream<HardwareEvent>.Continuation
    private let queue = DispatchQueue(label: "com.digster.audiolyzer.hal-events")
    private let listeners = Mutex(Listeners())
    private let sleepObservers: SleepObservers

    public init() {
        let (events, continuation) = AsyncStream.makeStream(of: HardwareEvent.self)
        self.events = events
        self.continuation = continuation
        sleepObservers = SleepObservers { continuation.yield($0) }

        // Our audio callback would otherwise keep the Mac from going to sleep.
        // Apps that play something still do that themselves.
        try? HALObject.system.set(kAudioHardwarePropertySleepingIsAllowed, to: UInt32(1))
        listenToSystem()
    }

    deinit { continuation.finish() }

    /// Registered again when the audio service restarts, since that drops them.
    private func listenToSystem() {
        let selectors: [(AudioObjectPropertySelector, HardwareEvent)] = [
            (kAudioHardwarePropertyDefaultOutputDevice, .defaultOutputChanged),
            (kAudioHardwarePropertyProcessObjectList, .processesChanged),
        ]
        var system = selectors.compactMap { selector, event in
            PropertyListener(.system, selector, queue: queue) { [continuation] in continuation.yield(event) }
        }
        let restart = PropertyListener(.system, kAudioHardwarePropertyServiceRestarted, queue: queue) { [weak self] in
            self?.listenToSystem()
            self?.continuation.yield(.serviceRestarted)
        }
        if let restart { system.append(restart) }
        // Swapped out here but released on the queue: a listener must not be
        // removed from inside its own callback.
        let old = listeners.withLock { listeners in
            defer { listeners.system = system }
            return listeners.system
        }
        queue.async { withExtendedLifetime(old) {} }
    }

    public func currentOutput() throws -> OutputDevice {
        let id = try HALObject.system.value(kAudioHardwarePropertyDefaultOutputDevice, initial: AudioObjectID(0))
        guard id != kAudioObjectUnknown else {
            throw HALError(operation: "Finding an output device", status: kAudioHardwareBadDeviceError)
        }
        let device = HALObject(id: id)
        return OutputDevice(
            id: id,
            uid: try device.string(kAudioDevicePropertyDeviceUID),
            name: try device.string(kAudioObjectPropertyName),
            sampleRate: try device.value(kAudioDevicePropertyNominalSampleRate, initial: 0.0))
    }

    public func watch(_ device: OutputDevice?) {
        let selectors: [(AudioObjectPropertySelector, HardwareEvent)] = [
            (kAudioDevicePropertyNominalSampleRate, .sampleRateChanged),
            (kAudioDevicePropertyDeviceIsAlive, .deviceDisappeared),
            (kAudioDevicePropertyDeviceIsRunningSomewhere, .deviceActivityChanged),
        ]
        let new = device.map { device in
            selectors.compactMap { selector, event in
                PropertyListener(HALObject(id: device.id), selector, queue: queue) { [continuation] in
                    continuation.yield(event)
                }
            }
        }
        listeners.withLock { $0.device = new ?? [] }
    }

    public func openSession(on device: OutputDevice, options: CaptureOptions) throws -> any TapSession {
        try CoreAudioTapSession(device: device, options: options)
    }

    public func isAnyAppPlaying(on device: OutputDevice?, excluding excludedApps: Set<String>) -> Bool {
        let ownPID = getpid()
        return Self.processes().contains { process in
            guard (try? process.value(kAudioProcessPropertyIsRunningOutput, initial: UInt32(0))) ?? 0 != 0,
                (try? process.value(kAudioProcessPropertyPID, initial: pid_t(0))) ?? ownPID != ownPID
            else { return false }
            if let device {
                let devices = (try? process.objects(kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput)) ?? []
                guard devices.contains(HALObject(id: device.id)) else { return false }
            }
            guard !excludedApps.isEmpty, let bundleID = try? process.string(kAudioProcessPropertyBundleID) else { return true }
            return !AppMatcher.matches(bundleID, excludedApps)
        }
    }

    // MARK: Processes

    private static func processes() -> [HALObject] {
        (try? HALObject.system.objects(kAudioHardwarePropertyProcessObjectList)) ?? []
    }

    /// The audio processes that belong to these apps, helpers included.
    static func processes(of apps: Set<String>) -> [AudioObjectID] {
        guard !apps.isEmpty else { return [] }
        return processes().filter { process in
            (try? process.string(kAudioProcessPropertyBundleID)).map { AppMatcher.matches($0, apps) } ?? false
        }.map(\.id)
    }
}

/// Forwards the Mac's sleep and wake notifications.
private final class SleepObservers: @unchecked Sendable { // immutable after init
    private let tokens: [any NSObjectProtocol]

    init(onChange: @escaping @Sendable (HardwareEvent) -> Void) {
        let center = NSWorkspace.shared.notificationCenter
        tokens = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { _ in
                onChange(.willSleep)
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in
                onChange(.didWake)
            },
        ]
    }

    deinit { tokens.forEach(NSWorkspace.shared.notificationCenter.removeObserver) }
}
