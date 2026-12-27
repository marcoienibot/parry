import AppKit
import ApplicationServices
import Testing
@testable import ParryCore
@testable import parry

/// Use the test process's own Accessibility tree. No cross-app permission,
/// screen capture or global mouse movement is needed.
@Test @MainActor func captureFollowsNestedParagraphsOnlyWithinThePointedPage() async throws {
    // AppKit registers the process's AX server during launch.
    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let frame = CGRect(x: 120, y: 120, width: 540, height: 440)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.title = UUID().uuidString
    let root = try #require(window.contentView)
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
    paragraph("ction", in: link, y: 290).frame = CGRect(x: 10 + width, y: 290, width: 60, height: 40)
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
    paragraph("Last word.", in: cell, y: 0)
    let header = group(in: table, role: kAXGroupRole)
    paragraph("Duplicate header.", in: header, y: 40)
    table.setAccessibilityHeader(header)
    paragraph("Outside the page.", in: root, y: 40)
    window.orderFrontRegardless()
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
        // A browser can navigate or move behind another window while waiting
        // for positions. Never continue the previous read in a different run.
        let current = ChromeCapture(pid: getpid(), need: .positions("A 🦜 perches."))
        #expect(try current.matches(element))
        for stale in [ChromeCapture(pid: getpid(), need: .positions("Old text")), ChromeCapture(pid: -1, need: .document)] {
            guard case .complete(.blocked) = try CaptureAccessibility.pointed(
                at: point, hit: element, detail: .none, previous: stale
            ) else { Issue.record("A changed target must suppress speech and OCR"); return }
        }
        for detail in [CaptureDetail.words, .lines, .none] {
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
            #expect(passage.lines.count == (detail == .none ? 1 : 20))
            if detail == .words {
                #expect(passage.words.last.map { (passage.text as NSString).substring(with: $0.range) } == "word")
                let section = (passage.text as NSString).range(of: "section")
                let pieces = passage.words.filter { NSIntersectionRange($0.range, section).length > 0 }
                try #require(pieces.count == 2)
                #expect(passage.bounds(for: section, scope: .word) == pieces[0].rect.union(pieces[1].rect))
            } else {
                #expect(passage.words.isEmpty)
            }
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
        #expect(clipped.words.map { (clipped.text as NSString).substring(with: $0.range) } == ["Another", "document"])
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
    final class Text: NSView {
        var glyphs = [CGRect]()
        var requests = 0
        var onRequest: (NSRange) -> Void = { _ in }
        override func accessibilityFrame() -> NSRect { glyphs.reduce(.null) { $0.union($1) } }
        override func accessibilityFrame(for range: NSRange) -> NSRect {
            requests += 1
            onRequest(range)
            return glyphs[range.location..<NSMaxRange(range)].reduce(.null) { $0.union($1) }
        }
    }

    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let top = try #require(NSScreen.screens.first).frame.height
    let window = NSWindow(contentRect: CGRect(x: 180, y: top - 400, width: 700, height: 300),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.title = UUID().uuidString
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
    window.orderFrontRegardless()
    defer { window.close() }

    let title = window.title
    let reading = Task.detached {
        let app = AXUIElementCreateApplication(getpid())
        let windows = try #require(app.value(kAXWindowsAttribute) as? [AXUIElement])
        let target = try #require(windows.first { $0.value(kAXTitleAttribute) as? String == title })
        let areas = try #require(target.value(kAXChildrenAttribute) as? [AXUIElement])
        for (text, area) in zip(texts, areas) {
            let hit = (area.value(kAXChildrenAttribute) as? [AXUIElement])?.first
            for (y, start) in text.hits {
                let result = try CaptureAccessibility.pointed(at: CGPoint(x: 330, y: 200 + y), hit: hit, detail: .lines)
                guard case .complete(.found(let passage)) = result else { #expect(start == nil); continue }
                #expect(start.map(passage.text.hasPrefix) == true)
                #expect(passage.lines.dropFirst().allSatisfy { $0.rect.height == 18 })
            }
        }
        let last = (areas.last?.value(kAXChildrenAttribute) as? [AXUIElement])?.first
        _ = try CaptureAccessibility.pointed(at: CGPoint(x: 330, y: 209), hit: last, detail: .lines)
    }
    views[7].onRequest = { _ in reading.cancel() }
    try await reading.value
    #expect(views[7].requests == 1)
    // Measuring every row must fit in the time for highlights, even in a long paragraph.
    #expect(views[3].requests < 1500)
    #expect(views[4].requests < 450) // 750 ms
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
