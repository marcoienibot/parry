import AppKit
import ApplicationServices
import Testing
@testable import ParryCore
@testable import parry

@MainActor private protocol Glyphs: NSView { var glyphs: [CGRect] { get } }

/// Answers like text in Chrome: a length of 0 and no lines, without an error. Its frame ends where the visible part of the page does.
class WebText: NSView {
    override func accessibilityNumberOfCharacters() -> Int { 0 }
    override func accessibilityLine(for index: Int) -> Int { NSNotFound }
    override func accessibilityRange(forLine line: Int) -> NSRange { NSRange() }
    func clipped(_ rect: NSRect) -> NSRect {
        guard let page = window?.frame else { return rect }
        let bottom = min(max(rect.minY, page.minY), page.maxY), top = min(max(rect.maxY, page.minY), page.maxY)
        return NSRect(x: rect.minX, y: bottom, width: rect.width, height: top - bottom)
    }
}

/// Test pages lie on top of each other. Hits go to the text of the one in front.
private final class Pages: NSView {
    nonisolated(unsafe) var front = 0
    var lastOnTop = true
    override func hitTest(_ point: NSPoint) -> NSView? {
        let point = window!.convertPoint(toScreen: point)
        func text(in view: NSView) -> NSView? {
            if (view as? Glyphs)?.glyphs.contains(where: { $0.contains(point) }) == true { return view }
            return (lastOnTop ? view.subviews.reversed() : view.subviews).lazy.compactMap(text).first
        }
        return text(in: subviews[front])
    }
}

// Some tests have a time limit and others block the main thread, so run one at a time.
@Suite(.serialized, .onScreen) struct CapturePageTests {

/// Use the test process's own Accessibility tree. No cross-app permission,
/// screen capture or global mouse movement is needed.
@Test @MainActor func captureFollowsNestedParagraphsOnlyWithinThePointedPage() async throws {
    final class Root: NSView {
        var front = [NSTextView]() // The groups cover each other. Hits go to these.
        override func hitTest(_ point: NSPoint) -> NSView? {
            front.first { $0.convert($0.visibleRect.intersection($0.bounds), to: nil).contains(point) }
        }
    }
    let frame = CGRect(x: 120, y: 120, width: 540, height: 440)
    let root = Root(frame: CGRect(origin: .zero, size: frame.size)), window = try await hittableWindow(frame.size, root)
    func group(in parent: NSView, role: String) -> NSView {
        let view = NSView(frame: parent.bounds)
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(NSAccessibility.Role(rawValue: role))
        parent.addSubview(view)
        return view
    }
    @discardableResult
    func paragraph(_ text: String, in parent: NSView, y: Int) -> NSTextView {
        let view = NSTextView(frame: CGRect(x: 10, y: y, width: 500, height: 40))
        view.isEditable = false
        view.isSelectable = false
        view.font = .systemFont(ofSize: 18)
        view.string = text
        view.setAccessibilityRole(.staticText)
        parent.addSubview(view)
        return view
    }
    let page = group(in: root, role: "AXWebArea")
    let depth = 52
    let section = (0..<depth).reduce(page) { parent, _ in group(in: parent, role: kAXGroupRole) }
    paragraph("Earlier.", in: section, y: 390)
    let hit = paragraph("A 🦜 perches.", in: section, y: 340)
    let body = group(in: section, role: kAXGroupRole)
    let prefix = paragraph("More within the se", in: body, y: 290)
    let width = (prefix.string as NSString).size(withAttributes: [.font: try #require(prefix.font)]).width
    prefix.frame.size.width = width + 10 // Allow the text view's padding on both sides.
    let link = group(in: body, role: "AXLink")
    let ction = paragraph("ction", in: link, y: 290)
    ction.frame = CGRect(x: 10 + width, y: 290, width: 60, height: 40)
    paragraph(".", in: body, y: 290).frame = CGRect(x: 75 + width, y: 290, width: 35, height: 40)
    let column = group(in: body, role: "AXLink")
    paragraph("See also", in: column, y: 290).frame = CGRect(x: 350, y: 290, width: 90, height: 40)
    let otherLink = group(in: body, role: "AXLink")
    paragraph("Docs", in: otherLink, y: 290).frame = CGRect(x: 456, y: 290, width: 80, height: 40)
    paragraph("Next paragraph.", in: body, y: 220).frame = CGRect(x: 350, y: 220, width: 180, height: 40)
    for (index, run) in ["#swift", "#rust", "@handle", "(details)"].enumerated() {
        paragraph(run, in: body, y: 175).frame = CGRect(x: 10 + index * 120, y: 175, width: 110, height: 40)
    }
    // The target follows more entries than the old first-page cap.
    let earlier: [Any] = (0..<2100).map { _ in
        let item = NSAccessibilityElement()
        item.setAccessibilityRole(.staticText)
        item.setAccessibilityParent(section)
        return item
    }
    section.setAccessibilityChildren(earlier + section.subviews)
    let protected = group(in: page, role: kAXGroupRole)
    protected.setAccessibilitySubrole(.secureTextField)
    paragraph("Protected.", in: protected, y: 240)
    paragraph("Form.", in: group(in: page, role: kAXButtonRole), y: 190)
    let item = group(in: page, role: "AXListItem")
    paragraph("Task", in: item, y: 240)
    paragraph("Details", in: item, y: 190)
    paragraph("here.", in: group(in: item, role: "AXLink"), y: 150)
    let columns = group(in: page, role: "AXListItem")
    paragraph("Left", in: columns, y: 190).frame = CGRect(x: 150, y: 190, width: 100, height: 80)
    paragraph("Right", in: columns, y: 190).frame = CGRect(x: 282, y: 190, width: 100, height: 80)
    let nested = group(in: page, role: "AXWebArea")
    nested.frame = CGRect(x: 0, y: 140, width: 540, height: 32)
    nested.clipsToBounds = true
    let nestedHit = paragraph("Another document.\nBeyond viewport.", in: nested, y: -12)
    let deep = (0..<105).reduce(page) { parent, _ in group(in: parent, role: kAXGroupRole) }
    paragraph("Too deep.", in: deep, y: 140)
    let heading = group(in: page, role: "AXHeading")
    paragraph("Two-line", in: heading, y: 115).frame.size.height = 24
    paragraph("heading", in: heading, y: 90).frame.size.height = 24
    let table = group(in: page, role: kAXTableRole)
    let row = group(in: table, role: kAXRowRole)
    let cell = group(in: row, role: kAXCellRole)
    paragraph("Summary", in: cell, y: 40)
    let last = paragraph("Last word.", in: cell, y: 0)
    let header = group(in: table, role: kAXGroupRole)
    paragraph("Duplicate header.", in: header, y: 40)
    table.setAccessibilityHeader(header)
    paragraph("Outside the page.", in: root, y: 40)
    root.front = [prefix, ction, last, nestedHit]
    defer { window.close() }

    let height = try #require(NSScreen.screens.first).frame.height
    func firstPoint(_ view: NSTextView) -> CGPoint {
        let box = view.accessibilityFrame(for: NSRange(location: 0, length: 1))
        return CGPoint(x: box.midX, y: height - box.midY)
    }
    let point = firstPoint(hit)
    let nestedPoint = firstPoint(nestedHit)
    let title = window.title
    try await Task.detached {
        let app = AXUIElementCreateApplication(getpid())
        let windows = try #require(app.value(kAXWindowsAttribute) as? [AXUIElement])
        let target = try #require(windows.first { $0.value(kAXTitleAttribute) as? String == title })
        func child(_ parent: AXUIElement, _ role: String, at position: CGPoint) throws -> AXUIElement {
            let children = try #require(parent.value(kAXChildrenAttribute) as? [AXUIElement])
            return try #require(children.first { $0.role == role && $0.frame?.contains(position) == true })
        }
        let document = try child(target, "AXWebArea", at: point)
        var container = document
        for _ in 0..<depth { container = try child(container, kAXGroupRole, at: point) }
        let all = try #require(container.value(kAXChildrenAttribute) as? [AXUIElement])
        try #require(all.count > 2100)
        let element = try #require(all.suffix(3).first {
            $0.role == kAXStaticTextRole && $0.frame?.contains(point) == true
        })
        for detail in [CaptureDetail.words, .lines] {
            guard case let .complete(.found(passage)) = try CaptureAccessibility.pointed(
                at: point, hit: element, detail: detail
            ) else {
                Issue.record("The pointed paragraph was not found")
                return
            }
            let paragraphs = ["A 🦜 perches.", "More within the section.", "See also Docs", "Next paragraph.",
                              "#swift #rust @handle (details)", "Task", "Details here.", "Left", "Right",
                              "Two-line heading", "Summary", "Last word."]
            #expect(passage.text == paragraphs.joined(separator: "\n\n"))
            #expect(!passage.isSelection)
            #expect(passage.lines.first?.rect.contains(point) == true)
            #expect(passage.lines.count == 1 && passage.words.isEmpty)
            #expect(passage.sources.count == 20)
            let text = passage.text as NSString
            for source in passage.sources {
                #expect(try source.element.string(in: source.range) == text.substring(with: NSRange(source.spoken)))
            }
            let section = text.range(of: "section"), word = text.range(of: "word")
            #expect(await position(of: word, in: passage) != nil)
            let start = try #require(await position(of: NSRange(location: section.location, length: 2), in: passage))
            let end = try #require(await position(of: NSRange(location: section.location + 2, length: 5), in: passage))
            #expect(start.maxX <= end.minX + 2)
            #expect(await position(of: section, in: passage) == start.union(end))
        }
        let nestedPage = try child(document, "AXWebArea", at: nestedPoint)
        let only = try child(nestedPage, kAXStaticTextRole, at: nestedPoint)
        guard case let .complete(.found(clipped)) = try CaptureAccessibility.pointed(
            at: nestedPoint, hit: only, detail: .words
        ) else {
            Issue.record("The nested document was not found")
            return
        }
        #expect(clipped.text == "Another document.\nBeyond viewport.")
        #expect(clipped.lines.count == 1)
        #expect(clipped.lines.first?.rect.contains(nestedPoint) == true)
        for (word, isVisible) in [("Another", true), ("document", true), ("Beyond", false), ("viewport", false)] {
            let range = (clipped.text as NSString).range(of: word)
            #expect(await (position(of: range, in: clipped) != nil) == isVisible, "\(word)")
        }
    }.value
}

@Test func captureIdentifiesWrappedWebLinesFromUTF16GlyphBounds() {
    let source = "First 🦜second last" as NSString
    let rows = ["First ", "🦜second ", "last"].map { source.range(of: $0) }
    func glyph(_ range: NSRange) -> CGRect? {
        #expect(source.rangeOfComposedCharacterSequences(for: range) == range)
        return rows.enumerated().reduce(nil) { box, row in
            let part = NSIntersectionRange(range, row.element)
            guard part.length > 0 else { return box }
            let rect = CGRect(x: part.location, y: row.offset * 24, width: part.length, height: 18)
            return box?.union(rect) ?? rect
        }
    }
    #expect(CapturePage.line(at: 27, text: source, bounds: glyph) == rows[1])
    #expect(CapturePage.line(at: 21, text: source, bounds: glyph) == nil)
    #expect(CapturePage.line(at: 60, text: source, bounds: glyph) == rows[2])
    #expect(CapturePage.line(at: 27, text: source, bounds: { _ in nil }) == nil)
    // A request can also fail when the app is busy.
    #expect(CapturePage.line(at: 27, text: source, bounds: { $0.length > 6 ? nil : glyph($0) }) == nil)
    let spaced = "one two" as NSString
    let wrapped = CapturePage.line(at: 25, text: spaced) { range in
        if range.location == 3 { return .zero }
        let rows = range.location < 3 && NSMaxRange(range) > 4 ? 2 : 1
        return CGRect(x: range.location, y: range.location < 3 ? 0 : 20, width: 1, height: rows * 20 - 5)
    }
    #expect(wrapped == spaced.range(of: "two"))
    let indented = CapturePage.line(at: 9, text: " one") { _ in CGRect(x: 0, y: 0, width: 1, height: 18) }
    #expect(indented == NSRange(location: 0, length: 4))
    // Without bounds for the first letter, the row can't start at the next one.
    for text in ["I agree", "Not this"] {
        for length in 1...text.count {
            let row = CapturePage.line(at: 9, text: text as NSString) {
                $0 == NSRange(location: 0, length: length) ? nil : CGRect(x: $0.location, y: 0, width: $0.length, height: 18)
            }
            #expect(row == nil || row == NSRange(location: 0, length: text.count))
        }
    }
}

/// Boxes as Safari reports them. Later columns are in their real position.
@Test func captureFindsRowsBySafariBounds() {
    let text = "Tall pines sway in the wind" as NSString
    let rows = ["Tall ", "pines ", "sway ", "in ", "the ", "wind"].map { text.range(of: $0) }
    // Two columns of three rows. The first letter is a drop cap of two rows.
    func safari(_ range: NSRange) -> CGRect? {
        rows.enumerated().reduce(nil) { box, row in
            let part = NSIntersectionRange(range, row.element)
            guard part.length > 0 else { return box }
            var rect = CGRect(x: row.offset / 3 * 100 + part.location, y: row.offset % 3 * 24, width: part.length, height: 18)
            if range.location == 0 { rect = rect.union(CGRect(x: 0, y: -6, width: 1, height: 48)) }
            // A whole row is a point shorter than its letters.
            if part.length > 1, NSMaxRange(part) >= NSMaxRange(row.element) - 1 { rect.size.height -= 1 }
            // Alone, the space or the letter before a wrap spans both rows.
            if range.length == 1, NSMaxRange(range) == NSMaxRange(row.element) || range.location == text.range(of: "y").location {
                rect.size.height += 24
            }
            return box?.union(rect) ?? rect
        }
    }
    #expect(CapturePage.line(at: -3, text: text, bounds: safari) == rows[0])
    for (y, columns) in [(9, [0, 3]), (33, [1, 4]), (41.5, [1, 4]), (57, [2, 5])] {
        #expect(CapturePage.line(at: CGFloat(y), text: text, bounds: safari) == rows[columns[0]])
        #expect(CapturePage.line(at: CGFloat(y), from: NSMaxRange(rows[columns[0]]), text: text, bounds: safari) == rows[columns[1]])
    }
    // A range can leave out the first letter of the next row.
    let late = CapturePage.line(at: 33, text: text) { safari($0 == NSRange(location: 3, length: 3) ? NSRange(location: 3, length: 1) : $0) }
    #expect(late == rows[1])
}

/// Chrome measures any range of a text element. It leaves out a space
/// collapsed after a link, and places later columns over the first one.
@Test @MainActor func captureReadsThePointedRowOfWebText() async throws {
    final class Text: WebText, Glyphs {
        var glyphs = [CGRect]()
        var character: Int?
        var requests = 0
        var onRequest: (NSRange) -> Void = { _ in }
        override func accessibilityRange(for point: NSPoint) -> NSRange {
            guard let character else { return super.accessibilityRange(for: point) }
            return NSRange(location: character, length: 1)
        }
        override func accessibilityFrame() -> NSRect { clipped(glyphs.reduce(.null) { $0.union($1) }) }
        override func accessibilityFrame(for range: NSRange) -> NSRect {
            requests += 1
            onRequest(range)
            return glyphs[range.location..<NSMaxRange(range)].reduce(.null) { $0.union($1) }
        }
    }

    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let top = try #require(NSScreen.screens.first).frame.height
    let stack = Pages(), window = try await hittableWindow(CGSize(width: 700, height: 300), stack, at: CGPoint(x: 180, y: top - 400))
    stack.lastOnTop = false
    let columns = ["The lighthouse shone ", "A green parrot flew ", "A silver river ran ",
                   "A coral parrot sang ", "A golden parrot rose ", "Tall pines swayed. "]
    let long = (0..<200).map { "row \($0) of a long paragraph " }
    // The rows of each text, their positions, and what to read at x 330 and each y.
    let texts: [(rows: [String], y: [Int], hits: [(y: Int, text: String?)])] = [
        (columns, [0, 22, 44, 0, 22, 44], [(9, columns[0]), (31, columns[1]), (53, columns[2])]),
        ([" "] + columns, [0, 0, 22, 44, 66, 88, 110], [(31, columns[1]), (75, columns[3])]),
        (["One two ", "three four five "], [0, 14], [(16, "three")]),
        (long, long.indices.map { $0 * 22 }, [(9, long[0])]),
        // The pointer is past the end of the second row of 60 overlapping columns.
        ((0..<120).map { $0 % 2 == 0 ? "A longer title " : "end " }, (0..<120).map { $0 % 2 * 22 }, [(31, nil)]),
        (["A drop cap ", "end "], [0, 22], [(31, "A drop")]),
        (["Found too late "], [0], [(9, nil)]),
        (["one bird "], [0], []),
        (["Cancelled reading "], [0], [])
    ]
    let views = texts.map { rows, y, _ in
        let area = NSView(), view = Text(), next = Text() // The same text follows.
        for (view, role, parent) in [(area, "AXWebArea", window.contentView), (view, kAXStaticTextRole, area),
                                     (next, kAXStaticTextRole, area)] {
            view.frame = CGRect(x: 0, y: 0, width: 700, height: 300)
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(NSAccessibility.Role(rawValue: role))
            parent?.addSubview(view)
        }
        for (row, y) in zip(rows, y) where row != " " {
            // The space collapsed at a wrap has no bounds in Chrome, and spans both rows in Safari.
            let space = rows.count == long.count ? CGRect(x: 240, y: Int(top) - 240 - y, width: 300, height: 40) : .null
            view.glyphs += (0..<row.utf16.count - 1).map {
                CGRect(x: 240 + $0 * 10, y: Int(top) - 218 - y, width: 10, height: 18)
            } + [space]
        }
        view.glyphs += Array(repeating: .null, count: rows.joined().utf16.count - view.glyphs.count)
        next.glyphs = view.glyphs
        for view in [view, next] { view.setAccessibilityValue(rows.joined()) }
        return view
    }
    views[4].onRequest = { _ in Thread.sleep(forTimeInterval: 0.002) }
    views[5].glyphs[0] = CGRect(x: 240, y: top - 240, width: 100, height: 40)
    views[6].onRequest = { if NSMaxRange($0) == 14 { Thread.sleep(forTimeInterval: 0.8) } }
    // This host has a character hit, no AXRangeForLine and only line-sized bounds.
    views[7].character = 5
    views[7].glyphs = Array(repeating: views[7].accessibilityFrame(), count: views[7].glyphs.count)
    window.orderFrontRegardless()
    defer { window.close() }

    let title = window.title
    let reading = Task.detached {
        let app = AXUIElementCreateApplication(getpid())
        let windows = try #require(app.value(kAXWindowsAttribute) as? [AXUIElement])
        let target = try #require(windows.first { $0.value(kAXTitleAttribute) as? String == title })
        let areas = try #require(target.value(kAXChildrenAttribute) as? [AXUIElement])
        for (page, (text, area)) in zip(texts, areas).enumerated() {
            stack.front = page
            let hit = (area.value(kAXChildrenAttribute) as? [AXUIElement])?.first
            for (y, start) in text.hits {
                let result = try CaptureAccessibility.pointed(at: CGPoint(x: 330, y: 200 + y), hit: hit, detail: .lines)
                guard case .complete(.found(let passage)) = result else { #expect(start == nil); continue }
                #expect(start.map(passage.text.hasPrefix) == true)
                // The next rows in the window. A later column lies over the first one.
                let source = passage.sources[0], own = text.rows.joined() as NSString
                var next = 0
                for row in text.rows.prefix(9) {
                    let line = own.range(of: row, range: NSRange(location: next, length: own.length - next))
                    next = NSMaxRange(line)
                    guard line.location >= source.range.location, ![" ", "A drop cap "].contains(row), text.rows[0] != " " else { continue }
                    let start = line.location - source.range.location + source.start
                    let word = NSRange(location: start, length: row.prefix { $0 != " " }.count)
                    let box = await position(of: word, in: passage), marked = await position(of: word, in: passage, wholeLine: true)
                    #expect(box == CGRect(x: 240, y: 200 + text.y[text.rows.firstIndex(of: row)!], width: word.length * 10, height: 18))
                    #expect(marked?.height == 18 && marked?.width == CGFloat(row.count * 10 - 10), "\(row)")
                }
            }
        }
        let coarse = (areas[7].value(kAXChildrenAttribute) as? [AXUIElement])?.first
        let point = CGPoint(x: 295, y: 209)
        for scope in Scope.allCases {
            var preferences = Preferences()
            preferences.scope = scope
            let detail = preferences.captureDetail(for: .shortcut)
            let result = try CaptureAccessibility.pointed(at: point, hit: coarse, detail: detail)
            guard case .complete(.found(let passage)) = result else { Issue.record("Missing web row"); continue }
            #expect(passage.startingAtPointedWord().text.hasPrefix("bird "))
        }
        let last = (areas.last?.value(kAXChildrenAttribute) as? [AXUIElement])?.first
        _ = try CaptureAccessibility.pointed(at: CGPoint(x: 330, y: 209), hit: last, detail: .lines)
    }
    views[8].onRequest = { _ in reading.cancel() }
    try await reading.value
    #expect(views[8].requests == 1)
    // Measuring every row must fit in the time for highlights, even in a long paragraph.
    #expect(views[3].requests < 1500)
    #expect(views[4].requests < 450) // 750 ms
}

/// This process stands in for Chrome. At a new position, Chrome first answers with
/// any element whose frame contains it. It can also be too busy, or refuse.
@Test @MainActor func chromeReadsOnlyThePageThatWasUnderThePointer() async throws {
    final class Text: NSView {
        var measured = true
        override func accessibilityFrame(for range: NSRange) -> NSRect { measured ? accessibilityFrame() : .zero }
    }
    /// The system's answers about the focus
    final class Focus: NSView {
        var app: Any?, element: Any?
        override func accessibilityAttributeNames() -> [NSAccessibility.Attribute] { [.focusedUIElement, NSAccessibility.Attribute(rawValue: kAXFocusedApplicationAttribute)] }
        override func accessibilityAttributeValue(_ attribute: NSAccessibility.Attribute) -> Any? {
            attribute == .focusedUIElement ? element : app
        }
    }
    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let top = try #require(NSScreen.screens.first).frame.height
    let window = NSWindow(contentRect: CGRect(x: 180, y: top - 400, width: 700, height: 300),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.title = UUID().uuidString
    func add(_ view: NSView, _ role: String, to parent: NSView?) {
        view.frame = CGRect(x: 0, y: 0, width: 700, height: 300)
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(NSAccessibility.Role(rawValue: role))
        parent?.addSubview(view)
    }
    let focus = Focus(), editor = NSTextView(), scroll = NSView()
    add(focus, kAXGroupRole, to: window.contentView)
    add(editor, kAXTextAreaRole, to: window.contentView)
    add(scroll, kAXScrollAreaRole, to: window.contentView)
    editor.string = "Selection"
    editor.selectAll(nil)
    for name in ["birds", "boats"] {
        let area = NSView(), guess = NSView(), early = Text(), text = Text()
        add(area, "AXWebArea", to: scroll)
        area.setAccessibilityURL(URL(string: "https://example.com/" + name))
        add(guess, kAXImageRole, to: area)
        for text in [early, text] {
            add(text, kAXStaticTextRole, to: area)
            text.setAccessibilityValue("The " + name)
        }
        early.measured = false
    }
    window.orderFrontRegardless()
    defer { window.close() }
    // Chrome's answer to each attempt. The last one repeats.
    let cases: [(answers: [String], result: String, attempts: Int)] = [
        (["birds guess", "birds"], "The birds", 2),
        (["birds early", "busy", "birds"], "The birds", 3),
        (["busy", "birds"], "The birds", 2),
        (["scroll", "birds"], "The birds", 2),
        (["birds guess", "scroll", "birds"], "The birds", 3),
        (["refused", "birds"], "The birds", 2),
        (["refused"], "denied", 7),
        (["birds guess", "refused"], "denied", 8),
        (["denied by another app"], "denied", 1),
        (["denied, no focus"], "denied", 7),
        (["denied, no focus", "denied, selected"], "Selection", 2),
        (["no focus"], "blocked", 7),
        (["no focus", "birds"], "The birds", 2),
        (["birds guess", "no focus"], "blocked", 8),
        (["another app", "birds"], "blocked", 2),
        (["another app", "busy", "birds"], "blocked", 3),
        (["birds guess", "boats"], "blocked", 2),
        (["birds early", "busy", "no focus", "boats"], "blocked", 4),
        (["birds guess", "scroll", "boats"], "blocked", 3),
        (["birds guess", "refused", "boats"], "blocked", 3),
        (["birds guess", "birds selected"], "Selection", 2),
        (["birds guess", "boats selected"], "blocked", 2),
        // The selection can only be read once the page under the pointer is still the same.
        (["busy, selected"], "Selection", 1),
        (["birds guess", "busy, selected", "boats"], "blocked", 3),
        (["birds guess", "refused, selected", "boats"], "blocked", 3),
        (["birds guess", "scroll, selected", "boats"], "blocked", 3),
        (["birds guess", "scroll, selected"], "blocked", 8)
    ]
    let title = window.title
    try await Task.detached {
        let app = AXUIElementCreateApplication(getpid())
        let windows = try #require(app.value(kAXWindowsAttribute) as? [AXUIElement])
        let target = try #require(windows.first { $0.value(kAXTitleAttribute) as? String == title })
        func children(_ element: AXUIElement) throws -> [AXUIElement] {
            try #require(element.value(kAXChildrenAttribute) as? [AXUIElement])
        }
        let views = try children(target), system = views[0], pages = try children(views[2])
        let birds = try children(pages[0]), boats = try children(pages[1])
        let elements = ["scroll": views[2], "scroll, selected": views[2], "birds": birds[2], "birds guess": birds[0], "birds early": birds[1],
                        "birds selected": birds[2], "boats": boats[2], "boats selected": boats[2],
                        "no focus": birds[2], "another app": AXUIElementCreateApplication(1)]
        for (answers, expected, count) in cases {
            var attempts = 0, answer = ""
            let result = await CaptureWorker().accessibility(read: { previous in
                answer = answers[min(attempts, answers.count - 1)]
                attempts += 1
                DispatchQueue.main.sync {
                    focus.element = answer.hasSuffix("no focus") ? nil : answer.hasSuffix("selected") ? editor : scroll
                    focus.app = NSApp
                }
                return CaptureAccessibility.read(
                    at: CGPoint(x: 300, y: 250), detail: .lines, trusted: true, previous: previous, system: system,
                    hitTest: { _, _, _, hit in
                        hit.pointee = elements[answer]
                        return hit.pointee != nil ? .success : answer.hasPrefix("busy") ? .cannotComplete : .apiDisabled
                    }, front: getpid(), isBrowser: { $0 == getpid() })
            }, browser: { answer.hasPrefix("refused") ? getpid() : nil }, request: { _ in .success }, wait: { _ in })
            let text = switch result {
            case .found(let passage): passage.text
            case .pointAccessDenied: "denied"
            case .blocked: "blocked"
            case .unavailable: "unavailable"
            }
            #expect(text == expected && attempts == count, "\(answers): \(text) after \(attempts)")
        }
    }.value
}

@Test @MainActor func captureResolvesWordHitsBeforeJoiningLabels() async throws {
    final class Label: NSView {
        var text = ""
        var hasHit = true
        override func accessibilityValue() -> Any? { text }
        override func accessibilityRange(for point: NSPoint) -> NSRange {
            hasHit ? NSRange(location: 5, length: 1) : NSRange(location: NSNotFound, length: 0)
        }
        override func accessibilityLine(for index: Int) -> Int { 0 }
        override func accessibilityRange(forLine line: Int) -> NSRange {
            NSRange(location: 0, length: text.utf16.count)
        }
        override func accessibilityFrame(for range: NSRange) -> NSRect {
            if hasHit { return .zero } // Native character, no range bounds.
            // Only “bird” reports bounds, and they cover the whole run.
            return range.location == 4 || text == "The " ? accessibilityFrame() : .zero
        }
    }

    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let top = try #require(NSScreen.screens.first).frame.height
    let window = NSWindow(contentRect: CGRect(x: 180, y: top - 400, width: 700, height: 300),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.title = UUID().uuidString
    let root = try #require(window.contentView)
    func add(_ text: String, to parent: NSView, x: Int, hit: Bool) {
        let label = Label(frame: CGRect(x: x, y: 200, width: text.utf16.count * 10, height: 18))
        label.hasHit = hit
        label.setAccessibilityElement(true)
        label.setAccessibilityRole(.staticText)
        label.text = text
        parent.addSubview(label)
    }
    add("one bird", to: root, x: 60, hit: true)
    for hit in [true, false] {
        let area = NSView(frame: root.bounds)
        area.setAccessibilityElement(true)
        area.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXWebArea"))
        root.addSubview(area)
        add("The ", to: area, x: 20, hit: false)
        add("one bird", to: area, x: 60, hit: hit)
    }
    window.orderFrontRegardless()
    defer { window.close() }
    let title = window.title
    try await Task.detached {
        let app = AXUIElementCreateApplication(getpid())
        let windows = try #require(app.value(kAXWindowsAttribute) as? [AXUIElement])
        let target = try #require(windows.first { $0.value(kAXTitleAttribute) as? String == title })
        let children = try #require(target.value(kAXChildrenAttribute) as? [AXUIElement])
        try #require(children.count == 3)
        let cases = [(295, "bird"), (295, "bird"), (255, "The one bird")]
        for (child, (x, expected)) in zip(children, cases) {
            let hit = child.role == kAXStaticTextRole ? child
                : try #require((child.value(kAXChildrenAttribute) as? [AXUIElement])?.last)
            let point = CGPoint(x: x, y: 191)
            for scope in Scope.allCases {
                var preferences = Preferences()
                preferences.scope = scope
                let detail = preferences.captureDetail(for: .shortcut)
                let result = try CaptureAccessibility.pointed(at: point, hit: hit, detail: detail)
                guard case .complete(.found(let passage)) = result else { Issue.record("Missing label"); continue }
                #expect(passage.startingAtPointedWord().text == expected)
            }
        }
    }.value
}

/// Chrome cuts frames off at the edge of the visible part. What's below has the right
/// horizontal position but no height, while the bounds of its text stay correct.
@Test @MainActor func captureReadsCutOffTextLikeVisibleText() async throws {
    final class Run: WebText {
        var glyphs = [CGRect]()
        var edge = CGFloat.zero
        override func accessibilityFrame() -> NSRect {
            var frame = glyphs.reduce(CGRect.null) { $0.union($1) }
            frame.size.height = max(0, frame.maxY - max(edge, frame.minY))
            frame.origin.y = max(edge, frame.minY)
            return frame
        }
        override func accessibilityFrame(for range: NSRange) -> NSRect {
            glyphs[range.location..<NSMaxRange(range)].reduce(.null) { $0.union($1) }
        }
    }

    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let top = try #require(NSScreen.screens.first).frame.height
    let window = NSWindow(contentRect: CGRect(x: 180, y: top - 700, width: 700, height: 600),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.title = UUID().uuidString
    func add(_ view: NSView, _ role: String, to parent: NSView?) {
        view.frame = CGRect(x: 0, y: 0, width: 700, height: 600)
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(NSAccessibility.Role(rawValue: role))
        parent?.addSubview(view)
    }
    let group = kAXGroupRole, link = "AXLink", bold = "AXStrongStyleGroup", code = "AXCodeStyleGroup", high = "AXSuperscriptStyleGroup"
    let away = "AXLink to another page", section = "AXLink to a section of it", same = "The first parent of the previous run"
    // The blocks as Chrome exposes them. Bold and italic text have no element of their own. Text starts
    // where the previous one ended unless it follows a bar, and a slash marks a wrap. An underscore is a gap,
    // a tilde is the padding of a style, a caret starts much further down, and a hash is for large text.
    let blocks: [(runs: [(parents: [String], text: String)], text: String)] = [
        ([([bold], "One "), ([group], "|marked"), ([], " word.")], "One marked word."),
        ([([], "One "), ([], "bold"), ([], " word.")], "One bold word."),
        ([([], "A sentence that wraps /before "), ([], "bold text"), ([], ". It ends.")],
         "A sentence that wraps before bold text. It ends."),
        ([([], "The bold word starts a row "), ([], "|here"), ([], ".")], "The bold word starts a row here."),
        ([([], "Code "), ([group], "|starts"), ([], " a row "), ([group], "|too"), ([], ".")], "Code starts a row too."),
        ([([], "The note follows /this."), ([group, link], "["), ([group, link], "8"), ([group, link], "]")],
         "The note follows this.[8]"),
        ([([], "Next paragraph.")], "Next paragraph."),
        ([([], "First line"), ([], "|second line")], "First line\n\nsecond line"), // <br>
        ([([], "let a = 1\n"), ([], "|b"), ([], " = 2")], "let a = 1\n\n\nb = 2"),
        ([([], "Lines end after "), ([group], "code"), ([], "|. More.")], "Lines end after code. More."),
        ([([group], "One message "), ([group], "|another")], "One message \n\nanother"),
        ([([], "Buy:"), ([], "|- two eggs"), ([], "|- some milk")], "Buy:\n\n- two eggs\n\n- some milk"),
        ([([group], "Options"), ([group], "|- first")], "Options\n\n- first"),
        ([([], "A parrot "), ([], "|- a green one"), ([], " - sings.")], "A parrot - a green one - sings."),
        ([([], "First "), ([], "^Second")], "First \n\nSecond"),
        ([([group], "Name"), ([group], "_Size"), ([group], "~Kind")], "Name\n\nSize Kind"),
        ([([], "Flex one"), ([], "_Flex two")], "Flex one\n\nFlex two"),
        ([([link], "Home"), ([link], "_Docs")], "Home Docs"),
        ([([group, link], "Parrot"), ([group, link], "_Green")], "Parrot\n\nGreen"),
        ([([group, link], "First item"), ([group], "|Next item")], "First item\n\nNext item"),
        // Marks that point to a note leave spaces of the same length, here as dots.
        ([([], "Proven."), ([high, link], "[1]"), ([high, link], "|[2]")], "Proven.··· ···"),
        ([([], "Parrots"), ([high, link], "["), ([high, link], "1"), ([high, link], "]"), ([], " are green.")], "Parrots··· are green."),
        ([([], "The end."), ([high, link], "[2][3][4]"), ([], " Next /one.")], "The end.········· Next one."),
        ([([], "Birds /"), ([high, link], "[note 2]"), ([], " sing"), ([high], "[a]"), ([], ", too"), ([high, link], "[۱۲]"), ([], ".")],
         "Birds ········ sing···, too····."),
        ([([], "One "), ([high, link], "[5]"), ([], " space"), ([high, link], "|[6]"), ([], " or none.")], "One ··· space ··· or none."),
        ([([], "Un fait"), ([high, link], "[1]"), ([high], ","), ([high, link], "[2]"), ([], ".")], "Un fait·······."),
        ([([], "On a page"), ([high, link], "[7]"), ([high], ":\u{200A}4–5\u{200A}"), ([], " of it.")], "On a page········· of it."),
        ([([], "Journals"), ([high, link], "1,2"), ([], " and blogs"), ([link, high], "3"), ([], " do it.")], "Journals··· and blogs· do it."),
        ([([high, link], "4"), ([], " A footnote.")], "· A footnote."),
        ([([], "Lists"), ([high, link], "1"), ([same, link], "2"), ([same], ","), ([], " of them.")], "Lists··· of them."),
        ([([], "Two"), ([high, link], "[1]"), ([same], " "), ([same, link], "[2]"), ([], " notes.")], "Two······· notes."),
        // Other superscripts say something.
        ([([], "10"), ([high], "2"), ([], " km, the 1"), ([high], "st"), ([], " Parrot"), ([high], "®")], "102 km, the 1st Parrot®"),
        ([([], "A fact"), ([high, link], "[citation needed]"), ([], " and a"), ([high, link], "b"), ([], ".")],
         "A fact[citation needed] and ab."),
        ([([], "Not"), ([high], "[Revised 2024]"), ([], " a"), ([high, link], "[May 2024]"), ([], " note"), ([high], "[CO2]"), ([], ".")],
         "Not[Revised 2024] a[May 2024] note[CO2]."),
        ([([], "From"), ([high], "1990–"), ([same, link], "1995"), ([], " 10 m"), ([high, away], "2"), ([], " or cm"), ([section, high], "2"), ([], "."), ([high, section], "3")],
         "From1990–1995 10 m2 or cm2.3"),
        ([([], "Dear Ann"), ([], "|\u{A0}"), ([], "|Second")], "Dear Ann\u{A0}\n\nSecond"),
        ([([], "A verse"), ([], "|\u{A0}\u{A0}goes on")], "A verse\n\n\u{A0}\u{A0}goes on"),
        ([([], "第一段。"), ([], "|\u{3000}\u{3000}第二段")], "第一段。\n\n\u{3000}\u{3000}第二段"),
        ([([], "Buy:"), ([], "|  - two eggs")], "Buy:\n\n  - two eggs"),
        ([([link], "- eggs"), ([link], "|- milk")], "- eggs\n\n- milk"),
        ([([], "Change"), ([], "_-10%")], "Change\n\n-10%"),
        ([([], "Run ("), ([code], "_let"), ([], "_) now")], "Run ( let) now"),
        ([([], "#Zoomed"), ([], "#_text")], "Zoomed text"),
        ([([], "The "), ([group], "~let"), ([], "~, or a"), ([group], "~var"), ([], "~too")], "The let, or a var too"),
        ([([], "A long text /here"), ([], "\u{A0}"), ([], ": it goes /on.")], "A long text here\u{A0}: it goes on."),
        ([([link], "A wrapped /link"), ([], "\u{A0}and what /follows.")], "A wrapped link\u{A0}and what follows.")
    ]
    // Everything is visible, the edge is in the second row, or the first block is above it.
    let edges = [1000, 130, 122]
    for edge in edges {
        let area = NSView()
        add(area, "AXWebArea", to: window.contentView)
        area.setAccessibilityURL(URL(string: "page#top"))
        var y = 100
        for block in blocks {
            let paragraph = NSView()
            add(paragraph, group, to: area)
            var x = 240
            var last: NSView?, outer: NSView?
            for (parents, text) in block.runs {
                let run = Run(), characters = text.filter { !"|/_~^#".contains($0) }, height = text.hasPrefix("#") ? 40 : 18
                for character in text {
                    if character == "|" || character == "/" { (x, y) = (240, y + 22); continue }
                    if character == "#" { continue }
                    if character == "^" { (x, y) = (240, y + 85); continue }
                    if character == "_" || character == "~" { x += character == "_" ? 15 : 5; continue }
                    run.glyphs.append(CGRect(x: x, y: Int(top) - y - height, width: 10, height: height))
                    x += 10
                }
                run.edge = top - CGFloat(edge)
                run.setAccessibilityValue(characters)
                // The parts of a link share its group.
                var parent = paragraph
                if parents.count == 2, !"|_".contains(text.prefix(1)), let last { parent = last } else {
                    for role in parents {
                        if role == same, let outer { parent = outer; continue }
                        let view = NSView(), style = role.hasSuffix("StyleGroup")
                        add(view, style ? group : role.hasPrefix(link) ? link : role, to: parent)
                        if style { view.setAccessibilitySubrole(NSAccessibility.Subrole(rawValue: role)) }
                        if let url = [link: "page#note", away: "units", section: "units#area"][role] { view.setAccessibilityURL(URL(string: url)) }
                        if parent == paragraph { outer = view }
                        parent = view
                    }
                    last = parents.count == 2 ? parent : nil
                }
                add(run, kAXStaticTextRole, to: parent)
            }
            y += 38
        }
    }
    window.orderFrontRegardless()
    defer { window.close() }
    let title = window.title
    try await Task.detached {
        let app = AXUIElementCreateApplication(getpid())
        let windows = try #require(app.value(kAXWindowsAttribute) as? [AXUIElement])
        let target = try #require(windows.first { $0.value(kAXTitleAttribute) as? String == title })
        let areas = try #require(target.value(kAXChildrenAttribute) as? [AXUIElement])
        try #require(areas.count == edges.count)
        for (area, edge) in zip(areas, edges) {
            var hit = area
            while hit.role != kAXStaticTextRole { hit = try #require((hit.value(kAXChildrenAttribute) as? [AXUIElement])?.first) }
            let result = try CaptureAccessibility.pointed(at: CGPoint(x: 245, y: 109), hit: hit, detail: .lines)
            guard case .complete(.found(let passage)) = result else { Issue.record("Missing text"); continue }
            #expect(passage.text == blocks.map(\.text).joined(separator: "\n\n").replacing("·", with: "\u{2005}"), "The visible part ends at \(edge)")
            // The highlight looks for a word in the element that showed it, whatever the pauses before.
            let text = passage.text as NSString
            #expect(passage.sources.count == blocks.flatMap(\.runs).count { !$0.text.allSatisfy { $0.isWhitespace || "|/_~^#".contains($0) } })
            for source in passage.sources {
                #expect(source.element.value(kAXValueAttribute) as? String == source.text)
                let shown = text.substring(with: NSRange(location: source.start, length: source.text.utf16.count))
                #expect(shown == source.text || shown.allSatisfy { $0 == "\u{2005}" }) // A reference mark
            }
        }
    }.value
}

@Test func captureDistinguishesAWebCaretFromAnUnreadableSelection() throws {
    func marker(_ offset: UInt8) -> AXTextMarker {
        var byte = offset
        return AXTextMarkerCreate(kCFAllocatorDefault, &byte, 1)
    }
    let caret = AXTextMarkerRangeCreate(kCFAllocatorDefault, marker(3), marker(3))
    let selected = AXTextMarkerRangeCreate(kCFAllocatorDefault, marker(3), marker(8))
    let result = try CaptureAccessibility.markerSelection(caret) {
        Issue.record("A caret should continue to the pointed paragraph without requesting a string")
        return nil
    }
    #expect(result == nil)
    #expect(try CaptureAccessibility.markerSelection(selected) { "words" } == "words")
    #expect(throws: (any Error).self) { try CaptureAccessibility.markerSelection(selected) { nil } }
    #expect(throws: (any Error).self) { try CaptureAccessibility.markerSelection(selected) { "" } }
}

/// Chrome exposes a link or bold text as separate elements. It can measure any
/// range of an element, but has no line numbers for it.
@Test @MainActor func captureReadsTheLineAcrossLinksAndStyles() async throws {
    final class Run: WebText, Glyphs {
        var glyphs = [CGRect]()
        var delay = 0.0
        var requests = 0
        var values = 0
        var onBounds: () -> Void = {}
        override func accessibilityValue() -> Any? {
            values += 1
            return super.accessibilityValue()
        }
        override func accessibilityFrame() -> NSRect { clipped(glyphs.reduce(.null) { $0.union($1) }) }
        override func accessibilityFrame(for range: NSRange) -> NSRect {
            requests += 1
            onBounds()
            Thread.sleep(forTimeInterval: delay)
            // The last glyph stands for the rest of a very long text.
            let last = min(NSMaxRange(range), glyphs.count)
            return glyphs[min(range.location, last - 1)..<last].reduce(.null) { $0.union($1) }
        }
    }
    final class Area: NSView {
        var onRequest: (String) -> Void = { _ in }
        override func accessibilityChildren() -> [Any]? {
            onRequest("children")
            return super.accessibilityChildren()
        }
        override func accessibilitySubrole() -> NSAccessibility.Subrole? {
            onRequest("subrole")
            return super.accessibilitySubrole() ?? .unknown
        }
        override func accessibilityFrame() -> NSRect {
            onRequest("frame")
            return super.accessibilityFrame()
        }
    }

    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let top = try #require(NSScreen.screens.first).frame.height
    let stack = Pages(), window = try await hittableWindow(CGSize(width: 700, height: 300), stack, at: CGPoint(x: 180, y: top - 400))
    func add(_ view: NSView, _ role: String, to parent: NSView?, style: String? = nil) {
        view.frame = CGRect(x: 0, y: 0, width: 700, height: 300)
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(NSAccessibility.Role(rawValue: role))
        if let style { view.setAccessibilitySubrole(NSAccessibility.Subrole(rawValue: style)) }
        parent?.addSubview(view)
    }
    let link = "AXLink", bold = "AXStrongStyleGroup", code = "AXCodeStyleGroup"
    let low = "AXSubscriptStyleGroup", high = "AXSuperscriptStyleGroup"
    let many = String(repeating: "a ", count: 600)
    let long = String(repeating: "鹉", count: 40) + "/" + String(repeating: "鹉", count: 900_000)
    // Glyphs are 10 points wide. A bar marks a wrap above the line, a slash one below it.
    // Text that starts with a slash is below. The pointer is on the last run unless given.
    let pages: [(runs: [(group: String?, text: String, x: Int)], hit: Int?, text: String)] = [
        ([(nil, "Earlier row. |The ", 200), (link, "green", 240), (nil, " ", 290), (bold, "parrot", 300)], nil, "The green parrot"),
        ([(nil, "The ", 200), (link, "green parrot", 240), (nil, " flew.", 360)], nil, "The green parrot flew."),
        ([(nil, "A ", 200), (link, "red", 220), (nil, " and ", 250), (bold, "blue", 300), (nil, " bird /flew.", 340)], 1, "A red and blue bird /flew."),
        ([(nil, "Use ", 200), (code, "river", 245), (nil, ", then", 300)], nil, "Use river, then"),
        ([(nil, "Hello ", 200), (nil, "🦜", 260), (nil, " friend", 280)], nil, "Hello 🦜 friend"),
        ([(nil, "🦜 ", 200), (bold, "🦜", 248)], nil, "🦜 🦜"),
        ([(nil, "Posted ", 200), ("AXTimeGroup", "2 May", 270), (nil, " by Ada", 320)], nil, "Posted 2 May by Ada"),
        ([(nil, "\r\nThe ", 200), (bold, "end", 260)], nil, "The end"),
        ([(nil, "T", 200), (nil, "he end", 210)], nil, "The end"),
        ([(nil, "Total ", 200), (bold, "42", 260), (nil, " birds", 280)], 0, "Total 42 birds"),
        ([(nil, "Total ", 200), (bold, "42", 260), (nil, " birds", 280)], nil, "Total 42 birds"),
        ([(nil, "Total ", 200), (bold, "42", 260), (nil, " birds", 280)], 1, "Total 42 birds"),
        ([(nil, "Far ", 200), (link, "below", 240)], 0, "Far below"),
        ([(nil, "Far ", 200), (link, "below", 240)], nil, "Far below"),
        ([(nil, "H", 200), (low, "2", 210), (nil, "O or x", 220), (high, "2", 280)], nil, "H2O or x2"),
        ([(nil, "x", 200), (high, "2", 210), (nil, "+H", 220), (low, "2", 240)], nil, "x2+H2"),
        ([(nil, "H", 200), (low, "2", 210), (nil, "O or x", 220), (link, "3", 280)], nil, "H2O or x3"),
        ([(link, "Home", 200), (link, "Docs", 244)], nil, "Docs"),
        ([(bold, "Open", 200), (nil, "daily", 244)], nil, "daily"),
        ([(nil, "Left ", 200), (bold, "Right", 280)], nil, "Right"),
        ([(nil, "Left /column", 200), (bold, "Right", 250)], nil, "Right"),
        ([(nil, "Hidden ", 200), (nil, "shown", 210)], nil, "shown"),
        ([(kAXButtonRole, "Skip ", 200), (nil, "this ", 250), (bold, "line", 300)], nil, "this line"),
        ([(nil, "Gone ", 130), (bold, "here", 180)], nil, "Gone here"),
        ([(link, "Go ", 200), (nil, many, 230)], nil, "Go " + many),
        ([(link, "Go", 200), (nil, long, 220)], nil, "Go" + long),
        ([(nil, String(repeating: "a", count: 40), 200), (bold, "slow", 600)], nil, "slow"),
        // A reference mark leaves spaces of the same length, here as dots. Its line goes on.
        ([(nil, "Space ", 200), (high, "[1]", 255), (nil, " here", 283)], nil, "Space ··· here"),
        ([(nil, "Space ", 200), (high, "[1]", 255), (nil, " here", 283)], 1, "Space ··· here"),
        ([(nil, "Red", 200), (high, "[2]", 230), (high, "[3]", 260), (nil, ", ", 290), (bold, "blue", 305)], nil, "Red······, blue"),
        ([(nil, "Red", 200), (high, "[2]", 230), (high, "[3]", 260), (nil, ", ", 290), (bold, "blue", 305)], 1, "Red······, blue"),
        ([(nil, "The end.", 200), (high, "[4]", 280), (nil, "/ Next row.", 200)], 0, "The end.···/ Next row."),
        ([(nil, "The end.", 200), (high, "[4]", 280), (nil, "/ Next row.", 200)], 1, "The end.···/ Next row."),
        ([(high, "[5]", 200)], nil, "···"),
        ([(link, "Parrots", 200), (high, "[6]", 270), (nil, " are green.", 298)], 1, "Parrots··· are green."),
        ([(nil, "Wide", 200), (high, "[7]", 250), (nil, "gaps", 290)], 1, "Wide··· gaps")
    ]
    let marked = pages.count - 9
    var slow: Run?
    for page in pages {
        let area = NSView()
        add(area, "AXWebArea", to: window.contentView)
        // Children are fetched in batches of 256.
        if page.text.hasPrefix("Far") { for _ in 0..<255 { add(NSView(), kAXButtonRole, to: area) } }
        for (group, text, x) in page.runs {
            let run = Run(), parent = group == nil ? area : NSView()
            let rows = text.split { "|/".contains($0) }, wraps = text.contains("|") ? rows.count - 1 : 0
            run.setAccessibilityValue(rows.joined())
            // A drop cap reaches down over the next rows, and a large number up.
            let height = text.contains("🦜") ? 32 : text == "2" ? 10 : text == "3" ? 13 : text.hasPrefix("[") ? 11 : text == "T" || text == "42" ? 60 : 18
            let y = Int(top) - 200 + (group == high || text == "3" ? 8 : text == "T" ? -32 : 0)
            for (i, row) in rows.enumerated() {
                run.glyphs += (0..<min(row.utf16.count, 46)).map {
                    CGRect(x: x + $0 * 10, y: y + (wraps - i - (text.hasPrefix("/") ? 1 : 0)) * 22, width: 10, height: height)
                }
            }
            if let group {
                let styled = group.hasSuffix("Group")
                add(parent, styled ? kAXGroupRole : group, to: area, style: styled ? group : nil)
                parent.setAccessibilityFrame(run.accessibilityFrame().insetBy(dx: group == code ? -5 : 0, dy: 0))
            }
            add(run, kAXStaticTextRole, to: parent)
            if text.hasPrefix("aa") { run.delay = 0.015; slow = run }
        }
    }
    // A superscript that answers slowly before the pointed text
    let slowPage = Area(), slowMark = Area(), pointed = Run()
    var parts = 0
    add(slowPage, "AXWebArea", to: window.contentView)
    add(slowMark, kAXGroupRole, to: slowPage, style: high)
    slowMark.setAccessibilityFrame(CGRect(x: 200, y: Int(top) - 192, width: 60, height: 11))
    for _ in 0..<60 {
        let part = Area()
        add(part, kAXStaticTextRole, to: slowMark)
        part.setAccessibilityValue("1")
        part.onRequest = { if $0 == "frame" { parts += 1; Thread.sleep(forTimeInterval: 0.01) } }
    }
    pointed.setAccessibilityValue(" after it")
    pointed.glyphs = (26..<35).map { CGRect(x: $0 * 10, y: Int(top) - 200, width: 10, height: 18) }
    add(pointed, kAXStaticTextRole, to: slowPage)
    // Below it are a bold number, an exponent and a clipped mark that takes too long to measure.
    let below = Run(), clipped = Area(), clippedParts = (0..<30).map { _ in Run() }
    below.setAccessibilityValue("Below")
    below.glyphs = (20..<25).map { CGRect(x: $0 * 10, y: Int(top) - 260, width: 10, height: 18) }
    add(below, kAXStaticTextRole, to: slowPage)
    var requests = [bold: [String](), high: [String]()]
    for style in [bold, high] {
        let number = Area(), digit = Area()
        add(number, kAXGroupRole, to: slowPage, style: style)
        add(digit, kAXStaticTextRole, to: number)
        digit.setAccessibilityValue("2")
        for view in [number, digit] { view.onRequest = { requests[style]?.append($0) } }
    }
    add(clipped, kAXGroupRole, to: slowPage, style: high)
    for part in clippedParts {
        part.setAccessibilityValue("[7]")
        part.glyphs = [CGRect(x: 300, y: Int(top) - 260, width: 30, height: 0)]
        part.delay = 0.05
        add(part, kAXStaticTextRole, to: clipped)
    }
    let area = Area(), style = Area(), part = Run(), run = Run()
    part.setAccessibilityValue("Not")
    part.glyphs = (17..<20).map { CGRect(x: $0 * 10, y: Int(top) - 200, width: 10, height: 18) }
    run.setAccessibilityValue("Cancelled")
    run.glyphs = (20..<29).map { CGRect(x: $0 * 10, y: Int(top) - 200, width: 10, height: 18) }
    add(area, "AXWebArea", to: window.contentView)
    add(style, kAXGroupRole, to: area, style: bold)
    style.setAccessibilityFrame(part.accessibilityFrame())
    add(part, kAXStaticTextRole, to: style)
    add(run, kAXStaticTextRole, to: area)
    window.orderFrontRegardless()
    defer { window.close() }

    let title = window.title
    let webAreas = { @Sendable in
        let app = AXUIElementCreateApplication(getpid())
        let windows = try #require(app.value(kAXWindowsAttribute) as? [AXUIElement])
        let target = try #require(windows.first { $0.value(kAXTitleAttribute) as? String == title })
        return try #require(target.value(kAXChildrenAttribute) as? [AXUIElement])
    }
    let cancelled = { @Sendable in
        let last = (try webAreas().last?.value(kAXChildrenAttribute) as? [AXUIElement])?.last
        _ = try? CaptureAccessibility.pointed(at: CGPoint(x: 205, y: 190), hit: last, detail: .lines)
    }
    let reading = Task.detached {
        let areas = try webAreas()
        // The marker covers all of a drop cap, unlike the line that hover reads once.
        func marker(for line: TextBox, on page: Int) -> CGRect {
            let letter = CGRect(x: 200, y: 172, width: 10, height: 60)
            return line.rect.union(pages[page].runs[0].text == "T" ? letter : .null).intersection(CGRect(x: 180, y: 100, width: 700, height: 300))
        }
        func read(_ run: Int, of page: Int, at point: CGPoint, _ detail: CaptureDetail) throws -> Passage? {
            let runs = try #require(areas[page].value(kAXChildrenAttribute) as? [AXUIElement]).suffix(pages[page].runs.count)
            var hit = Array(runs)[run]
            while hit.role != kAXStaticTextRole { hit = try #require((hit.value(kAXChildrenAttribute) as? [AXUIElement])?.last) }
            guard case .complete(.found(let passage)) = try CaptureAccessibility.pointed(at: point, hit: hit, detail: detail)
            else { return nil }
            return passage
        }
        for (n, page) in pages.enumerated() {
            stack.front = n
            let index = page.hit ?? page.runs.count - 1
            let point = CGPoint(x: page.runs[index].x + (page.runs[index].text.count > 1 ? 15 : 5), y: 190)
            for detail in [CaptureDetail.words, .lines] {
                let passage = try #require(try read(index, of: n, at: point, detail))
                let rows = page.text.replacing("·", with: "\u{2005}").split(separator: "/"), line = try #require(passage.lines.first)
                #expect(passage.text == rows.joined())
                #expect(line.rect.contains(point))
                #expect(line.rect.maxY < 204) // The next row
                let tall = page.text.contains("🦜") || page.text.contains("42")
                #expect((line.rect.minY < 175) == tall) // A drop cap must not cover the previous row.
                #expect(passage.lines.count == 1 && passage.words.isEmpty)
                guard detail == .words, page.text.count < 10_000 else { continue }
                let text = passage.text as NSString
                var words = [NSRange]()
                text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byWords) { _, word, _, _ in words.append(word) }
                for word in words.prefix(30) {
                    let box = await position(of: word, in: passage)
                    // "Gone" is outside the page's visible part, over another app.
                    guard text.substring(with: word) != "Gone" else { #expect(box == nil); continue }
                    #expect(box?.width == CGFloat(word.length * 10))
                    let marked = try #require(await position(of: word, in: passage, wholeLine: true), "\(page.text)")
                    let isFirst = NSMaxRange(word) <= rows[0].utf16.count
                    #expect(isFirst ? marked == marker(for: line, on: n)
                        : marked.height == 18 && marked.minY == 204, "\(page.text)")
                }
            }
        }
        // A word can span two styled runs. A word start must also leave out
        // earlier words in the same row, regardless of highlight scope.
        for scope in Scope.allCases {
            var preferences = Preferences()
            preferences.scope = scope
            let detail = preferences.captureDetail(for: .shortcut)
            for (page, run, x, expected) in [(0, 3, 320, "parrot"), (2, 1, 235, "red and blue bird flew."),
                                              (8, 1, 215, "The end"), (marked + 1, 1, 275, "here"),
                                              (marked + 3, 1, 245, ", blue"), (marked + 5, 1, 295, "Next row."), (marked + 7, 1, 285, "are green.")] {
                let point = CGPoint(x: x, y: 190)
                let line = try #require(try read(run, of: page, at: point, detail)), passage = line.startingAtPointedWord()
                #expect(passage.text.trimmingCharacters(in: .whitespaces) == expected)
                stack.front = page
                let first = (passage.text as NSString).range(of: String(expected.split { !$0.isLetter }[0]))
                #expect(await position(of: first, in: passage)?.width == CGFloat(first.length * 10))
                #expect(await position(of: first, in: passage, wholeLine: true)
                    == (expected == "Next row." ? CGRect(x: 210, y: 204, width: 90, height: 18) : marker(for: line.lines[0], on: page)))
            }
        }
        // Moving along a line reads it once. Coming back to it reads it again.
        for (page, start, end) in [(2, 205, 390), (marked + 2, 205, 350), (marked + 2, 245, 350), (marked + 4, 285, 200), (marked + 7, 285, 200),
                                   (marked + 8, 265, 330)] {
            for detail in [CaptureDetail.words, .lines] {
                var dwell = Dwell(), readings = 0
                for (x, y) in stride(from: start, to: end, by: start < end ? 10 : -10).map({ ($0, 190) }) + [(start, 260), (start, 190)] {
                    let point = CGPoint(x: x, y: y)
                    guard dwell.moved(to: point), y == 190, let run = pages[page].runs.lastIndex(where: { $0.x <= x && !$0.text.hasPrefix("/") }),
                          let passage = try read(run, of: page, at: point, detail) else { continue }
                    if dwell.remember(passage) { readings += 1 }
                }
                #expect(readings == 2)
            }
        }
        let after = try #require(areas[pages.count].value(kAXChildrenAttribute) as? [AXUIElement])[1]
        _ = try CaptureAccessibility.pointed(at: CGPoint(x: 285, y: 190), hit: after, detail: .lines)
        try cancelled()
    }
    // Cancel as soon as the row is found. Nothing more is requested.
    var values = 0
    area.onRequest = {
        guard $0 == "children", run.requests > 0, !reading.isCancelled else { return }
        reading.cancel()
        values = run.values
    }
    try await reading.value
    #expect(reading.isCancelled)
    #expect(run.values == values)
    area.onRequest = { _ in }
    // Cancel during each of these requests in turn. The next one isn't sent.
    for (request, next, times) in [("subrole", "children", 1), ("bounds", "frame", 2)] {
        var count = 0, stopped = true
        while stopped {
            count += 1
            var left = count, late = false
            let reading = Task.detached { try cancelled() }
            style.onRequest = {
                if reading.isCancelled { late = late || $0 == next }
                if $0 == request { left -= 1 }
                if left == 0 { reading.cancel() }
            }
            part.onBounds = { style.onRequest("bounds") }
            try await reading.value
            #expect(!late)
            stopped = reading.isCancelled
        }
        #expect(count > times)
    }
    #expect(try #require(slow).requests < 30) // Three captures, 100 ms each
    #expect((1..<20).contains(parts)) // 100 ms
    #expect(requests[high] == requests[bold] && requests[high]?.isEmpty == false) // An exponent is asked once.
    #expect((1..<20).contains(clippedParts.reduce(0) { $0 + $1.requests })) // 750 ms
}

}
