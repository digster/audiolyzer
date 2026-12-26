import CoreAudio
import Foundation

/// A failed Core Audio call, with the step that failed and its status code.
struct HALError: Error, CustomStringConvertible {
    let operation: String
    let status: OSStatus

    /// Core Audio statuses are usually four packed ASCII characters.
    var description: String {
        let bytes = withUnsafeBytes(of: status.bigEndian, Array.init)
        let isText = bytes.allSatisfy { (32..<127).contains($0) }
        let code = isText ? "'\(String(decoding: bytes, as: UTF8.self))'" : "\(status)"
        return "\(operation) failed (\(code))"
    }

    static func check(_ status: OSStatus, _ operation: @autoclosure () -> String) throws {
        guard status == noErr else { throw HALError(operation: operation(), status: status) }
    }
}

/// Typed property access for any Core Audio object (device, tap, process).
struct HALObject: Hashable, Sendable {
    let id: AudioObjectID

    static let system = HALObject(id: AudioObjectID(kAudioObjectSystemObject))

    static func address(
        _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    func value<T: BitwiseCopyable>(
        _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        initial: T
    ) throws -> T {
        var address = Self.address(selector, scope)
        var result = initial
        var size = UInt32(MemoryLayout<T>.size)
        try HALError.check(AudioObjectGetPropertyData(id, &address, 0, nil, &size, &result), "Reading \(selector.text)")
        return result
    }

    func string(_ selector: AudioObjectPropertySelector) throws -> String {
        var address = Self.address(selector)
        var result: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        try HALError.check(AudioObjectGetPropertyData(id, &address, 0, nil, &size, &result), "Reading \(selector.text)")
        // The HAL hands over ownership of the string.
        return result?.takeRetainedValue() as String? ?? ""
    }

    func objects(
        _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) throws -> [HALObject] {
        var address = Self.address(selector, scope)
        var size: UInt32 = 0
        try HALError.check(AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size), "Sizing \(selector.text)")
        guard size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        try HALError.check(AudioObjectGetPropertyData(id, &address, 0, nil, &size, &ids), "Reading \(selector.text)")
        // The list may have shrunk between the two calls.
        return ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).map(HALObject.init)
    }

    func set<T: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, to newValue: T) throws {
        var address = Self.address(selector)
        var value = newValue
        try HALError.check(
            AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value),
            "Setting \(selector.text)")
    }

    /// Total channels across all streams on the input or output side.
    func channelCount(scope: AudioObjectPropertyScope) throws -> Int {
        var address = Self.address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        try HALError.check(AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size), "Sizing the stream layout")
        guard size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        try HALError.check(AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw), "Reading the stream layout")
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

extension AudioObjectPropertySelector {
    /// The selector as its four-character code, e.g. `nsrt`.
    fileprivate var text: String { String(decoding: withUnsafeBytes(of: bigEndian, Array.init), as: UTF8.self) }
}

/// Calls back whenever a property changes, until it is released.
final class PropertyListener: @unchecked Sendable { // immutable after init
    private let object: HALObject
    private let selector: AudioObjectPropertySelector
    private let queue: DispatchQueue
    private let block: AudioObjectPropertyListenerBlock

    init?(
        _ object: HALObject, _ selector: AudioObjectPropertySelector, queue: DispatchQueue,
        onChange: @escaping @Sendable () -> Void
    ) {
        self.object = object
        self.selector = selector
        self.queue = queue
        block = { _, _ in onChange() }
        var address = HALObject.address(selector)
        guard AudioObjectAddPropertyListenerBlock(object.id, &address, queue, block) == noErr else { return nil }
    }

    deinit {
        var address = HALObject.address(selector)
        AudioObjectRemovePropertyListenerBlock(object.id, &address, queue, block)
    }
}
