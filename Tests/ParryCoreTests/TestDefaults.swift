import Foundation

/// Preferences for one test, kept in memory. A real suite would leave a file
/// in ~/Library/Preferences, even after removePersistentDomain.
final class TestDefaults: UserDefaults {
    private var values: [String: Any] = [:]

    override func object(forKey key: String) -> Any? { values[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values[key] = nil }
}
