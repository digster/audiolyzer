import Foundation
import Testing

@testable import EQCore

@Suite struct PresetLibraryTests {
    private var library = PresetLibrary()
    private let xm5 = IncludedPresets.wh1000xm5

    @Test func includedXM5PresetIsTheAutoEqProfile() throws {
        #expect(xm5.settings.sounds(like: try AutoEqReference.settings()))
    }

    @Test func includedPresetsAreValid() {
        for preset in IncludedPresets.all { #expect(preset.settings == preset.settings.clamped) }
    }

    @Test func theXM5StartsWithItsPresetAndOthersFlat() {
        #expect(library.profile(uid: "a", name: "WH-1000XM5").presetID == xm5.id)
        #expect(library.profile(uid: "a", name: "Ana's wh-1000xm5").settings == xm5.settings)
        let speakers = library.profile(uid: "b", name: "MacBook Pro Speakers")
        #expect(speakers.presetID == nil && speakers.settings.isFlat)
    }

    @Test mutating func removingTheXM5PresetSticks() throws {
        library.select(xm5.id, uid: "used", name: "WH-1000XM5")
        library.remove(xm5.id)
        for uid in ["used", "never seen"] {
            let profile = library.profile(uid: uid, name: "WH-1000XM5")
            #expect(profile.presetID == nil && profile.settings.isFlat)
        }
        let restored = try JSONDecoder().decode(PresetLibrary.self, from: JSONEncoder().encode(library))
        #expect(restored.preset(xm5.id) == nil)
        #expect(restored.profile(uid: "used", name: "WH-1000XM5").settings.isFlat)
    }

    @Test mutating func editsBelongToOneDevice() {
        let id = library.add(name: "Mine", settings: .flat)
        library.select(id, uid: "a", name: "A")
        library.select(id, uid: "b", name: "B")
        library.edit(EQSettings(bands: [Band(frequency: 100, gain: 3)]), uid: "a", name: "A")
        #expect(library.hasUnsavedChanges(library.profile(uid: "a", name: "A")))
        #expect(!library.hasUnsavedChanges(library.profile(uid: "b", name: "B")))
        #expect(library.preset(id)?.settings.isFlat == true)
    }

    @Test mutating func savingAPresetUpdatesDevicesThatFollowIt() {
        let id = library.add(name: "Shared", settings: .flat)
        for uid in ["follows", "edited"] { library.select(id, uid: uid, name: uid) }
        let own = EQSettings(bands: [Band(frequency: 50, gain: 1)])
        library.edit(own, uid: "edited", name: "edited")
        let new = EQSettings(bands: [Band(frequency: 9_000, gain: -2)])
        library.update(id, settings: new)
        #expect(library.profile(uid: "follows", name: "").settings == new)
        #expect(library.profile(uid: "edited", name: "").settings == own)
    }

    @Test mutating func undoingAnEditByHandCountsAsUnchanged() throws {
        library.select(xm5.id, uid: "a", name: "A")
        // Reloading gives flat bands new IDs; only the sound should matter.
        var settings = xm5.settings
        for index in settings.bands.indices { settings.bands[index].id = UUID() }
        library.edit(settings, uid: "a", name: "A")
        #expect(!library.hasUnsavedChanges(library.profile(uid: "a", name: "A")))
        library.select(nil, uid: "b", name: "B")
        #expect(!library.hasUnsavedChanges(library.profile(uid: "b", name: "B")))
    }

    @Test mutating func namesStayUniqueAndNeverEmpty() {
        let first = library.add(name: "Rock", settings: .flat)
        let second = library.add(name: " rock ", settings: .flat)
        let blank = library.add(name: "  \n", settings: .flat)
        #expect(library.preset(second)?.name == "rock 2")
        #expect(library.preset(blank)?.name == "Untitled")
        library.rename(first, to: "Rock")
        #expect(library.preset(first)?.name == "Rock") // its own name is not a clash
        library.rename(second, to: "Rock")
        #expect(library.preset(second)?.name == "Rock 2")
    }

    @Test mutating func unknownPresetsAreHarmless() {
        let before = library
        library.remove(UUID())
        library.rename(UUID(), to: "x")
        library.update(UUID(), settings: .flat)
        #expect(library == before)
        library.select(UUID(), uid: "a", name: "A")
        #expect(library.profile(uid: "a", name: "A").presetID == nil)
    }

    @Test mutating func wildEditsAreClamped() {
        library.edit(EQSettings(bands: [Band(frequency: -5, gain: 1_000)]), uid: "a", name: "A")
        #expect(library.profile(uid: "a", name: "A").settings.bands[0].gain == 24)
    }
}

@Suite struct LibraryFileTests {
    private let folder = URL.temporaryDirectory.appending(path: "audiolyzer-tests-\(UUID().uuidString)")
    private var file: LibraryFile { LibraryFile(url: folder.appending(path: "sub/library.json")) }

    @Test func survivesSavingAndLoading() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var library = file.load().library
        library.add(name: "Mine", settings: EQSettings(bands: [Band(frequency: 77, gain: 1.5)], preamp: .manual(-2)))
        library.select(nil, uid: "a", name: "WH-1000XM5")
        try file.save(library)
        let loaded = file.load()
        #expect(loaded.library == library && loaded.setAside == nil)
    }

    @Test(arguments: ["not json", "{}", #"{"version":99,"presets":[],"devices":{}}"#])
    func keepsFilesItCannotRead(contents: String) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: file.url)
        let loaded = file.load()
        let backup = try #require(loaded.setAside)
        #expect(try String(contentsOf: backup, encoding: .utf8) == contents)
        #expect(loaded.library.presets.count == IncludedPresets.all.count)
    }
}
