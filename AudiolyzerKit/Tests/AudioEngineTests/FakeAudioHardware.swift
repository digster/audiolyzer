import CoreAudio
import Synchronization

@testable import AudioEngine

struct FakeError: Error, CustomStringConvertible { let description: String }

final class FakeSession: TapSession {
    private struct State {
        var hearsSound = false
        var isMuting = false
        var isClosed = false
        var fadedOut = false
        var refusesPlayback = false
    }
    private let state = Mutex(State())
    let sampleRate = 48_000.0
    let bufferFrames = 512
    let overloads = 0

    var isMuting: Bool { state.withLock { $0.isMuting } }
    var isClosed: Bool { state.withLock { $0.isClosed } }
    var fadedOut: Bool { state.withLock { $0.fadedOut } }

    func hearSound() { state.withLock { $0.hearsSound = true } }
    func refusePlayback() { state.withLock { $0.refusesPlayback = true } }

    func readMeters() -> Meters {
        var meters = Meters()
        meters.signalCycles = state.withLock { $0.hearsSound ? 1 : 0 }
        return meters
    }
    func beginPlayback() throws {
        try state.withLock {
            if $0.refusesPlayback { throw FakeError(description: "refused") }
            $0.isMuting = true
        }
    }
    func close(fadeOut: Bool) {
        state.withLock {
            $0.isClosed = true
            $0.isMuting = false
            $0.fadedOut = fadeOut
        }
    }
}

final class FakeAudioHardware: AudioHardware {
    struct State {
        var output: OutputDevice? = OutputDevice(id: 1, uid: "xm5", name: "XM5", sampleRate: 44_100)
        var watched: OutputDevice?
        var sessions: [FakeSession] = []
        var scopes: [TapScope] = []
        var isAnotherAppPlaying = false
        var openFails = false
    }
    let state = Mutex(State())
    let events = AsyncStream<HardwareEvent> { _ in }

    var sessions: [FakeSession] { state.withLock { $0.sessions } }
    var openSessions: [FakeSession] { sessions.filter { !$0.isClosed } }

    func currentOutput() throws -> OutputDevice {
        guard let output = state.withLock({ $0.output }) else { throw FakeError(description: "no output") }
        return output
    }
    func watch(_ device: OutputDevice?) { state.withLock { $0.watched = device } }
    func openSession(on device: OutputDevice, scope: TapScope) throws -> any TapSession {
        try state.withLock {
            if $0.openFails { throw FakeError(description: "cannot open") }
            let session = FakeSession()
            $0.sessions.append(session)
            $0.scopes.append(scope)
            return session
        }
    }
    func isAnotherAppPlaying() -> Bool { state.withLock { $0.isAnotherAppPlaying } }
    func setRate(_ rate: Double) {
        state.withLock { $0.output = OutputDevice(id: 1, uid: "xm5", name: "XM5", sampleRate: rate) }
    }
}
