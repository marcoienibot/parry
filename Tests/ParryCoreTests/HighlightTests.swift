import AppKit
import ApplicationServices
import ScreenCaptureKit
import Testing
@testable import ParryCore
@testable import parry

/// These tests need their windows on top, so other test runs on this Mac wait. A busy Mac
/// can also take longer than the 0.2 seconds that parry waits for an app.
struct OnScreen: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing run: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { return try await run() }
        let file = open("/tmp/parry-on-screen-tests", O_CREAT | O_RDONLY, 0o666)
        try #require(file >= 0)
        defer { close(file) }
        let deadline = ContinuousClock.now + .seconds(300)
        while flock(file, LOCK_EX | LOCK_NB) != 0 {
            let error = errno
            try #require(error == EWOULDBLOCK || error == EINTR)
            try #require(ContinuousClock.now < deadline, "Timed out waiting for the screen")
            try await Task.sleep(for: .milliseconds(100))
        }
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 2)
        defer { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0) } // The default
        try await run()
    }
}

extension Trait where Self == OnScreen { static var onScreen: Self { OnScreen() } }

/// Hit testing needs a window that isn't fully transparent and that nothing else covers.
@MainActor func hittableWindow(_ size: CGSize, _ view: NSView, at origin: CGPoint = CGPoint(x: 180, y: 260)) async throws -> NSWindow {
    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let window = NSWindow(contentRect: CGRect(origin: origin, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0.05
    window.level = .statusBar
    window.title = UUID().uuidString
    window.contentView = view
    window.orderFrontRegardless()
    #expect(try await eventually { window.isOnTop() })
    return window
}

private extension NSWindow {
    /// The window server needs a moment to move windows.
    func isOnTop(at point: CGPoint? = nil) -> Bool {
        NSWindow.windowNumber(at: point ?? NSPoint(x: frame.midX, y: frame.midY), belowWindowWithWindowNumber: 0) == windowNumber
    }
}

func position(of range: NSRange, in passage: Passage, wholeLine: Bool = false) async -> CGRect? {
    await PositionFinder(passage).position(of: range, wholeLine: wholeLine, moved: .now)
}

/// Position in the coordinates that Accessibility uses.
@MainActor private func box(_ range: NSRange, in view: NSTextView) -> CGRect {
    let rect = view.accessibilityFrame(for: range)
    return CGRect(x: rect.minX, y: NSScreen.screens[0].frame.height - rect.maxY, width: rect.width, height: rect.height)
}

/// These tests read their own windows from another thread. If the main thread draws or lays out text meanwhile, they can crash.
private final class Editor: NSTextView {
    override func viewWillDraw() {}
    override func draw(_ rect: NSRect) {}
}

@MainActor private func editor(_ string: String, width: CGFloat = 600, wraps: Bool = true) -> (NSScrollView, NSTextView) {
    let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: width, height: 300)), text = Editor(frame: scroll.bounds)
    text.layoutManager?.backgroundLayoutEnabled = false
    text.isVerticallyResizable = true
    text.font = .systemFont(ofSize: 15)
    text.string = string
    if !wraps {
        text.maxSize = CGSize(width: 10_000, height: 10_000)
        text.isHorizontallyResizable = true
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.size = text.maxSize
    }
    scroll.documentView = text
    text.layoutManager?.ensureLayout(for: text.textContainer!)
    text.sizeToFit()
    return (scroll, text)
}

@MainActor private func editorWindow(_ string: String, width: CGFloat = 600) async throws -> (NSWindow, NSTextView) {
    let (scroll, text) = editor(string, width: width)
    return (try await hittableWindow(scroll.frame.size, scroll), text)
}

/// Wait until the element that shows a text answers at a point.
private func element(at point: CGPoint, showing text: String) async throws -> AXUIElement {
    var found: AXUIElement?, status = AXError.success, other: String?
    for _ in 0..<200 {
        status = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &found)
        other = found?.value(kAXValueAttribute) as? String
        if status == .success, let found, other == text { return found }
        try await Task.sleep(for: .milliseconds(20))
    }
    return try #require(nil as AXUIElement?, "Status \(status.rawValue) and \(found?.role ?? "nothing") “\(other ?? "")” at \(point)")
}

/// The laid out line, without the spaces around it. For the first character of a wrapped
/// line, accessibilityLine(for:) returns the line before it.
@MainActor private func line(at index: Int, in view: NSTextView, within limits: NSRange? = nil) -> CGRect {
    let layout = view.layoutManager!
    var glyphs = NSRange()
    layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: &glyphs)
    var line = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    if let limits { line = NSIntersectionRange(line, limits) }
    return box(CapturePage.visible(line, in: view.string as NSString), in: view).intersection(view.window!.contentScreenBox)
}

private extension CGRect {
    /// In AppKit's coordinates
    @MainActor var center: CGPoint { CGPoint(x: midX, y: NSScreen.screens[0].frame.height - midY) }
}

private extension NSWindow {
    var contentScreenBox: CGRect { CGRect(x: frame.minX, y: NSScreen.screens[0].frame.height - frame.maxY, width: frame.width, height: frame.height) }
}

/// Read from a word, as the shortcut does. Point at its first letter, or at the right edge of its last one.
@MainActor private func read(_ word: String, in view: NSTextView, atEnd: Bool = false) async throws -> Passage {
    let rect = box((view.string as NSString).range(of: word), in: view), text = view.string
    let point = CGPoint(x: atEnd ? rect.maxX - 1 : rect.minX + 1, y: rect.midY)
    let detail = Preferences().captureDetail
    let result = try await Task.detached {
        try CaptureAccessibility.pointed(at: point, hit: await element(at: point, showing: text), detail: detail)
    }.value
    var passage: Passage?
    if case .complete(.found(let found)) = result { passage = found }
    return try #require(passage, "\(result) at \(word)").startingAtPointedWord()
}

private extension Passage {
    init(text: String, sources: [TextSource], isSelection: Bool = false) {
        self.init(text: text, isSelection: isSelection)
        self.sources = sources
    }
}

private extension NSString {
    func ranges(of words: [String]) -> [NSRange] { words.map(range(of:)) }
}

@Suite(.serialized, .onScreen) struct HighlightTests {

/// The window server only shares a process's own windows without a permission.
@Test(.enabled(if: try canRunVisionRasterTest(),
               "The standalone Vision request in CI returned TextRecognition.CRImageReaderError code 9."))
@MainActor func captureNeverReadsAWindowInFrontOfText() async throws {
    let rows = ["First green parrot", "Second yellow canary", "Third old wooden fence", "Fourth quiet harbour"], font = NSFont.systemFont(ofSize: 16)
    let image = NSImage(size: CGSize(width: 500, height: 200), flipped: true) { frame in
        NSColor.white.setFill()
        frame.fill()
        for (i, row) in rows.enumerated() { row.draw(at: NSPoint(x: 40, y: 20 + i * 26), withAttributes: [.font: font, .foregroundColor: NSColor.black]) }
        return true
    }
    let window = try await hittableWindow(image.size, NSImageView(image: image)), frame = window.frame
    defer { window.close() }
    // Narrow, over the second and the third row
    let other = try await hittableWindow(CGSize(width: 65, height: 48), NSTextField(labelWithString: "Secret"), at: CGPoint(x: frame.minX + 100, y: frame.maxY - 94))
    defer { other.close() }
    let top = NSScreen.screens[0].frame.height - frame.maxY, point = CGPoint(x: frame.minX + 60, y: top + 30)
    let shared = try #require(await SCShareableContent.currentProcess.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
    var passage = try #require(await CaptureOCR.read(shared, at: point, detail: .words, isControl: false))
    // Vision can add a dot to a row of this faint window.
    #expect(passage.text.replacing(".", with: "") == rows.joined(separator: "\n"))
    #expect(await CaptureOCR.read(shared, at: point, detail: .lines, isControl: true)?.text.replacing(".", with: "") == rows[0])
    // The boxes are where the text is. The highlight doesn't cover the other window.
    #expect(abs(passage.lines[0].rect.minX - frame.minX - 40) < 4 && abs(passage.lines[0].rect.midY - point.y) < 4)
    passage.window = shared.windowID
    #expect(passage.lines.map { passage.isUncovered(at: $0.rect) } == [true, false, false, true])
}

/// The picture of a button or a menu item can show others below it.
@Test @MainActor func captureTellsControlsFromPictures() async throws {
    let view = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 60)), button = NSButton(title: "Save", target: nil, action: nil)
    let picture = NSImageView(image: NSImage(size: CGSize(width: 100, height: 40), flipped: false) { NSColor.red.setFill(); $0.fill(); return true })
    (button.frame, picture.frame) = (CGRect(x: 0, y: 10, width: 100, height: 40), CGRect(x: 150, y: 10, width: 100, height: 40))
    [button, picture].forEach(view.addSubview)
    let window = try await hittableWindow(view.frame.size, view), y = NSScreen.screens[0].frame.height - window.frame.midY, x = window.frame.minX
    defer { window.close() }
    #expect(await Task.detached { [50, 200].map { CaptureAccessibility.isControl(at: CGPoint(x: x + $0, y: y)) } }.value == [true, false])
}

@Test @MainActor func highlightFindsEveryWordOfALongTextWhereverItScrolls() async throws {
    let words = (1...3000).map { "word\($0)" + ($0 % 90 == 0 ? ".\r\n\r\n🦜" : "") }
    let (window, view) = try await editorWindow(words.joined(separator: " "))
    defer { window.close() }
    let source = view.string as NSString
    let passage = try await read("word3", in: view), text = passage.text as NSString
    #expect(passage.text.hasPrefix("word3 word4"))
    #expect(passage.text.hasSuffix("word2970.\r\n\r\n🦜 " + words[2970...].joined(separator: " ")))
    for word in ["word3 ", "word1500", "word2971", "word3 "] {
        let spoken = text.range(of: word.trimmingCharacters(in: .whitespaces)), own = source.range(of: word.trimmingCharacters(in: .whitespaces))
        if word != "word3 " {
            for wholeLine in [false, true] { #expect(await position(of: spoken, in: passage, wholeLine: wholeLine) == nil) }
        }
        view.scrollRangeToVisible(own)
        #expect(await position(of: spoken, in: passage) == box(own, in: view))
        // The first line starts before the reading does.
        #expect(await position(of: spoken, in: passage, wholeLine: true) == line(at: own.location, in: view))
    }
    // Every word in the window, including the first and the last one of each line
    let shown = view.accessibilityVisibleCharacterRange()
    var rows = Set<CGFloat>()
    for number in 1...3000 {
        let own = source.range(of: "word\(number) ")
        guard own.length > 0, number >= 3, NSIntersectionRange(own, shown) == own, number % 90 != 0 else { continue }
        let word = NSRange(location: own.location, length: own.length - 1), row = line(at: word.location, in: view)
        guard row.minY > window.contentScreenBox.minY, row.maxY < window.contentScreenBox.maxY else { continue }
        rows.insert(row.minY)
        #expect(await position(of: text.range(of: "word\(number)"), in: passage, wholeLine: true) == row, "\(number)")
    }
    #expect(rows.count > 10)
    // Reading can start at the first letter of a wrapped line, and at the last one.
    view.scroll(.zero)
    let second = NSMaxRange(view.accessibilityRange(forLine: 0))
    let start = source.substring(from: second).prefix { $0 != " " }, end = source.substring(to: second).split(separator: " ").last!
    #expect(try await read(String(start), in: view).text.hasPrefix(start + " "))
    #expect(try await read(String(end), in: view, atEnd: true).text.hasPrefix(end + " " + start + " "))
}

@Test @MainActor func highlightOnlyShowsWhatIsOnTop() async throws {
    let (window, view) = try await editorWindow("one two three")
    defer { window.close() }
    let passage = try await read("one", in: view), word = NSRange(location: 4, length: 3), expected = box(word, in: view)
    #expect(await position(of: word, in: passage) == expected)
    window.level = .init(NSWindow.Level.floating.rawValue - 1) // The highlight is above it.
    let marker = Highlight()
    marker.show(expected.insetBy(dx: -40, dy: -40), with: Preferences())
    defer { marker.hide() }
    #expect(try await eventually { Self.markerFrame()?.contains(expected.center) == true && window.isOnTop(at: expected.center) })
    #expect(await position(of: word, in: passage) == expected, "parry's own highlight must not hide the word")
    marker.show(.null, with: Preferences())
    #expect(Self.markerFrame() == nil)
    // The same text in another window, such as the next tab
    let (cover, _) = try await editorWindow("one two three")
    #expect(await position(of: word, in: passage) == nil)
    cover.close()
    #expect(try await eventually { window.isOnTop(at: expected.center) })
    #expect(await position(of: word, in: passage) == expected)
    window.setFrameOrigin(NSPoint(x: 230, y: 300))
    let moved = expected.offsetBy(dx: 50, dy: -40)
    #expect(try await eventually { window.isOnTop(at: moved.center) })
    #expect(await position(of: word, in: passage) == moved)
}

@Test @MainActor func highlightMarksOnlyTheWordIfALineIsPartlyHidden() async throws {
    let (window, view) = try await editorWindow("one two three four five six seven")
    defer { window.close() }
    let passage = try await read("one", in: view), word = NSRange(location: 0, length: 3)
    #expect(await position(of: word, in: passage, wholeLine: true) == line(at: 0, in: view))
    let last = box((view.string as NSString).range(of: "seven"), in: view).center
    let cover = try await hittableWindow(CGSize(width: 60, height: 60), NSView(), at: CGPoint(x: last.x - 30, y: last.y - 30))
    #expect(await position(of: word, in: passage, wholeLine: true) == box(word, in: view))
    cover.close()

    // A line that doesn't wrap continues under the next pane.
    let (left, long) = editor((1...80).map { "word\($0)" }.joined(separator: " "), width: 300, wraps: false), (right, _) = editor("Notes")
    right.frame.origin.x = 300
    let panes = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 300))
    panes.subviews = [left, right]
    let split = try await hittableWindow(panes.frame.size, panes)
    defer { split.close() }
    let words = try await read("word1", in: long), first = NSRange(location: 0, length: 5)
    #expect(await position(of: first, in: words, wholeLine: true) == box(first, in: long))
}

@Test @MainActor func highlightWorksInAPopoverButNotUnderOne() async throws {
    let (window, view) = try await editorWindow("one two three")
    defer { window.close() }
    let passage = try await read("one", in: view), word = NSRange(location: 4, length: 3)
    let (content, text) = editor("four five six", width: 200)
    let popover = NSPopover()
    popover.animates = false
    popover.contentViewController = NSViewController()
    popover.contentViewController?.view = content
    popover.contentSize = CGSize(width: 200, height: 300)
    popover.show(relativeTo: view.bounds.insetBy(dx: 0, dy: 100), of: view, preferredEdge: .minY)
    defer { popover.close() }
    let own = try #require(content.window)
    own.level = .statusBar
    own.setFrameOrigin(NSPoint(x: window.frame.minX - 10, y: window.frame.minY))
    #expect(try await eventually { own.isOnTop(at: box(word, in: view).center) && own.isOnTop(at: box(word, in: text).center) })
    #expect(await position(of: word, in: passage) == nil)
    let inside = try await read("four", in: text)
    #expect(await position(of: word, in: inside, wholeLine: true) == line(at: 0, in: text))
}

@Test @MainActor func highlightFollowsEditsOnlyWithMatchingContext() async throws {
    let rows = ["A", "B", "C"].map { $0 + " 12345678 target 12345678\n" }
    let original = "First. " + rows.joined() + "A bird saw a cat and a 🦜"
    let (window, view) = try await editorWindow(original)
    defer { window.close() }
    let passage = try await read("First", in: view), text = passage.text as NSString, finder = PositionFinder(passage)
    let target = text.range(of: "target", options: .backwards)
    let words = text.ranges(of: ["bird", "a cat", "and", "🦜"]).map { NSRange(location: $0.location, length: min($0.length, 4)) } + [target]
    func areMarked(after shift: Int = 0) async -> Bool {
        for word in words {
            var start = text.rangeOfComposedCharacterSequence(at: word.location)
            start.location += shift
            guard await finder.position(of: word, wholeLine: false, moved: .now)?.minX == box(start, in: view).minX else { return false }
        }
        return true
    }
    func edit(_ range: NSRange, _ new: String) { view.insertText(new, replacementRange: range) }
    #expect(await areMarked())
    edit(NSRange(location: 0, length: 0), "Hello! ")
    #expect(await areMarked(after: 7))
    let shifted = NSRange(location: target.location + 7, length: target.length)
    #expect(await finder.position(of: target, wholeLine: true, moved: .now) == line(at: shifted.location, in: view))
    edit(NSRange(location: 0, length: 7), "")
    #expect(await areMarked())
    // The row before has the same words.
    edit(text.range(of: rows[2]), "")
    #expect(await finder.position(of: target, wholeLine: false, moved: .now) == nil)
    // “a” is now a letter of “cat”.
    view.string = original
    edit(text.range(of: "A b"), "")
    #expect(await finder.position(of: words[1], wholeLine: false, moved: .now) == nil)
    // An answer in a chat can still grow.
    view.string = original
    edit(NSRange(location: text.length, length: 0), " and more")
    #expect(await areMarked())
    view.string = "Gone"
    for word in words { #expect(await finder.position(of: word, wholeLine: false, moved: .now) == nil) }
    // The last word of the second paragraph is gone, too far away to matter for the first one.
    view.string = "One.\nTwo birds sing in the evening"
    let second = try await read("Two", in: view)
    edit(NSRange(location: 26, length: 8), "")
    #expect(second.sources.first?.location == 5)
    #expect(await position(of: NSRange(location: 0, length: 3), in: second) == box(NSRange(location: 5, length: 3), in: view))
}

@Test @MainActor func highlightFollowsRepeatedEditsInAnEditorAndItsSelection() async throws {
    let original = "A quick note.\nThe wind carried the little blue boat out beyond the lighthouse.\nA fisherman waved."
    let (window, view) = try await editorWindow(original)
    defer { window.close() }
    let text = original as NSString, word = text.range(of: "lighthouse")
    for selected in [false, true] {
        view.string = original
        view.setSelectedRange(selected ? NSRange(location: 14, length: text.length - 14) : NSRange())
        let passage = selected ? try await selection(at: box(word, in: view), showing: original) : try await read("A", in: view)
        let finder = PositionFinder(passage), spoken = (passage.text as NSString).range(of: "lighthouse")
        let moved = ContinuousClock.now
        for now in [original, String(original.dropFirst(14)), "🦜 " + original, "🦜 " + original + " A wave.", original] {
            view.string = now
            let here = (now as NSString).range(of: "lighthouse")
            let marked = await finder.position(of: spoken, wholeLine: false, moved: moved)
            #expect(marked == box(here, in: view), "At \(here.location), selected \(selected)")
            #expect(await finder.position(of: spoken, wholeLine: true, moved: moved) == line(at: here.location, in: view))
        }
        view.string = original.replacingOccurrences(of: "lighthouse", with: "boathouse")
        #expect(await finder.position(of: spoken, wholeLine: false, moved: moved) == nil)
    }
}

@Test @MainActor func highlightNeverMovesToAnotherCopyOfTheSameWords() async throws {
    let paragraph = "An old lighthouse stood on the headland above a quiet fishing village.\n"
    let (window, view) = try await editorWindow(paragraph)
    defer { window.close() }
    for copies in [1, 2] {
        view.string = String(repeating: paragraph, count: copies)
        let passage = try await read("An", in: view), finder = PositionFinder(passage)
        let word = (passage.text as NSString).range(of: "headland")
        view.string = "New. " + String(repeating: paragraph, count: 3 - copies)
        for whole in [false, true] { #expect(await finder.position(of: word, wholeLine: whole, moved: .now) == nil) }
    }
}

@Test @MainActor func highlightWontFindAPartOfALongerWordAfterAnEdit() async throws {
    let (window, view) = try await editorWindow("A bright blue bird")
    defer { window.close() }
    let passage = try await read("A", in: view), word = (passage.text as NSString).range(of: "bird")
    let finder = PositionFinder(passage)
    view.string = "New. A bright blue bird"
    #expect(await finder.position(of: word, wholeLine: false, moved: .now) == box((view.string as NSString).range(of: "bird"), in: view))
    view.string += "house"
    #expect(await position(of: word, in: passage) == nil)
    #expect(await finder.position(of: word, wholeLine: false, moved: .now) == nil)
}

@Test @MainActor func highlightChecksEachPartOfAnEditedLine() async throws {
    let view = Host(), window = try await hittableWindow(CGSize(width: 620, height: 100), view)
    defer { window.close() }
    let parts = ["The little red boat", "sailed past the lighthouse"]
    view.text = parts.joined(separator: " ")
    let source = try #require(try await view.passage().sources.first)
    let sources = parts.map { part in
        let offset = (view.text as NSString).range(of: part).location
        return TextSource(element: source.element, text: part, location: offset, start: offset)
    }
    let passage = Passage(text: view.text, sources: sources), finder = PositionFinder(passage)
    let moved = ContinuousClock.now
    for shares in [Host.Shares.ranges, .value] {
        view.shares = shares
        view.text = "Once " + passage.text
        for word in ["past", "little"] {
            let spoken = (passage.text as NSString).range(of: word)
            let mark = await finder.position(of: spoken, wholeLine: true, moved: moved)
            #expect(mark == view.box((view.text as NSString).range(of: word)))
        }
        view.text = passage.text
        #expect(await finder.position(of: (passage.text as NSString).range(of: "little"), wholeLine: false, moved: moved)
                == view.box((view.text as NSString).range(of: "little")))
    }
    // A style split the two copies. Deleting one must not move its marker to the other.
    let first = sources[0], second = TextSource(element: first.element, text: first.text, location: 20, start: 20)
    let repeated = Passage(text: first.text + " " + first.text, sources: [first, second])
    view.text = "Once " + first.text
    #expect(await position(of: (first.text as NSString).range(of: "little"), in: repeated) == nil)
}

@Test @MainActor func highlightChecksTheSameSmallRangeAfterMoving() async throws {
    let view = Host(), window = try await hittableWindow(CGSize(width: 650, height: 100), view)
    defer { window.close() }
    view.text = "The little blue boat sailed past the lighthouse to the shore."
    let passage = try await view.passage(), finder = PositionFinder(passage), text = passage.text as NSString
    let moved = ContinuousClock.now
    for (i, word) in ["boat", "sailed", "past", "lighthouse"].enumerated() {
        if i == 1 { view.text = "An edit. " + passage.text }
        view.requests = []
        let spoken = text.range(of: word), now = (view.text as NSString).range(of: word)
        let rect = await finder.position(of: spoken, wholeLine: false, moved: moved)
        #expect(rect == view.box(now))
        #expect(view.requests.filter { $0 == "value" }.count == (i == 1 ? 1 : 0))
        if i != 1 { #expect(view.requests.filter { $0 == "string" }.count == 1) }
    }
}

/// A web page splits a line into several elements, and each one can change.
@Test @MainActor func highlightMarksOnlyTheWordBesideChangedText() async throws {
    let page = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 100))
    let left = Host(frame: CGRect(x: 0, y: 0, width: 70, height: 100)), right = Host(frame: CGRect(x: 70, y: 0, width: 230, height: 100))
    (left.text, right.text) = ("one two", "three four five")
    page.subviews = [left, right]
    let window = try await hittableWindow(page.frame.size, page)
    defer { window.close() }
    var sources = try await left.passage().sources + right.passage().sources
    sources[1].start = 8
    let passage = Passage(text: "one two three four five", sources: sources), finder = PositionFinder(passage)
    let moved = ContinuousClock.now, one = NSRange(location: 0, length: 3), four = NSRange(location: 14, length: 4)
    func line(at word: NSRange) async -> CGRect? { await finder.position(of: word, wholeLine: true, moved: moved) }
    let whole = left.box(NSRange(location: 0, length: 7)).union(right.box(NSRange(location: 0, length: 15)))
    for word in [one, four] { #expect(await line(at: word) == whole) }
    right.text = "other text here"
    #expect(await line(at: one) == left.box(one))
    // The remembered line now starts before its element does.
    right.text = "Oh, three four five"
    #expect(await line(at: one) == left.box(one))
    let shifted = right.box(NSRange(location: 10, length: 4))
    #expect(await finder.position(of: four, wholeLine: false, moved: moved) == shifted)
    #expect(await line(at: four)?.contains(shifted) == true)
    #expect(await line(at: one) == left.box(one))
    right.text = "three four five and more"
    #expect(await line(at: one) == whole)
}

/// Chrome answers a hit test at a new point with an estimate, and with the real element if it's asked there again.
private final class EstimatingPage: NSView {
    var estimate: NSView?
    var hits = 0
    private var last: NSPoint?
    override func hitTest(_ point: NSPoint) -> NSView? {
        defer { (last, hits) = (point, hits + 1) }
        return point == last ? super.hitTest(point) : estimate ?? super.hitTest(point)
    }
}

@Test @MainActor func highlightTrustsAnEstimateOnlyAtTheEndsOfALine() async throws {
    let page = EstimatingPage(frame: CGRect(x: 0, y: 0, width: 300, height: 100))
    let left = Host(frame: CGRect(x: 0, y: 0, width: 70, height: 100)), right = Host(frame: CGRect(x: 70, y: 0, width: 230, height: 100))
    (left.text, right.text) = ("one two", "three four five")
    page.subviews = [left, right]
    let window = try await hittableWindow(page.frame.size, page)
    defer { window.close() }
    let sources = try await left.passage().sources + right.passage().sources
    func passage(separator: String) -> Passage {
        var sources = sources
        sources[1].start = 7 + separator.utf16.count
        return Passage(text: left.text + separator + right.text, sources: sources)
    }
    let line = passage(separator: " "), one = NSRange(location: 0, length: 3), two = NSRange(location: 4, length: 3)
    let whole = left.box(NSRange(location: 0, length: 7)).union(right.box(NSRange(location: 0, length: 15)))
    for (word, sibling) in [(one, right), (NSRange(location: 14, length: 4), left)] {
        page.estimate = sibling
        #expect(await position(of: word, in: line, wholeLine: true) == whole)
    }
    // Text that isn't selected can really cover the line.
    page.estimate = right
    #expect(await position(of: one, in: Passage(text: left.text, sources: [sources[0]], isSelection: true), wholeLine: true) == left.box(one))
    page.estimate = left
    // A style can end inside a word.
    let both = left.box(two).union(right.box(NSRange(location: 0, length: 5)))
    #expect(await position(of: NSRange(location: 4, length: 8), in: passage(separator: "")) == both)
    // Other text of the same reading covers the word, such as a sticky heading or label.
    page.estimate = nil
    right.frame = page.bounds
    for passage in [line, passage(separator: "\n\n")] {
        for wholeLine in [false, true] { #expect(await position(of: one, in: passage, wholeLine: wholeLine) == nil) }
    }
    // A short heading only covers the start of the line.
    right.frame.size.width = 30
    #expect(await position(of: two, in: passage(separator: "\n\n"), wholeLine: true) == left.box(two))
    // A title is cut off before the next text on its line.
    left.frame.size.width = 40
    right.frame = CGRect(x: 40, y: 0, width: 260, height: 100)
    #expect(await position(of: two, in: line) == nil)
    for wholeLine in [false, true] { #expect(await position(of: one, in: line, wholeLine: wholeLine) == left.box(one)) }
    #expect(await position(of: NSRange(location: 14, length: 4), in: line, wholeLine: true) == right.box(NSRange(location: 6, length: 4)))
}

/// A wrap can hide the space at the start of an element. Chrome leaves it out of the positions, so each letter
/// has the place of the next one.
@Test @MainActor func highlightStartsAtTheFirstLetterAfterAWrap() async throws {
    let page = EstimatingPage(frame: CGRect(x: 0, y: 0, width: 400, height: 140))
    func add(_ text: String, x: CGFloat, y: CGFloat = 0, isLate: Bool = false) -> Host {
        let host = Host(frame: CGRect(x: x, y: y, width: CGFloat(text.count * 10), height: 80))
        (host.text, host.isLate) = (text, isLate)
        page.addSubview(host)
        return host
    }
    let hosts = [add("plumage", x: 300, y: 40), add(" et un ", x: 0, isLate: true), add("bec", x: 60), add(" sans dents", x: 90)]
    let (and, link, rest) = (hosts[1], hosts[2], hosts[3])
    let window = try await hittableWindow(page.frame.size, page)
    defer { window.close() }
    var text = "", sources = [TextSource]()
    for host in hosts {
        var source = try #require(try await host.passage().sources.first)
        source.start = text.utf16.count
        sources.append(source)
        text += host.text
    }
    func range(_ word: String) -> NSRange { (text as NSString).range(of: word) }
    let passage = Passage(text: text, sources: sources)
    // The pointed element starts after its space.
    let pointed = TextSource(element: sources[1].element, text: "et un ", location: 1, start: 8)
    let whole = and.box(NSRange(location: 0, length: 1)).union(rest.box(NSRange(location: 0, length: 11)))
    for passage in [passage, Passage(text: text, sources: [pointed] + sources[2...])] {
        for (word, box) in [("et", and.box(NSRange(location: 0, length: 2))), ("un", and.box(NSRange(location: 3, length: 2))),
                            ("bec", link.box(NSRange(location: 0, length: 3))), ("dents", rest.box(NSRange(location: 6, length: 5)))] {
            #expect(await position(of: range(word), in: passage) == box, "\(word)")
            page.hits = 0
            #expect(await position(of: range(word), in: passage, wholeLine: true) == whole, "\(word)")
            #expect(page.hits == 5) // The word, both ends of its part and the far end of the others
        }
    }
    // A selection can start and stop inside an element.
    let selected = Passage(text: "ec sans", sources: [TextSource(element: sources[2].element, text: "ec", location: 1, start: 0),
                                                      TextSource(element: sources[3].element, text: " sans", location: 0, start: 2)])
    #expect(await position(of: NSRange(location: 0, length: 2), in: selected, wholeLine: true)
        == link.box(NSRange(location: 1, length: 2)).union(rest.box(NSRange(location: 0, length: 5))))
    // Without the text around it, Chrome tells whether a wrap hides the first space or the last one, or there's no marker.
    for (isLate, answers) in [(true, true), (false, true), (true, false)] {
        (and.isLate, and.cut, and.answers) = (isLate, isLate ? 0 : 1, answers)
        for (word, location) in [("et", 1), ("un", 4), (" et", 0)] {
            let source = TextSource(element: sources[1].element, text: word, location: location, start: 5)
            // The space before a button is selected too.
            let part = Passage(text: " Save\(word)", sources: [TextSource(element: sources[3].element, text: " ", location: 5, start: 0), source],
                               isSelection: true)
            let letters = and.box(NSRange(location: max(location, 1) - (isLate ? 1 : 0), length: 2))
            for wholeLine in [false, true] {
                let marker = await position(of: (part.text as NSString).range(of: word.trimmingCharacters(in: .whitespaces)), in: part, wholeLine: wholeLine)
                #expect(marker == (answers ? letters : nil), "\(word)")
            }
        }
    }
    (and.isLate, and.cut, and.answers) = (true, 0, true)
    // Another window of the same app covers the start of the last part.
    let cover = try await hittableWindow(CGSize(width: 20, height: 20), NSView(), at: CGPoint(x: window.frame.minX + 91, y: window.frame.minY + 50))
    #expect(await position(of: range("et"), in: passage, wholeLine: true) == and.box(NSRange(location: 0, length: 2)))
    cover.close()
    // The next wrap hides the last space. The first one is in its place, or hidden too.
    link.frame.origin.y = 40
    and.cut = 1
    for (isLate, start) in [(false, 1), (true, 0)] {
        and.isLate = isLate
        #expect(await position(of: range("et"), in: passage) == and.box(NSRange(location: start, length: 2)))
        #expect(await position(of: range("et"), in: passage, wholeLine: true) == and.box(NSRange(location: start, length: 5)))
    }
    // Without an answer from the next text, the word still gets a marker.
    link.protects = true
    (and.isLate, and.cut) = (false, 1)
    #expect(await position(of: range("et"), in: passage) == and.box(NSRange(location: 1, length: 2)))
    // The next rows
    (rest.text, rest.rowLength, rest.isLate) = (" one two six ten", 8, true)
    let six = NSRange(location: 9, length: 3)
    for (wholeLine, length) in [(false, 3), (true, 7)] {
        #expect(await position(of: six, in: try rest.passage(), wholeLine: wholeLine)
            == rest.box(NSRange(location: 0, length: length)).offsetBy(dx: 0, dy: 20))
    }
}

@Test @MainActor func highlightOnlyMovesToTheLetterBeforeAfterAHiddenSpace() async throws {
    let view = Host(), window = try await hittableWindow(CGSize(width: 200, height: 100), view), one = NSRange(location: 1, length: 3)
    defer { window.close() }
    // The last letters can have no width of their own.
    for end in ["", "\u{200E}", "\u{200B}", "\u{AD}", "🦜", "e\u{301}", "\u{200E} "] {
        for isLate in [false, true] {
            (view.text, view.isLate) = (" one" + end, isLate)
            #expect(await position(of: one, in: try view.passage()) == view.box(NSRange(location: isLate ? 0 : 1, length: 3)), "\(end.unicodeScalars)")
        }
    }
    view.isLate = false
    view.text = " one\u{200E} "
    view.cut = 1
    #expect(await position(of: one, in: try view.passage()) == view.box(one))
    // Other apps count their letters.
    view.text = " one two"
    view.counts = true
    #expect(await position(of: one, in: try view.passage()) == view.box(one))
    (view.counts, view.cut) = (false, 0)
    // The last word is gone, too far away to matter for this one.
    view.text = " one two three four"
    let passage = try await view.passage()
    view.text = " one two three"
    #expect(await position(of: one, in: passage) == view.box(one))
    // Nothing to see
    view.text = " \u{200B}"
    #expect(await position(of: NSRange(location: 1, length: 1), in: try view.passage()) == nil)
}

@Test @MainActor func highlightFindsARangeThatStartsBeforeItsParagraph() async throws {
    let view = Host(), window = try await hittableWindow(CGSize(width: 200, height: 100), view)
    defer { window.close() }
    view.text = "… sang"
    var sources = try await view.passage().sources
    sources[0].start = 9
    let passage = Passage(text: "one two\n\n… sang", sources: sources)
    // A voice can report the line breaks together with the “…”.
    for (length, word, line) in [(3, view.box(NSRange(location: 0, length: 1)), view.box(NSRange(location: 0, length: 6))), (2, nil, nil)] {
        let gap = NSRange(location: 7, length: length)
        #expect(await position(of: gap, in: passage) == word)
        #expect(await position(of: gap, in: passage, wholeLine: true) == line)
    }
    let (other, editor) = try await editorWindow(passage.text)
    defer { other.close() }
    #expect(await position(of: NSRange(location: 7, length: 4), in: try await read("one", in: editor)) == box(NSRange(location: 9, length: 1), in: editor))
}

@Test @MainActor func highlightedLinesStayInsideTheSelection() async throws {
    let (window, view) = try await editorWindow("zero one two three\r\nfour שלום עולם five", width: 100)
    defer { window.close() }
    let source = view.string as NSString
    let start = source.range(of: "two").location, selected = NSRange(location: start, length: source.range(of: "עולם").location + 4 - start)
    view.setSelectedRange(selected)
    let passage = try await selection(at: box(source.range(of: "zero"), in: view), showing: view.string)
    #expect(passage.isSelection && passage.lines.isEmpty && passage.words.isEmpty)
    let text = passage.text as NSString
    #expect(text as String == source.substring(with: selected))
    for word in ["two", "three", "four", "שלום", "עולם"] {
        let own = source.range(of: word)
        #expect(await position(of: text.range(of: word), in: passage) == box(own, in: view), "\(word)")
        #expect(await position(of: text.range(of: word), in: passage, wholeLine: true)
            == line(at: own.location, in: view, within: selected), "\(word)")
    }
    // A voice can report punctuation, several words or a range past the end.
    #expect(await position(of: NSRange(location: 0, length: 9), in: passage) == box(source.range(of: "two"), in: view))
    for range in [NSRange(location: text.length, length: 4), NSRange(location: NSNotFound, length: 0)] {
        #expect(await position(of: range, in: passage) == nil)
    }
}

/// The longest part of a text that fits on the row where it starts
@MainActor private func firstRow(of range: NSRange, in view: NSTextView) -> CGRect {
    var part = range
    while box(part, in: view).height > 25 { part.length -= 1 }
    return box(part, in: view)
}

/// Japanese voices can report several words at once.
@Test @MainActor func highlightStaysOnOneRowOfJapaneseText() async throws {
    let string = "今日はとても良い天気ですから散歩に行きましょう", text = string as NSString
    let (window, view) = try await editorWindow(string, width: 110)
    defer { window.close() }
    let passage = try await read("今日", in: view)
    var words = [NSRange](), wraps = 0
    text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byWords) { _, word, _, _ in words.append(word) }
    for (word, next) in zip(words, words.dropFirst()) {
        let both = word.union(next), place = await position(of: both, in: passage)
        if box(both, in: view).height > 25 { wraps += 1 }
        #expect(place == firstRow(of: both, in: view), "\(text.substring(with: word))")
    }
    #expect(wraps > 0)
}

/// A box around both rows would cover other words.
@Test @MainActor func highlightMarksTheFirstRowOfAWrappedWord() async throws {
    let string = "See extraordinarilylongwordmoreletters and shorter.", word = NSRange(location: 4, length: 34)
    let (window, view) = try await editorWindow(string, width: 125)
    defer { window.close() }
    #expect(box(word, in: view).height > 50)
    let place = await position(of: word, in: try await read("See", in: view))
    #expect(place == firstRow(of: word, in: view))

    // Chrome doesn't share its rows.
    let page = Host(), other = try await hittableWindow(CGSize(width: 200, height: 100), page, at: CGPoint(x: 180, y: 600))
    defer { other.close() }
    (page.text, page.rowLength) = ("one twothreefour five", 11)
    let passage = try await page.passage(), part = NSRange(location: 4, length: 7)
    #expect(await position(of: NSRange(location: 4, length: 12), in: passage) == page.box(part))
    for refused in [part, NSRange(location: 4, length: 1)] {
        page.refused = refused
        #expect(await position(of: NSRange(location: 4, length: 12), in: passage) == nil)
    }
    // The letters of vertical text are below each other.
    (page.text, page.rowLength, page.refused) = ("two", 1, nil)
    let top = page.box(NSRange(location: 0, length: 1)).origin
    #expect(await position(of: NSRange(location: 0, length: 3), in: try await page.passage()) == CGRect(origin: top, size: CGSize(width: 10, height: 60)))
}

private func selection(at rect: CGRect, showing text: String) async throws -> Passage {
    let result = try await Task.detached {
        try CaptureAccessibility.selection(in: await element(at: CGPoint(x: rect.midX, y: rect.midY), showing: text), ignoringSelection: nil)
    }.value
    var passage: Passage?
    if case .found(let found) = result { passage = found }
    return try #require(passage, "\(String(describing: result))")
}

/// What happens while parry looks for a word below the window
private final class Following: @unchecked Sendable {
    var spoken: NSRange?, asked = [String?](), moved = ContinuousClock.now
    /// Right before parry scrolls
    var isInFront: @MainActor () -> Bool = { true }

    func finder(_ passage: Passage, center: @escaping @MainActor () -> Void = {}) -> PositionFinder {
        PositionFinder(passage, keyAge: { 2 }, isInFront: { _ in DispatchQueue.main.sync { self.isInFront() } }) { element in
            // An action would stop the run loop of this process.
            self.asked.append(element.role)
            DispatchQueue.main.sync { center() }
        }
    }

    @MainActor func find(_ word: NSRange, _ finder: PositionFinder, scrolls: Bool = true) async -> CGRect? {
        spoken = scrolls ? word : nil
        return await finder.position(of: word, wholeLine: false, moved: moved) { self.spoken }
    }
}

/// A paragraph around texts
private final class Page: NSView {
    var role = kAXGroupRole
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .init(rawValue: role) }
    override func accessibilityChildren() -> [Any]? { subviews }
}

/// Text whose app counts, delays or refuses requests.
private final class Host: WebText {
    /// What the app shares besides the bounds of a range
    enum Shares { case ranges, value, title, label, selection }
    var text = "one two three"
    var shares = Shares.ranges
    var requests = [String]()
    var onRequest: (String) -> Void = { _ in }
    var delay = 0.0
    var protects = false
    var selected = NSRange()
    var rowLength: Int?
    /// Whether a wrap hides the first space, and how many of the last letters have no place
    var isLate = false, cut = 0
    /// Whether it says which of its letters it shows, like Chrome
    var answers = true
    /// Whether the app counts its letters, unlike Chrome
    var counts = false
    var scrolled: CGFloat = 0
    /// Whether the app returns more than the line that it's asked for
    var isBroken = false
    /// A range without a place
    var refused: NSRange?
    /// Safari's ranges and markers don't count a bullet.
    var bullet = ""
    /// Firefox adds a bullet to the letters at the start of an item.
    var added = ""
    /// Safari's markers count hidden text.
    var unread = ""
    /// Before macOS 27.3, Safari's ranges end at the first bold letter, but not in the paragraph around the text.
    var bold: Int?, paragraph: Host?
    override func accessibilityParent() -> Any? { paragraph ?? super.accessibilityParent() }
    private func log<T>(_ name: String, _ value: T) -> T {
        requests.append(name)
        onRequest(name)
        Thread.sleep(forTimeInterval: delay)
        return value
    }
    /// Whether the app only shares the frame of the whole text
    private var isLabel: Bool { [.title, .label].contains(shares) }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { isLabel ? .button : .staticText }
    override func accessibilityTitle() -> String? { shares == .title ? text : nil }
    override func accessibilityValue() -> Any? { [.ranges, .value, .label].contains(shares) ? log("value", text) : nil }
    override func isAccessibilityProtectedContent() -> Bool { log("protected", protects) }
    override func accessibilityNumberOfCharacters() -> Int { counts ? text.utf16.count : super.accessibilityNumberOfCharacters() }
    override func accessibilityLine(for index: Int) -> Int { isLabel ? 0 : super.accessibilityLine(for: index) }
    override func accessibilityRange(forLine line: Int) -> NSRange {
        isLabel ? NSRange(location: 0, length: text.utf16.count) : super.accessibilityRange(forLine: line)
    }
    override func accessibilityString(for range: NSRange) -> String? {
        guard shares == .ranges, NSMaxRange(range) <= text.utf16.count else { return nil }
        let answer = (range.location == 0 ? added : "") + (text as NSString).substring(with: range)
        return log("string", isBroken && requests.contains("bounds") ? answer + " and more" : answer)
    }
    @available(*, deprecated) override func accessibilityParameterizedAttributeNames() -> [NSAccessibility.ParameterizedAttribute] {
        super.accessibilityParameterizedAttributeNames()
            + ["AXTextMarkerRangeForUIElement", "AXStringForTextMarkerRange", "AXTextMarkerForPosition", "AXLengthForTextMarkerRange"].map { .init(rawValue: $0) }
    }
    @available(*, deprecated) override func accessibilityAttributeValue(_ attribute: NSAccessibility.ParameterizedAttribute, forParameter parameter: Any?) -> Any? {
        guard attribute.rawValue.contains("TextMarker") else { return super.accessibilityAttributeValue(attribute, forParameter: parameter) }
        guard answers else { return nil }
        func marker(_ index: Int) -> AXTextMarker { AXTextMarkerCreate(kCFAllocatorDefault, [UInt8(index + 10)], 1) }
        let length = text.utf16.count - bullet.utf16.count + unread.utf16.count
        switch attribute.rawValue {
        case "AXStringForTextMarkerRange": return String(text.dropFirst(isLate ? 1 : 0))
        case "AXTextMarkerForPosition":
            let point = (parameter as! NSValue).pointValue, origin = window!.convertPoint(toScreen: frame.origin)
            let row = rowLength.map { Int((origin.y + 70 - point.y) / 20) * $0 } ?? 0
            return marker(min(max(0, row + Int(((point.x - origin.x) / 10).rounded())), length))
        case "AXLengthForTextMarkerRange":
            let range = parameter as! AXTextMarkerRange, ends = [AXTextMarkerRangeCopyStartMarker(range), AXTextMarkerRangeCopyEndMarker(range)]
            return Int(AXTextMarkerGetBytePtr(ends[1])[0]) - Int(AXTextMarkerGetBytePtr(ends[0])[0])
        // The paragraph starts a row earlier.
        default: return AXTextMarkerRangeCreate(kCFAllocatorDefault, marker(paragraph != nil && parameter as? Host == paragraph ? -10 : 0), marker(length))
        }
    }
    override func accessibilitySelectedText() -> String? {
        (text as NSString).substring(with: NSRange(location: selected.location, length: min(7, text.utf16.count - selected.location)))
    }
    override func accessibilitySelectedTextRange() -> NSRange { selected }
    override func accessibilityFrame(for range: NSRange) -> NSRect {
        guard !isLabel, range != refused else { return .zero }
        let letters = Array(text.utf16.dropFirst(isLate ? 1 : bullet.utf16.count).dropLast(cut).prefix(bold ?? text.utf16.count)), end = min(NSMaxRange(range), letters.count)
        guard range.location < end else {
            guard !bullet.isEmpty || bold != nil else { return log("bounds", .zero) }
            // Safari has a place after the last letter.
            let last = accessibilityFrame(for: NSRange(location: letters.count - 1, length: 1))
            return CGRect(x: last.maxX - 2, y: last.minY, width: 2, height: last.height)
        }
        // Chrome gives an emoji's width to its first half, and none to the second or to a control character.
        func width(_ part: Range<Int>) -> Int {
            letters[part].count { !(0xDC00...0xDFFF ~= $0 || Unicode.Scalar($0).map(CharacterSet.controlCharacters.union(.nonBaseCharacters).contains) == true) }
        }
        let row = rowLength ?? .max, first = range.location / row, last = (end - 1) / row, origin = window!.convertPoint(toScreen: frame.origin)
        let x = first == last ? width(first * row..<range.location) : 0, length = first == last ? width(range.location..<end) : row
        return log("bounds", CGRect(x: origin.x + CGFloat(x * 10), y: origin.y + 50 + scrolled - CGFloat(last * 20),
                                    width: CGFloat(length * 10), height: CGFloat((last - first) * 20 + 20)))
    }
    /// All of the text in a reading, without the capture
    func passage() async throws -> Passage {
        let rect = box(NSRange(location: 0, length: 1)), text = text
        let element = try await Task.detached { try await element(at: CGPoint(x: rect.midX, y: rect.midY), showing: text) }.value
        return Passage(text: text, sources: [TextSource(element: element, text: text, location: 0, start: 0)])
    }
    func box(_ range: NSRange) -> CGRect {
        let rect = CGRect(x: window!.frame.minX + frame.minX + CGFloat(range.location * 10), y: window!.frame.minY + frame.minY + 50, width: CGFloat(range.length * 10), height: 20)
        return CGRect(x: rect.minX, y: NSScreen.screens[0].frame.height - rect.maxY, width: rect.width, height: rect.height)
    }
}

@Test func parryOnlyScrollsInTimeAndNotAfterAKeyOrAStop() async {
    let end = ContinuousClock.now + .seconds(60)
    #expect(PositionFinder.mayScroll(until: end, keyAge: 1.1))
    #expect(!PositionFinder.mayScroll(until: end, keyAge: 0.9))
    #expect(!PositionFinder.mayScroll(until: .now - .seconds(1), keyAge: 2))
    #expect(await !Task { withUnsafeCurrentTask { $0?.cancel() }; return PositionFinder.mayScroll(until: end, keyAge: 2) }.value)
}

/// The text is in a pane that ends above its window.
@Test @MainActor func theReadingBringsItsNextWordsIntoATextView() async throws {
    let (pane, view) = editor((1...3000).map { "word\($0)" }.joined(separator: " ")), other = NSTextView()
    let page = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 380))
    pane.frame.origin.y = 80
    [pane, other].forEach(page.addSubview)
    let window = try await hittableWindow(page.frame.size, page)
    defer { window.close() }
    let passage = try await read("word3", in: view), text = passage.text as NSString, top = window.contentScreenBox.minY
    let reading = Following(), finder = reading.finder(passage)
    func own(_ word: String) -> CGRect { box((view.string as NSString).range(of: word), in: view) }
    func find(_ word: String, scrolls: Bool = true) async -> CGRect? { await reading.find(text.range(of: word), finder, scrolls: scrolls) }
    // The test process isn't an app that could have the focus.
    func focus(_ view: NSView?) { NSApp.setAccessibilityApplicationFocusedUIElement(view) }
    focus(view)
    defer { focus(nil) }
    let last = "word\(try #require((3...3000).last { own("word\($0) ").maxY < top + 300 }))"
    let next = "word\(try #require((3...3000).first { own("word\($0) ").minY > top + 300 }))"
    #expect(await find(next) == nil, "No spoken word could be seen yet")
    #expect(await find(last) == own(last))
    #expect(await find(next, scrolls: false) == nil)
    // Someone can pause or skip during the lookup.
    for spoken in [nil, text.range(of: last)] {
        reading.isInFront = { reading.spoken = spoken; return true }
        #expect(await find(next) == nil && view.visibleRect.minY == 0)
    }
    reading.isInFront = { true }
    let selected = view.selectedRange()
    #expect(await find(next) == own(next) && view.selectedRange() == selected)
    #expect(1..<2.5 ~= (own(next).minY - top) / own(next).height, "The line above it stays")
    // After someone did something, it waits until a spoken word can be seen again.
    let changes: [@MainActor () -> Void] = [
        { view.setSelectedRange(NSRange(location: 9, length: 0)) }, { focus(other) }, { reading.isInFront = { false } },
        { reading.moved = .now }, { view.scroll(.zero) },
        { view.textStorage?.replaceCharacters(in: (view.string as NSString).range(of: "word900"), with: "edit900") },
    ]
    for (n, change) in changes.enumerated() {
        view.scroll(NSPoint(x: 0, y: 30))
        #expect(await find(last) == own(last))
        change()
        let distance = view.visibleRect.minY
        for word in ["word900", "word902"] { #expect(await find(word) == nil && view.visibleRect.minY == distance, "\(n)") }
        reading.isInFront = { true }
    }
    #expect(await find(last) == own(last))
    #expect(await find("word902") == own("word902"))
}

/// A browser centers a whole text. If the page cuts it off, Chrome also scrolls inside of its box.
@Test @MainActor func aPageOnlyScrollsToTextThatFitsAndIsNotCutOff() async throws {
    let page = Page(frame: CGRect(x: 0, y: 0, width: 200, height: 100)), view = Host(frame: page.bounds)
    page.addSubview(view)
    view.rowLength = 20
    let window = try await hittableWindow(page.frame.size, page)
    defer { window.close() }
    /// What parry asks the browser to center for two words below the window. The page only scrolls to the first one, and the voice goes on meanwhile.
    func centered(rows: Int = 8, end: String = "", by distance: CGFloat = 30) async throws -> [String?] {
        view.text = String(repeating: "green parrots fly to", count: rows) + end
        view.scrolled = 0
        let reading = Following(), first = NSRange(location: 80, length: 5), second = NSRange(location: 100, length: 5)
        let finder = reading.finder(try await view.passage()) { (view.scrolled, reading.spoken) = (distance, second) }
        #expect(await reading.find(NSRange(location: 20, length: 5), finder) != nil)
        #expect((await reading.find(first, finder) != nil) == (view.scrolled > 0))
        #expect(await reading.find(second, finder) == nil)
        return reading.asked
    }
    for end in ["", "🦜", "e\u{301}"] { #expect(try await centered(end: end) == [kAXGroupRole], "Alone in its paragraph \(end)") }
    #expect(try await centered(by: 0) == [kAXGroupRole], "The app does nothing, so parry only asks once")
    #expect(try await centered(rows: 30).isEmpty, "The middle of a long text would be far below the word")
    for role in [kAXScrollAreaRole, "AXWebArea"] {
        page.role = role
        #expect(try await centered() == [kAXStaticTextRole], "\(role) isn't a paragraph")
    }
    page.role = kAXGroupRole
    page.addSubview(Host(frame: .zero))
    #expect(try await centered() == [kAXStaticTextRole], "Beside a link")
}

@Test @MainActor func highlightAsksForNothingOnceContentIsProtected() async throws {
    let group = Host(frame: CGRect(x: 0, y: 0, width: 200, height: 100)), view = Host(frame: group.bounds)
    group.addSubview(view)
    let window = try await hittableWindow(group.frame.size, group)
    defer { window.close() }
    let word = NSRange(location: 4, length: 3), passage = try await view.passage(), finder = PositionFinder(passage)
    let selection = Passage(text: passage.text, sources: passage.sources, isSelection: true)
    func lookup(moved: ContinuousClock.Instant = .now) async -> CGRect? {
        view.requests = []
        return await finder.position(of: word, wholeLine: true, moved: moved)
    }
    #expect(await lookup() == view.box(NSRange(location: 0, length: 13)))
    view.protects = true
    #expect(await lookup() == nil)
    #expect(Set(view.requests) == ["protected"])
    // The request for Chrome's positions looks for one too.
    view.requests = []
    await Task.detached { await ChromeCapture.requestPositions(of: selection, isBrowser: { _ in true }) { _ in Issue.record("Asked Chrome") } }.value
    #expect(Set(view.requests) == ["protected"])
    view.protects = false
    #expect(await lookup() != nil)
    // After a click, scroll or app switch, a parent is checked at once. Otherwise within a second.
    group.protects = true
    #expect(await lookup() == nil)
    #expect(Set(view.requests) == ["protected"])
    group.protects = false
    #expect(await lookup() != nil)
    group.protects = true
    #expect(await lookup() == nil)
    group.protects = false
    let moved = ContinuousClock.now
    #expect(await lookup(moved: moved) != nil)
    group.protects = true
    let start = ContinuousClock.now
    while await lookup(moved: moved) != nil, .now < start + .seconds(3) { try await Task.sleep(for: .milliseconds(20)) }
    #expect(.now - start < .seconds(1))
    #expect(Set(view.requests) == ["protected"])
    // A slow lookup can't outlast that check.
    group.protects = false
    view.delay = 0.06
    view.rowLength = 30
    var since: ContinuousClock.Instant?, late = [String]()
    view.onRequest = { name in
        if name == "string", since == nil { (group.protects, since) = (true, .now) }
        if let since, .now - since > .seconds(1) { late.append(name) }
    }
    view.text = String(repeating: view.text + " ", count: 200)
    let slow = PositionFinder(try await view.passage())
    #expect(await slow.position(of: word, wholeLine: true, moved: .now) == nil)
    #expect(since != nil && late.isEmpty, "\(late)")
    // Before it scrolls, too
    (group.protects, view.delay, view.onRequest) = (false, 0, { _ in })
    let reading = Following(), next = reading.finder(try await view.passage()), below = NSRange(location: 124, length: 3)
    #expect(await reading.find(word, next) != nil)
    #expect(await next.position(of: below, wholeLine: false, moved: reading.moved) {
        usleep(1_100_000)
        (group.protects, view.requests) = (true, [])
        return below
    } == nil)
    #expect(view.requests.isEmpty && reading.asked.isEmpty)
}

@Test @MainActor func highlightStopsAskingWhenItIsNoLongerNeeded() async throws {
    let view = Host(), window = try await hittableWindow(CGSize(width: 200, height: 100), view)
    defer { window.close() }
    let passage = try await view.passage(), word = NSRange(location: 4, length: 3), finder = PositionFinder(passage)
    for request in ["protected", "string", "bounds"] {
        view.requests = []
        let stopped = Task { await finder.position(of: word, wholeLine: true, moved: .now) }
        view.onRequest = { if $0 == request { stopped.cancel() } }
        #expect(await stopped.value == nil)
        #expect(view.requests.firstIndex(of: request) == view.requests.count - 1, "\(view.requests)")
    }
    view.onRequest = { _ in }

    // A new word every 50 ms, each replacing the last, from an app that takes 30 ms for every answer
    view.delay = 0.03
    view.requests = []
    var pending: Task<CGRect?, Never>?
    for _ in 0..<30 {
        pending?.cancel()
        pending = Task { await finder.position(of: word, wholeLine: false, moved: .now) }
        try await Task.sleep(for: .milliseconds(50))
    }
    pending?.cancel()
    _ = await pending?.value
    let count = view.requests.count
    #expect(count > 1 && count < 30, "\(count) requests of 30 ms in 1.5 s")
    // Once a word lasts long enough, it's found again.
    for _ in 0..<2 { #expect(await finder.position(of: word, wholeLine: false, moved: .now) != nil) }
}

/// Some apps only share a title or the selected text. Others don't share trustworthy ranges, or answer with too much.
@Test @MainActor func highlightWorksWithWhatAnAppShares() async throws {
    let view = Host(), window = try await hittableWindow(CGSize(width: 200, height: 100), view)
    defer { window.close() }
    let whole = NSRange(location: 0, length: 13), word = NSRange(location: 4, length: 3), point = view.box(whole).center
    let element = try #require(try await view.passage().sources.first).element
    // Browsers can count line breaks differently, or start at the paragraph instead of the page.
    for shares in [Host.Shares.ranges, .value, .selection] {
        view.shares = shares
        for (length, isHighlighted) in [(7, true), (8, false), (3, false)] {
            view.selected = NSRange(location: 0, length: length)
            let result = try await Task.detached { try CaptureAccessibility.selection(in: element, ignoringSelection: nil) }.value
            guard case .found(let passage) = result else { Issue.record("Missing selection"); return }
            #expect(passage.text == "one two")
            #expect(await position(of: word, in: passage) == (isHighlighted ? view.box(word) : nil))
            guard shares == .selection, isHighlighted else { continue }
            // The same words are selected somewhere else.
            view.text = "six one two x"
            view.selected.location = 4
            #expect(await position(of: word, in: passage) == nil)
            view.text = "one two three"
        }
    }
    for shares in [Host.Shares.title, .label] {
        view.text = "one two three"
        view.shares = shares
        let frame = view.box(NSRange(location: 0, length: 20)).insetBy(dx: 0, dy: -40)
        let result = try await Task.detached {
            try CaptureAccessibility.pointed(at: CGPoint(x: frame.midX, y: frame.midY), hit: element, detail: .words)
        }.value
        guard case .complete(.found(let label)) = result else { Issue.record("Missing label at \(point)"); return }
        #expect(label.text == view.text)
        #expect(await position(of: word, in: label) == label.lines[0].rect)
        let cover = try await hittableWindow(CGSize(width: 60, height: 100), NSView(), at: CGPoint(x: window.frame.maxX - 60, y: window.frame.minY))
        for wholeLine in [false, true] { #expect(await position(of: word, in: label, wholeLine: wholeLine) == nil) }
        cover.close()
        #expect(try await eventually { window.isOnTop(at: CGPoint(x: window.frame.maxX - 30, y: window.frame.midY)) })
        // The end is too far away to matter for the word itself.
        view.text = "one two threw"
        for wholeLine in [false, true] { #expect(await position(of: NSRange(location: 0, length: 3), in: label, wholeLine: wholeLine) == nil) }
        view.text = "six"
        #expect(await position(of: word, in: label) == nil)
    }

    view.text = "one two three"
    view.shares = .ranges
    let sources = [TextSource(element: element, text: view.text, location: 0, start: 0),
                   TextSource(element: element, text: "one", location: 0, start: 14)]
    view.requests = []
    view.isBroken = true
    #expect(await position(of: word, in: Passage(text: "one two three one", sources: sources), wholeLine: true) == view.box(word))
}

/// The ranges of a list item in Safari don't count its bullet.
@Test @MainActor func highlightFindsTheWordsOfASafariListItem() async throws {
    let view = Host(), window = try await hittableWindow(CGSize(width: 400, height: 100), view)
    defer { window.close() }
    for bullet in ["• ", "10. ", "一、", ""] {
        (view.text, view.bullet) = (bullet + "Two brown eggs and a loaf", "")
        let text = view.text as NSString
        var passage = try await view.passage()
        (passage.sources[0].rest, passage.sources[0].extra) = (0, -bullet.utf16.count)
        view.bullet = bullet
        let finder = PositionFinder(passage), start = ContinuousClock.now
        for word in ["Two", "brown", "eggs", "a", "loaf"] {
            let range = text.range(of: word == "a" ? "a " : word), own = NSRange(location: range.location - bullet.utf16.count, length: word.count)
            let place = await finder.position(of: NSRange(location: range.location, length: word.count), wholeLine: false, moved: start)
            #expect(place == view.box(own), "\(word) after \(bullet)")
        }
        if !bullet.isEmpty { #expect(await position(of: NSRange(location: 0, length: 2), in: passage) == nil) }
        // The page shows something else there, or the text has changed.
        passage.sources[0].rest = -40
        #expect(await position(of: text.range(of: "eggs"), in: passage) == nil)
        passage.sources[0].rest = 0
        // Whole rows
        view.rowLength = 10
        for (word, x, row, length) in [("brown", 0, 0, 9), ("eggs", 0, 1, 10), ("loaf", 1, 2, 4)] {
            let place = await position(of: text.range(of: word), in: passage, wholeLine: true)
            #expect(place == view.box(NSRange(location: x, length: length)).offsetBy(dx: 0, dy: CGFloat(row * 20)), "Row of \(word) after \(bullet)")
        }
        view.rowLength = nil
        // The text can grow or end earlier meanwhile, but not change before the word or next to it.
        let eggs = text.range(of: "eggs"), place = view.box(NSRange(location: 10, length: 4))
        for (now, isRight) in [("Two brown eggs and a loaf and tea", true), ("Two brown eggs and a lo", true), ("My two brown eggs and a loaf", false),
                               ("Brown eggs and a loaf", false), ("Two brown bugs and a loaf", false)] {
            view.text = bullet + now
            #expect(await position(of: eggs, in: passage) == (isRight ? place : nil), "\(now) after \(bullet)")
        }
        // Text that only the markers count can be hidden or new, so nothing says how far they are off.
        view.text = text as String
        for now in ["", " and tea"] {
            view.unread = now
            #expect(await position(of: eggs, in: passage) == (now.isEmpty ? place : nil), "Hidden\(now) after \(bullet)")
        }
        view.unread = ""
        view.onRequest = { [weak view] in if $0 == "value" { view?.text = "\(text) and tea" } }
        #expect(await position(of: eggs, in: passage) == place, "New text after \(bullet)")
        view.onRequest = { _ in }
    }
    let paragraph = Host(frame: CGRect(x: 0, y: 20, width: 400, height: 100))
    (view.text, view.bullet, view.rowLength, paragraph.text, paragraph.rowLength) = ("• Two brown eggs", "", 10, "My basket Two brown eggs", 10)
    window.contentView = NSView()
    for part in [paragraph, view] { window.contentView?.addSubview(part) }
    var item = try await view.passage()
    (item.sources[0].rest, item.sources[0].extra) = (0, -2)
    (view.bullet, view.bold, view.paragraph) = ("• ", 4, paragraph)
    for (word, x, row, line) in [("Two", 0, 0, 9), ("brown", 4, 0, 9), ("eggs", 0, 1, 4)] {
        let range = (item.text as NSString).range(of: word), down = CGFloat(row * 20)
        #expect(await position(of: range, in: item) == view.box(NSRange(location: x, length: word.count)).offsetBy(dx: 0, dy: down), "\(word)")
        #expect(await position(of: range, in: item, wholeLine: true) == view.box(NSRange(location: 0, length: line)).offsetBy(dx: 0, dy: down), "Row of \(word)")
    }
    (view.bold, view.paragraph, view.rowLength) = (nil, nil, nil)
    // The bullet can be in another element of the row.
    let next = Host(frame: CGRect(x: 40, y: 0, width: 200, height: 100))
    (view.text, view.bullet, view.frame.size.width, next.text) = ("• Two ", "• ", 40, "eggs")
    window.contentView = NSView()
    for part in [view, next] { window.contentView?.addSubview(part) }
    var sources = try await [view.passage().sources[0], next.passage().sources[0]]
    (sources[0].rest, sources[0].extra, sources[1].rest, sources[1].start) = (0, -2, 0, 6)
    let row = await position(of: NSRange(location: 6, length: 4), in: Passage(text: "• Two eggs", sources: sources), wholeLine: true)
    #expect(row == view.box(NSRange(location: 0, length: 8)))
}

@Test @MainActor func highlightFindsTheWordsOfAFirefoxListItem() async throws {
    let view = Host(), window = try await hittableWindow(CGSize(width: 400, height: 100), view)
    defer { window.close() }
    view.text = "Two brown eggs and a loaf"
    var sources = try await view.passage().sources
    (view.added, sources[0].start) = ("• ", 2)
    for (passage, isRight) in [("• Two brown eggs and a loaf", true), ("- Two brown eggs and a loaf", false)] {
        for word in ["Two", "loaf"] {
            let own = (view.text as NSString).range(of: word), place = await position(of: NSRange(location: own.location + 2, length: own.length),
                                                                                      in: Passage(text: passage, sources: sources))
            #expect(place == (isRight || word == "loaf" ? view.box(own) : nil), "\(word) in \(passage)")
        }
    }
}

/// Chrome doesn't share the lines of web text, so each one is found by its bounds.
@Test(arguments: [true, false]) @MainActor func highlightFindsEachLineOfWebTextOnce(sharesRanges: Bool) async throws {
    let view = Host()
    view.rowLength = 30
    view.text = String(repeating: "word1 word2 word3 word4 word5 ", count: 200)
    let window = try await hittableWindow(CGSize(width: 650, height: 100), view)
    defer { window.close() }
    let finder = PositionFinder(try await view.passage()), start = ContinuousClock.now
    if !sharesRanges { view.shares = .value }
    func line(at location: Int) async -> CGRect? {
        view.requests = []
        return await finder.position(of: NSRange(location: location, length: 5), wholeLine: true, moved: start)
    }
    func row(_ length: Int) -> CGRect { view.box(NSRange(location: 0, length: length)).offsetBy(dx: 0, dy: 20) }
    var counts = [(values: Int, bounds: Int)]()
    for location in [30, 36, 42, 48] {
        #expect(await line(at: location) == row(29))
        counts.append((view.requests.filter { $0 == "value" }.count, view.requests.filter { $0 == "bounds" }.count))
    }
    print("Requests for each word of a web line:", counts)
    #expect(counts[0].values == 1)
    let isFresh = .now - start < .milliseconds(500)
    #expect(!isFresh || counts.dropFirst().allSatisfy { $0 == (sharesRanges ? 0 : 1, 2) })
    // Now the text wraps after three words, and then after six.
    view.rowLength = 18
    #expect(await line(at: 24) == row(17))
    view.rowLength = 36
    let change = ContinuousClock.now, wider = view.box(NSRange(location: 0, length: 35))
    while await line(at: 24) != wider, .now - change < .seconds(3) { try await Task.sleep(for: .milliseconds(20)) }
    #expect(.now - change < .seconds(1))
    // The eleventh row, below the page and then in it
    #expect(await line(at: 360) == nil)
    view.scrolled = 200
    #expect(await line(at: 360) == wider)
}

/// A phrase of Kokoro audio that is all quiet voice, so its words are spread over all of it.
private static func phrase(seconds: Int) -> Data {
    let samples = (0..<24000 * seconds).map { Int16(340 * sin(Double($0) * .pi / 60)) }
    var bytes = Data()
    func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) } }
    add(UInt32(44 + samples.count * 2)) // The length that the helper sends first
    bytes += Data("RIFF".utf8); add(UInt32(36 + samples.count * 2)); bytes += Data("WAVEfmt ".utf8)
    add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(24000)); add(UInt32(48000)); add(UInt16(2)); add(UInt16(16))
    bytes += Data("data".utf8); add(UInt32(samples.count * 2))
    samples.forEach { add($0) }
    return bytes
}

/// The marker on the screen
@MainActor private static func markerFrame() -> CGRect? {
    NSApp.windows.first { ($0 as? NSPanel)?.ignoresMouseEvents == true && $0.isVisible && $0.level == .floating }?.frame
}

/// A reading of a text view by the real reader, with recorded audio.
@MainActor private final class Reading {
    let reader: Reader, passage: Passage, view: NSTextView
    var pressedMouseButtons = 0
    private let helper: FakeHelper, audio: URL

    init(_ passage: Passage, of view: NSTextView, seconds: Int, scope: Scope = .word, trigger: Trigger = .shortcut) throws {
        (self.passage, self.view) = (passage, view)
        audio = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try HighlightTests.phrase(seconds: seconds).write(to: audio)
        helper = try FakeHelper("while read request; do cat '\(audio.path)'; done")
        var pressed: () -> Int = { 0 }
        reader = Reader(store: TestDefaults(.kokoro), checkAccess: { _ in true }, pressedMouseButtons: { pressed() },
                        speech: SpeechEngine(files: helper.files))
        reader.preferences.scope = scope
        pressed = { [unowned self] in pressedMouseButtons }
        reader.lookup(for: trigger) { .found(passage) }
    }

    func end() {
        reader.stop()
        helper.remove()
        try? FileManager.default.removeItem(at: audio)
    }

    /// Whether the marker is where the word that the voice reported last, or its line, is now
    func isRight() -> Bool {
        guard let marker = HighlightTests.markerFrame(), let spoken = reader.marked?.range else { return false }
        let start = view.string.utf16.count - passage.text.utf16.count, height = NSScreen.screens[0].frame.height
        let word = NSRange(location: start + spoken.location, length: spoken.length)
        let rect = reader.preferences.scope == .word ? box(word, in: view) : line(at: word.location, in: view)
        let frame = CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
        return frame.insetBy(dx: -2, dy: -1).integral == marker
    }
}

@Test(arguments: [Scope.word, .line]) @MainActor func highlightReturnsToTheSpokenWordAfterAnInteraction(scope: Scope) async throws {
    let text = (1...400).map { "word\($0)" }.joined(separator: " ")
    let (window, view) = try await editorWindow(text)
    defer { window.close() }
    let reading = try Reading(try await read("word31", in: view), of: view, seconds: 5, scope: scope), reader = reading.reader
    defer { reading.end() }
    let app = AppDelegate(reader: reader), change = Notification(name: NSApplication.didChangeScreenParametersNotification)
    func moveDisplays() { app.displays = []; app.applicationDidChangeScreenParameters(change) }
    func marksTheNextWord() async throws -> Bool {
        let last = reader.marked?.range
        return try await eventually { reader.marked?.range != last && reading.isRight() && keepsDisplayOn() }
    }
    for _ in 0..<3 { #expect(try await marksTheNextWord()) }
    for (name, act) in [("scroll", { view.scroll(NSPoint(x: 0, y: 25)); reader.pointerInteraction(.scrollWheel) }),
                        ("click", { reader.pointerInteraction(.leftMouseDown) }),
                        ("another app", { reader.changedApp() }), ("another Space", app.changedSpace),
                        ("another display", moveDisplays)] as [(String, () -> Void)] {
        act()
        #expect(Self.markerFrame() == nil, "\(name)")
        #expect(try await marksTheNextWord(), "\(name)")
        #expect(reader.active == .shortcut)
    }
    // Page Down moves the text without telling parry.
    view.scroll(NSPoint(x: 0, y: 10))
    #expect(try await marksTheNextWord())
    view.scroll(NSPoint(x: 0, y: 600))
    #expect(try await eventually { Self.markerFrame() == nil && !keepsDisplayOn() })
    view.scroll(.zero)
    #expect(try await marksTheNextWord())
    reader.stop()
    #expect(Self.markerFrame() == nil && reader.marked == nil)

    // Nothing can tell where text in an image went.
    let area = TextBox(range: NSRange(location: 0, length: text.utf16.count), rect: box(NSRange(location: 0, length: 5), in: view))
    for act in [app.changedSpace, moveDisplays] as [() -> Void] {
        reader.lookup(for: .shortcut) { .found(Passage(text: text, lines: [area])) }
        #expect(try await eventually { Self.markerFrame() != nil })
        // Only the brightness of a display changed.
        app.applicationDidChangeScreenParameters(change)
        #expect(Self.markerFrame() != nil)
        act()
        #expect(Self.markerFrame() == nil && reader.marked == nil && reader.active == .shortcut)
        reader.stop()
    }
    reader.lookup(for: .shortcut) { .found(Passage(text: text, lines: [area])) }
    #expect(try await eventually { Self.markerFrame() != nil && keepsDisplayOn() })
    reader.pointerInteraction(.scrollWheel)
    #expect(Self.markerFrame() == nil && reader.marked == nil && reader.active == .shortcut)
    #expect(try await eventually { !keepsDisplayOn() })
}

/// The shortcut and hover use the same marker in the sample as Listen does, and none above it.
@Test(arguments: [Trigger.shortcut, .hover, .preview]) @MainActor func sampleMarksTheSpokenWord(trigger: Trigger) async throws {
    let sample = SampleText(frame: CGRect(x: 0, y: 0, width: 600, height: 100))
    sample.update("The parrot is green.", preferences: Preferences(), range: nil, isReading: true)
    let window = try await hittableWindow(sample.frame.size, sample)
    defer { window.close() }
    let audio = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Self.phrase(seconds: 1).write(to: audio)
    let helper = try FakeHelper("while read request; do cat '\(audio.path)'; done")
    let reader = Reader(store: TestDefaults(.kokoro), checkAccess: { _ in true }, speech: SpeechEngine(files: helper.files))
    defer { reader.stop(); helper.remove(); try? FileManager.default.removeItem(at: audio) }
    reader.sampleView = sample
    reader.preferences.delay = 0.05
    let word = box(NSRange(location: 4, length: 6), in: sample), point = CGPoint(x: word.midX, y: word.midY)
    switch trigger {
    case .shortcut: reader.toggle(at: point, local: true)
    case .hover: reader.preferences.hover = true; reader.sampleMoved(to: point)
    case .preview: sample.setSelectedRange(NSRange(location: 4, length: 9)); reader.preview()
    }
    let words = [(0, 3), (4, 6), (11, 2), (14, 5)].map(NSRange.init)
    let expected = trigger == .preview ? Array(words[1...2]) : Array(words[1...])
    var marked = [NSRange](), isCovered = false
    #expect(try await eventually {
        if let range = reader.previewRange, range != marked.last { marked.append(range) }
        isCovered = isCovered || Self.markerFrame() != nil
        return marked.count == expected.count
    })
    #expect(marked == expected && !isCovered)
}

@Test @MainActor func highlightDropsALineOnceFollowChanges() async throws {
    let view = Host(), window = try await hittableWindow(CGSize(width: 200, height: 100), view)
    defer { window.close() }
    let reading = try Reading(try await view.passage(), of: NSTextView(), seconds: 6, scope: .line)
    defer { reading.end() }
    view.onRequest = { if $0 == "bounds" { reading.reader.preferences.scope = .word } }
    #expect(try await eventually { Self.markerFrame() != nil })
    #expect(Self.markerFrame()?.width != view.box(NSRange(location: 0, length: 13)).width + 4)
}

@Test @MainActor func highlightFollowsTextThatMovesDuringALongWord() async throws {
    let (window, view) = try await editorWindow("one" + String(repeating: "\n", count: 40))
    defer { window.close() }
    let passage = Passage(text: "one", sources: try await read("one", in: view).sources.map {
        TextSource(element: $0.element, text: "one", location: 0, start: 0)
    })
    let reading = try Reading(passage, of: view, seconds: 20)
    defer { reading.end() }
    func isRight() -> Bool {
        guard let marker = Self.markerFrame() else { return false }
        let rect = box(NSRange(location: 0, length: 3), in: view), top = NSScreen.screens[0].frame.height - marker.maxY
        return abs(marker.minX - rect.minX + 2) <= 1 && abs(top - rect.minY + 1) <= 1
    }
    #expect(try await eventually { isRight() })
    view.scroll(NSPoint(x: 0, y: 5))
    #expect(!isRight())
    var start = ContinuousClock.now
    #expect(try await eventually { isRight() })
    #expect(.now - start < .seconds(1))
    // While a window is dragged by its title bar, there's no telling where it goes.
    reading.pressedMouseButtons = 1
    reading.reader.pointerInteraction(.leftMouseDown)
    for step in 1...40 {
        window.setFrameOrigin(NSPoint(x: 180 + step, y: 260))
        try await Task.sleep(for: .milliseconds(10))
        #expect(Self.markerFrame() == nil)
    }
    reading.pressedMouseButtons = 0
    #expect(try await eventually { isRight() })
    view.string = "new"
    start = .now
    #expect(try await eventually { Self.markerFrame() == nil })
    #expect(.now - start < .seconds(1))
    #expect(reading.reader.active == .shortcut)
}

@Test(.enabled(if: hasAudioOutput)) @MainActor func aPausedHighlightOnlyLooksForItsWordAfterAnInteraction() async throws {
    let view = Host(), window = try await hittableWindow(CGSize(width: 200, height: 100), view)
    defer { window.close() }
    let reading = try Reading(try await view.passage(), of: NSTextView(), seconds: 9, trigger: .hover), reader = reading.reader
    defer { reading.end() }
    try #require(try await eventually { reader.marked?.range != nil })
    #expect(reader.wordToFollow == nil)
    // Once someone uses the banner, the reading is their own.
    reader.press(.slower)
    #expect(reader.wordToFollow != nil)
    reading.pressedMouseButtons = 1
    #expect(reader.wordToFollow == nil)
    reading.pressedMouseButtons = 0
    reader.togglePause()
    #expect(reader.wordToFollow == nil)
    var frame: CGRect?
    #expect(try await eventually { frame = Self.markerFrame(); return frame != nil })
    let marker = try #require(frame), word = reader.marked?.range
    func settles(at frame: CGRect?) async throws {
        // Two seconds pass before it looks again for a word that it didn't find.
        for _ in 0..<8 {
            let count = view.requests.count
            try await Task.sleep(for: .seconds(frame == nil ? 2.5 : 0.8))
            if view.requests.count == count, Self.markerFrame() == frame { return }
        }
        Issue.record("It still looks for the word, or \(String(describing: Self.markerFrame())) isn't \(String(describing: frame)).")
    }
    func scroll(to distance: CGFloat) {
        view.scrolled = distance
        reader.pointerInteraction(.scrollWheel)
        #expect(Self.markerFrame() == nil)
    }
    try await settles(at: marker)
    // It doesn't give up after one failed look.
    scroll(to: 1000)
    try await Task.sleep(for: .seconds(3))
    view.scrolled = 0
    try await settles(at: marker)
    scroll(to: 1000)
    try await settles(at: nil)
    #expect(reader.isPaused && reader.marked?.range == word)
    // It looks again after a change, also this late in the pause. The banner may have covered the word.
    let banner = try #require(NSApp.windows.lazy.compactMap { $0.contentView as? BannerView }.first { $0.window?.isVisible == true })
    let place = try #require(banner.window).frame
    for change in [{ reader.preferences.scope = .off; reader.preferences.scope = .word }, { reader.press(.previous) }, { banner.dropped(place) }] {
        view.scrolled = 1000
        change()
        #expect(try await eventually { Self.markerFrame() == nil })
        // The app doesn't have the answer at once.
        try await Task.sleep(for: .milliseconds(500))
        view.scrolled = 0
        #expect(try await eventually { Self.markerFrame() == marker })
    }
    // Another Space or display hides it until it's found again.
    let app = AppDelegate(reader: reader), change = Notification(name: NSApplication.didChangeScreenParametersNotification)
    for act in [app.changedSpace, { app.displays = []; app.applicationDidChangeScreenParameters(change) }] as [() -> Void] {
        act()
        #expect(Self.markerFrame() == nil && reader.isPaused)
        #expect(try await eventually { Self.markerFrame() == marker })
    }
    // Nothing tells that the text moved, so it looks for the word when the reading goes on.
    view.scrolled = 20
    reader.togglePause()
    #expect(try await eventually { Self.markerFrame() == marker.offsetBy(dx: 0, dy: 20) })
    #expect(try await eventually { reader.marked?.range != word && Self.markerFrame().map { $0.minX > marker.minX } == true })
}

}
