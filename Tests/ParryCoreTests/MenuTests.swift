import AppKit
import Carbon.HIToolbox
import Testing
@testable import ParryCore
@testable import parry

/// The parrot's menu, with a voice that never answers.
@MainActor private final class Menu {
    let reader: Reader, menu = NSMenu()
    private let app: AppDelegate, helper: FakeHelper

    init(checkAccess: @escaping (String?) -> Bool = { _ in true }) throws {
        _ = NSApplication.shared
        helper = try FakeHelper("cat > /dev/null")
        reader = Reader(store: TestDefaults(.kokoro), checkAccess: checkAccess, speech: SpeechEngine(files: helper.files))
        app = AppDelegate(reader: reader)
        open()
    }

    func open() { app.menuNeedsUpdate(menu) }

    func close() {
        reader.stop()
        helper.remove()
    }

    private var row: StatusRow? { menu.items.first?.view as? StatusRow }
    var buttons: [MenuButton] { row?.views(in: .trailing).last?.subviews.compactMap { $0 as? MenuButton } ?? [] }
    private var texts: [NSTextField] { (row?.views ?? []).compactMap { $0 as? NSTextField }.filter { !$0.stringValue.isEmpty } }
    /// The texts and symbols from the leading side, and the other items
    var contents: [String] {
        texts.map(\.stringValue) + buttons.map(symbol) + menu.items.filter { !$0.isHidden && $0.view == nil }.map(\.title)
    }
    /// The texts that VoiceOver finds: the name of the first item, and those in it
    var spoken: [String] { [menu.items[0].title] + texts.filter { $0.cell?.isAccessibilityElement() == true }.map(\.stringValue) }

    private func symbol(of button: MenuButton) -> String {
        ["play.fill", "pause.fill", "stop.fill"].first {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)?.tiffRepresentation == button.image?.tiffRepresentation
        } ?? ""
    }

    func press(_ key: String) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0))
        // An open menu ignores the shortcuts of other hidden items.
        #expect(menu.items.allSatisfy { !$0.isHidden || $0.allowsKeyEquivalentWhenHidden })
        #expect(menu.performKeyEquivalent(with: event))
    }
}

@Test @MainActor func menuButtonsFollowTheReading() async throws {
    let menu = try Menu(), reader = menu.reader
    defer { menu.close() }
    let shortcut = Shortcut(code: UInt32(kVK_ANSI_6), modifiers: UInt32(optionKey | cmdKey | controlKey | shiftKey))
    reader.finishRecording(shortcut)
    func shows(_ contents: [String], _ labels: [String]) throws {
        menu.open()
        let controls = reader.canPause ? ["previousSentence", "nextSentence", "slower", "faster"].map(L) + [""] : []
        #expect(menu.contents == contents + controls + [L("hover"), "", L("settings"), L("quit")])
        #expect(menu.spoken == contents.filter { !$0.hasSuffix(".fill") })
        #expect(menu.buttons.map(\.toolTip) == labels)
        for (button, label) in zip(menu.buttons, labels) { #expect(label.hasPrefix(try #require(button.accessibilityLabel()) + " (⌘")) }
    }
    func start() { reader.lookup(for: .shortcut) { .found(Passage(text: "Parrot")) } }
    let (pause, resume, stop) = (L("pause") + " (⌘P)", L("resume") + " (⌘P)", L("stop") + " (⌘S)")

    try shows([L("ready"), shortcut.description, "play.fill"], [L("readNow") + " (⌘P)"])
    start()
    try shows([L("reading"), "stop.fill"], [stop])
    #expect(try await eventually { reader.canPause })
    for useKeys in [true, false] {
        try shows([L("reading"), "pause.fill", "stop.fill"], [pause, stop])
        if useKeys { try menu.press("p") } else { menu.buttons[0].performClick(nil) }
        #expect(reader.isPaused)
        try shows([L("paused"), "play.fill", "stop.fill"], [resume, stop])
        if useKeys { try menu.press("p") } else { menu.buttons[0].performClick(nil) }
        #expect(reader.canPause && !reader.isPaused)
        menu.open()
        if useKeys { try menu.press("s") } else { menu.buttons[1].performClick(nil) }
        #expect(reader.active == nil)
        start()
        #expect(try await eventually { reader.canPause })
    }
    reader.stop()
    reader.lookup(for: .shortcut) { .unavailable }
    #expect(try await eventually { reader.notice.text == L("empty") })
    // The pointer has it already.
    try shows([L("ready"), shortcut.description, "play.fill"], [L("readNow") + " (⌘P)"])
}

@Test @MainActor func menuHasTheControlsOfTheBannerAlsoWithoutIt() async throws {
    let menu = try Menu(), reader = menu.reader, text = "It rained. The river rose. We slept."
    defer { menu.close() }
    let titles = ["previousSentence", "nextSentence", "slower", "faster"].map(L)
    var enabled: [Bool] { titles.map { title in menu.menu.items.first { $0.title == title }?.action != nil } }
    var word: String? { reader.marked?.range.map((text as NSString).substring) }
    reader.preferences.banner = false
    reader.preferences.speed = 1.4
    // The banner never shows for a sample.
    reader.preview()
    menu.open()
    #expect(reader.canPause && !menu.menu.items.contains { titles.contains($0.title) })
    reader.stop()
    reader.lookup(for: .hover) { .found(Passage(text: text)) }
    try #require(try await eventually { reader.canPause })
    for (key, expected) in [("]", "The"), ("]", "We"), ("[", "The")] {
        menu.open()
        #expect(enabled == [true, true, true, true])
        try menu.press(key)
        #expect(word == expected && reader.active == .shortcut)
    }
    for (key, speed) in [("+", 1.5), ("=", 1.6), ("-", 1.5)] {
        menu.open()
        try menu.press(key)
        #expect(reader.speed == speed && reader.preferences.speed == 1.4)
    }
    func pressUntilTheEnd(_ key: String) throws {
        for _ in 0..<20 {
            menu.open()
            try menu.press(key)
        }
    }
    try pressUntilTheEnd("+")
    menu.open()
    #expect(enabled == [true, true, true, false])
    // A paused reading stays paused.
    reader.togglePause()
    try pressUntilTheEnd("-")
    menu.open()
    #expect(reader.speed == 0.6 && reader.isPaused && enabled == [true, true, false, true])
}

@Test(arguments: [true, false]) @MainActor func readingWaitsUntilTheMenuHasClosed(useKeys: Bool) async throws {
    let menu = try Menu(), reader = menu.reader
    defer { menu.close() }
    reader.finishRecording(Shortcut(code: UInt32(kVK_ANSI_6), modifiers: UInt32(optionKey | cmdKey | controlKey | shiftKey)))
    menu.open()
    var starts = false
    reader.onStatusChange = { starts = true }
    let startsEarly = try await withCheckedThrowingContinuation { result in
        // As in a menu, blocks of the main queue can run during this one.
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                result.resume(with: Result {
                    if useKeys { try menu.press("p") } else { menu.buttons[0].performClick(nil) }
                    CFRunLoopRunInMode(CFRunLoopMode(RunLoop.Mode.eventTracking.rawValue as CFString), 0.2, false)
                    return starts
                })
            }
        }
    }
    #expect(!startsEarly)
    #expect(try await eventually { starts })
}

@Test @MainActor func menuProblemsStayTextThatYouCanClick() throws {
    let menu = try Menu()
    defer { menu.close() }
    #expect(menu.contents == ["parry · " + L("taken"), "", L("readNow"), L("hover"), "", L("settings"), L("quit")])
    #expect(menu.menu.items[0].action == Selector(("showShortcutSettings")))
    let denied = try Menu(checkAccess: { _ in false })
    defer { denied.close() }
    denied.reader.finishRecording(Shortcut(code: UInt32(kVK_ANSI_6), modifiers: UInt32(optionKey | cmdKey | controlKey | shiftKey)))
    denied.open()
    #expect(denied.contents.first == "parry · " + L("missing"))
    #expect(denied.menu.items[0].action == Selector(("showPermissions")))
}

@Test @MainActor func everyMessageFitsBesideTheButtons() throws {
    _ = NSApplication.shared
    let folders = try FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "lproj" }
    for language in folders.map({ $0.deletingPathExtension().lastPathComponent }) {
        let translation = try translationTable(language)
        for key in ["ready", "press", "reading", "paused", "empty", "failed"] {
            let buttons = ["Pause", "Stop"].map { MenuButton("pause.fill", for: NSMenuItem(title: $0, action: nil, keyEquivalent: "p")) }
            let row = StatusRow(try #require(translation[key]), shortcut: nil, buttons: buttons)
            #expect(row.frame.width >= row.fittingSize.width, "\(language) \(key)")
            row.layoutSubtreeIfNeeded()
            for button in buttons { #expect(button.frame.width == 26 && row.bounds.contains(button.convert(button.bounds, to: row))) }
        }
    }
}

@Test @MainActor func aReleaseOnlyClicksTheButtonUnderIt() async throws {
    let target = Target(), item = NSMenuItem(title: "Pause", action: #selector(Target.act), keyEquivalent: "p")
    item.target = target
    let button = MenuButton("pause.fill", for: item)
    button.frame = CGRect(x: 0, y: 0, width: 26, height: 26)
    for (x, clicks) in [(13, 1), (27, 1), (25, 2)] {
        button.mouseUp(with: try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: CGPoint(x: x, y: 13), modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)))
        try await Task.sleep(for: .milliseconds(200))
        #expect(target.clicks == clicks)
    }
}

private final class Target: NSObject {
    var clicks = 0
    @objc func act() { clicks += 1 }
}
