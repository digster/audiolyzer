import EQCore
import Testing

@testable import AudioEngine

@Suite struct EqualizerEngineTests {
    private let hardware = FakeAudioHardware()
    private let engine: EqualizerEngine
    private let start = ContinuousClock.now
    private static let bassBoost = EQSettings(bands: [Band(kind: .lowShelf, frequency: 100, gain: 6, q: 0.7)])

    init() {
        engine = EqualizerEngine(hardware: hardware) { $0.uid == "xm5" ? Self.bassBoost : .flat }
    }

    private var state: EngineState { get async { await engine.snapshot.state } }

    /// Turns the engine on and lets it hear sound, ending in `.playing`.
    @discardableResult private func startPlaying() async throws -> FakeSession {
        await engine.setEnabled(true, at: start)
        let session = try #require(hardware.sessions.last)
        session.hearSound()
        await engine.poll(at: start)
        #expect(await state == .playing)
        return session
    }

    /// Polls once per simulated second, from second `from` up to and including `to`.
    private func pass(from: Int = 1, to: Int) async {
        for second in from...to { await engine.poll(at: start + .seconds(second)) }
    }

    // MARK: Permission safety

    @Test func neverMutesBeforeHearingSound() async throws {
        await engine.setEnabled(true, at: start)
        await pass(to: 60)
        #expect(await state == .listening(missingAudio: true))
        #expect(hardware.sessions.allSatisfy { !$0.isMuting })
        #expect(hardware.openSessions.count == 1)
    }

    @Test func mutesOnceSoundArrives() async throws {
        #expect(try await startPlaying().isMuting)
    }

    @Test func silenceIsNotSuspiciousWhenNothingPlays() async {
        hardware.setAppPlaying(false)
        await engine.setEnabled(true, at: start)
        await pass(to: 60)
        // Stays open, so that the permission prompt can appear and be answered.
        #expect(await state == .listening(missingAudio: false))
        #expect(hardware.sessions.count == 1)
    }

    @Test func reopensTheTapSoALateGrantIsNoticed() async throws {
        await engine.setEnabled(true, at: start)
        await pass(to: 5)
        #expect(hardware.sessions.count == 2)
        #expect(hardware.sessions[0].isClosed)
        hardware.sessions[1].hearSound()
        await engine.poll(at: start + .seconds(6))
        #expect(await state == .playing)
    }

    @Test func givesSoundBackWhenMutingIsRefused() async throws {
        await engine.setEnabled(true, at: start)
        let session = try #require(hardware.sessions.last)
        session.refusePlayback()
        session.hearSound()
        await engine.poll(at: start)
        #expect(session.isClosed)
        #expect(await state == .switching) // and tries again
    }

    @Test func aTapThatGoesSilentStopsMuting() async throws {
        let session = try await startPlaying()
        await pass(to: 9)
        #expect(session.isMuting)
        await pass(from: 10, to: 12)
        #expect(session.isClosed)
        // Back to normal sound, without claiming the permission is missing.
        #expect(await state == .listening(missingAudio: false))
        #expect(hardware.openSessions.count == 1 && !hardware.openSessions[0].isMuting)
        hardware.openSessions[0].hearSound()
        await engine.poll(at: start + .seconds(13))
        #expect(await state == .playing)
    }

    // MARK: Idle

    @Test func releasesEverythingWhenNothingPlays() async throws {
        try await startPlaying()
        hardware.setAppPlaying(false)
        await pass(to: 19)
        #expect(await state == .playing)
        await pass(from: 20, to: 22)
        #expect(await state == .idle)
        #expect(hardware.openSessions.isEmpty)
    }

    @Test func wakesFromIdleAsSoonAsSomethingPlays() async throws {
        try await startPlaying()
        hardware.setAppPlaying(false)
        await pass(to: 22)
        hardware.setAppPlaying(true)
        await engine.handle(.deviceActivityChanged, at: start + .milliseconds(22_100))
        #expect(hardware.openSessions.count == 1)
    }

    @Test func aShortPauseKeepsTheSession() async throws {
        let session = try await startPlaying()
        hardware.setAppPlaying(false)
        await pass(to: 15)
        hardware.setAppPlaying(true)
        session.hearSound()
        await pass(from: 16, to: 17)
        hardware.setAppPlaying(false)
        await pass(from: 18, to: 30)
        #expect(await state == .playing && !session.isClosed)
    }

    // MARK: Call mode

    @Test func releasesSoundDuringACallAndResumes() async throws {
        let session = try await startPlaying()
        hardware.setOutput(rate: 16_000)
        await engine.handle(.sampleRateChanged, at: start)
        #expect(session.isClosed) // immediately, not after the settle time
        await pass(to: 1)
        #expect(await state == .callMode)
        #expect(hardware.openSessions.isEmpty)
        #expect(hardware.state.withLock { $0.watched } != nil) // or the call's end goes unnoticed

        hardware.setOutput(rate: 44_100)
        await engine.handle(.sampleRateChanged, at: start + .seconds(60))
        await pass(from: 61, to: 61)
        #expect(await state == .listening(missingAudio: false))
        #expect(hardware.openSessions.count == 1)
    }

    // MARK: Changes and failures

    @Test func burstOfChangesReopensOnlyOnce() async throws {
        try await startPlaying()
        for step in 0..<5 {
            let now = start + .milliseconds(100 * step)
            await engine.handle(.defaultOutputChanged, at: now)
            await engine.poll(at: now)
        }
        #expect(await state == .switching)
        await pass(to: 1)
        #expect(hardware.sessions.count == 2)
        #expect(hardware.openSessions.count == 1)
    }

    @Test func retriesUntilTheDeviceIsReady() async throws {
        hardware.state.withLock { $0.failuresLeft = 3 }
        await engine.setEnabled(true, at: start)
        #expect(await state == .switching)
        await pass(to: 10)
        #expect(hardware.openSessions.count == 1)
    }

    @Test func givesUpAfterSeveralFailuresUntilSomethingChanges() async throws {
        hardware.state.withLock { $0.failuresLeft = 100 }
        await engine.setEnabled(true, at: start)
        await pass(to: 60)
        #expect(await state == .failed("cannot open"))
        #expect(hardware.state.withLock { $0.failuresLeft } == 94) // the first try and five more
        #expect(hardware.openSessions.isEmpty)

        hardware.state.withLock { $0.failuresLeft = 0 }
        await engine.handle(.defaultOutputChanged, at: start + .seconds(61))
        await pass(from: 62, to: 62)
        #expect(hardware.openSessions.count == 1)
    }

    @Test func recoversWhenAnOutputComesBack() async throws {
        try await startPlaying()
        hardware.state.withLock { $0.output = nil }
        await engine.handle(.deviceDisappeared, at: start)
        await pass(to: 60)
        #expect(await state == .failed("no output"))
        hardware.setOutput(rate: 48_000)
        await engine.handle(.defaultOutputChanged, at: start + .seconds(61))
        await pass(from: 62, to: 62)
        #expect(await state == .listening(missingAudio: false))
    }

    @Test func reopensAfterTheAudioServiceRestarts() async throws {
        let session = try await startPlaying()
        await engine.handle(.serviceRestarted, at: start)
        await pass(to: 1)
        #expect(session.isClosed)
        #expect(hardware.openSessions.count == 1)
    }

    // MARK: Sleep

    @Test func staysClosedWhileAsleepAndResumesOnce() async throws {
        let session = try await startPlaying()
        await engine.handle(.willSleep, at: start)
        #expect(session.isClosed)
        // Bluetooth drops out while going to sleep.
        await engine.handle(.defaultOutputChanged, at: start)
        await pass(to: 5)
        #expect(hardware.openSessions.isEmpty)

        await engine.handle(.didWake, at: start + .seconds(6))
        await engine.handle(.didWake, at: start + .seconds(6))
        await pass(from: 7, to: 8)
        await engine.handle(.didWake, at: start + .seconds(8))
        #expect(hardware.sessions.count == 2)
        #expect(hardware.openSessions.count == 1)
    }

    @Test func turningOnWhileAsleepWaitsForWaking() async throws {
        await engine.handle(.willSleep, at: start)
        await engine.setEnabled(true, at: start)
        await pass(to: 5)
        #expect(hardware.sessions.isEmpty)
        await engine.handle(.didWake, at: start + .seconds(6))
        await pass(from: 7, to: 7)
        #expect(hardware.openSessions.count == 1)
    }

    // MARK: Switching off

    @Test func turningOffFadesAndIgnoresLaterEvents() async throws {
        let session = try await startPlaying()
        await engine.setEnabled(false, at: start)
        #expect(session.isClosed && session.fadedOut)
        await engine.handle(.defaultOutputChanged, at: start)
        await engine.handle(.didWake, at: start)
        await pass(to: 1)
        #expect(await state == .off)
        #expect(hardware.sessions.count == 1)
    }

    @Test func turningOffWhileSwitchingCancelsTheRestart() async throws {
        try await startPlaying()
        await engine.handle(.defaultOutputChanged, at: start)
        await engine.setEnabled(false, at: start)
        await pass(to: 1)
        #expect(await state == .off)
        #expect(hardware.openSessions.isEmpty)
    }

    // MARK: Settings

    @Test func appliesTheDevicesOwnSoundBeforePlaying() async throws {
        await engine.setEnabled(true, at: start)
        let session = try #require(hardware.sessions.last)
        #expect(session.settings == [RenderSettings(Self.bassBoost, bypassed: false, sampleRate: 44_100)])

        hardware.setOutput(uid: "speakers", rate: 48_000)
        await engine.handle(.defaultOutputChanged, at: start)
        await pass(to: 1)
        let next = try #require(hardware.sessions.last)
        #expect(next.settings == [RenderSettings(.flat, bypassed: false, sampleRate: 48_000)])
    }

    @Test func bypassSwapsTheBandsForMatchingVolume() async throws {
        let session = try await startPlaying()
        await engine.setBypassed(true)
        let bypassed = try #require(session.settings.last)
        #expect(bypassed.sections.isEmpty && bypassed.gain < 1)
        await engine.setBypassed(false)
        #expect(session.settings.last?.sections.count == 1)
    }

    @Test func excludingAppsDoesNotInterruptPlayback() async throws {
        let session = try await startPlaying()
        await engine.setOptions(CaptureOptions(excludedApps: ["us.zoom.xos"]), at: start)
        #expect(session.excluded == ["us.zoom.xos"])
        #expect(!session.isClosed && hardware.sessions.count == 1)
    }

    @Test func otherOptionsReopenTheTap() async throws {
        try await startPlaying()
        await engine.setOptions(CaptureOptions(scope: .allApps, bufferFrames: 256), at: start)
        #expect(hardware.sessions.count == 2)
        #expect(hardware.openSessions.first?.bufferFrames == 256)
    }
}

@Suite struct AppMatcherTests {
    @Test(arguments: [
        ("com.google.Chrome", true), ("com.google.Chrome.helper", true), ("COM.GOOGLE.CHROME.helper", true),
        ("com.google.ChromeCanary", false), ("com.google", false), ("", false),
    ])
    func coversHelpersButNotLookalikes(process: String, matches: Bool) {
        #expect(AppMatcher.matches(process, ["com.google.Chrome"]) == matches)
    }

    @Test func safariPlaysThroughWebKit() {
        #expect(AppMatcher.matches("com.apple.WebKit.GPU", ["com.apple.Safari"]))
        #expect(!AppMatcher.matches("com.apple.WebKit.GPU", ["com.google.Chrome"]))
        #expect(!AppMatcher.matches("com.apple.Music", []))
    }
}
