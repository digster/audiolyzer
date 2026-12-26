import CoreAudio
import Foundation
import Synchronization

/// The real implementation, backed by Core Audio's hardware layer (HAL).
public final class CoreAudioHardware: AudioHardware {
    public let events: AsyncStream<HardwareEvent>

    private let continuation: AsyncStream<HardwareEvent>.Continuation
    private let queue = DispatchQueue(label: "com.digster.audiolyzer.hal-events")
    private let defaultOutputListener: PropertyListener?
    private let sampleRateListener = Mutex<PropertyListener?>(nil)

    public init() {
        let (events, continuation) = AsyncStream.makeStream(of: HardwareEvent.self)
        self.events = events
        self.continuation = continuation
        defaultOutputListener = PropertyListener(.system, kAudioHardwarePropertyDefaultOutputDevice, queue: queue) {
            continuation.yield(.defaultOutputChanged)
        }
    }

    deinit { continuation.finish() }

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
        let listener = device.flatMap { device in
            PropertyListener(HALObject(id: device.id), kAudioDevicePropertyNominalSampleRate, queue: queue) {
                [continuation] in continuation.yield(.sampleRateChanged)
            }
        }
        sampleRateListener.withLock { $0 = listener }
    }

    public func openSession(on device: OutputDevice, scope: TapScope) throws -> any TapSession {
        try CoreAudioTapSession(device: device, scope: scope)
    }

    public func isAnotherAppPlaying() -> Bool {
        let ownPID = getpid()
        let processes = (try? HALObject.system.objects(kAudioHardwarePropertyProcessObjectList)) ?? []
        return processes.contains { process in
            let playing = (try? process.value(kAudioProcessPropertyIsRunningOutput, initial: UInt32(0))) ?? 0
            let pid = (try? process.value(kAudioProcessPropertyPID, initial: pid_t(0))) ?? ownPID
            return playing != 0 && pid != ownPID
        }
    }
}
