import Foundation
import ParryCore
@testable import parry

/// Preferences for one test, kept in memory. A real suite would leave a file
/// in ~/Library/Preferences, even after removePersistentDomain.
final class TestDefaults: UserDefaults {
    private var values: [String: Any] = [:]

    /// Kokoro is silent with a FakeHelper. Mac voices aren't.
    convenience init(_ provider: SpeechProvider) {
        self.init()
        var preferences = Preferences()
        preferences.provider = provider
        preferences.save(to: self)
    }

    override func object(forKey key: String) -> Any? { values[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values[key] = nil }
}
