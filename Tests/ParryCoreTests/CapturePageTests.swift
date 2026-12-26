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
    _ = group(in: root, role: kAXGroupRole) // Empty browser host before the page is exposed.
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
        for detail in [CaptureDetail.words, .lines, .none] {
            let result = try CaptureAccessibility.pointed(at: point, hit: element, detail: detail) { _ in
                Issue.record("A resolved hit should skip the app role request")
                return .success
            }
            guard case let .found(passage) = result else {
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
        let host = try child(target, kAXGroupRole, at: nestedPoint)
        func miss(roleStatus: AXError) throws -> CaptureResult {
            try CaptureAccessibility.pointed(at: nestedPoint, hit: host, detail: .none) { root in
                #expect(root == app)
                return roleStatus
            }
        }
        #expect(try miss(roleStatus: .apiDisabled) == .pointAccessDenied)
        #expect(try miss(roleStatus: .cannotComplete) == .retryOnly)
        #expect(try miss(roleStatus: .invalidUIElement) == .retryOnly)
        #expect(throws: (any Error).self) { try miss(roleStatus: .failure) }
        #expect(try miss(roleStatus: .noValue) == .unavailable)

        let nestedPage = try child(document, "AXWebArea", at: nestedPoint)
        let only = try child(nestedPage, kAXStaticTextRole, at: nestedPoint)
        // Chrome can expose the page before resolving the same point to text.
        var hits = [host, nestedPage, only].makeIterator()
        let result = await CaptureWorker().read(allowOCR: false) {
            (try? CaptureAccessibility.pointed(at: nestedPoint, hit: hits.next(), detail: .words) { _ in
                .cannotComplete
            }) ?? .blocked
        } ocr: {
            Issue.record("Screen capture is off")
            return nil
        }
        #expect(hits.next() == nil)
        guard case let .found(clipped) = result else {
            Issue.record("The nested document was not found")
            return
        }
        #expect(!clipped.isSelection)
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
        #expect(source.rangeOfComposedCharacterSequence(at: range.location) == range)
        guard let index = rows.firstIndex(where: { NSLocationInRange(range.location, $0) }) else { return nil }
        return CGRect(x: range.location, y: index * 24, width: range.length, height: 18)
    }
    #expect(CapturePage.line(at: 27, text: source, bounds: glyph) == rows[1])
    #expect(CapturePage.line(at: 21, text: source, bounds: glyph) == nil)
    #expect(CapturePage.line(at: 60, text: source, bounds: glyph) == rows[2])
    #expect(CapturePage.line(at: 27, text: source, bounds: { _ in nil }) == nil)
    let spaced = "one two" as NSString
    let wrapped = CapturePage.line(at: 25, text: spaced) { range in
        if range.location == 3 { return .zero }
        return CGRect(x: range.location, y: range.location < 3 ? 0 : 20, width: 1, height: 15)
    }
    #expect(wrapped == spaced.range(of: "two"))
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
