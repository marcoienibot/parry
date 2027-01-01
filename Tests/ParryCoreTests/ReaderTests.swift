import AppKit
import Carbon.HIToolbox
import os
@testable import ParryCore
import Testing
@testable import parry

@Test func captureDetailFollowsHighlightScope() {
    #expect(Scope.word.captureDetail == .words)
    #expect(Scope.line.captureDetail == .lines)
    #expect(Scope.off.captureDetail == .lines)
}

@available(macOS 27.3, *)
@Test @MainActor func accessibilityStepsTrackChangesBetweenSelectedAppsAndFullAccess() {
    _ = NSApplication.shared
    var trusted = false
    var full = false
    let reader = Reader(checkAccess: { id in
        guard let id else { return trusted }
        #expect(id == kAXTrustedCheckTargetAllApplications as String)
        return full
    })
    #expect(reader.permissionSteps(.access) == L("accessSteps"))

    trusted = true
    reader.refreshPermissions()
    #expect(reader.allowed(.access))
    #expect(reader.permissionSteps(.access) == L("addAppsSteps"))

    full = true
    reader.refreshPermissions()
    #expect(reader.allowed(.access))
    #expect(reader.permissionSteps(.access) == nil)

    full = false
    reader.refreshPermissions()
    #expect(reader.permissionSteps(.access) == L("addAppsSteps"))
}

@Test @MainActor func onlySomeoneWhoKnowsParryIsToldToRemoveItsOldEntry() {
    _ = NSApplication.shared
    let store = TestDefaults()
    var trusted = false
    func isTold(_ reader: Reader) -> Bool { reader.permissionSteps(.access)?.hasPrefix(L("oldEntry") + "\n") == true }
    #expect(!isTold(Reader(store: store, checkAccess: { _ in trusted })))
    store.set(true, forKey: "introduced")
    let updated = Reader(store: store, checkAccess: { _ in trusted })
    #expect(isTold(updated))
    #expect(updated.allowed(.screen) || updated.permissionSteps(.screen)?.hasPrefix(L("oldEntry")) == true)
    trusted = true
    updated.refreshPermissions()
    #expect(updated.allowed(.access) && !isTold(updated))
}

@Test @MainActor func shortcutIdentifiesDeniedAppAndRechecksItWhenReturningFromSettings() {
    _ = NSApplication.shared
    let safari = ReadingTarget(bundleID: "com.apple.Safari", name: "Safari")
    var safariAllowed = false
    let reader = Reader(checkAccess: { id in id != safari.bundleID || safariAllowed })
    var shown = [ReadingTarget]()
    reader.showPermissions = {
        if let app = reader.deniedApp { shown.append(app) }
    }
    defer { reader.showPermissions = nil }

    #expect(reader.allowed(.access))
    #expect(!reader.canRead(safari, trigger: .shortcut))
    #expect(shown == [safari])
    #expect(!reader.allowed(.access))
    #expect(reader.accessWarning == safari.warning)
    if #available(macOS 27.3, *) {
        #expect(reader.permissionSteps(.access) == String(format: L("appAccessSteps"), safari.name))
    }
    reader.refreshPermissions()
    #expect(reader.deniedApp == safari)

    safariAllowed = true
    reader.refreshPermissions()
    #expect(reader.accessWarning == nil)
    #expect(reader.allowed(.access))
    #expect(reader.canRead(safari, trigger: .shortcut))
    #expect(shown == [safari])
}

@Test @MainActor func systemSettingsHoverPreservesTheAppBeingAuthorized() {
    _ = NSApplication.shared
    let safari = ReadingTarget(bundleID: "com.apple.Safari", name: "Safari")
    let settings = ReadingTarget(bundleID: "com.apple.systempreferences", name: "System Settings")
    let helper = ReadingTarget(bundleID: "test.auth", name: "Authentication", isRegular: false)
    var safariAllowed = false
    let reader = Reader(checkAccess: { $0 == nil || ($0 == safari.bundleID && safariAllowed) })
    #expect(!reader.canRead(safari, trigger: .shortcut))
    #expect(!reader.canRead(settings, trigger: .hover))
    #expect(reader.deniedApp == safari)
    #expect(!reader.canRead(helper, trigger: .hover))
    #expect(reader.deniedApp == safari)
    #expect(!reader.canRead(nil, trigger: .hover))
    #expect(reader.deniedApp == safari)
    safariAllowed = true
    reader.refreshPermissions()
    #expect(reader.accessWarning == nil)

    safariAllowed = false
    #expect(!reader.canRead(safari, trigger: .hover))
    #expect(!reader.canRead(settings, trigger: .shortcut))
    #expect(reader.deniedApp == settings)
    #expect(!reader.canRead(helper, trigger: .shortcut))
    #expect(reader.deniedApp == helper)
}

@Test @MainActor func hoverShowsActionableMenuWarningWithoutOpeningSettingsOrBlockingOtherApps() {
    _ = NSApplication.shared
    let safari = ReadingTarget(bundleID: "com.apple.Safari", name: "Safari")
    let editor = ReadingTarget(bundleID: "com.apple.TextEdit", name: "TextEdit")
    let accessory = ReadingTarget(bundleID: "test.notes", name: "Quick Notes", isRegular: false)
    let reader = Reader(checkAccess: { $0 == nil || $0 == editor.bundleID || $0 == accessory.bundleID })
    reader.showPermissions = { Issue.record("Hover must not take focus") }
    #expect(!reader.canRead(safari, trigger: .hover))
    let status = MenuStatus(reading: false, recording: false, accessWarning: reader.accessWarning,
                            shortcut: "⌥⌘R", feedback: L("empty"))
    #expect(status.needsAccess)
    #expect(status.title == "parry · " + safari.warning)
    #expect(reader.canRead(editor, trigger: .hover))
    #expect(reader.accessWarning == nil)
    #expect(!reader.canRead(safari, trigger: .hover))
    #expect(reader.canRead(accessory, trigger: .hover))
    #expect(reader.accessWarning == nil)
}

@Test @MainActor func unknownTargetUsesGeneralAccessibilityPermission() {
    _ = NSApplication.shared
    var trusted = false
    let reader = Reader(checkAccess: { id in
        #expect(id == nil)
        return trusted
    })
    var requests = 0
    reader.showPermissions = { requests += 1 }
    #expect(!reader.canRead(nil, trigger: .shortcut))
    #expect(requests == 1)
    #expect(reader.accessWarning == L("missing"))
    trusted = true
    #expect(reader.canRead(nil, trigger: .shortcut))
    #expect(reader.accessWarning == nil)
    #expect(requests == 1)
}

@Test @MainActor func onlyDeniedPointerReadsCheckTheWindowBehindTheFrontApp() async {
    _ = NSApplication.shared
    let safari = ReadingTarget(bundleID: "com.apple.Safari", name: "Safari")
    let reader = Reader(checkAccess: { $0 != safari.bundleID })
    var windowsChecked = 0
    var opened = 0
    reader.showPermissions = { opened += 1 }
    func attempt(_ result: CaptureResult) async {
        await withCheckedContinuation { done in
            reader.onStatusChange = { [weak reader] in
                guard let reader, reader.active == nil else { return }
                reader.onStatusChange = nil
                done.resume()
            }
            reader.lookup(for: .shortcut, pointedApp: {
                windowsChecked += 1
                return safari
            }) { result }
        }
    }

    await attempt(.unavailable)
    await attempt(.blocked)
    #expect(windowsChecked == 0)
    #expect(opened == 0)
    #expect(reader.notice.text == L("empty"))
    await attempt(.pointAccessDenied)
    #expect(windowsChecked == 1)
    #expect(opened == 1)
    #expect(reader.deniedApp == safari)
    #expect(reader.notice.text == nil)
    #expect(reader.active == nil)
}

@Test @MainActor func repeatedHoverSkipsTheSelectionWithoutFallingThrough() async throws {
    final class Editor: NSView {
        let row = "alpha beta gamma delta epsilon zeta eta theta iota kappa\n"
        var length: Int { row.utf16.count }
        var lines = 0
        var boundsRequests = 0
        override func accessibilityLine(for index: Int) -> Int {
            lines += 1
            return index / length
        }
        override func accessibilityRange(forLine line: Int) -> NSRange {
            NSRange(location: line * length, length: length)
        }
        override func accessibilityFrame(for range: NSRange) -> NSRect {
            boundsRequests += 1
            return CGRect(x: range.location % length * 8, y: range.location / length * 20,
                          width: range.length * 8, height: 19)
        }
    }

    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let frame = CGRect(x: 120, y: 120, width: 540, height: 440)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.title = UUID().uuidString
    let editor = Editor(frame: frame)
    editor.setAccessibilityElement(true)
    editor.setAccessibilityRole(.textArea)
    let text = String(repeating: editor.row, count: 40)
    let range = NSRange(location: 0, length: text.utf16.count)
    editor.setAccessibilitySelectedText(text)
    editor.setAccessibilitySelectedTextRange(range)
    editor.setAccessibilityVisibleCharacterRange(range)
    window.contentView = editor
    window.orderFrontRegardless()
    defer { window.close() }

    let title = window.title
    func read(_ trigger: Trigger, dwell: Dwell) async throws -> CaptureResult? {
        editor.lines = 0
        editor.boundsRequests = 0
        return try await Task.detached {
            let app = AXUIElementCreateApplication(getpid())
            let windows = try #require(app.value(kAXWindowsAttribute) as? [AXUIElement])
            let target = try #require(windows.first { $0.value(kAXTitleAttribute) as? String == title })
            let hit = try #require((target.value(kAXChildrenAttribute) as? [AXUIElement])?.first)
            return try CaptureAccessibility.selection(in: hit, ignoringSelection: dwell.selectionToSkip(for: trigger))
        }.value
    }

    var dwell = Dwell()
    guard case .found(let first) = try await read(.hover, dwell: dwell) else {
        Issue.record("Missing selection")
        return
    }
    #expect(first.isSelection && first.text == text)
    #expect(editor.lines == 0 && editor.boundsRequests == 0, "Speech must not wait for positions")
    dwell.remember(first)
    dwell.resetPosition()
    let duplicate = try await read(.hover, dwell: dwell)
    #expect(editor.lines == 0)
    #expect(editor.boundsRequests == 0)
    guard case .blocked = duplicate else { Issue.record("A duplicate must stop capture"); return }
    for (trigger, state) in [(Trigger.shortcut, dwell), (.hover, Dwell())] {
        guard case .found = try await read(trigger, dwell: state) else { Issue.record("Lost a fresh read"); return }
    }
    editor.setAccessibilitySelectedText(text.replacingOccurrences(of: "alpha", with: "bravo"))
    guard case .found = try await read(.hover, dwell: dwell) else { Issue.record("Lost changed selection"); return }
}

@Test func movingToAnotherDwellPointDoesNotRestartASelection() {
    var dwell = Dwell()
    let selected = Passage(text: "selected text", isSelection: true)
    let other = Passage(text: "a different selection", isSelection: true)
    #expect((dwell.remember(selected)) == true)
    #expect((dwell.moved(to: CGPoint(x: 200, y: 440))) == true)
    #expect((dwell.remember(selected)) == false)
    #expect((dwell.remember(other)) == true)
    #expect((dwell.remember(other)) == false)
    #expect((dwell.remember(Passage(text: "a different selection"))) == true)
    #expect((dwell.remember(other)) == true)
    dwell = Dwell()
    #expect((dwell.remember(other)) == true)
}

@Test func sampleFollowsUtteranceRangesInsideTheOriginalSelection() {
    let full = "🦜 Green parrot on a perch" as NSString
    let selected = full.range(of: "Green parrot")
    let spoken = (full.substring(with: selected) as NSString).range(of: "parrot")
    #expect(previewRangeInSample(spoken, selection: selected) == full.range(of: "parrot"))
    #expect(previewRangeInSample(spoken, selection: nil) == spoken)
    #expect(previewRangeInSample(spoken, selection: NSRange(location: 12, length: 0)) == spoken)
    #expect(previewRangeInSample(NSRange(location: 6, length: 8), selection: selected) == nil)
    #expect(previewRangeInSample(NSRange(location: NSNotFound, length: 0), selection: selected) == nil)
}

@Test func scrollingPreservesTheCurrentSelectionFingerprint() {
    var dwell = Dwell()
    let selected = Passage(text: "selected text", isSelection: true)
    #expect((dwell.remember(selected)) == true)
    dwell.resetPosition()
    #expect((dwell.remember(selected)) == false)
}

@Test func partialPreferencesKeepUnrelatedSettings() throws {
    let saved = Data(#"{"hover":true,"speed":1.3,"style":"oldStyle","voices":{"kokoro":"35"}}"#.utf8)
    let preferences = try JSONDecoder().decode(Preferences.self, from: saved)
    #expect(preferences.hover)
    #expect(preferences.speed == 1.3)
    #expect(preferences.voices["kokoro"] == "35")
    #expect(preferences.quality == .full)
    #expect(preferences.style == .fill)
    #expect(preferences.opacity == Preferences().opacity)
}

@Test @MainActor func pickerPreviewsReplaceAndStopWithoutSavingTheCandidate() throws {
    _ = NSApplication.shared
    let helper = try FakeHelper("cat > /dev/null")
    defer { helper.remove() }
    let store = TestDefaults(.kokoro)
    let reader = Reader(store: store, checkAccess: { _ in true }, speech: SpeechEngine(files: helper.files))
    reader.refreshVoices()
    let saved = try #require(reader.voices.first { $0.name == "Bella" })
    reader.voice = saved.id
    let italian = try #require(reader.voices.first { $0.name == "Sara" })
    let french = try #require(reader.voices.first { $0.name == "Siwis" })
    reader.preview(italian)
    #expect(reader.previewVoice == italian.id)
    #expect(reader.voice == saved.id)
    reader.preview(french)
    #expect(reader.previewVoice == french.id)
    #expect(reader.active == .preview)
    reader.preview(french)
    #expect(reader.previewVoice == nil)
    #expect(reader.active == nil)
    #expect(Preferences.load(from: store).voices == ["kokoro": saved.id])
}

@Test @MainActor func macVoiceRefreshPreservesSavedIDsEvenWhenAVoiceIsMissing() {
    _ = NSApplication.shared
    let store = TestDefaults()
    var preferences = Preferences()
    preferences.provider = .system
    preferences.voices = ["system": "unavailable", "kokoro": "35"]
    preferences.save(to: store)
    let reader = Reader(store: store, checkAccess: { _ in true })
    reader.refreshVoices()
    #expect(reader.voices.first { $0.id == reader.voice }?.language == reader.voices.first?.language)
    #expect(Preferences.load(from: store).voices == preferences.voices)
    if let installed = reader.voices.last {
        reader.preferences.voices["system"] = installed.id
        reader.refreshVoices()
        #expect(reader.voice == installed.id)
        #expect(Preferences.load(from: store).voices == ["system": installed.id, "kokoro": "35"])
    }
}

@Test @MainActor func settingsResetCancelsReadingAndSavesDefaults() {
    _ = NSApplication.shared
    let store = TestDefaults()
    store.set(true, forKey: "introduced")
    var changed = Preferences()
    changed.hover = true
    changed.startReadingFrom = .line
    changed.delay = 1.5
    changed.provider = .system
    changed.quality = .compact
    changed.voices = ["system": "test", "kokoro": "35"]
    changed.speed = 1.3
    changed.scope = .line
    changed.style = .outline
    changed.tint = Tint.palette[2]
    changed.opacity = 0.3
    changed.lineOpacity = 0.9
    changed.save(to: store)
    let reader = Reader(store: store)
    #expect(reader.preferences == changed)
    reader.lookup(for: .shortcut) { .unavailable }
    reader.restoreDefaults()
    #expect(reader.active == nil)
    #expect(reader.preferences == Preferences())
    #expect(Preferences.load(from: store) == Preferences())
    #expect(store.bool(forKey: "introduced"))
}

@Test func kokoroQualityPersistsAcrossProvidersAndSurvivesUnknownValues() throws {
    var settings = Preferences()
    settings.quality = .compact
    settings.provider = .system
    let data = try JSONEncoder().encode(settings)
    var restored = try JSONDecoder().decode(Preferences.self, from: data)
    restored.provider = .kokoro
    #expect(restored.quality == .compact)

    let unknown = Data(#"{"quality":"future","speed":1.3}"#.utf8)
    let recovered = try JSONDecoder().decode(Preferences.self, from: unknown)
    #expect(recovered.quality == .full)
    #expect(recovered.speed == 1.3)
}

@Test func shortcutSelectionOutlivesTheMenuAndHoverChanges() {
    var dwell = Dwell()
    let selection = Passage(text: "read only this", isSelection: true)
    #expect((dwell.remember(selection, trigger: .shortcut)) == true)
    dwell.resetPosition()
    #expect((dwell.remember(selection, trigger: .hover)) == false)
    #expect((dwell.remember(selection, trigger: .shortcut)) == true)
    #expect((dwell.remember(selection, trigger: .hover)) == false)
}

@Test @MainActor func shortcutLoadsKokoroWhileLookingForTextButHoverDoesNot() async throws {
    _ = NSApplication.shared
    let helper = try FakeHelper("cat > /dev/null")
    defer { helper.remove() }
    let speech = SpeechEngine(files: helper.files)
    let reader = Reader(store: TestDefaults(.kokoro), checkAccess: { _ in true }, speech: speech)
    defer { reader.stop() }
    reader.lookup(for: .hover) { .unavailable }
    speech.prepare(provider: .system, quality: .full)
    // Neither should start a helper. Leave time for a wrong launch to appear.
    try await Task.sleep(for: .milliseconds(300))
    #expect(helper.launches.isEmpty)

    let loading = await withCheckedContinuation { result in
        reader.lookup(for: .shortcut) {
            result.resume(returning: (try? await eventually { !helper.launches.isEmpty }) == true)
            return .unavailable
        }
    }
    #expect(loading)
}

/// Chrome can take a while to answer, and shares more until it quits.
@Test @MainActor func selectionAsksChromeForPositionsOnlyForTheHighlightAndWhileTheVoiceStarts() async throws {
    _ = NSApplication.shared
    let helper = try FakeHelper("cat > /dev/null")
    defer { helper.remove() }
    let reader = Reader(store: TestDefaults(.kokoro), checkAccess: { _ in true }, speech: SpeechEngine(files: helper.files))
    defer { reader.stop() }
    let requests = OSAllocatedUnfairLock(initialState: [String]()), answer = DispatchSemaphore(value: 0)
    let isAnswered = { @Sendable in answer.wait(timeout: .now() + 5) == .success }
    reader.requestPositions = { passage in
        requests.withLock { $0.append(passage.text) }
        #expect(isAnswered())
    }
    for scope in Scope.allCases {
        reader.preferences.scope = scope
        reader.lookup(for: .shortcut) { .found(Passage(text: scope.rawValue, isSelection: true)) }
        #expect(try await eventually { reader.canPause })
        if scope == .off {
            try await Task.sleep(for: .milliseconds(100))
            #expect(requests.withLock { !$0.contains(scope.rawValue) })
            reader.preferences.scope = .word
        }
        #expect(try await eventually { requests.withLock { $0.contains(scope.rawValue) } })
        reader.stop()
        answer.signal()
    }
}

/// Only a reading that someone asked for may change an Electron app.
@Test @MainActor func onlyHoverReadsAsHover() async throws {
    _ = NSApplication.shared
    let helper = try FakeHelper("cat > /dev/null")
    defer { helper.remove() }
    let reader = Reader(store: TestDefaults(.kokoro), checkAccess: { _ in true }, speech: SpeechEngine(files: helper.files))
    defer { reader.stop() }
    let hovers = OSAllocatedUnfairLock(initialState: [Bool]())
    reader.requestPositions = { _ in hovers.withLock { $0.append(ChromeCapture.isHover) } }
    for trigger in [Trigger.hover, .shortcut] {
        hovers.withLock { $0 = [] }
        reader.lookup(for: trigger) {
            hovers.withLock { $0.append(ChromeCapture.isHover) }
            return .found(Passage(text: "\(trigger)", isSelection: true))
        }
        #expect(try await eventually { hovers.withLock { $0.count } == 2 })
        // The highlight can also be turned on during the reading.
        for scope in [Scope.off, .word] { reader.preferences.scope = scope }
        #expect(try await eventually { hovers.withLock { $0.count } == 3 })
        #expect(hovers.withLock { $0 } == Array(repeating: trigger == .hover, count: 3))
        reader.stop()
    }
}

@Test(arguments: [
    { $0.preferences.quality = .compact },
    { $0.preferences.provider = .system },
    {
        var both = $0.preferences
        both.provider = .system
        both.quality = .compact
        $0.preferences = both
    }
] as [@MainActor @Sendable (Reader) -> Void])
@MainActor func choosingAnotherModelReleasesTheLoadedOne(choose: @MainActor @Sendable (Reader) -> Void) async throws {
    _ = NSApplication.shared
    let helper = try FakeHelper("reply; cat > /dev/null")
    defer { helper.remove() }
    let speech = SpeechEngine(files: helper.files)
    let reader = Reader(store: TestDefaults(.kokoro), checkAccess: { _ in true }, speech: speech)
    speech.prepare(provider: .kokoro, quality: .full)
    try #require(try await eventually { helper.isRunning })
    reader.voice = "2"
    reader.preferences.speed = 1.3
    reader.preferences.scope = .line
    // An answer comes from the same helper, unless one of those has released it.
    await withCheckedContinuation { done in
        speech.speak("Hello", provider: .kokoro, voice: reader.voice, speed: 1, onRange: { _ in }) { _ in done.resume() }
    }
    #expect(helper.launches == [""])
    choose(reader)
    #expect(try await eventually { !helper.isRunning })
    reader.restoreDefaults()
    #expect(helper.launches == [""])
    speech.prepare(provider: .kokoro, quality: .full)
    #expect(try await eventually { helper.launches == ["", ""] && helper.isRunning })
}

@Test @MainActor func restoringDefaultsReleasesTheSmallerModel() async throws {
    _ = NSApplication.shared
    let helper = try FakeHelper("cat > /dev/null")
    defer { helper.remove() }
    let speech = SpeechEngine(files: helper.files)
    let reader = Reader(store: TestDefaults(.kokoro), checkAccess: { _ in true }, speech: speech)
    reader.preferences.quality = .compact
    speech.prepare(provider: .kokoro, quality: .compact)
    try #require(try await eventually { helper.isRunning })
    reader.restoreDefaults()
    #expect(try await eventually { !helper.isRunning })
    #expect(helper.launches == ["--compact"])
}

@Test @MainActor func switchingModelsQuicklyLeavesOneHelper() async throws {
    _ = NSApplication.shared
    let helper = try FakeHelper("echo $$ >> pids; cat > /dev/null")
    defer { helper.remove() }
    let speech = SpeechEngine(files: helper.files)
    let reader = Reader(store: TestDefaults(.kokoro), checkAccess: { _ in true }, speech: speech)
    func running() -> Int {
        let pids = try? String(contentsOf: helper.file("pids"), encoding: .utf8)
        return (pids ?? "").split(separator: "\n").compactMap { pid_t($0) }.filter { kill($0, 0) == 0 }.count
    }
    for _ in 0..<10 {
        for quality in [KokoroQuality.compact, .full] {
            reader.preferences.quality = quality
            speech.prepare(provider: .kokoro, quality: quality)
        }
    }
    #expect(try await eventually { helper.launches.last == "" && helper.isRunning && running() == 1 })
    reader.preferences.provider = .system
    #expect(try await eventually { running() == 0 })
}

@Test @MainActor func pointerChangesCancelPendingShortcutReads() async {
    _ = NSApplication.shared
    let reader = Reader(store: TestDefaults())
    for event in [NSEvent.EventType.leftMouseDown, .scrollWheel] {
        reader.lookup(for: .shortcut) { .unavailable }
        #expect(reader.active == .shortcut)
        reader.pointerInteraction(event)
        #expect(reader.active == nil)
        await Task.yield()
        #expect(reader.notice.text == nil)
    }
}

@Test @MainActor func screenChangesOnlyCancelReadsByHover() async throws {
    _ = NSApplication.shared
    let reader = Reader(store: TestDefaults())
    defer { reader.stop() }
    for trigger in [Trigger.hover, .shortcut] {
        reader.lookup(for: trigger) { .unavailable }
        reader.changedScreen()
        #expect(reader.active == (trigger == .hover ? nil : .shortcut))
    }
    #expect(try await eventually { reader.active == nil && reader.notice.text == L("empty") })
}

@Test @MainActor func shortcutTakesPriorityOverHoverButCancelsItsOwnLookup() {
    _ = NSApplication.shared
    let reader = Reader(store: TestDefaults(), checkAccess: { _ in true })
    defer { reader.stop() }
    var requestedAccess = false
    reader.showPermissions = { requestedAccess = true }
    reader.lookup(for: .shortcut) { .unavailable }
    reader.toggle(at: .zero, local: true)
    #expect(reader.active == nil)
    #expect(reader.notice.text == nil)
    reader.lookup(for: .hover) { .unavailable }
    reader.toggle(at: .zero, local: true)
    #expect(reader.active == nil)
    #expect(reader.notice.text == L("empty"))
    #expect(!requestedAccess)
}

@Test @MainActor func aServiceReadsItsTextAndOnlyNeedsTheAppForTheHighlight() async throws {
    _ = NSApplication.shared
    let helper = try FakeHelper("cat > /dev/null"), store = TestDefaults(.kokoro), pasteboard = NSPasteboard.withUniqueName()
    var isAllowed = false
    let reader = Reader(store: store, checkAccess: { _ in isAllowed }, speech: SpeechEngine(files: helper.files))
    let app = AppDelegate(reader: reader, store: store)
    defer {
        reader.stop()
        helper.remove()
        pasteboard.releaseGlobally()
    }
    reader.showPermissions = { Issue.record("macOS already gave parry the text") }
    func give(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        app.readText(pasteboard, userData: nil, error: nil)
    }
    // A second text replaces the first one, also while that one is paused.
    for text in ["One two.", "Three four.", "Five six."] {
        give(text)
        #expect(try await eventually { reader.marked?.passage.text == text })
        #expect(reader.active == .shortcut && reader.canPause && !reader.isPaused)
        if text != "One two." { reader.togglePause() }
    }
    reader.read(" \n")
    #expect(reader.marked?.passage.text == "Five six." && reader.isPaused)
    // The older of two requests in a row never starts.
    var starts = 0
    let readings = reader.$active.dropFirst().removeDuplicates().sink { if $0 != nil { starts += 1 } }
    for text in ["Seven.", "Eight."] { give(text) }
    #expect(try await eventually { reader.marked?.passage.text == "Eight." })
    #expect(starts == 1)
    readings.cancel()

    // Browsers part paragraphs in their own way.
    let page = Passage(text: "One two.\n\nThree four.", isSelection: true)
    for (text, access, spoken) in [("One two. \nThree four.", true, page.text), ("One two.Three four.", true, "One two.Three four."), ("One two.\nThree four.", false, "One two.\nThree four.")] {
        isAllowed = access
        reader.read(text) { .found(page) }
        #expect(try await eventually { reader.marked?.passage.text == spoken }, "\(text) \(access)")
    }
}

/// The text is there already, so whatever happens while parry looks for its place, the voice reads it.
@Test(arguments: ["scroll", "click", "app switch", "sleep", "no answer", "highlight off", "shortcut"])
@MainActor func aServiceNeverLosesItsTextToTheSearch(event: String) async throws {
    _ = NSApplication.shared
    let speech = SpeechEngine(), voice = SilentSynthesizer(), store = TestDefaults()
    speech.synthesizer = voice
    var preferences = Preferences()
    preferences.provider = .system
    if event == "highlight off" { preferences.scope = .off }
    preferences.shortcut = Shortcut(code: UInt32(kVK_ANSI_7), modifiers: UInt32(optionKey | cmdKey | controlKey | shiftKey))
    preferences.save(to: store)
    let reader = Reader(store: store, checkAccess: { _ in true }, speech: speech)
    reader.start()
    defer { reader.stop() }
    var searches = 0, answer: CheckedContinuation<CaptureResult, Never>?
    reader.read("One two.") {
        searches += 1
        return await withCheckedContinuation { answer = $0 }
    }
    if event != "highlight off" { #expect(try await eventually { answer != nil }) }
    switch event {
    case "scroll": reader.pointerInteraction(.scrollWheel)
    case "click": reader.pointerInteraction(.leftMouseDown)
    case "app switch": reader.changedApp()
    case "sleep": NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
    case "shortcut": reader.toggle(at: .zero)
    default: #expect(try await eventually { reader.canPause })
    }
    #expect(searches == (event == "highlight off" ? 0 : 1))
    #expect(voice.queue.map(\.speechString) == (event == "shortcut" ? [] : ["One two."]))
    #expect(reader.canPause == (event != "shortcut") && reader.isPaused == (event == "sleep"))
    // A late answer starts nothing.
    answer?.resume(returning: .found(Passage(text: "One two.", isSelection: true)))
    try await Task.sleep(for: .milliseconds(20))
    #expect(voice.queue.count == (event == "shortcut" ? 0 : 1))
}

@Test @MainActor func onlyAShortcutExplainsNearThePointerThatNothingWasFound() async throws {
    _ = NSApplication.shared
    let reader = Reader(store: TestDefaults(), checkAccess: { _ in true })
    func attempt(_ trigger: Trigger) async {
        await withCheckedContinuation { done in
            reader.onStatusChange = { [weak reader] in
                guard reader?.active == nil else { return }
                reader?.onStatusChange = nil
                done.resume()
            }
            reader.lookup(for: trigger) { .unavailable }
        }
    }
    await attempt(.hover)
    #expect(reader.notice.text == nil)
    await attempt(.shortcut)
    #expect(reader.notice.text == L("empty"))
    // Hovering over the notice must not read it.
    await attempt(.hover)
    #expect(reader.notice.text == nil)
    await attempt(.shortcut)
    reader.stop()
    #expect(reader.notice.text == nil)
}

@Test @MainActor func onlyAVoiceThatFailedIsWorthRemembering() async throws {
    _ = NSApplication.shared
    let speech = SpeechEngine(), voice = SilentSynthesizer(), store = TestDefaults()
    speech.synthesizer = voice
    var preferences = Preferences()
    preferences.provider = .system
    preferences.save(to: store)
    let reader = Reader(store: store, checkAccess: { _ in true }, speech: speech)
    defer { reader.stop() }
    func attempt(_ trigger: Trigger, _ result: CaptureResult) async throws -> [String?] {
        reader.lookup(for: trigger) { result }
        try #require(try await eventually { reader.active == nil || reader.canPause })
        if reader.canPause { speech.speechSynthesizer(voice, didCancel: try #require(voice.queue.last)) }
        try #require(try await eventually { reader.active == nil })
        return [reader.notice.text, reader.feedback]
    }
    let silence = CaptureResult.found(Passage(text: " \n")), failure = CaptureResult.found(Passage(text: "Parrot"))
    #expect(try await attempt(.shortcut, .unavailable) == [L("empty"), nil])
    #expect(try await attempt(.shortcut, silence) == [L("empty"), nil])
    #expect(try await attempt(.shortcut, failure) == [L("failed"), L("failed")])
    #expect(try await attempt(.shortcut, silence) == [L("empty"), nil])
    #expect(try await attempt(.hover, failure) == [nil, L("failed")])
    #expect(try await attempt(.hover, .unavailable) == [nil, L("failed")])
    #expect(try await attempt(.shortcut, .unavailable) == [L("empty"), nil])
    #expect(try await attempt(.hover, silence) == [nil, nil])
    #expect(try await attempt(.hover, failure) == [nil, L("failed")])
    // Settings without a sample
    reader.toggle(at: .zero, local: true)
    #expect(reader.notice.text == L("empty") && reader.feedback == nil)
    #expect(try await attempt(.hover, failure) == [nil, L("failed")])
    reader.settingsPageChanged()
    #expect(reader.feedback == nil)
}

@Test @MainActor func shortcutShowsThatSpeechIsComingUntilItStarts() async throws {
    _ = NSApplication.shared
    let words = Passage(text: "One two three.")
    func reader(_ script: String) throws -> (Reader, FakeHelper) {
        let helper = try FakeHelper(script)
        return (Reader(store: TestDefaults(.kokoro), checkAccess: { _ in true }, speech: SpeechEngine(files: helper.files)), helper)
    }
    let (waiting, silent) = try reader("cat > /dev/null")
    defer { silent.remove() }
    // It appears while looking for text or loading the voice, but not at once.
    for end in ["stop", "pause", "scroll"] {
        waiting.lookup(for: .shortcut) {
            if end == "scroll" { try? await Task.sleep(for: .seconds(5)) }
            return .found(words)
        }
        try await Task.sleep(for: .milliseconds(400))
        #expect(waiting.active == .shortcut && waiting.notice.text == nil)
        #expect(try await eventually { waiting.notice.text == L("reading") })
        switch end {
        case "stop": waiting.stop()
        case "pause": waiting.togglePause()
        default: waiting.pointerInteraction(.scrollWheel)
        }
        #expect(waiting.notice.text == nil && waiting.isPaused == (end == "pause"))
        waiting.stop()
    }
    waiting.lookup(for: .hover) { .found(words) }
    try await Task.sleep(for: .milliseconds(900))
    #expect(waiting.active == .hover && waiting.notice.text == nil)
    waiting.stop()

    // Two seconds of silence, ready after a second
    var wav = Data("RIFF".utf8)
    func add(_ values: UInt32...) { for value in values { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } } }
    add(96_036); wav.append(Data("WAVEfmt ".utf8)); add(16, 0x1_0001, 24_000, 48_000, 0x10_0002)
    wav.append(Data("data".utf8)); add(96_000); wav.append(Data(count: 96_000))
    let (slow, helper) = try reader("read request; sleep 1; printf '\\054\\167\\001\\0'; cat audio; cat > /dev/null")
    defer { slow.stop(); helper.remove() }
    try wav.write(to: helper.file("audio"))
    slow.lookup(for: .shortcut) { .found(words) }
    #expect(try await eventually { slow.notice.text == L("reading") })
    #expect(try await eventually { slow.notice.text != L("reading") })
    #expect(slow.active == .shortcut)
}

@Test(arguments: [Trigger.shortcut, .hover]) @MainActor func aVoiceThatFailsDuringAPauseSaysSoWhenItShouldGoOn(trigger: Trigger) async throws {
    _ = NSApplication.shared
    // Without waiting, it could fail before the test pauses.
    let helper = try FakeHelper("read request; while [ ! -e paused ]; do sleep 0.02; done; exit 1")
    let reader = Reader(store: TestDefaults(.kokoro), checkAccess: { _ in true }, speech: SpeechEngine(files: helper.files))
    defer { reader.stop(); helper.remove() }
    reader.lookup(for: trigger) { .found(Passage(text: "Parrot")) }
    try #require(try await eventually { reader.canPause })
    reader.togglePause()
    try Data().write(to: helper.file("paused"))
    // It gets a second try.
    try #require(try await eventually { helper.launches.count == 2 })
    try await Task.sleep(for: .milliseconds(300))
    #expect(reader.isPaused && reader.notice.text == nil)
    reader.togglePause()
    #expect(try await eventually { reader.notice.text == L("failed") && reader.active == nil })
}

@Test @MainActor func noticeStaysOnTheScreenAndOffThePointer() {
    let screen = CGRect(x: -500, y: 100, width: 500, height: 400), size = CGSize(width: 160, height: 50)
    for x in [-500.0, -250, 0] { for y in [60.0, 100, 300, 500, 540] {
        let pointer = CGPoint(x: x, y: y), frame = Notice.frame(size, at: pointer, in: screen)
        #expect(screen.contains(frame) && !frame.contains(pointer))
    } }
}
