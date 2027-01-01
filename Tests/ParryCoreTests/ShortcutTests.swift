import AppKit
import Carbon.HIToolbox
import Combine
import Testing
@testable import parry

@Test @MainActor func settingsResetKeepsCurrentShortcutWhenDefaultIsTaken() throws {
    _ = NSApplication.shared
    // Reserve the default in this process so Carbon rejects a second registration.
    let owner = HotKey()
    try #require(owner.register(.standard))
    defer { owner.unregister() }
    let store = TestDefaults()
    let custom = Shortcut(code: UInt32(kVK_ANSI_8), modifiers: UInt32(optionKey | cmdKey | controlKey | shiftKey))
    let reader = Reader(store: store)
    reader.finishRecording(custom)
    try #require(reader.preferences.shortcut == custom)
    reader.preferences.speed = 1.4
    var advertised = [Shortcut?]()
    reader.onStatusChange = { [weak reader] in advertised.append(reader?.registeredShortcut) }
    reader.beginRecording()
    #expect(advertised == [nil])
    reader.restoreDefaults()
    #expect(!reader.recording)
    #expect(reader.shortcutError == L("taken"))
    #expect(reader.registeredShortcut == custom)
    #expect(advertised.last == custom)
    var expected = Preferences()
    expected.shortcut = custom
    #expect(reader.preferences == expected)
    #expect(Preferences.load(from: store) == expected)

    owner.unregister()
    reader.restoreDefaults()
    #expect(reader.shortcutError == nil)
    #expect(advertised.last == .standard)
    #expect(reader.preferences == Preferences())
    #expect(Preferences.load(from: store) == Preferences())
}

@Test(arguments: [("US", kVK_ANSI_R, cmdKey, "⌘R"), ("Russian", kVK_ANSI_R, cmdKey, "⌘R"), ("Hebrew", kVK_ANSI_R, cmdKey, "⌘R"),
                  ("Dvorak", kVK_ANSI_R, cmdKey, "⌘P"), ("Russian", kVK_ANSI_R, optionKey, "⌥К"),
                  // This key has no letter while ⌘ is held.
                  ("RussianWin", kVK_ISO_Section, cmdKey, "⌘Ё")])
@MainActor func aShortcutHasTheLetterOfAMenuInEveryLayout(name: String, code: Int, modifiers: Int, label: String) throws {
    let filter = [kTISPropertyInputSourceID: "com.apple.keylayout.\(name)"] as CFDictionary
    let layout = try #require((TISCreateInputSourceList(filter, true).takeRetainedValue() as? [TISInputSource])?.first)
    #expect(Shortcut(code: UInt32(code), modifiers: UInt32(modifiers)).description(on: layout) == label)
}

@Test @MainActor func recordingRespectsMenuKeysWithoutRejectingSavedShortcuts() throws {
    let previous = NSApplication.shared.mainMenu
    defer { NSApp.mainMenu = previous }
    let menu = NSMenu(), edit = NSMenu()
    menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
    edit.addItem(withTitle: "Find", action: nil, keyEquivalent: "f").isHidden = true
    edit.addItem(withTitle: "Redo", action: nil, keyEquivalent: "Z")
    NSApp.mainMenu = menu

    let store = TestDefaults()
    let reader = Reader(store: store)
    func record(_ code: Int, _ key: String, _ plain: String, _ flags: NSEvent.ModifierFlags = .command) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: plain,
            isARepeat: false, keyCode: UInt16(code)))
        reader.beginRecording()
        NSApp.sendEvent(event)
    }
    // US, Russian and Dvorak-QWERTY ⌘ all send f with Command held.
    for (code, key, plain, flags) in [
        (kVK_ANSI_F, "f", "f", NSEvent.ModifierFlags.command),
        (kVK_ANSI_F, "f", "а", .command), (kVK_ANSI_F, "f", "u", .command),
        // Russian – PC ignores Command while Caps Lock is on.
        (kVK_ANSI_F, "А", "а", [.command, .capsLock]),
        (kVK_ANSI_Z, "Z", "Z", [.command, .shift]), (kVK_ANSI_Z, "z", "Z", [.command, .shift, .capsLock]),
        // The buttons in the parrot's menu
        (kVK_ANSI_P, "p", "p", .command), (kVK_ANSI_S, "s", "ы", .command), (kVK_ANSI_S, "Ы", "ы", [.command, .capsLock])
    ] {
        try record(code, key, plain, flags)
        #expect(reader.shortcutError == L("taken"))
        #expect(reader.registeredShortcut == .standard)
        #expect(Preferences.load(from: store).shortcut == .standard)
    }
    // Dvorak-QWERTY ⌘ types f on the physical Y key until Command is held.
    try record(kVK_ANSI_Y, "y", "f")
    #expect(reader.shortcutError == nil)
    #expect(reader.registeredShortcut?.code == UInt32(kVK_ANSI_Y))
    try record(kVK_ANSI_S, "S", "S", [.command, .shift])
    #expect(reader.registeredShortcut == Shortcut(code: UInt32(kVK_ANSI_S), modifiers: UInt32(cmdKey | shiftKey)))
    reader.preferences.shortcut = Shortcut(code: UInt32(kVK_ANSI_F), modifiers: UInt32(cmdKey))
    let saved = Reader(store: store)
    saved.beginRecording()
    saved.finishRecording()
    #expect(saved.registeredShortcut == reader.preferences.shortcut)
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

@Test @MainActor func recordingAcceptsFunctionKeysAndEscapeOrSpaceWithAModifier() throws {
    _ = NSApplication.shared
    func event(_ code: Int, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true))
        key.flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
        return try #require(NSEvent(cgEvent: key))
    }
    for (code, flags, modifiers, name) in [
        (kVK_F1, .function, 0, "F1"), (kVK_F11, .function, 0, "F11"), (kVK_F17, .function, 0, "F17"), (kVK_F20, .function, 0, "F20"),
        (kVK_F5, [.function, .shift], shiftKey, "⇧F5"), (kVK_F13, [.function, .control, .command], controlKey | cmdKey, "⌃⌘F13"),
        (kVK_Escape, .option, optionKey, "⌥Esc")
    ] as [(Int, NSEvent.ModifierFlags, Int, String)] {
        let shortcut = try #require(Shortcut(event: event(code, flags)))
        #expect(shortcut == Shortcut(code: UInt32(code), modifiers: UInt32(modifiers)))
        #expect(shortcut.description == name)
    }
    // The name of Space depends on the language.
    let space = try #require(Shortcut(event: event(kVK_Space, [.control, .shift])))
    #expect(space == Shortcut(code: UInt32(kVK_Space), modifiers: UInt32(controlKey | shiftKey)))
    #expect(space.description.last?.isWhitespace == false)
    for flags in [[], .shift] as [NSEvent.ModifierFlags] {
        for code in [kVK_Escape, kVK_Space, kVK_ANSI_A] { #expect(try Shortcut(event: event(code, flags)) == nil) }
    }
    for code in [kVK_LeftArrow, kVK_Tab] { #expect(try Shortcut(event: event(code, .option)) == nil) }

    let reader = Reader(store: TestDefaults())
    reader.beginRecording()
    NSApp.sendEvent(try event(kVK_Space, []))
    #expect(reader.recording && reader.shortcutError == L("invalid"))
    NSApp.sendEvent(try event(kVK_F19, .function))
    // Another app on this Mac can already use F19.
    #expect(reader.registeredShortcut?.code == UInt32(kVK_F19) || reader.shortcutError == L("taken"))
    let registered = reader.registeredShortcut
    for flags in [[], .shift] as [NSEvent.ModifierFlags] {
        reader.beginRecording()
        NSApp.sendEvent(try event(kVK_Escape, flags))
        #expect(!reader.recording && reader.shortcutError == nil)
        #expect(reader.registeredShortcut == registered)
    }
}

@Test func menuStatusShowsOnlyUsableShortcutsAndPrioritizesReading() {
    let keys = "⌥⌘R"
    let failure = MenuStatus(reading: false, recording: false, accessWarning: L("missing"), shortcut: nil, feedback: nil)
    #expect(failure.shortcutUnavailable)
    #expect(!failure.needsAccess)
    #expect(failure.title == "parry · " + L("taken"))
    #expect(failure.toolTip == failure.title)
    #expect(failure.readNow == L("readNow"))

    let recording = MenuStatus(reading: false, recording: true, accessWarning: nil, shortcut: nil, feedback: nil)
    #expect(!recording.shortcutUnavailable)
    #expect(recording.title == "parry · " + L("press"))
    #expect(recording.readNow == L("readNow"))

    let reading = MenuStatus(reading: true, recording: false, accessWarning: L("missing"), shortcut: nil, feedback: L("empty"))
    #expect(!reading.shortcutUnavailable)
    #expect(!reading.needsAccess)
    #expect(reading.title == "parry · " + L("reading"))
    #expect(reading.toolTip == reading.title)

    let paused = MenuStatus(reading: true, paused: true, recording: false, accessWarning: L("missing"), shortcut: nil, feedback: nil)
    #expect(!paused.shortcutUnavailable && !paused.needsAccess)
    #expect(paused.title == "parry · " + L("paused"))
    #expect([failure, reading, paused].map(\.symbol) == [nil, "waveform", "pause.fill"])

    let ready = MenuStatus(reading: false, recording: false, accessWarning: nil, shortcut: keys, feedback: nil)
    #expect(ready.title == "parry · " + L("ready"))
    #expect(!ready.needsAccess)
    #expect(ready.toolTip.contains(keys))
    #expect(ready.readNow.contains(keys))
    let denied = MenuStatus(reading: false, recording: false, accessWarning: L("missing"), shortcut: keys, feedback: L("empty"))
    #expect(denied.title == "parry · " + L("missing"))
    #expect(denied.needsAccess)
    #expect(!denied.shortcutUnavailable)
    let feedback = MenuStatus(reading: false, recording: false, accessWarning: nil, shortcut: keys, feedback: L("empty"))
    #expect(feedback.title == "parry · " + L("empty"))
}

@Test @MainActor func unavailableShortcutIsNotAdvertisedUntilRegistrationSucceeds() throws {
    _ = NSApplication.shared
    let store = TestDefaults()
    let custom = Shortcut(code: UInt32(kVK_ANSI_7), modifiers: UInt32(optionKey | cmdKey | controlKey | shiftKey))
    let owner = HotKey()
    try #require(owner.register(custom))
    defer { owner.unregister() }

    let reader = Reader(store: store)
    reader.preferences.shortcut = custom
    var prompts = [String]()
    let observer = reader.shortcutPrompts.sink { prompts.append($0) }
    defer { observer.cancel() }
    reader.beginRecording()
    #expect(prompts == [L("press")])
    for (key, repeated) in [("s", false), ("s", true), ("b", false)] {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key,
            isARepeat: repeated, keyCode: UInt16(key == "s" ? kVK_ANSI_S : kVK_ANSI_B)))
        NSApp.sendEvent(event)
    }
    #expect(prompts == [L("press"), L("invalid"), L("invalid")])
    reader.finishRecording()
    #expect(prompts == [L("press"), L("invalid"), L("invalid"), L("taken")])
    #expect(reader.shortcutError == L("taken"))
    #expect(reader.registeredShortcut == nil)
    owner.unregister()
    reader.finishRecording(custom)
    #expect(reader.registeredShortcut == custom)
    #expect(prompts.count == 4)
}

@Test @MainActor func refocusingSettingsRecoversAnUnavailableShortcut() throws {
    _ = NSApplication.shared
    let app = AppDelegate()
    let reader = app.reader
    let saved = reader.preferences.shortcut
    let owner = HotKey()
    try #require(owner.register(saved))
    defer { owner.unregister() }
    let focus = Notification(name: NSWindow.didBecomeKeyNotification)
    reader.beginRecording()
    reader.finishRecording()
    app.windowDidBecomeKey(focus)
    #expect(reader.shortcutError == L("taken"))
    #expect(reader.registeredShortcut == nil)

    owner.unregister()
    var advertised: Shortcut?
    reader.onStatusChange = { [weak reader] in advertised = reader?.registeredShortcut }
    app.windowDidBecomeKey(focus)
    #expect(reader.shortcutError == nil)
    #expect(reader.registeredShortcut == saved)
    #expect(advertised == saved)
    reader.beginRecording()
    app.windowDidBecomeKey(focus)
    #expect(reader.recording)
    #expect(reader.registeredShortcut == nil)
    reader.finishRecording()
}

@Test @MainActor func hotKeyRespectsExclusiveRegistrationsInOtherApps() async throws {
    _ = NSApplication.shared
    let binding = Shortcut(code: UInt32(kVK_ANSI_9), modifiers: UInt32(optionKey | cmdKey | controlKey | shiftKey))
    let id = EventHotKeyID(signature: 0x54455354, id: 1)
    for exclusive in [false, true] {
        var owner: EventHotKeyRef?
        let options = exclusive ? UInt32(kEventHotKeyExclusive) : 0
        try #require(RegisterEventHotKey(binding.code, binding.modifiers, id, GetApplicationEventTarget(), options, &owner) == noErr)
        defer { UnregisterEventHotKey(owner) }
        // In the same process Carbon rejects even a shared registration.
        await #expect(processExitsWith: .success) { [binding = binding as Shortcut, exclusive = exclusive as Bool] in
            await MainActor.run {
                _ = NSApplication.shared
                if HotKey().register(binding) == exclusive { exit(1) }
            }
        }
    }
}
