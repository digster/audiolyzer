import CoreAudio
import EQCore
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

public struct CaptureOptions: Equatable, Sendable {
    public static let bufferSizes = [128, 256, 512, 1_024]

    public var scope = TapScope.currentDevice
    /// Smaller means less delay and more CPU use.
    public var bufferFrames = 512
    /// Bundle IDs of apps that play without the equalizer. Their helper
    /// processes are left out too.
    public var excludedApps: Set<String> = []

    public init(scope: TapScope = .currentDevice, bufferFrames: Int = 512, excludedApps: Set<String> = []) {
        self.scope = scope
        self.bufferFrames = bufferFrames
        self.excludedApps = excludedApps
    }
}

public enum HardwareEvent: Sendable {
    case defaultOutputChanged
    case sampleRateChanged
    case deviceDisappeared
    /// Some app started or stopped using the current output.
    case deviceActivityChanged
    /// An app connected to or left the audio system.
    case processesChanged
    /// The macOS audio service restarted, which invalidates everything we hold.
    case serviceRestarted
    case willSleep
    case didWake
}

public typealias Meters = RKMeters

/// Filters and volume in the form the audio thread uses.
public struct RenderSettings: Equatable, Sendable {
    public var gain: Double
    public var sections: [Biquad]

    /// - Parameter bypassed: Leaves out the bands but keeps the loudness, so the
    ///   two can be compared fairly.
    public init(_ settings: EQSettings, bypassed: Bool, sampleRate: Double) {
        let response = FrequencyResponse(settings, sampleRate: sampleRate)
        gain = pow(10, (bypassed ? response.matchedBypassGain : response.preampGain) / 20)
        // Most outputs stay flat, and then there is nothing to calculate.
        sections = bypassed || settings.bands.allSatisfy(\.isNeutral) ? [] : response.sections
    }
}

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
    func apply(_ settings: RenderSettings)
    /// Leaves these apps out of the tap from now on.
    func exclude(_ apps: Set<String>) throws
    /// Mutes the original sound and starts playing the captured copy.
    func beginPlayback() throws
    /// Copies the most recent output, mixed to mono, oldest sample first.
    func readRecentOutput(into samples: inout [Float])
    /// Stops and gives sound back to macOS. Safe to call more than once.
    func close(fadeOut: Bool)
}

/// Everything the engine needs from Core Audio, so tests can supply a fake.
public protocol AudioHardware: Sendable {
    var events: AsyncStream<HardwareEvent> { get }
    func currentOutput() throws -> OutputDevice
    /// Reports changes of this device through `events`.
    func watch(_ device: OutputDevice?)
    func openSession(on device: OutputDevice, options: CaptureOptions) throws -> any TapSession
    /// Whether an app that is not excluded has sound open. With `device`, only
    /// counts apps using that device.
    func isAnyAppPlaying(on device: OutputDevice?, excluding excludedApps: Set<String>) -> Bool
}

/// Matches an app and its helpers, e.g. `com.google.Chrome` also covers
/// `com.google.Chrome.helper`, which is the process that really plays the sound.
enum AppMatcher {
    /// Safari and other WebKit apps play sound through a shared system process.
    private static let sharedHelpers = ["com.apple.Safari": "com.apple.WebKit.GPU"]

    static func matches(_ processBundleID: String, _ apps: Set<String>) -> Bool {
        apps.contains { app in
            processBundleID.caseInsensitiveCompare(app) == .orderedSame
                || processBundleID.lowercased().hasPrefix(app.lowercased() + ".")
                || sharedHelpers[app] == processBundleID
        }
    }
}
