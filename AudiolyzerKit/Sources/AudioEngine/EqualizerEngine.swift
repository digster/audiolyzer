import Dispatch
import Foundation
import os

public enum EngineState: Equatable, Sendable {
    case off
    /// The output just changed; waiting for it to settle.
    case switching
    /// The tap is open but nothing is muted yet. `missingAudio` means another
    /// app seems to be playing while the tap hears nothing, which is what a
    /// missing recording permission looks like.
    case listening(missingAudio: Bool)
    case playing
    /// The headset is in its low-quality call mode, so sound is left alone.
    case callMode
    case failed(String)
}

public struct EngineSnapshot: Sendable {
    public var state: EngineState = .off
    public var device: OutputDevice?
    public var bufferFrames = 0
    public var overloads = 0
    public var meters = Meters()

    public init() {}
}

/// Decides when to capture, when to take over the sound and when to let go.
///
/// All Core Audio calls run on this actor's own queue, because some of them
/// block (starting a tap waits for the permission prompt). Time is passed in, so
/// tests can drive the engine without waiting.
public actor PassthroughEngine {
    public typealias Instant = ContinuousClock.Instant

    /// Below this rate a Bluetooth headset is in call mode.
    static let minimumSampleRate = 32_000.0
    /// Devices often send several change events in a row; act on the last one.
    static let settleTime = Duration.milliseconds(250)
    static let missingAudioDelay = Duration.seconds(3)
    /// How often to reopen a tap that hears nothing. A tap opened before the
    /// permission was granted may stay silent.
    static let reopenInterval = Duration.seconds(5)
    static let reportInterval = Duration.seconds(10)

    public nonisolated let snapshots: AsyncStream<EngineSnapshot>
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let queue = DispatchSerialQueue(label: "com.digster.audiolyzer.engine", qos: .userInitiated)
    private let log = Logger(subsystem: "com.digster.audiolyzer", category: "engine")
    private let continuation: AsyncStream<EngineSnapshot>.Continuation
    private let hardware: any AudioHardware
    private var scope: TapScope

    private(set) var snapshot = EngineSnapshot()
    private var session: (any TapSession)?
    private var isEnabled = false
    private var restartAt: Instant?
    private var sessionOpenedAt: Instant?
    private var silentSince: Instant?
    private var reportedAt: Instant?

    public init(hardware: any AudioHardware, scope: TapScope = .currentDevice) {
        self.hardware = hardware
        self.scope = scope
        (snapshots, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// Processes hardware events and polls the session until cancelled.
    public func run() async {
        let events = Task { [weak self, hardware] in
            for await event in hardware.events { await self?.handle(event, at: .now) }
        }
        defer { events.cancel() }
        while !Task.isCancelled {
            poll(at: .now)
            try? await Task.sleep(for: pollInterval)
        }
        close(fadeOut: true)
    }

    /// Checks often only while waiting for something to happen.
    private var pollInterval: Duration {
        switch snapshot.state {
        case .switching, .listening: .milliseconds(100)
        case .off, .playing, .callMode, .failed: .milliseconds(500)
        }
    }

    // MARK: Control

    public func setEnabled(_ enabled: Bool, at now: Instant = .now) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        restartAt = nil
        if enabled {
            open(at: now)
        } else {
            close(fadeOut: true)
            hardware.watch(nil)
            snapshot.device = nil
            transition(to: .off)
        }
    }

    public func setScope(_ newScope: TapScope, at now: Instant = .now) {
        guard newScope != scope else { return }
        scope = newScope
        if isEnabled { open(at: now) }
    }

    func handle(_ event: HardwareEvent, at now: Instant) {
        guard isEnabled else { return }
        log.info("Hardware event: \(String(describing: event), privacy: .public)")
        // Let go at once, so the new device plays normal sound in the meantime.
        close(fadeOut: false)
        restartAt = now + Self.settleTime
        transition(to: .switching)
    }

    func poll(at now: Instant) {
        if let restartAt, now >= restartAt {
            self.restartAt = nil
            open(at: now)
        }
        guard let session else { return }
        snapshot.meters = session.readMeters()
        snapshot.overloads = session.overloads

        if case .listening = snapshot.state { listen(to: session, at: now) }
        if snapshot.state == .playing { report(at: now) }
        publish()
    }

    // MARK: Lifecycle

    private func open(at now: Instant) {
        close(fadeOut: true)
        do {
            let device = try hardware.currentOutput()
            hardware.watch(device)
            snapshot.device = device
            guard device.sampleRate >= Self.minimumSampleRate else {
                transition(to: .callMode)
                return
            }
            // Published first: opening blocks while the permission prompt is up.
            if case .listening = snapshot.state {} else { transition(to: .listening(missingAudio: false)) }
            let session = try hardware.openSession(on: device, scope: scope)
            self.session = session
            sessionOpenedAt = now
            snapshot.bufferFrames = session.bufferFrames
        } catch {
            close(fadeOut: false)
            transition(to: .failed(String(describing: error)))
        }
    }

    private func close(fadeOut: Bool) {
        session?.close(fadeOut: fadeOut && snapshot.state == .playing)
        session = nil
        sessionOpenedAt = nil
        silentSince = nil
        reportedAt = nil
        snapshot.meters = Meters()
        snapshot.overloads = 0
        snapshot.bufferFrames = 0
    }

    /// Takes over only after real sound has come through the tap. A tap without
    /// permission delivers silence, and muting then would silence the Mac.
    private func listen(to session: any TapSession, at now: Instant) {
        if snapshot.meters.signalCycles > 0 {
            do {
                try session.beginPlayback()
                silentSince = nil
                transition(to: .playing)
            } catch {
                close(fadeOut: false)
                transition(to: .failed(String(describing: error)))
            }
            return
        }

        guard hardware.isAnotherAppPlaying() else {
            silentSince = nil
            transition(to: .listening(missingAudio: false))
            return
        }
        let since = silentSince ?? now
        silentSince = since
        guard now - since >= Self.missingAudioDelay else { return }
        transition(to: .listening(missingAudio: true))
        if let sessionOpenedAt, now - sessionOpenedAt >= Self.reopenInterval {
            open(at: now)
            silentSince = since // still the same silence
        }
    }

    /// Writes a health summary to the log every few seconds while playing.
    private func report(at now: Instant) {
        if let reportedAt, now - reportedAt < Self.reportInterval { return }
        reportedAt = now
        let meters = snapshot.meters
        let averageMicroseconds = meters.cycles > 0 ? meters.renderSecondsTotal / Double(meters.cycles) * 1e6 : 0
        log.notice("""
            Health: cycles \(meters.cycles), signal \(meters.signalCycles), skips \(meters.discontinuities), \
            gaps \(meters.shortGaps), overloads \(self.snapshot.overloads), \
            delay \(meters.addedDelaySeconds * 1_000, format: .fixed(precision: 1)) ms, \
            render \(averageMicroseconds, format: .fixed(precision: 1)) us average, \
            \(meters.renderSecondsPeak * 1e6, format: .fixed(precision: 1)) us peak
            """)
    }

    private func transition(to state: EngineState) {
        guard snapshot.state != state else { return }
        snapshot.state = state
        log.notice("State: \(String(describing: state), privacy: .public)")
        publish()
    }

    private func publish() { continuation.yield(snapshot) }
}
