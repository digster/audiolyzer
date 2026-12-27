import Foundation

/// Settings that are never written to disk.
nonisolated final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    private var fallbacks: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] ?? fallbacks[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func set(_ value: Int, forKey key: String) { values[key] = value }
    override func bool(forKey key: String) -> Bool { object(forKey: key) as? Bool ?? false }
    override func integer(forKey key: String) -> Int { object(forKey: key) as? Int ?? 0 }
    override func string(forKey key: String) -> String? { object(forKey: key) as? String }
    override func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
    override func register(defaults: [String: Any]) { fallbacks.merge(defaults) { $1 } }
}
