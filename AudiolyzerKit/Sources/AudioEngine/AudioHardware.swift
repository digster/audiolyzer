import CoreAudio
import RenderKernel

/// The output device the user is listening on.
public struct OutputDevice: Equatable, Sendable {
    public let id: AudioObjectID
    /// Contains the MAC address for Bluetooth devices, so never log it.
    public let uid: String
    public let name: String
    public let sampleRate: Double

    public init(id: AudioObjectID, uid: String, name: String, sampleRate: Double) {
        self.id = id
        self.uid = uid
        self.name = name
        self.sampleRate = sampleRate
    }
}

/// Which sound the tap captures.
public enum TapScope: String, Sendable, CaseIterable {
    /// Only sound already headed for the current output device. The default: it
    /// captures at the device's own sample rate and leaves apps alone that chose
    /// a different output themselves.
    case currentDevice
    /// Everything, wherever it was headed. Captured at 48 kHz, so it is resampled
    /// when the device runs at another rate.
    case allApps
}

public enum HardwareEvent: Sendable {
    case defaultOutputChanged
    case sampleRateChanged
}

public typealias Meters = RKMeters

/// One open tap plus the aggregate device that plays it back.
///
/// A new session never mutes anything. Sound is only taken over by
/// `beginPlayback()`, once the caller has seen real audio in `readMeters()`.
public protocol TapSession: AnyObject, Sendable {
    var sampleRate: Double { get }
    var bufferFrames: Int { get }
    /// Cycles that missed their deadline, as reported by Core Audio.
    var overloads: Int { get }
    func readMeters() -> Meters
    /// Mutes the original sound and starts playing the captured copy.
    func beginPlayback() throws
    /// Stops and gives sound back to macOS. Safe to call more than once.
    func close(fadeOut: Bool)
}

/// Everything the engine needs from Core Audio, so tests can supply a fake.
public protocol AudioHardware: Sendable {
    var events: AsyncStream<HardwareEvent> { get }
    func currentOutput() throws -> OutputDevice
    /// Reports sample-rate changes of this device through `events`.
    func watch(_ device: OutputDevice?)
    func openSession(on device: OutputDevice, scope: TapScope) throws -> any TapSession
    func isAnotherAppPlaying() -> Bool
}
