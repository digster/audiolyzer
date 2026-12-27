import CoreAudio
import EQCore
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

    let sampleRate: Double
    let bufferFrames: Int
    var overloads: Int { overloadCount.withLock { $0 } }

    private let description: CATapDescription
    private let resources: Mutex<Resources>
    private let overloadCount = Mutex(0)
    private let ownProcess: AudioObjectID

    init(device: OutputDevice, options: CaptureOptions) throws {
        var resources = Resources()
        do {
            ownProcess = try Self.findOwnProcess()
            description = Self.makeDescription(
                device: device, scope: options.scope,
                excluding: [ownProcess] + CoreAudioHardware.processes(of: options.excludedApps))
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
            let frames = min(max(UInt32(options.bufferFrames), UInt32(range.mMinimum)), UInt32(range.mMaximum))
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
            Self.log.notice("""
                Opened: scope \(options.scope.rawValue, privacy: .public), device \(device.sampleRate) Hz, \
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

    func readRecentOutput(into samples: inout [Float]) {
        resources.withLock { resources in
            guard let kernel = resources.kernel else { return }
            samples.withUnsafeMutableBufferPointer { RKKernelReadHistory(kernel, $0.baseAddress!, UInt32($0.count)) }
        }
    }

    func apply(_ settings: RenderSettings) {
        let sections = settings.sections.map { RKBiquad(b0: $0.b0, b1: $0.b1, b2: $0.b2, a1: $0.a1, a2: $0.a2) }
        // The lock also keeps this to one caller at a time, as the kernel requires.
        resources.withLock { resources in
            guard let kernel = resources.kernel else { return }
            RKKernelSetEqualizer(kernel, settings.gain, sections, UInt32(sections.count))
        }
    }

    func exclude(_ apps: Set<String>) throws {
        let processes = [ownProcess] + CoreAudioHardware.processes(of: apps)
        try resources.withLock { resources in
            // Called whenever any app starts or stops, so usually nothing changes.
            guard resources.tap != kAudioObjectUnknown, Set(processes) != Set(description.processes) else { return }
            description.processes = processes
            try AudioHardwareTap(id: resources.tap).setDescription(description)
            Self.log.notice("Now leaving out \(processes.count - 1) processes")
        }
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

    /// Our own output must never reach the tap, or it would feed back. If the
    /// process object is missing, refuse to start instead of risking that.
    private static func findOwnProcess() throws -> AudioObjectID {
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
        return ownProcess
    }

    private static func makeDescription(
        device: OutputDevice, scope: TapScope, excluding processes: [AudioObjectID]
    ) -> CATapDescription {
        let description = switch scope {
        case .allApps: CATapDescription(stereoGlobalTapButExcludeProcesses: processes)
        case .currentDevice: CATapDescription(excludingProcesses: processes, deviceUID: device.uid, stream: 0)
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
