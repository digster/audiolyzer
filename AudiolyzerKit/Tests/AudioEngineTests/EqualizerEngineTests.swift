import Testing

@testable import AudioEngine

@Suite struct PassthroughEngineTests {
    private let hardware = FakeAudioHardware()
    private let engine: PassthroughEngine
    private let start = ContinuousClock.now

    init() { engine = PassthroughEngine(hardware: hardware) }

    private var state: EngineState { get async { await engine.snapshot.state } }

    /// Turns the engine on and lets it hear sound, ending in `.playing`.
    private func startPlaying() async throws -> FakeSession {
        await engine.setEnabled(true, at: start)
        let session = try #require(hardware.sessions.last)
        session.hearSound()
        await engine.poll(at: start)
        #expect(await state == .playing)
        return session
    }

    // MARK: Permission safety

    @Test func neverMutesBeforeHearingSound() async throws {
        hardware.state.withLock { $0.isAnotherAppPlaying = true }
        await engine.setEnabled(true, at: start)
        for second in 0..<30 { await engine.poll(at: start + .seconds(second)) }
        #expect(await state == .listening(missingAudio: true))
        #expect(hardware.sessions.allSatisfy { !$0.isMuting })
        #expect(hardware.openSessions.count == 1)
    }

    @Test func mutesOnceSoundArrives() async throws {
        let session = try await startPlaying()
        #expect(session.isMuting)
    }

    @Test func silenceIsNotSuspiciousWhenNothingPlays() async {
        await engine.setEnabled(true, at: start)
        for second in 0..<30 { await engine.poll(at: start + .seconds(second)) }
        #expect(await state == .listening(missingAudio: false))
        #expect(hardware.sessions.count == 1)
    }

    @Test func reopensTheTapSoALateGrantIsNoticed() async throws {
        hardware.state.withLock { $0.isAnotherAppPlaying = true }
        await engine.setEnabled(true, at: start)
        await engine.poll(at: start)
        await engine.poll(at: start + .seconds(5))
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
        #expect(await state == .failed("refused"))
        #expect(session.isClosed)
    }

    // MARK: Call mode

    @Test func releasesSoundDuringACallAndResumes() async throws {
        let session = try await startPlaying()
        hardware.setRate(16_000)
        await engine.handle(.sampleRateChanged, at: start)
        #expect(session.isClosed) // immediately, not after the settle time
        await engine.poll(at: start + .seconds(1))
        #expect(await state == .callMode)
        #expect(hardware.openSessions.isEmpty)
        #expect(hardware.state.withLock { $0.watched } != nil) // or the call's end goes unnoticed

        hardware.setRate(44_100)
        await engine.handle(.sampleRateChanged, at: start + .seconds(60))
        await engine.poll(at: start + .seconds(61))
        #expect(await state == .listening(missingAudio: false))
        #expect(hardware.openSessions.count == 1)
    }

    // MARK: Devices

    @Test func burstOfChangesReopensOnlyOnce() async throws {
        _ = try await startPlaying()
        for step in 0..<5 {
            let now = start + .milliseconds(100 * step)
            await engine.handle(.defaultOutputChanged, at: now)
            await engine.poll(at: now)
        }
        #expect(await state == .switching)
        await engine.poll(at: start + .seconds(1))
        #expect(hardware.sessions.count == 2)
        #expect(hardware.openSessions.count == 1)
    }

    @Test func recoversWhenAnOutputComesBack() async throws {
        _ = try await startPlaying()
        hardware.state.withLock { $0.output = nil }
        await engine.handle(.defaultOutputChanged, at: start)
        await engine.poll(at: start + .seconds(1))
        #expect(await state == .failed("no output"))
        hardware.setRate(48_000)
        await engine.handle(.defaultOutputChanged, at: start + .seconds(2))
        await engine.poll(at: start + .seconds(3))
        #expect(await state == .listening(missingAudio: false))
    }

    @Test func openFailureLeavesNothingBehind() async {
        hardware.state.withLock { $0.openFails = true }
        await engine.setEnabled(true, at: start)
        #expect(await state == .failed("cannot open"))
        #expect(hardware.openSessions.isEmpty)
    }

    // MARK: Switching off

    @Test func turningOffFadesAndIgnoresLaterEvents() async throws {
        let session = try await startPlaying()
        await engine.setEnabled(false, at: start)
        #expect(session.isClosed && session.fadedOut)
        await engine.handle(.defaultOutputChanged, at: start)
        await engine.poll(at: start + .seconds(1))
        #expect(await state == .off)
        #expect(hardware.sessions.count == 1)
    }

    @Test func turningOffWhileSwitchingCancelsTheRestart() async throws {
        _ = try await startPlaying()
        await engine.handle(.defaultOutputChanged, at: start)
        await engine.setEnabled(false, at: start)
        await engine.poll(at: start + .seconds(1))
        #expect(await state == .off)
        #expect(hardware.openSessions.isEmpty)
    }

    @Test func changingScopeReopensTheTap() async throws {
        _ = try await startPlaying()
        await engine.setScope(.allApps, at: start)
        #expect(hardware.state.withLock { $0.scopes } == [.currentDevice, .allApps])
        #expect(hardware.openSessions.count == 1)
    }
}
