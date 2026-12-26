import CoreAudio
import Synchronization

@testable import AudioEngine

struct FakeError: Error, CustomStringConvertible { let description: String }

final class FakeSession: TapSession {
    struct State {
        var signalCycles: UInt64 = 0
        var isMuting = false
        var isClosed = false
        var fadedOut = false
        var refusesPlayback = false
        var settings: [RenderSettings] = []
        var excluded: Set<String>
    }
    let state: Mutex<State>
    let sampleRate: Double
    let bufferFrames: Int
    let overloads = 0

    init(sampleRate: Double, options: CaptureOptions) {
        self.sampleRate = sampleRate
        bufferFrames = options.bufferFrames
        state = Mutex(State(excluded: options.excludedApps))
    }

    var isMuting: Bool { state.withLock { $0.isMuting } }
    var isClosed: Bool { state.withLock { $0.isClosed } }
    var fadedOut: Bool { state.withLock { $0.fadedOut } }
    var settings: [RenderSettings] { state.withLock { $0.settings } }
    var excluded: Set<String> { state.withLock { $0.excluded } }

    func hearSound() { state.withLock { $0.signalCycles += 1 } }
    func refusePlayback() { state.withLock { $0.refusesPlayback = true } }

    func readMeters() -> Meters {
        var meters = Meters()
        meters.signalCycles = state.withLock { $0.signalCycles }
        return meters
    }
    func apply(_ settings: RenderSettings) { state.withLock { $0.settings.append(settings) } }
    func exclude(_ apps: Set<String>) { state.withLock { $0.excluded = apps } }
    func readRecentOutput(into samples: inout [Float]) {}
    func beginPlayback() throws {
        try state.withLock {
            if $0.refusesPlayback { throw FakeError(description: "refused") }
            $0.isMuting = true
        }
    }
    func close(fadeOut: Bool) {
        state.withLock {
            guard !$0.isClosed else { return }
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
        var options: [CaptureOptions] = []
        var isAppPlaying = true
        var failuresLeft = 0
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
    func openSession(on device: OutputDevice, options: CaptureOptions) throws -> any TapSession {
        try state.withLock {
            if $0.failuresLeft > 0 {
                $0.failuresLeft -= 1
                throw FakeError(description: "cannot open")
            }
            let session = FakeSession(sampleRate: device.sampleRate, options: options)
            $0.sessions.append(session)
            $0.options.append(options)
            return session
        }
    }
    func isAnyAppPlaying(on device: OutputDevice?, excluding excludedApps: Set<String>) -> Bool {
        state.withLock { $0.isAppPlaying }
    }

    func setAppPlaying(_ playing: Bool) { state.withLock { $0.isAppPlaying = playing } }
    func setOutput(uid: String = "xm5", rate: Double) {
        state.withLock { $0.output = OutputDevice(id: 1, uid: uid, name: uid, sampleRate: rate) }
    }
}
