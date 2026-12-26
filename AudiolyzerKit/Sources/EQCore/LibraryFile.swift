import Foundation

/// Keeps the preset library in a JSON file.
public struct LibraryFile: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    /// `~/Library/Application Support/Audiolyzer/library.json`
    public static var standard: LibraryFile {
        LibraryFile(url: .applicationSupportDirectory.appending(path: "Audiolyzer/library.json"))
    }

    /// Reads the library, or creates a new one if there is none yet.
    ///
    /// A file that cannot be read is moved aside and never overwritten, so nothing
    /// is lost if it is damaged or was written by a newer version. `setAside` then
    /// says where it went.
    public func load() -> (library: PresetLibrary, setAside: URL?) {
        guard let data = try? Data(contentsOf: url) else { return (PresetLibrary(), nil) }
        if let library = try? JSONDecoder().decode(PresetLibrary.self, from: data),
            library.version <= PresetLibrary.currentVersion {
            return (library, nil)
        }
        let name = "library-unreadable-\(UUID().uuidString.prefix(8)).json"
        let backup = url.deletingLastPathComponent().appending(path: name)
        try? FileManager.default.moveItem(at: url, to: backup)
        return (PresetLibrary(), backup)
    }

    public func save(_ library: PresetLibrary) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // Atomic, so a crash halfway leaves the old file intact.
        try encoder.encode(library).write(to: url, options: .atomic)
    }
}
