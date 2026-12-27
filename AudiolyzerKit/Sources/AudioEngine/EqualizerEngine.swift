import Dispatch
import EQCore
import Foundation
import os

public enum EngineState: Equatable, Sendable {
    case off
    /// Something changed; waiting for it to settle or trying again.
    case switching
    /// Nothing is playing. The tap is closed, so the Mac and headset can sleep.
    case idle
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

/// Runs an actor on its own dispatch queue.
///
/// `DispatchSerialQueue` can do this by itself, but it hands work over in a way
/// Thread Sanitizer cannot follow, which then reports races that don't exist.
private final class QueueExecutor: SerialExecutor {
    private let queue: DispatchQueue
    init(label: String) { queue = DispatchQueue(label: label, qos: .userInitiated) }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedSerialExecutor()) }
    }
}

/// Decides when to capture, when to take over the sound and when to let go.
/// Every start, stop and rebuild goes through here.
///
/// All Core Audio calls run on this actor's own queue, because some of them
/// block (starting a tap waits for the permission prompt). Time is passed in, so
/// tests can drive the engine without waiting.
public actor EqualizerEngine {
    public typealias Instant = ContinuousClock.Instant
    /// Looks up the sound for a device. Called on every open and change.
    public typealias SettingsProvider = @Sendable (OutputDevice) -> EQSettings

    /// Below this rate a Bluetooth headset is in call mode.
    static let minimumSampleRate = 32_000.0
    /// Devices often send several change events in a row; act on the last one.
    static let settleTime = Duration.milliseconds(250)
    static let missingAudioDelay = Duration.seconds(3)
    /// How often to reopen a tap that hears nothing. A tap opened before the
    /// permission was granted may stay silent.
    static let reopenInterval = Duration.seconds(5)
    /// The same once sound has been heard, when silence is probably just a pause.
    static let provenReopenInterval = Duration.seconds(30)
    /// Silence this long while an app has sound open means it is paused, or that
    /// the tap broke. Either way, stop muting.
    static let silenceLimit = Duration.seconds(10)
    /// How long to stay ready after the last app stops playing.
    static let idleDelay = Duration.seconds(20)
    /// Waits between attempts after a failed start, e.g. right after waking.
    static let retryDelays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(8)]
    /// Asking which apps are playing takes many calls to the audio service.
    static let activityCheckInterval = Duration.seconds(1)
    /// The same while idle, where a device event usually announces playback. It
    /// doesn't if the device was already in use, for example by an excluded app.
    static let idleCheckInterval = Duration.seconds(2)
    static let reportInterval = Duration.seconds(60)

    public nonisolated let snapshots: AsyncStream<EngineSnapshot>
    public nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    private let executor = QueueExecutor(label: "com.digster.audiolyzer.engine")
    private let log = Logger(subsystem: "com.digster.audiolyzer", category: "engine")
    private let continuation: AsyncStream<EngineSnapshot>.Continuation
    private let hardware: any AudioHardware
    private let settings: SettingsProvider
    private var options: CaptureOptions

    private(set) var snapshot = EngineSnapshot()
    private var session: (any TapSession)?
    private var isEnabled = false
    private var isAsleep = false
    private var isBypassed = false
    /// Real sound came through a tap since launch, so the permission works.
    private var hasHeardSound = false
    private var failedAttempts = 0

    private var restartAt: Instant?
    private var sessionOpenedAt: Instant?
    private var silentSince: Instant? // an app is playing, but the tap is silent
    private var unusedSince: Instant? // no app is playing
    private var checkedActivityAt: Instant?
    private var isAppPlaying = false
    private var lastSignalCycles: UInt64 = 0
    private var reportedAt: Instant?

    public init(
        hardware: any AudioHardware, options: CaptureOptions = CaptureOptions(),
        settings: @escaping SettingsProvider = { _ in .flat }
    ) {
        self.hardware = hardware
        self.options = options
        self.settings = settings
        (snapshots, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// Processes hardware events and polls the session until cancelled.
    public func run() async {
        let events = Task { [weak self, hardware] in
            for await event in hardware.events { await self?.handle(event, at: .now) }
        }
        defer { events.cancel() }
        if !isEnabled { showCurrentDevice() }
        while !Task.isCancelled {
            poll(at: .now)
            try? await Task.sleep(for: pollInterval)
        }
        close(fadeOut: true)
    }

    /// Checks often only while waiting for something to happen.
    private var pollInterval: Duration {
        switch snapshot.state {
        case .switching, .listening: .milliseconds(50)
        case .off, .idle, .playing, .callMode, .failed: .milliseconds(500)
        }
    }

    // MARK: Control

    public func setEnabled(_ enabled: Bool, at now: Instant = .now) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        restartAt = nil
        failedAttempts = 0
        if enabled {
            open(at: now)
        } else {
            close(fadeOut: true)
            hardware.watch(nil)
            transition(to: .off)
            showCurrentDevice()
        }
    }

    public func setOptions(_ newOptions: CaptureOptions, at now: Instant = .now) {
        guard newOptions != options else { return }
        var reopening = options
        reopening.excludedApps = newOptions.excludedApps
        let onlyExclusionsChanged = reopening == newOptions
        options = newOptions
        if onlyExclusionsChanged {
            updateExclusions(at: now)
        } else if session != nil {
            open(at: now)
        }
    }

    /// Plays the sound without the EQ, at matching loudness.
    public func setBypassed(_ bypassed: Bool) {
        guard bypassed != isBypassed else { return }
        isBypassed = bypassed
        applySettings()
    }

    /// Call when the sound chosen for a device has changed.
    public func settingsChanged() { applySettings() }

    /// The most recent output for the spectrum, or nil when not playing.
    public func recentOutput(count: Int) -> (samples: [Float], sampleRate: Double)? {
        guard snapshot.state == .playing, let session else { return nil }
        var samples = [Float](repeating: 0, count: count)
        session.readRecentOutput(into: &samples)
        return (samples, session.sampleRate)
    }

    func handle(_ event: HardwareEvent, at now: Instant) {
        if !isEnabled, event == .defaultOutputChanged { showCurrentDevice() }
        switch event {
        case .willSleep:
            isAsleep = true
            restartAt = nil
            guard isEnabled else { return }
            close(fadeOut: false)
            transition(to: .switching)
        case .didWake:
            // macOS can report waking more than once; only the first matters.
            guard isAsleep else { return }
            isAsleep = false
            failedAttempts = 0
            scheduleRestart(at: now)
        case .defaultOutputChanged, .sampleRateChanged, .deviceDisappeared, .serviceRestarted:
            failedAttempts = 0
            scheduleRestart(at: now)
        case .processesChanged:
            updateExclusions(at: now)
            return
        case .deviceActivityChanged:
            checkedActivityAt = nil // look again at the next poll
            if snapshot.state == .idle { poll(at: now) }
            return
        }
        log.notice("Event: \(String(describing: event), privacy: .public)")
    }

    func poll(at now: Instant) {
        if let restartAt, now >= restartAt {
            self.restartAt = nil
            open(at: now)
        }
        guard isEnabled, !isAsleep else { return }

        switch snapshot.state {
        case .idle:
            if appIsPlaying(at: now) { open(at: now) }
        case .listening, .playing:
            guard let session else { return }
            snapshot.meters = session.readMeters()
            snapshot.overloads = session.overloads
            if snapshot.state == .playing { monitor(at: now) } else { listen(to: session, at: now) }
            publish()
        case .off, .switching, .callMode, .failed:
            break
        }
    }

    /// Keeps the device up to date while off, so its sound can still be edited.
    private func showCurrentDevice() {
        snapshot.device = try? hardware.currentOutput()
        publish()
    }

    // MARK: Lifecycle

    /// Lets go of the sound at once and opens again after things settle, so the
    /// new device plays normal sound in the meantime.
    private func scheduleRestart(at now: Instant, after delay: Duration = settleTime) {
        guard isEnabled, !isAsleep else { return }
        close(fadeOut: false)
        restartAt = now + delay
        transition(to: .switching)
    }

    private func open(at now: Instant) {
        close(fadeOut: true)
        guard !isAsleep else { return }
        do {
            let device = try hardware.currentOutput()
            hardware.watch(device)
            snapshot.device = device
            guard device.sampleRate >= Self.minimumSampleRate else {
                failedAttempts = 0
                transition(to: .callMode)
                return
            }
            checkedActivityAt = nil
            // Until sound has been heard once, open even if nothing plays: that is
            // what makes macOS ask for the permission.
            guard !hasHeardSound || appIsPlaying(at: now) else {
                failedAttempts = 0
                transition(to: .idle)
                return
            }
            // Published first: opening blocks while the permission prompt is up.
            if case .listening = snapshot.state {} else { transition(to: .listening(missingAudio: false)) }
            let session = try hardware.openSession(on: device, options: options)
            self.session = session
            sessionOpenedAt = now
            snapshot.bufferFrames = session.bufferFrames
            failedAttempts = 0
            applySettings()
        } catch {
            fail(error, at: now)
        }
    }

    /// Tries again with growing pauses, then gives up until something changes.
    private func fail(_ error: any Error, at now: Instant) {
        let reason = String(describing: error)
        log.error("\(reason, privacy: .public) (attempt \(self.failedAttempts + 1))")
        guard failedAttempts < Self.retryDelays.count else {
            close(fadeOut: false)
            transition(to: .failed(reason))
            return
        }
        let delay = Self.retryDelays[failedAttempts]
        failedAttempts += 1
        scheduleRestart(at: now, after: delay)
    }

    private func close(fadeOut: Bool) {
        session?.close(fadeOut: fadeOut && snapshot.state == .playing)
        session = nil
        sessionOpenedAt = nil
        silentSince = nil
        unusedSince = nil
        reportedAt = nil
        lastSignalCycles = 0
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
                hasHeardSound = true
                silentSince = nil
                lastSignalCycles = snapshot.meters.signalCycles
                transition(to: .playing)
            } catch {
                fail(error, at: now)
            }
            return
        }

        guard appIsPlaying(at: now) else {
            silentSince = nil
            transition(to: .listening(missingAudio: false))
            if hasHeardSound { releaseIfUnused(at: now) }
            return
        }
        unusedSince = nil
        let since = silentSince ?? now
        silentSince = since
        // Once the permission is known to work, silence is just a paused app.
        if !hasHeardSound, now - since >= Self.missingAudioDelay { transition(to: .listening(missingAudio: true)) }
        let interval = hasHeardSound ? Self.provenReopenInterval : Self.reopenInterval
        if let sessionOpenedAt, now - sessionOpenedAt >= interval {
            open(at: now)
            silentSince = since // still the same silence
        }
    }

    /// Watches a running session for silence and for being no longer needed.
    private func monitor(at now: Instant) {
        report(at: now)
        if snapshot.meters.signalCycles != lastSignalCycles {
            lastSignalCycles = snapshot.meters.signalCycles
            silentSince = nil
            unusedSince = nil
            return
        }
        guard appIsPlaying(at: now) else {
            silentSince = nil
            releaseIfUnused(at: now)
            return
        }
        unusedSince = nil
        let since = silentSince ?? now
        silentSince = since
        if now - since >= Self.silenceLimit {
            // A fresh tap that mutes nothing. If this one was broken, normal
            // sound is back; if the app was paused, playback resumes from here.
            log.notice("Silent while an app has sound open, starting over")
            open(at: now)
        }
    }

    private func releaseIfUnused(at now: Instant) {
        let since = unusedSince ?? now
        unusedSince = since
        guard now - since >= Self.idleDelay else { return }
        close(fadeOut: false)
        transition(to: .idle)
    }

    private func appIsPlaying(at now: Instant) -> Bool {
        let isAnnounced = snapshot.state == .idle && options.scope == .currentDevice
        let interval = isAnnounced ? Self.idleCheckInterval : Self.activityCheckInterval
        if let checkedActivityAt, now - checkedActivityAt < interval { return isAppPlaying }
        checkedActivityAt = now
        let device = options.scope == .currentDevice ? snapshot.device : nil
        isAppPlaying = hardware.isAnyAppPlaying(on: device, excluding: options.excludedApps)
        return isAppPlaying
    }

    // MARK: Settings

    private func applySettings() {
        guard let session, let device = snapshot.device else { return }
        session.apply(RenderSettings(settings(device), bypassed: isBypassed, sampleRate: session.sampleRate))
    }

    private func updateExclusions(at now: Instant) {
        checkedActivityAt = nil
        guard let session else { return }
        do {
            try session.exclude(options.excludedApps)
        } catch {
            fail(error, at: now)
        }
    }

    // MARK: Reporting

    /// Writes a health summary to the log every so often while playing.
    private func report(at now: Instant) {
        if let reportedAt, now - reportedAt < Self.reportInterval { return }
        reportedAt = now
        let meters = snapshot.meters
        let averageMicroseconds = meters.cycles > 0 ? meters.renderSecondsTotal / Double(meters.cycles) * 1e6 : 0
        log.notice("""
            Health: cycles \(meters.cycles), signal \(meters.signalCycles), skips \(meters.discontinuities), \
            gaps \(meters.shortGaps), overloads \(self.snapshot.overloads), limited \(meters.limitedCycles), \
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
