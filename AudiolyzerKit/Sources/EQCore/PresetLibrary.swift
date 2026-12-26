import Foundation

public struct Preset: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var settings: EQSettings
    /// Where the settings came from, shown as a credit.
    public var source: String?

    public init(id: UUID = UUID(), name: String, settings: EQSettings, source: String? = nil) {
        self.id = id
        self.name = name
        self.settings = settings
        self.source = source
    }
}

/// The sound of one output device.
public struct DeviceProfile: Codable, Equatable, Sendable {
    public var name: String
    /// The preset this started from. Nil means flat.
    public var presetID: UUID?
    /// What actually plays, including edits not saved to the preset.
    public var settings: EQSettings
}

/// All presets, and which one each output device uses.
///
/// Included presets are only added when the library is first created. After that
/// they are ordinary presets, so a removed one never comes back by itself.
public struct PresetLibrary: Codable, Equatable, Sendable {
    static let currentVersion = 1

    let version: Int
    public private(set) var presets: [Preset]
    /// Keyed by the device's unique ID. Holds only devices that were changed.
    public private(set) var devices: [String: DeviceProfile]

    public init(presets: [Preset] = IncludedPresets.all) {
        version = Self.currentVersion
        self.presets = presets
        devices = [:]
    }

    public func preset(_ id: UUID?) -> Preset? { presets.first { $0.id == id } }

    // MARK: Devices

    /// The device's sound, or a sensible start for one that has never been seen.
    public func profile(uid: String, name: String) -> DeviceProfile {
        if let known = devices[uid] { return known }
        let preset = IncludedPresets.defaultPreset(forDeviceNamed: name).flatMap(preset)
        return DeviceProfile(name: name, presetID: preset?.id, settings: preset?.settings ?? .flat)
    }

    public func hasUnsavedChanges(_ profile: DeviceProfile) -> Bool {
        !profile.settings.sounds(like: preset(profile.presetID)?.settings ?? .flat)
    }

    /// Switches a device to a preset, or to flat with nil. Drops unsaved edits.
    public mutating func select(_ presetID: UUID?, uid: String, name: String) {
        let preset = preset(presetID)
        devices[uid] = DeviceProfile(name: name, presetID: preset?.id, settings: preset?.settings ?? .flat)
    }

    public mutating func edit(_ settings: EQSettings, uid: String, name: String) {
        var profile = profile(uid: uid, name: name)
        profile.settings = settings.clamped
        devices[uid] = profile
    }

    // MARK: Presets

    /// Adds a preset, making its name unique, and returns its ID.
    @discardableResult
    public mutating func add(name: String, settings: EQSettings, source: String? = nil) -> UUID {
        let preset = Preset(name: uniqueName(name), settings: settings.clamped, source: source)
        presets.append(preset)
        return preset.id
    }

    /// Overwrites a preset. Devices that use it unchanged follow along; devices
    /// with their own edits keep them.
    public mutating func update(_ id: UUID, settings: EQSettings) {
        guard let index = presets.firstIndex(where: { $0.id == id }) else { return }
        let old = presets[index].settings
        presets[index].settings = settings.clamped
        for (uid, profile) in devices where profile.presetID == id && profile.settings.sounds(like: old) {
            devices[uid]?.settings = settings.clamped
        }
    }

    public mutating func rename(_ id: UUID, to name: String) {
        guard let index = presets.firstIndex(where: { $0.id == id }) else { return }
        presets[index].name = uniqueName(name, ignoring: id)
    }

    /// Removes a preset. Devices that used it go back to flat.
    public mutating func remove(_ id: UUID) {
        presets.removeAll { $0.id == id }
        for (uid, profile) in devices where profile.presetID == id {
            devices[uid] = DeviceProfile(name: profile.name, presetID: nil, settings: .flat)
        }
    }

    /// "Rock", then "Rock 2", "Rock 3" and so on.
    private func uniqueName(_ name: String, ignoring id: UUID? = nil) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "Untitled" : trimmed
        let taken = Set(presets.filter { $0.id != id }.map { $0.name.lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        return (2...).lazy.map { "\(base) \($0)" }.first { !taken.contains($0.lowercased()) }!
    }
}

extension EQSettings {
    /// Compares what is heard and ignores the bands' internal IDs.
    public func sounds(like other: EQSettings) -> Bool {
        func stripped(_ settings: EQSettings) -> [Band] {
            settings.bands.map { band in
                var band = band
                band.id = UUID(uuid: UUID_NULL)
                return band
            }
        }
        return preamp == other.preamp && stripped(self) == stripped(other)
    }
}

public enum IncludedPresets {
    public static let wh1000xm5 = Preset(
        id: UUID(uuidString: "5D3E9D0A-6C1B-4B7E-9C55-1000A0000005")!,
        name: "Sony WH-1000XM5",
        settings: EQSettings(bands: [
            Band(kind: .lowShelf, frequency: 105, gain: -3.2, q: 0.7),
            Band(frequency: 2_448, gain: 6.9, q: 2.46),
            Band(frequency: 173, gain: -5.6, q: 0.96),
            Band(frequency: 3_028, gain: -5.4, q: 2.03),
            Band(frequency: 1_327, gain: 3.3, q: 0.58),
            Band(kind: .highShelf, frequency: 10_000, gain: 4.9, q: 0.7),
            Band(frequency: 6_110, gain: -2.3, q: 5.81),
            Band(frequency: 875, gain: -1.2, q: 4.07),
            Band(frequency: 1_197, gain: 1, q: 3.28),
            Band(frequency: 63, gain: 0.4, q: 2.13),
        ]),
        source: "AutoEq, measured by oratory1990")

    public static let all = [
        wh1000xm5,
        Preset(name: "Bass Boost", settings: EQSettings(bands: [Band(kind: .lowShelf, frequency: 100, gain: 5, q: 0.7)])),
        Preset(name: "Treble Boost", settings: EQSettings(bands: [Band(kind: .highShelf, frequency: 6_000, gain: 4, q: 0.7)])),
        Preset(
            name: "Voice Clarity",
            settings: EQSettings(bands: [
                Band(kind: .highPass, frequency: 80, q: 0.7), Band(frequency: 250, gain: -2.5, q: 1),
                Band(frequency: 3_000, gain: 4, q: 0.9),
            ])),
    ]

    /// Headphones that come with a matching preset get it the first time they are used.
    static func defaultPreset(forDeviceNamed name: String) -> UUID? {
        name.localizedCaseInsensitiveContains("WH-1000XM5") ? wh1000xm5.id : nil
    }
}
