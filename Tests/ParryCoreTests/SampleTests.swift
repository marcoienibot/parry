import AppKit
import ParryCore
import SwiftUI
import Testing
@testable import parry

/// An AppKit text view supplies real local accessibility ranges without
/// asking for access to any other application.
@Test @MainActor func sampleSelectionAlwaysWinsOverThePointedLine() throws {
    _ = NSApplication.shared
    let frame = CGRect(x: 90, y: 120, width: 680, height: 125)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    let sample = SampleText(frame: CGRect(origin: .zero, size: frame.size))
    sample.isEditable = false
    sample.isSelectable = true
    let text = "A bird flies past the window.\nA second line with café and a 🦜."
    sample.update(text, preferences: Preferences(), range: nil, isReading: true)
    window.contentView = sample
    window.orderFrontRegardless()
    defer { window.close() }
    let screen = try #require(NSScreen.screens.first)
    let word = sample.accessibilityFrame(for: NSRange(location: 2, length: 4))
    let point = CGPoint(x: word.midX, y: screen.frame.height - word.midY)
    let selection = (text as NSString).range(of: "café and a 🦜")
    sample.setSelectedRange(selection)
    let selected = try #require(sample.passage(at: point, detail: .words))
    #expect(selected.isSelection)
    #expect(selected.text == "café and a 🦜")
    #expect(sample.range(of: selected) == selection)
    #expect(try marked(NSRange(location: selection.location, length: 4), in: sample).minY > point.y)
    sample.setSelectedRange(NSRange(location: 0, length: 0))
    let hovered = try #require(sample.passage(at: point, detail: .words))
    #expect(!hovered.isSelection)
    #expect(hovered.text == text)
    #expect(sample.range(of: hovered) == NSRange(location: 0, length: text.utf16.count))
    #expect(hovered.lines.count == 1 && hovered.lines[0].rect.contains(point))
    #expect(try marked(NSRange(location: 2, length: 4), in: sample).contains(point))
    for scope in Scope.allCases {
        var preferences = Preferences()
        preferences.scope = scope
        let word = try #require(sample.passage(at: point, detail: preferences.captureDetail))
        #expect(word.text == "bird flies past the window.\nA second line with café and a 🦜.")
        #expect(word.lines.first?.rect == hovered.lines.first?.rect)
        #expect(sample.range(of: word) == (text as NSString).range(of: word.text))
        // No point after the first word starts there, not even between two words.
        let points = stride(from: point.x, to: try #require(word.lines.first).rect.maxX, by: 1).map { CGPoint(x: $0, y: point.y) }
        #expect(!points.contains { sample.passage(at: $0, detail: preferences.captureDetail)?.text == text })
        sample.setSelectedRange(selection)
        #expect(sample.passage(at: point, detail: preferences.captureDetail)?.text == "café and a 🦜")
        sample.setSelectedRange(NSRange(location: 0, length: 0))
        preferences.startReadingFrom = .line
        #expect(sample.passage(at: point, detail: preferences.captureDetail)?.text == text)
    }
    let secondLine = try marked((text as NSString).range(of: "A second"), in: sample, scope: .line)
    let secondPoint = CGPoint(x: secondLine.midX, y: secondLine.midY)
    let suffix = try #require(sample.passage(at: secondPoint, detail: .lines))
    #expect(suffix.text == "A second line with café and a 🦜.")
    #expect(suffix.lines.first?.rect.contains(secondPoint) == true)
    #expect(suffix.words.isEmpty)
    #expect(sample.range(of: suffix) == (text as NSString).range(of: suffix.text))
    let letter = try marked(NSRange(location: 30, length: 1), in: sample)
    #expect(sample.passage(at: CGPoint(x: letter.midX, y: letter.midY), detail: .lines)?.text == suffix.text)
    #expect(sample.passage(at: .zero, detail: .words) == nil)
}

/// Where the sample's own marker is on the screen
@MainActor private func marked(_ range: NSRange, in sample: SampleText, scope: Scope = .word) throws -> CGRect {
    var preferences = Preferences()
    preferences.scope = scope
    sample.update(sample.string, preferences: preferences, range: range, isReading: true)
    sample.layoutSubtreeIfNeeded()
    let marker = try #require(sample.subviews.first { $0 is PreviewMarker && !$0.isHidden })
    let rect = try #require(sample.window).convertToScreen(sample.convert(marker.frame, to: nil))
    return CGRect(x: rect.minX, y: NSScreen.screens[0].frame.height - rect.maxY, width: rect.width, height: rect.height)
}

@MainActor private func sampleWindow() -> (NSWindow, SampleText) {
    _ = NSApplication.shared
    let frame = CGRect(x: 150, y: 200, width: 650, height: 110)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    let sample = SampleText(frame: CGRect(origin: .zero, size: frame.size))
    sample.update("The parrot is green.", preferences: Preferences(), range: nil, isReading: true)
    window.contentView = sample
    window.orderFrontRegardless()
    return (window, sample)
}

/// The Reading page in the smallest window
@MainActor private func readingPage(_ reader: Reader) async throws -> (NSWindow, SampleText) {
    _ = NSApplication.shared
    let navigation = Navigation()
    navigation.page = .reading
    let window = NSWindow(contentRect: CGRect(x: 150, y: 200, width: 735, height: 465), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.contentView = NSHostingView(rootView: Settings(reader: reader, navigation: navigation))
    window.orderFrontRegardless()
    #expect(try await eventually { reader.sampleView?.window === window && reader.sampleView?.frame.isEmpty == false })
    return (window, try #require(reader.sampleView))
}

@Test @MainActor func listenStaysInPlaceWhenAMessageAppears() async throws {
    let helper = try FakeHelper("cat > /dev/null")
    defer { helper.remove() }
    let reader = Reader(store: TestDefaults(.kokoro), speech: SpeechEngine(files: helper.files))
    let (window, sample) = try await readingPage(reader)
    defer { window.close() }
    let host = try #require(sample.superview), row = try #require(host.superview)
    /// SwiftUI adds a view for the focus ring of the button.
    func listen() throws -> CGRect {
        let button = try #require(row.subviews.first { $0 !== host && !$0.frame.intersects(host.frame) })
        return button.convert(button.bounds, to: nil)
    }
    let place = try listen(), height = row.frame.height
    sample.update(".", preferences: reader.preferences, range: nil, isReading: true)
    reader.preview()
    #expect(reader.feedback == L("empty"))
    #expect(try await eventually { row.frame.height > height })
    #expect(try listen() == place)
}

@Test @MainActor func sampleStaysInSightWhileItsSettingsScroll() async throws {
    let reader = Reader(store: TestDefaults())
    // Without a Mac voice, the help to download one makes the page longer.
    reader.preferences.provider = .system
    reader.refreshVoices([])
    let (window, sample) = try await readingPage(reader)
    defer { window.close() }
    func scrollViews(in view: NSView) -> [NSScrollView] {
        view.subviews.flatMap { [$0 as? NSScrollView].compactMap(\.self) + scrollViews(in: $0) }
    }
    let content = try #require(window.contentView)
    #expect(sample.frame.height == sample.height(for: sample.frame.width))
    let place = sample.convert(sample.bounds, to: nil)
    // The sidebar is a list. The settings are the longest document.
    let settings = try #require(scrollViews(in: content).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
    let document = try #require(settings.documentView)
    let hidden = document.frame.height + settings.contentInsets.top - settings.contentSize.height
    #expect(hidden > 0)
    for y in [hidden - settings.contentInsets.top, -settings.contentInsets.top] {
        settings.contentView.scroll(to: NSPoint(x: 0, y: y))
        settings.reflectScrolledClipView(settings.contentView)
        content.layoutSubtreeIfNeeded()
        #expect(sample.convert(sample.bounds, to: nil) == place)
        #expect(content.bounds.contains(content.convert(place, from: nil)))
        #expect(content.hitTest(NSPoint(x: place.midX, y: place.midY)) === sample)
    }
}

/// Some scripts need taller lines than the font of the interface.
@Test(arguments: ["en", "bn", "kn", "ml", "ta", "te"])
@MainActor func sampleMakesRoomForAMarkerOnItsLastLine(language: String) throws {
    let (window, sample) = sampleWindow()
    defer { window.close() }
    sample.isVerticallyResizable = false
    sample.textContainerInset.height = 12
    let text = try #require(translationTable(language)["sample"]) as NSString
    sample.update(text as String, preferences: Preferences(), range: nil, isReading: true)
    let oneLine = sample.height(for: 2000), width = sample.frame.width
    #expect(sample.height(for: 230) > oneLine)
    #expect(sample.textContainer?.size.width == width)
    window.setContentSize(NSSize(width: 230, height: sample.height(for: 230)))
    _ = try marked(NSRange(location: text.length - 3, length: 2), in: sample)
    let marker = try #require(sample.subviews.first { $0 is PreviewMarker })
    #expect(marker.frame.minY > oneLine / 2)
    #expect(sample.bounds.contains(marker.frame))
}

@Test @MainActor func sampleKeepsKoreanWordsOnOneLine() throws {
    let (window, sample) = sampleWindow()
    defer { window.close() }
    let text = try #require(translationTable("ko")["sample"]) as NSString
    sample.update(text as String, preferences: Preferences(), range: nil, isReading: true)
    for width in stride(from: 200.0, through: 400, by: 10) {
        window.setContentSize(NSSize(width: width, height: 200))
        let word = try marked(text.range(of: "날아갑니다"), in: sample)
        #expect(word.width < 150 && word.height < 40, "\(width)")
    }
}

@Test @MainActor func readingWithoutAPointIgnoresTextUnderThePointer() throws {
    let (window, sample) = sampleWindow()
    defer { window.close() }
    let reader = Reader(store: TestDefaults(), speech: silentEngine())
    defer { reader.stop() }
    reader.sampleView = sample
    let word = sample.accessibilityFrame(for: NSRange(location: 4, length: 6))
    let screen = try #require(NSScreen.screens.first)
    reader.toggle(at: CGPoint(x: word.midX, y: screen.frame.height - word.midY), local: true)
    #expect(reader.active == .shortcut)
    reader.stop()
    // The whole sample, like Listen, instead of the pointed word.
    reader.toggle(at: nil, local: true)
    #expect(reader.active == .preview)
    reader.stop()
    sample.setSelectedRange(NSRange(location: 4, length: 6))
    reader.toggle(at: nil, local: true)
    #expect(reader.active == .shortcut)
}

@Test @MainActor func readerCancelsAnExitedDwellAndStopsAHotKeyReading() async throws {
    let (window, sample) = sampleWindow()
    defer { window.close() }
    let reader = Reader(store: TestDefaults(), speech: silentEngine())
    defer { reader.stop() }
    reader.sampleView = sample
    reader.preferences.delay = 0.3
    reader.preferences.hover = true
    let rect = sample.accessibilityFrame(for: NSRange(location: 4, length: 6))
    let screen = try #require(NSScreen.screens.first)
    let point = CGPoint(x: rect.midX, y: screen.frame.height - rect.midY)
    var starts = [Trigger]()
    reader.onStatusChange = { [weak reader] in
        if let trigger = reader?.active { starts.append(trigger) }
    }
    reader.sampleMoved(to: point)
    reader.resetHover()
    try await Task.sleep(for: .milliseconds(360))
    #expect(starts.isEmpty)
    reader.sampleMoved(to: point)
    reader.settingsPageChanged()
    try await Task.sleep(for: .milliseconds(360))
    #expect(starts.isEmpty)
    reader.sampleMoved(to: point)
    try #require(try await eventually { starts == [.hover] })
    reader.settingsPageChanged()
    #expect(reader.active == nil)
    reader.toggle(at: point, local: true)
    #expect(reader.active == .shortcut)
    reader.toggle(at: point, local: true)
    #expect(reader.active == nil)
    #expect(starts == [.hover, .shortcut])
}

@Test @MainActor func shortcutWithoutASampleShowsTheRelevantMessage() {
    _ = NSApplication.shared
    for allowed in [false, true] {
        let reader = Reader(store: TestDefaults(), checkAccess: { _ in allowed })
        reader.toggle(at: .zero, local: true)
        #expect(reader.notice.text == L(allowed ? "empty" : "missing"))
        reader.stop()
    }
}

/// The helper never answers, so a hover reading lasts until something stops it.
@MainActor private final class HoveredSample {
    let window: NSWindow, sample: SampleText, reader: Reader, point: CGPoint
    let helper: FakeHelper

    init(_ text: String = "The parrot is green.") throws {
        (window, sample) = sampleWindow()
        sample.update(text, preferences: Preferences(), range: nil, isReading: true)
        helper = try FakeHelper("cat > /dev/null")
        reader = Reader(store: TestDefaults(.kokoro), checkAccess: { _ in true }, speech: SpeechEngine(files: helper.files))
        reader.sampleView = sample
        reader.preferences.delay = 0.05
        reader.preferences.hover = true
        let rect = sample.accessibilityFrame(for: NSRange(location: 4, length: 6))
        point = CGPoint(x: rect.minX, y: try #require(NSScreen.screens.first).frame.height - rect.midY)
    }

    func reads(at x: CGFloat) async throws -> Bool {
        reader.sampleMoved(to: CGPoint(x: point.x + x, y: point.y))
        for _ in 0..<500 where reader.active != .hover { try await Task.sleep(for: .milliseconds(10)) }
        return reader.active == .hover
    }

    func staysQuiet(at x: CGFloat) async throws -> Bool {
        reader.sampleMoved(to: CGPoint(x: point.x + x, y: point.y))
        try await Task.sleep(for: .milliseconds(250))
        return reader.active == nil
    }

    func close() {
        reader.preferences.hover = false
        reader.onStatusChange = nil // It can hold the reader.
        reader.stop()
        helper.remove()
        window.close()
    }
}

@Test(arguments: [(NSEvent.EventType.leftMouseDown, false), (.rightMouseDown, true)])
@MainActor func aClickThatStopsHoverKeepsTheLineQuietUntilThePointerLeavesIt(click: NSEvent.EventType, local: Bool) async throws {
    let hover = try HoveredSample(), reader = hover.reader
    defer { hover.close() }
    #expect(try await hover.reads(at: 0))
    reader.pointerInteraction(click, local: local)
    #expect(reader.active == nil)
    #expect(try await hover.staysQuiet(at: 8))
    #expect(try await hover.staysQuiet(at: 20))
    reader.sampleMoved(to: .zero)
    #expect(try await hover.reads(at: 8))
    // The text has moved, so the pointer is on another line.
    reader.pointerInteraction(.scrollWheel)
    #expect(reader.active == nil)
    #expect(try await hover.reads(at: 9))
    // The shortcut can start partway through the line.
    reader.pointerInteraction(click, local: local)
    reader.toggle(at: hover.point, local: true)
    #expect(reader.active == .shortcut)
    reader.stop()
    #expect(try await hover.staysQuiet(at: 20))
    // With nothing being read, a click makes the line new again.
    reader.pointerInteraction(.leftMouseDown)
    #expect(try await hover.reads(at: 21))
}

@Test @MainActor func aPausedHoverReadingWaitsForTheUser() async throws {
    let hover = try HoveredSample(), reader = hover.reader
    defer { hover.close() }
    reader.togglePause()
    #expect(!reader.isPaused)
    #expect(try await hover.reads(at: 0))
    reader.togglePause()
    #expect(reader.canPause && reader.isPaused)
    // Neither a click, another app nor hover ends it, also after it goes on.
    for isPaused in [true, false] {
        reader.pointerInteraction(.leftMouseDown)
        reader.changedApp()
        #expect(try await !hover.staysQuiet(at: isPaused ? 40 : 80))
        #expect(reader.canPause && reader.isPaused == isPaused && reader.active == .shortcut)
        reader.togglePause()
    }
    // The shortcut and another voice replace it.
    reader.toggle(at: hover.point, local: true)
    #expect(reader.canPause && !reader.isPaused)
    reader.togglePause()
    var wasPaused = [Bool]()
    reader.onStatusChange = { if reader.canPause { wasPaused.append(reader.isPaused) } }
    reader.refreshVoices()
    reader.preview(try #require(reader.voices.last))
    #expect(reader.active == .preview && !wasPaused.contains(true))
    reader.togglePause()
    reader.stop()
    #expect(!reader.canPause && !reader.isPaused)
}

@Test(.enabled(if: hasAudioOutput)) @MainActor func onlyAnotherWindowHidesTheHighlightInAnotherApp() async throws {
    _ = NSApplication.shared
    let helper = try FakeHelper.silent(seconds: 3)
    let reader = Reader(store: TestDefaults(.kokoro), checkAccess: { _ in true }, speech: SpeechEngine(files: helper.files))
    defer {
        reader.stop()
        helper.remove()
    }
    // Off the screen
    let word = TextBox(range: NSRange(location: 0, length: 6), rect: CGRect(x: -9000, y: -9000, width: 60, height: 20))
    var isMarked: Bool { NSApp.windows.contains { $0.isVisible && $0.frame.contains(CGPoint(x: -8970, y: $0.frame.midY)) } }
    reader.lookup(for: .shortcut) { .found(Passage(text: "Parrot", words: [word])) }
    #expect(!reader.canPause)
    try #require(try await eventually { isMarked })
    // Opening the menu is a click in parry.
    reader.pointerInteraction(.leftMouseDown, local: true)
    reader.togglePause()
    #expect(isMarked)
    reader.pointerInteraction(.leftMouseDown)
    #expect(!isMarked && reader.isPaused)
}

@Test @MainActor func hoverReadsWordsSelectedInTheLineAClickStopped() async throws {
    let hover = try HoveredSample("One parrot, two parrots."), reader = hover.reader, sample = hover.sample
    defer { hover.close() }
    #expect(try await hover.reads(at: 0))
    reader.pointerInteraction(.leftMouseDown)
    sample.setSelectedRange(NSRange(location: 4, length: 6))
    #expect(try await hover.reads(at: 1))
    reader.pointerInteraction(.rightMouseDown)
    #expect(reader.active == nil)
    #expect(try await hover.staysQuiet(at: 40))
    reader.stop()
    reader.sampleMoved(to: .zero)
    #expect(try await hover.staysQuiet(at: 20))
}

@Test @MainActor func clearingAReadSelectionKeepsTheStoppedLineQuiet() async throws {
    let hover = try HoveredSample("One parrot, two parrots."), reader = hover.reader, sample = hover.sample
    defer { hover.close() }
    #expect(try await hover.reads(at: 0))
    reader.pointerInteraction(.leftMouseDown)
    sample.setSelectedRange(NSRange(location: 4, length: 6))
    #expect(try await hover.reads(at: 1))
    reader.stop()
    // An arrow key clears the selection without another click.
    sample.setSelectedRange(NSRange(location: 4, length: 0))
    #expect(try await hover.staysQuiet(at: 20))
    // Selecting the same words again is a new selection.
    sample.setSelectedRange(NSRange(location: 4, length: 6))
    #expect(try await hover.reads(at: 30))
    reader.stop()
    sample.setSelectedRange(NSRange(location: 4, length: 0))
    reader.sampleMoved(to: .zero)
    #expect(try await hover.reads(at: 20))
}

@Test @MainActor func fingersRestingOnATrackpadDoNotScroll() async throws {
    let hover = try HoveredSample(), reader = hover.reader
    defer { hover.close() }
    func scroll(_ distance: Int32) throws -> NSEvent {
        try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: distance, wheel2: 0, wheel3: 0)
            .flatMap(NSEvent.init(cgEvent:)))
    }
    #expect(try await hover.reads(at: 0))
    reader.pointerInteraction(try scroll(0))
    #expect(reader.active == .hover)
    reader.pointerInteraction(.rightMouseDown)
    reader.pointerInteraction(try scroll(0))
    #expect(try await hover.staysQuiet(at: 8))
    reader.pointerInteraction(try scroll(5))
    #expect(try await hover.reads(at: 9))
}

@Test @MainActor func hoverReadsTheSameWordSelectedElsewhere() async throws {
    let hover = try HoveredSample("One parrot, two parrots."), reader = hover.reader, sample = hover.sample
    defer { hover.close() }
    sample.setSelectedRange(NSRange(location: 4, length: 6))
    #expect(try await hover.reads(at: 0))
    reader.pointerInteraction(.leftMouseDown)
    sample.setSelectedRange(NSRange(location: 16, length: 6))
    #expect(try await hover.reads(at: 1))
}

@Test @MainActor func aStoppedLineStaysQuietWhenItsTextChanges() async throws {
    let hover = try HoveredSample(), reader = hover.reader
    defer { hover.close() }
    func find(_ text: String, shift: CGFloat = 0) {
        let rect = CGRect(x: 100 - shift, y: 100 + shift, width: 400 + 2 * shift, height: 20)
        let line = TextBox(range: NSRange(location: 0, length: text.utf16.count), rect: rect)
        reader.lookup(for: .hover) { .found(Passage(text: text, lines: [line])) }
    }
    find("Closed Mondays, but open late")
    try #require(try await eventually { hover.helper.launches.count == 1 })
    reader.pointerInteraction(.leftMouseDown)
    #expect(reader.active == nil)
    // A link on the web and text recognition can both give a slightly different line.
    for text in ["Closed", "Closed Mondavs. but open late"] {
        find(text, shift: 2)
        for _ in 0..<200 where reader.active != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(reader.active == nil)
    }
}

@Test @MainActor func shortcutAwayFromSamplePreviewsOnlyVisibleTextAndRespectsSelection() {
    let (window, sample) = sampleWindow()
    defer { window.close() }
    let reader = Reader(store: TestDefaults(), speech: silentEngine())
    reader.sampleView = sample
    defer { reader.stop() }

    reader.toggle(at: .zero, local: true)
    #expect(reader.active == .preview)
    #expect(reader.feedback == nil)
    reader.toggle(at: .zero, local: true)
    #expect(reader.active == nil)

    sample.setSelectedRange(NSRange(location: 4, length: 6))
    reader.toggle(at: .zero, local: true)
    #expect(reader.active == .shortcut)
    reader.settingsPageChanged()
    #expect(reader.active == nil)
    reader.preview()
    #expect(reader.active == .preview)
    reader.settingsPageChanged()
    #expect(reader.active == nil)

    sample.isHidden = true
    reader.toggle(at: .zero, local: true)
    #expect(reader.active == nil)
    #expect(reader.notice.text == reader.accessWarning ?? L("empty") && reader.feedback == nil)
    reader.settingsPageChanged()
    reader.lookup(for: .shortcut) { .found(Passage(text: "From another app.")) }
    reader.settingsPageChanged()
    #expect(reader.active == .shortcut)
}

@Test @MainActor func closingSettingsStopsTheSampleButNotAReadingFromAnotherApp() throws {
    let (window, sample) = sampleWindow()
    defer { window.close() }
    let app = AppDelegate(reader: Reader(store: TestDefaults(), speech: silentEngine()))
    let reader = app.reader
    reader.sampleView = sample
    defer { reader.stop() }
    func close() { app.windowWillClose(Notification(name: NSWindow.willCloseNotification)) }

    reader.preview()
    #expect(reader.active == .preview)
    close()
    #expect(reader.active == nil)
    sample.setSelectedRange(NSRange(location: 4, length: 6))
    reader.toggle(at: .zero, local: true)
    #expect(reader.active == .shortcut)
    close()
    #expect(reader.active == nil)
    reader.refreshVoices()
    reader.preview(try #require(reader.voices.first))
    #expect(reader.previewVoice != nil)
    close()
    #expect(reader.previewVoice == nil)
    #expect(reader.active == nil)

    reader.lookup(for: .shortcut) { .found(Passage(text: "From another app.")) }
    close()
    #expect(reader.active == .shortcut)
}

@Test @MainActor func leavingSettingsKeepsHoverFromRepeatingASelectionInAnotherApp() async throws {
    _ = NSApplication.shared
    let helper = try FakeHelper("cat > /dev/null")
    defer { helper.remove() }
    let reader = Reader(store: TestDefaults(.kokoro), checkAccess: { _ in true }, speech: SpeechEngine(files: helper.files))
    defer { reader.stop() }
    func hover() async throws {
        reader.lookup(for: .hover) { .found(Passage(text: "From another app.", isSelection: true)) }
        try #require(try await eventually { reader.canPause || reader.active == nil })
    }
    try await hover()
    reader.settingsPageChanged()
    #expect(reader.active == .hover)
    reader.stop()
    try await hover()
    #expect(reader.active == nil)
}

@Test @MainActor func punctuationFeedbackFollowsTheSelectionAndVoiceSettings() throws {
    let (window, sample) = sampleWindow()
    defer { window.close() }
    let helper = try FakeHelper("cat > /dev/null")
    defer { helper.remove() }
    let reader = Reader(store: TestDefaults(.kokoro), checkAccess: { _ in false }, speech: SpeechEngine(files: helper.files))
    reader.sampleView = sample
    sample.reader = reader
    window.makeFirstResponder(sample)
    sample.setSelectedRange((sample.string as NSString).range(of: "."))
    func listen() {
        reader.preview()
        #expect(reader.active == nil)
        #expect(reader.feedback == L("empty"))
    }

    listen()
    reader.voice = "2"
    #expect(reader.feedback == nil)
    listen()
    reader.preferences.quality = .compact
    #expect(reader.feedback == nil)
    listen()
    reader.preferences.provider = .system
    #expect(reader.feedback == nil)
    reader.preferences.provider = .kokoro
    listen()
    sample.setSelectedRange(NSRange(location: 0, length: 3))
    #expect(reader.feedback == nil)
    sample.setSelectedRange((sample.string as NSString).range(of: "."))
    listen()
    window.makeFirstResponder(nil)
    sample.update("Another sample.", preferences: Preferences(), range: nil, isReading: true)
    #expect(reader.feedback == L("empty"))
    #expect(reader.accessWarning == L("missing"))
}

@Test @MainActor func sampleMarksExactlyOneWordInEveryLanguage() throws {
    let folders = try FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "lproj" }
    let (window, sample) = sampleWindow()
    defer { window.close() }
    for language in folders.map({ $0.deletingPathExtension().lastPathComponent }) {
        let text = try #require(translationTable(language)["sample"])
        sample.update(text, preferences: Preferences(), range: nil, isReading: false)
        window.layoutIfNeeded()
        let marker = try #require(sample.subviews.first { $0 is PreviewMarker })
        #expect(!marker.isHidden, "\(language)")
        let example = marker.frame.insetBy(dx: 3, dy: 0)
        var ranges = [NSRange](), words = [CGRect]()
        (text as NSString).enumerateSubstrings(in: NSRange(location: 0, length: text.utf16.count),
                                               options: .byWords) { _, word, _, _ in ranges.append(word) }
        for range in ranges {
            sample.update(text, preferences: Preferences(), range: range, isReading: true)
            sample.layoutSubtreeIfNeeded()
            words.append(marker.frame.insetBy(dx: 3, dy: 0))
        }
        words.sort { $0.minX < $1.minX }
        #expect(zip(words, words.dropFirst()).allSatisfy { $0.maxX <= $1.minX }, "\(language)")
        #expect(words.filter { $0.minX < example.maxX && example.minX < $0.maxX }.count == 1, "\(language)")
        sample.update(text, preferences: Preferences(), range: nil, isReading: true)
        sample.layoutSubtreeIfNeeded()
        #expect(marker.isHidden)
    }
}
