import AppKit
import Carbon.HIToolbox
import Testing
@testable import parry

@Test @MainActor func settingsResetKeepsCurrentShortcutWhenDefaultIsTaken() throws {
    _ = NSApplication.shared
    // Reserve the default in this process so Carbon rejects a second registration.
    let owner = HotKey()
    try #require(owner.register(.standard))
    defer { owner.unregister() }
    let suite = UUID().uuidString
    let store = try #require(UserDefaults(suiteName: suite))
    defer { store.removePersistentDomain(forName: suite) }
    let custom = Shortcut(code: UInt32(kVK_ANSI_8), modifiers: UInt32(optionKey | cmdKey | controlKey | shiftKey))
    let reader = Reader(store: store)
    reader.finishRecording(custom)
    try #require(reader.preferences.shortcut == custom)
    reader.preferences.speed = 1.4
    reader.beginRecording()
    reader.restoreDefaults()
    #expect(!reader.recording)
    #expect(reader.shortcutError == L("taken"))
    var expected = Preferences()
    expected.shortcut = custom
    #expect(reader.preferences == expected)
    #expect(Preferences.load(from: store) == expected)

    owner.unregister()
    reader.restoreDefaults()
    #expect(reader.shortcutError == nil)
    #expect(reader.preferences == Preferences())
    #expect(Preferences.load(from: store) == Preferences())
}

/// Test directly against the test process's Carbon application target. No
/// keyboard input is posted to other applications on the test machine.
@Test @MainActor func hotKeyHandlesOnlyItsOwnApplicationEvent() throws {
    _ = NSApplication.shared
    let key = HotKey()
    let binding = Shortcut(code: UInt32(kVK_ANSI_9), modifiers: UInt32(optionKey | cmdKey | controlKey | shiftKey))
    var calls = 0
    key.action = { calls += 1 }
    try #require(key.register(binding))
    defer { key.unregister() }
    func deliver(_ signature: UInt32) throws {
        var event: EventRef?
        try #require(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
                                 0, EventAttributes(kEventAttributeNone), &event) == noErr)
        guard let event else { Issue.record("Missing event"); return }
        defer { ReleaseEvent(event) }
        var id = EventHotKeyID(signature: signature, id: 1)
        try #require(SetEventParameter(event, EventParamName(kEventParamDirectObject),
                                      EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id) == noErr)
        SendEventToEventTarget(event, GetApplicationEventTarget())
    }
    try deliver(0x00000000)
    #expect(calls == 0)
    try deliver(0x50525259)
    #expect(calls == 1)
    key.unregister()
    #expect(key.register(binding))
}
