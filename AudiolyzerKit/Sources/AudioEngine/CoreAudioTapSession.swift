import CoreAudio
import Foundation
import RenderKernel
import Synchronization
import os

/// Tap → private aggregate device → render kernel → real output.
///
/// The aggregate holds the real output device and the tap, so both run in one
/// callback on the output's own clock. Everything here is private to this
/// process: if the app dies, macOS removes the tap and unmutes the originals.
final class CoreAudioTapSession: TapSession, @unchecked Sendable { // `resources` is locked; the rest is immutable
    private struct Resources: ~Copyable {
        var tap = AudioObjectID(kAudioObjectUnknown)
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        var ioProc: AudioDeviceIOProcID?
        var kernel: OpaquePointer?
        var overloadListener: PropertyListener?
    }

    private static let log = Logger(subsystem: "com.digster.audiolyzer", category: "session")
    private static let preferredBufferFrames: UInt32 = 512

    let sampleRate: Double
    let bufferFrames: Int
    var overloads: Int { overloadCount.withLock { $0 } }

    private let description: CATapDescription
    private let resources: Mutex<Resources>
    private let overloadCount = Mutex(0)

    init(device: OutputDevice, scope: TapScope) throws {
        var resources = Resources()
        do {
            description = try Self.makeDescription(device: device, scope: scope)
            try HALError.check(AudioHardwareCreateProcessTap(description, &resources.tap), "Creating the tap")

            let tapFormat = try HALObject(id: resources.tap).value(
                kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
            guard tapFormat.mFormatFlags & kAudioFormatFlagIsFloat != 0, tapFormat.mBitsPerChannel == 32 else {
                throw HALError(operation: "Checking the tap format", status: kAudioDeviceUnsupportedFormatError)
            }

            try HALError.check(
                AudioHardwareCreateAggregateDevice(
                    Self.aggregateDescription(device: device, tap: description) as CFDictionary, &resources.aggregate),
                "Creating the aggregate device")
            let aggregate = HALObject(id: resources.aggregate)

            // The device's own inputs are switched off, so the tap must be the
            // only input. Anything else would mean playing a microphone back.
            let inputs = try aggregate.channelCount(scope: kAudioObjectPropertyScopeInput)
            guard inputs == Int(tapFormat.mChannelsPerFrame) else {
                Self.log.error("Expected \(tapFormat.mChannelsPerFrame) input channels, found \(inputs)")
                throw HALError(operation: "Checking the aggregate inputs", status: kAudioDeviceUnsupportedFormatError)
            }

            let range = try aggregate.value(
                kAudioDevicePropertyBufferFrameSizeRange, initial: AudioValueRange(mMinimum: 0, mMaximum: 0))
            let frames = min(max(Self.preferredBufferFrames, UInt32(range.mMinimum)), UInt32(range.mMaximum))
            try aggregate.set(kAudioDevicePropertyBufferFrameSize, to: frames)
            bufferFrames = Int(try aggregate.value(kAudioDevicePropertyBufferFrameSize, initial: frames))

            // The tap can report a different rate than the device really runs
            // at (seen with Bluetooth), so trust the aggregate.
            sampleRate = try aggregate.value(kAudioDevicePropertyNominalSampleRate, initial: 0.0)
            guard let kernel = RKKernelCreate(sampleRate) else {
                throw HALError(operation: "Creating the render kernel", status: kAudioDeviceUnsupportedFormatError)
            }
            resources.kernel = kernel
            try HALError.check(
                AudioDeviceCreateIOProcID(
                    resources.aggregate, RKKernelIOProc, UnsafeMutableRawPointer(kernel), &resources.ioProc),
                "Creating the audio callback")
            Self.log.info("""
                Opened: scope \(scope.rawValue, privacy: .public), device \(device.sampleRate) Hz, \
                tap \(tapFormat.mSampleRate) Hz x\(tapFormat.mChannelsPerFrame), \
                aggregate \(self.sampleRate) Hz, buffer \(self.bufferFrames)
                """)
            self.resources = Mutex(resources)
        } catch {
            Self.release(&resources)
            throw error
        }

        do {
            try start()
        } catch {
            close(fadeOut: false)
            throw error
        }
    }

    deinit { close(fadeOut: false) }

    // MARK: TapSession

    func readMeters() -> Meters {
        resources.withLock { $0.kernel.map(RKKernelReadMeters) ?? Meters() }
    }

    func beginPlayback() throws {
        try resources.withLock { resources in
            let tap = AudioHardwareTap(id: resources.tap)
            description.muteBehavior = .mutedWhenTapped
            try tap.setDescription(description)
            // Without this check a refused change would play everything twice.
            guard try tap.description.muteBehavior == .mutedWhenTapped else {
                throw HALError(operation: "Muting the original sound", status: kAudioHardwareIllegalOperationError)
            }
            if let kernel = resources.kernel { RKKernelSetMode(kernel, .play) }
        }
    }

    func close(fadeOut: Bool) {
        resources.withLock { resources in
            if fadeOut, let kernel = resources.kernel {
                RKKernelSetMode(kernel, .listen)
                // One 20 ms fade plus the buffer that is already queued.
                Thread.sleep(forTimeInterval: 0.02 + 2 * Double(bufferFrames) / sampleRate)
            }
            Self.release(&resources)
        }
    }

    // MARK: Setup

    private func start() throws {
        try resources.withLock { resources in
            resources.overloadListener = PropertyListener(
                HALObject(id: resources.aggregate), kAudioDeviceProcessorOverload, queue: .global(qos: .utility)
            ) { [weak self] in self?.overloadCount.withLock { $0 += 1 } }
            // The first start ever shows the System Audio Recording prompt.
            try HALError.check(AudioDeviceStart(resources.aggregate, resources.ioProc), "Starting audio")
        }
    }

    private static func makeDescription(device: OutputDevice, scope: TapScope) throws -> CATapDescription {
        // Our own output must never reach the tap, or it would feed back. If the
        // process object is missing, refuse to start instead of risking that.
        var address = HALObject.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = getpid()
        var ownProcess = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        try HALError.check(
            AudioObjectGetPropertyData(
                HALObject.system.id, &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &ownProcess),
            "Finding this app's audio process")
        guard ownProcess != kAudioObjectUnknown else {
            throw HALError(operation: "Finding this app's audio process", status: kAudioHardwareBadObjectError)
        }

        let description = switch scope {
        case .allApps: CATapDescription(stereoGlobalTapButExcludeProcesses: [ownProcess])
        case .currentDevice: CATapDescription(excludingProcesses: [ownProcess], deviceUID: device.uid, stream: 0)
        }
        description.name = "Audiolyzer"
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        return description
    }

    private static func aggregateDescription(device: OutputDevice, tap: CATapDescription) -> [String: Any] {
        [
            kAudioAggregateDeviceNameKey: "Audiolyzer",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceMainSubDeviceKey: device.uid,
            kAudioAggregateDeviceSubDeviceListKey: [
                [
                    kAudioSubDeviceUIDKey: device.uid,
                    // Leaves out the device's microphone. Opening it would ask
                    // for mic access and push a Bluetooth headset into call mode.
                    kAudioSubDeviceInputChannelsKey: 0,
                ]
            ],
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: tap.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]
            ],
        ]
    }

    /// Tears down in reverse order. The kernel goes last, after the callback
    /// that uses it can no longer run.
    private static func release(_ resources: inout Resources) {
        resources.overloadListener = nil
        if let ioProc = resources.ioProc {
            AudioDeviceStop(resources.aggregate, ioProc)
            AudioDeviceDestroyIOProcID(resources.aggregate, ioProc)
        }
        if resources.aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(resources.aggregate) }
        if resources.tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(resources.tap) }
        if let kernel = resources.kernel { RKKernelDestroy(kernel) }
        resources = Resources()
    }
}
