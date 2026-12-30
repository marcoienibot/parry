import AppKit
import ApplicationServices
import Testing
import WebKit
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

private final class Part: NSView {
    /// Whether the answer about a role or a parent gets lost
    nonisolated(unsafe) static var isLost = { false }
    override func accessibilityRole() -> NSAccessibility.Role? { Self.isLost() ? nil : super.accessibilityRole() }
}

/// Answers like a page in Chrome: the selection is a single text without any breaks, joined from all elements.
private final class SelectedPage: NSView {
    struct Place { var run = 0, index = 0 }
    /// An element, what a selection of it has, and the paragraph around it. Asking the element here would confuse AppKit.
    struct Run { let view: NSView, value: String, text: String, block: Int }
    var runs = [Run]()
    var start = Place(), end = Place()
    var isBackwards = false, delay = 0.0
    /// Whether the text up to the end of the selection goes on to the end of the page, like after some fields in Safari
    var goesOn = false
    /// The markers' texts that parry asked for, the ones up to another text past the selection, whether an answer gets lost,
    /// whether the page names itself as the first element, how often it's asked for its selection, and what's selected after that
    var asked = [String](), strays = [String](), isLost = { false }
    var isFirst = false, selections = 0, next: (start: Place, end: Place)?
    /// Whether it only shares the selection as text markers, and how many letters its range has too many
    var isSafari = false, extra = 0
    /// Whether it answers like Firefox 162, from GeckoTextMarker.mm and TextLeafRange.cpp
    var isFirefox = false
    var text: String { parts.joined() }
    /// What each element adds to the selection
    var parts: [String] { parts(from: withBullet(start), to: end) }
    /// Where a marker in Firefox can be. The length of a range doesn't count a bullet, but a range at the start of an item has its text.
    var leaves: [Int] { runs.indices.filter { !runs[$0].text.isEmpty && !runs[$0].text.hasPrefix("•") } }

    private func withBullet(_ place: Place) -> Place {
        guard isFirefox, place.index == 0, let last = runs[..<place.run].lastIndex(where: { !$0.text.isEmpty }), !leaves.contains(last) else { return place }
        return Place(run: last)
    }

    private func parts(from: Place, to: Place) -> [String] {
        let to = goesOn && from.run < to.run && (to.run, to.index) == (end.run, end.index) ? Place(run: runs.count) : to
        return runs.indices.map { i in
            // A wrap can hide the space at the start.
            let text = runs[i].text as NSString, hidden = max(0, runs[i].value.utf16.count - text.length)
            let end = i < to.run ? text.length : i == to.run ? to.index - hidden : 0
            let start = i > from.run ? 0 : i == from.run ? max(0, from.index - hidden) : end
            return start < end ? text.substring(with: NSRange(location: start, length: end - start)) : ""
        }
    }
    /// A reading has every letter and space of the selection. It can only have more spaces between two paragraphs, and the
    /// one that a wrap hides at the start of a text.
    func isRead(as reading: String) -> Bool {
        var edges = Set<Int>(), hidden = Set<Int>(), ends = [Int](), next = 0, block: Int?, last: Character = " "
        for (run, part) in zip(runs, parts) where !part.isEmpty {
            let isImage = part == "\u{FFFC}" // Not spoken, so it can be on either side
            if !isImage {
                if let block, block != run.block { edges.formUnion(ends) }
                (block, ends) = (run.block, [])
            }
            if run.value.first?.isWhitespace == true, !last.isWhitespace, !part.first!.isWhitespace { hidden.insert(next) }
            last = part.last!
            next += part.utf16.count
            ends.append(next)
        }
        let selected = Array(text.utf16)
        next = 0
        for letter in reading.utf16 {
            if next < selected.count, selected[next] == letter { next += 1; continue }
            if letter == 32, hidden.remove(next) != nil { continue }
            guard edges.contains(next), Unicode.Scalar(letter)?.properties.isWhitespace == true else { return false }
        }
        return next == selected.count
    }
    /// An image is a paragraph of its own, even inside a sentence.
    private func isLast(_ i: Int) -> Bool {
        guard let next = runs[(i + 1)...].first(where: { !$0.text.isEmpty }) else { return true }
        return next.block != runs[i].block || [next.text, runs[i].text].contains("\u{FFFC}")
    }
    private func marker(_ place: Place) -> AXTextMarker {
        withUnsafeBytes(of: place) { AXTextMarkerCreate(kCFAllocatorDefault, $0.bindMemory(to: UInt8.self).baseAddress!, $0.count) }
    }
    private func place(_ marker: Any?) -> Place {
        UnsafeRawPointer(AXTextMarkerGetBytePtr(marker as! AXTextMarker)).loadUnaligned(as: Place.self)
    }
    private func range(_ from: Place, _ to: Place) -> AXTextMarkerRange { AXTextMarkerRangeCreate(kCFAllocatorDefault, marker(from), marker(to)) }

    override func accessibilitySelectedText() -> String? { isSafari ? nil : text }
    override func accessibilitySelectedTextRange() -> NSRange {
        isSafari ? NSRange() : NSRange(location: parts(from: Place(), to: start).joined().utf16.count, length: text.utf16.count + extra)
    }
    @available(*, deprecated) override func accessibilityAttributeNames() -> [NSAccessibility.Attribute] {
        super.accessibilityAttributeNames() + [.init(rawValue: "AXSelectedTextMarkerRange")]
    }
    @available(*, deprecated) override func accessibilityAttributeValue(_ attribute: NSAccessibility.Attribute) -> Any? {
        guard attribute.rawValue == "AXSelectedTextMarkerRange" else { return super.accessibilityAttributeValue(attribute) }
        selections += 1
        defer { if let next { (start, end) = next } }
        return isBackwards ? range(end, start) : range(start, end)
    }
    @available(*, deprecated) override func accessibilityParameterizedAttributeNames() -> [NSAccessibility.ParameterizedAttribute] {
        super.accessibilityParameterizedAttributeNames() + ([
            "AXTextMarkerRangeForUnorderedTextMarkers", "AXUIElementForTextMarker", "AXTextMarkerRangeForUIElement", "AXStringForTextMarkerRange",
            "AXLengthForTextMarkerRange"
        ] + (isFirefox ? ["AXNextTextMarkerForTextMarker", "AXParagraphTextMarkerRangeForTextMarker"]
            : ["AXNextParagraphEndTextMarkerForTextMarker", "AXTextMarkerForPosition"])).map(NSAccessibility.ParameterizedAttribute.init)
    }
    @available(*, deprecated) override func accessibilityAttributeValue(_ attribute: NSAccessibility.ParameterizedAttribute, forParameter parameter: Any?) -> Any? {
        guard attribute.rawValue.contains("TextMarker") else { return super.accessibilityAttributeValue(attribute, forParameter: parameter) }
        Thread.sleep(forTimeInterval: delay)
        if isLost() || !accessibilityParameterizedAttributeNames().contains(attribute) { return nil }
        switch attribute.rawValue {
        case "AXTextMarkerRangeForUnorderedTextMarkers":
            let places = (parameter as! [AXTextMarker]).map(place).sorted { ($0.run, $0.index) < ($1.run, $1.index) }
            return range(places[0], places[1])
        case "AXNextTextMarkerForTextMarker":
            let place = place(parameter), length = runs[place.run].value.utf16.count
            if place.index + 1 < length { return marker(Place(run: place.run, index: place.index + 1)) }
            return marker(leaves.first { $0 > place.run }.map { Place(run: $0) } ?? Place(run: place.run, index: length))
        // At the start of a text, this is the one before it. A line break has no element.
        case "AXUIElementForTextMarker" where isFirefox:
            let place = place(parameter), run = runs[place.index > 0 ? place.run : leaves.last { $0 < place.run } ?? place.run]
            return run.value == "\n" ? nil : run.view
        // Never a group, but the first text or control in it
        case "AXUIElementForTextMarker": return isFirst ? self : runs[place(parameter).run...].first { !$0.value.isEmpty || !$0.text.isEmpty }?.view
        case "AXTextMarkerRangeForUIElement":
            let inside = runs.indices.filter { runs[$0].view.isDescendant(of: parameter as! NSView) }
            guard let first = inside.first, let last = inside.last else { return nil }
            return range(Place(run: first), Place(run: last, index: runs[last].value.utf16.count))
        case "AXStringForTextMarkerRange", "AXLengthForTextMarkerRange":
            let range = parameter as! AXTextMarkerRange
            var from = place(AXTextMarkerRangeCopyStartMarker(range)), to = place(AXTextMarkerRangeCopyEndMarker(range))
            // Chrome takes them in any order. In Firefox, a range that ends before it starts goes on to the end of the page.
            if (to.run, to.index) < (from.run, from.index) {
                if isFirefox { to = Place(run: runs.count) } else if !isSafari { swap(&from, &to) }
            }
            guard attribute.rawValue == "AXStringForTextMarkerRange" else {
                let parts = parts(from: from, to: to)
                return (isFirefox ? leaves.map { parts[$0] } : parts).joined().utf16.count
            }
            let view = runs[min(from.run, runs.count - 1)].view, roles = [view, view.superview].map { $0?.accessibilityRole() }
            let isEdited = isFirefox && from.run == to.run && (roles.contains(.textArea) || roles.contains(.textField))
            let text = isEdited ? "" : parts(from: withBullet(from), to: to).joined()
            if to.index == 0, parts(from: end, to: to).contains(where: { !$0.isEmpty }) { strays.append(text) }
            asked.append(text)
            return text
        case "AXNextParagraphEndTextMarkerForTextMarker", "AXParagraphTextMarkerRangeForTextMarker":
            let place = place(parameter)
            func marker(_ end: Place) -> CFTypeRef { isFirefox ? range(place, end) : self.marker(end) }
            for run in runs.indices[place.run...] {
                // A line break ends one too.
                let value = runs[run].value as NSString, from = run == place.run ? min(place.index + 1, value.length) : 0
                let line = value.range(of: "\n", range: NSRange(location: from, length: value.length - from))
                if line.length > 0 { return marker(Place(run: run, index: line.location)) }
                if isLast(run), run > place.run || place.index < value.length { return marker(Place(run: run, index: value.length)) }
            }
            return nil
        default: return nil
        }
    }
    /// Adds a text in its own elements. Without a selected text it's hidden, and an image has a sign for it.
    func add(_ value: String, selected: String, in roles: [String], of block: (view: NSView, id: Int), frame: CGRect) {
        var parent = block.view
        for role in roles where role != "field" {
            let view = Part()
            show(view, role.hasSuffix("StyleGroup") || role == "protected" ? kAXGroupRole : role, in: parent, frame: frame)
            if role.hasSuffix("StyleGroup") { view.setAccessibilitySubrole(.init(rawValue: role)) }
            if role == "protected" { view.setAccessibilitySubrole(.secureTextField) }
            parent = view
        }
        let text = SelectedText(), isField = roles == ["field"]
        text.setAccessibilityValue(value)
        text.setAccessibilityIdentifier("\(runs.count)")
        show(text, isField ? kAXTextFieldRole : value.isEmpty ? kAXImageRole : value.hasPrefix("•") ? "AXListMarker" : kAXStaticTextRole, in: parent, frame: frame)
        runs.append(.init(view: text, value: value, text: selected, block: block.id))
    }
    func addBlock(_ role: String = kAXGroupRole, id: Int, in parent: NSView? = nil, frame: CGRect) -> NSView {
        let view = NSView()
        show(view, role, in: parent ?? self, frame: frame)
        runs.append(.init(view: view, value: "", text: "", block: id))
        return view
    }
    /// Reads the selection like parry does, from another thread.
    func reading(ignoring: Int? = nil) -> Task<CaptureResult?, any Error> {
        let title = window!.title, index = superview!.subviews.firstIndex(of: self)!
        (asked, SelectedText.requests) = ([], [])
        return Task.detached {
            let windows = try #require(AXUIElementCreateApplication(getpid()).value(kAXWindowsAttribute) as? [AXUIElement])
            let target = try #require(windows.first { $0.value(kAXTitleAttribute) as? String == title })
            let areas = try #require(target.value(kAXChildrenAttribute) as? [AXUIElement]).filter { $0.role == "AXWebArea" }
            return try CaptureAccessibility.selection(in: areas[index], ignoringSelection: ignoring)
        }
    }
}

private final class SelectedText: WebText {
    nonisolated(unsafe) static var requests = [String](), delay = 0.0
    override func accessibilityParent() -> Any? { Part.isLost() ? nil : super.accessibilityParent() }
    override func accessibilityValue() -> Any? {
        Self.requests.append(super.accessibilityValue() as? String ?? "")
        Thread.sleep(forTimeInterval: Self.delay)
        return super.accessibilityValue()
    }
    override func accessibilityFrame(for range: NSRange) -> NSRect { accessibilityFrame() }
}

@MainActor private func show(_ view: NSView, _ role: String, in parent: NSView?, frame: CGRect? = nil) {
    view.frame = CGRect(x: 0, y: 0, width: 700, height: 600)
    view.setAccessibilityElement(true)
    view.setAccessibilityRole(NSAccessibility.Role(rawValue: role))
    if let frame { view.setAccessibilityFrame(frame) }
    parent?.addSubview(view)
}

@MainActor private func hiddenWindow() -> NSWindow {
    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let window = NSWindow(contentRect: CGRect(x: 180, y: 300, width: 700, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.title = UUID().uuidString
    return window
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

@Test @MainActor func pointedReadingEndsWithTheArticleOrTheFeedButSelectionCanGoOn() async throws {
    let window = hiddenWindow(), page = SelectedPage(), frame = window.frame
    defer { window.close() }
    show(page, "AXWebArea", in: window.contentView, frame: frame)
    func group(in parent: NSView) -> NSView {
        let view = NSView()
        show(view, kAXGroupRole, in: parent, frame: frame)
        return view
    }
    func line(_ value: String, in parent: NSView) {
        let row = page.runs.count
        let box = CGRect(x: frame.minX, y: frame.maxY - CGFloat(row * 30 + 20), width: 120, height: 20)
        page.add(value, selected: value, in: [], of: (parent, row), frame: box)
    }
    let main = group(in: page), story = group(in: main), inset = group(in: story)
    let article = NSAccessibility.Subrole(rawValue: "AXDocumentArticle")
    main.setAccessibilitySubrole(.init(rawValue: "AXLandmarkMain"))
    story.setAccessibilitySubrole(article)
    inset.setAccessibilitySubrole(article)
    line("First", in: inset)
    line("Last", in: story)
    let next = group(in: group(in: main))
    line("More", in: next)
    line("Footer", in: page)
    window.orderFrontRegardless()
    let title = window.title, point = CGPoint(x: frame.minX + 5, y: NSScreen.screens[0].frame.height - frame.maxY + 10)
    func pointed() async throws -> [String] {
        try await Task.detached {
            let windows = try #require(AXUIElementCreateApplication(getpid()).value(kAXWindowsAttribute) as? [AXUIElement])
            var hit = try #require(windows.first { $0.value(kAXTitleAttribute) as? String == title })
            while hit.role != kAXStaticTextRole { hit = try #require((hit.value(kAXChildrenAttribute) as? [AXUIElement])?.first) }
            guard case .complete(.found(let passage)) = try CaptureAccessibility.pointed(at: point, hit: hit, detail: .lines)
            else { Issue.record("Missing text"); return [] }
            let words = passage.text.split(whereSeparator: \.isWhitespace).map(String.init)
            #expect(passage.sources.map(\.text) == words)
            return words
        }.value
    }
    #expect(try await pointed() == ["First", "Last"])
    page.end = .init(run: 3, index: 6)
    guard case .found(let selected) = try await page.reading().value else { Issue.record("Lost selection"); return }
    #expect(selected.sources.map(\.text) == ["First", "Last", "More", "Footer"])
    next.setAccessibilitySubrole(article)
    #expect(try await pointed() == ["First", "Last", "More"])
    main.setAccessibilitySubrole(nil)
    #expect(try await pointed() == ["First", "Last", "More", "Footer"])
    for group in [story, inset, next] { group.setAccessibilitySubrole(nil) }
    main.setAccessibilitySubrole(.init(rawValue: "AXLandmarkMain"))
    #expect(try await pointed() == ["First", "Last", "More"])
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
            let detail = preferences.captureDetail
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

/// In Chrome, an editor has elements for its text, but a text field only has the text itself. It says that the pointer is at
/// the first letter, and that a wrapped paragraph is a single line.
@Test @MainActor func captureReadsEditableTextFromThePointedWord() async throws {
    final class Text: WebText, Glyphs {
        nonisolated(unsafe) static var hasPositions = true
        var glyphs = [CGRect](), isField = false, isSafari = false, requests = 0
        var onMeasure: () -> Void = {}
        private var text: NSString { super.accessibilityValue() as? NSString ?? "" }
        override func accessibilityValue() -> Any? {
            requests += 1
            return text
        }
        override func accessibilityNumberOfCharacters() -> Int { isField ? text.length : 0 }
        override func accessibilityRange(for point: NSPoint) -> NSRange {
            if isSafari, let letter = glyphs.firstIndex(where: { $0.contains(point) }) { return NSRange(location: letter, length: 1) }
            return isField ? NSRange() : super.accessibilityRange(for: point)
        }
        override func accessibilityLine(for index: Int) -> Int {
            isField ? text.substring(to: index).count { $0 == "\n" } : super.accessibilityLine(for: index)
        }
        override func accessibilityRange(forLine line: Int) -> NSRange {
            guard isField else { return super.accessibilityRange(forLine: line) }
            return (0..<line).reduce(text.lineRange(for: NSRange())) { last, _ in text.lineRange(for: NSRange(location: NSMaxRange(last), length: 0)) }
        }
        override func accessibilityFrame() -> NSRect { glyphs.reduce(.null) { $0.union($1) } }
        override func accessibilityFrame(for range: NSRange) -> NSRect {
            onMeasure()
            return Self.hasPositions ? glyphs[range.location..<NSMaxRange(range)].reduce(.null) { $0.union($1) } : .zero
        }
    }
    let stack = Pages(), window = try await hittableWindow(CGSize(width: 700, height: 320), stack, at: CGPoint(x: 180, y: 240))
    defer { window.close() }
    let page = NSView()
    show(page, "AXWebArea", in: stack)
    func group(_ role: String, in parent: NSView) -> NSView {
        let view = NSView()
        show(view, role, in: parent)
        return view
    }
    var row = 0, views = [Text]()
    func add(_ rows: [String], _ role: String = kAXStaticTextRole, in parent: NSView) {
        let view = Text()
        show(view, role, in: parent)
        view.isField = role != kAXStaticTextRole
        view.setAccessibilityValue(rows.joined())
        for text in rows {
            let y = window.frame.maxY - CGFloat(row * 22 + 18)
            // Neither a line break nor the space at a wrap has a width.
            view.glyphs += text.utf16.indices.map { i in
                let x = text.utf16.distance(from: text.startIndex, to: i)
                return CGRect(x: 200 + x * 10, y: Int(y), width: x == text.utf16.count - 1 && text.last!.isWhitespace ? 0 : 10, height: 18)
            }
            row += 1
        }
        views.append(view)
    }
    add(["Before it."], in: group(kAXGroupRole, in: page))
    add(["Break reminders ", "that never cover"], in: group(kAXTextAreaRole, in: group("AXHeading", in: page)))
    add(["bradipo lives in ", "your menu bar.\n", "\n", "Start a break ", "from there."], kAXTextAreaRole, in: page)
    let mail = group(kAXTextAreaRole, in: page)
    mail.setAccessibilityValue("Dear Anna, Best wishes")
    add(["Dear Anna, "], in: group(kAXGroupRole, in: mail))
    add(["Best wishes"], in: group(kAXGroupRole, in: mail))
    add(["Fresh bread"], kAXTextFieldRole, in: page)
    add(["Secret"], kAXTextFieldRole, in: page)
    views.last!.setAccessibilitySubrole(.secureTextField)
    add(["After it."], in: group(kAXGroupRole, in: page))
    // Safari knows the letter, also in a long text that is scrolled to its end.
    add([String(repeating: "a ", count: 600) + "long list"], kAXTextFieldRole, in: page)
    views.last!.isSafari = true
    views.last!.glyphs = views.last!.glyphs.map { $0.offsetBy(dx: -12_000, dy: 0) }
    // The text, the row and letter under the pointer, and what to read from there.
    let cases: [(view: Int, row: Int, letter: Int, text: String?)] = [
        (0, 0, 1, "Before it.\n\nAfter it."),
        (1, 1, 1, "Break reminders that never cover"), (1, 2, 6, "never cover"),
        (2, 3, 9, "lives in your menu bar.\n\nStart a break from there."), (2, 4, 6, "menu bar.\n\nStart a break from there."),
        (2, 4, 15, nil), (2, 4, 20, nil), (2, 5, 2, nil), (2, 6, 6, "a break from there."), (2, 7, 6, "there."),
        (3, 8, 6, "Anna, \n\nBest wishes"), (4, 9, 6, "wishes"), (5, 10, 7, "bread"), (6, 11, 2, nil),
        (8, 13, 6, "list")
    ]
    for (i, view) in views.enumerated() { view.setAccessibilityIdentifier("\(i)") }
    let title = window.title, origin = CGPoint(x: 205, y: NSScreen.screens[0].frame.height - window.frame.maxY + 9)
    func pointed(_ view: Int, row: Int, letter: Int) async throws -> CaptureAccessibility.Attempt {
        for view in views { view.requests = 0 }
        return try await Task.detached {
            func find(_ element: AXUIElement) -> AXUIElement? {
                if element.value(kAXIdentifierAttribute) as? String == "\(view)" { return element }
                return (element.value(kAXChildrenAttribute) as? [AXUIElement])?.lazy.compactMap(find).first
            }
            let windows = try #require(AXUIElementCreateApplication(getpid()).value(kAXWindowsAttribute) as? [AXUIElement])
            let hit = try #require(windows.first { $0.value(kAXTitleAttribute) as? String == title }.flatMap(find))
            var detail = CaptureDetail.words
            detail.startAtWord = true
            return try CaptureAccessibility.pointed(at: CGPoint(x: origin.x + CGFloat(letter * 10), y: origin.y + CGFloat(row * 22)), hit: hit,
                                                    detail: detail, isBrowser: { _ in true })
        }.value
    }
    for (index, row, letter, text) in cases {
        let attempt = try await pointed(index, row: row, letter: letter)
        // A control is only asked for its text if it's under the pointer, and a password field never.
        #expect(views.indices.allSatisfy { $0 == index && $0 != 6 || !views[$0].isField || views[$0].requests == 0 })
        guard case .complete(.found(let found)) = attempt else {
            #expect(text == nil, "Nothing found instead of “\(text ?? "")”")
            continue
        }
        let passage = found.startingAtPointedWord()
        #expect(passage.text == text)
        for source in passage.sources {
            let id = await Task.detached { source.element.value(kAXIdentifierAttribute) as? String }.value
            let glyphs = views[try #require(id.flatMap { Int($0) })].glyphs
            var words = [NSRange]()
            (source.text as NSString).enumerateSubstrings(in: NSRange(location: 0, length: source.text.utf16.count), options: .byWords) { _, word, _, _ in
                if source.start + word.location >= 0 { words.append(word) }
            }
            for word in words {
                var box = glyphs[source.own(word).location..<NSMaxRange(source.own(word))].reduce(CGRect.null) { $0.union($1) }
                box.origin.y = NSScreen.screens[0].frame.height - box.maxY
                let spoken = NSRange(location: source.start + word.location, length: word.length)
                #expect(await position(of: spoken, in: passage) == box)
                // One row of a wrapped paragraph
                let line = await position(of: spoken, in: passage, wholeLine: true)
                #expect(line?.contains(box) == true && line?.height == 18)
            }
        }
    }
    // Finding the row and the word in it share 750 ms.
    var measured = 0
    views[8].isSafari = false
    views[8].onMeasure = {
        measured += 1
        Thread.sleep(forTimeInterval: measured == 1 ? 0.6 : 0.001)
    }
    _ = try await pointed(8, row: 13, letter: 6)
    #expect(measured < 160)
    // Chrome has no positions yet, and never any for the space around an editor's text.
    Text.hasPositions = false
    defer { Text.hasPositions = true }
    for (view, row, letter) in [(1, 1, 1), (2, 3, 9), (5, 10, 7)] {
        guard case .pending(let chrome) = try await pointed(view, row: row, letter: letter) else { Issue.record("Didn't wait"); continue }
        #expect(chrome.need == .positions)
    }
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
        var app: Any?, element: Any?, focusedWindow: Any?
        override func accessibilityAttributeNames() -> [NSAccessibility.Attribute] {
            [.focusedUIElement, .focusedWindow, NSAccessibility.Attribute(rawValue: kAXFocusedApplicationAttribute)]
        }
        override func accessibilityAttributeValue(_ attribute: NSAccessibility.Attribute) -> Any? {
            attribute == .focusedUIElement ? element : attribute == .focusedWindow ? focusedWindow : app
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
    let focus = Focus(), front = Focus(), editor = NSTextView(), scroll = NSView()
    add(focus, kAXGroupRole, to: window.contentView)
    add(front, kAXApplicationRole, to: focus)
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
        (["no window"], "The birds", 1),
        (["window unknown"], "blocked", 7),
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
                        "no focus": birds[2], "no window": birds[2], "window unknown": birds[2], "another app": AXUIElementCreateApplication(1)]
        for (answers, expected, count) in cases {
            var attempts = 0, answer = ""
            let result = await CaptureWorker().accessibility(read: { previous in
                answer = answers[min(attempts, answers.count - 1)]
                attempts += 1
                DispatchQueue.main.sync {
                    focus.element = answer.contains("window") || answer.hasSuffix("no focus") ? nil : answer.hasSuffix("selected") ? editor : scroll
                    // A plain view doesn't know this attribute.
                    (front.focusedWindow, focus.app) = (answer == "no window" ? nil : window, answer == "window unknown" ? scroll : front)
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
                let detail = preferences.captureDetail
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
        var edge = CGFloat.zero, isFirst = false
        /// Whether Chrome only has a place for the pointed text
        nonisolated(unsafe) static var isBare = false
        /// Where the visible part starts
        nonisolated(unsafe) static var start = CGFloat.infinity
        override func accessibilityFrame() -> NSRect {
            var frame = glyphs.reduce(CGRect.null) { $0.union($1) }
            // Chrome leaves one point of a frame above it.
            guard frame.minY < Self.start else { return CGRect(x: frame.minX, y: Self.start - 1, width: frame.width, height: 1) }
            frame.size.height = min(frame.maxY, Self.start) - frame.minY
            frame.size.height = max(0, frame.maxY - max(edge, frame.minY))
            frame.origin.y = max(edge, frame.minY)
            return frame
        }
        override func accessibilityFrame(for range: NSRange) -> NSRect {
            Self.isBare && !isFirst ? .zero : glyphs[range.location..<NSMaxRange(range)].reduce(.null) { $0.union($1) }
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
    // a tilde is the padding of a style, a caret starts much further down, a hash is for large text, and an at
    // sign for text that's only there for screen readers.
    let blocks: [(runs: [(parents: [String], text: String)], text: String)] = [
        ([([bold], "One "), ([group], "|marked"), ([], " word.")], "One marked word."),
        ([([], "@For screen readers")], "For screen readers"),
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
        ([([link], "A wrapped /link"), ([], "\u{A0}and what /follows.")], "A wrapped link\u{A0}and what follows."),
        ([([link], "A link"), ([], " in text that wraps /twice, up to /the third "), ([link], "row"), ([], ".")],
         "A link in text that wraps twice, up to the third row.")
    ]
    // Everything is visible, the edge is in the first row of the last block, in the second row, or the first block is above it.
    let edges = [3000, 2021, 130, 122]
    for edge in edges {
        let area = SelectedPage()
        add(area, "AXWebArea", to: window.contentView)
        area.setAccessibilityURL(URL(string: "page#top"))
        var y = 100, count = 0
        for block in blocks {
            let paragraph = NSView()
            add(paragraph, group, to: area)
            var x = 240
            var last: NSView?, outer: NSView?
            for (i, (parents, text)) in block.runs.enumerated() {
                let run = Run(), characters = text.filter { !"|/_~^#@".contains($0) }, height = text.hasPrefix("#") ? 40 : text.hasPrefix("@") ? 1 : 18
                for character in text {
                    if character == "|" || character == "/" { (x, y) = (240, y + 22); continue }
                    if character == "#" || character == "@" { continue }
                    if character == "^" { (x, y) = (240, y + 85); continue }
                    if character == "_" || character == "~" { x += character == "_" ? 15 : 5; continue }
                    run.glyphs.append(CGRect(x: x, y: Int(top) - y - height, width: 10, height: height))
                    x += 10
                }
                run.edge = top - CGFloat(edge)
                run.isFirst = area.runs.isEmpty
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
                // Chrome tells a paragraph from a style, so only a row of groups has several.
                let isApart = block.runs.allSatisfy { $0.parents.first == group } && parent !== area.runs.last?.view.superview
                if i == 0 || isApart { count += 1 }
                area.runs.append(.init(view: run, value: characters, text: characters, block: count))
            }
            y += 38
        }
        area.end = .init(run: area.runs.count - 1, index: area.runs.last!.text.utf16.count)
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
            #expect(passage.sources.count == blocks.flatMap(\.runs).count { !$0.text.allSatisfy { $0.isWhitespace || "|/_~^#@".contains($0) } })
            for source in passage.sources {
                #expect(source.element.value(kAXValueAttribute) as? String == source.text)
                let shown = text.substring(with: NSRange(location: source.start, length: source.text.utf16.count))
                #expect(shown == source.text || shown.allSatisfy { $0 == "\u{2005}" }) // A reference mark
            }
            if edge == edges[0] {
                Run.isBare = true
                defer { Run.isBare = false }
                guard case .complete(.found(let bare)) = try CaptureAccessibility.pointed(at: CGPoint(x: 245, y: 109), hit: hit, detail: .lines)
                else { Issue.record("Missing text"); continue }
                #expect(bare.text == passage.text)
            }
            // The same text is selected, and part of it scrolled away. Only a new paragraph adds something to it, not a gap or a wrap.
            let selected = blocks.map { block in
                block.runs.allSatisfy { $0.parents.first == group } ? block.text : block.runs.map(\.text).joined().filter { !"|/_~^#@".contains($0) }
            }.joined(separator: "\n\n")
            for start in [0] + stride(from: 104, to: 2200, by: 23) {
                Run.start = top - CGFloat(start)
                guard case .found(let selection) = try CaptureAccessibility.selection(in: area, ignoringSelection: nil) else {
                    Issue.record("Missing selection")
                    continue
                }
                #expect(selection.text == selected, "The visible part starts at \(start)")
                #expect(selection.sources.map(\.element) == passage.sources.map(\.element))
                for source in selection.sources {
                    #expect((selection.text as NSString).substring(with: NSRange(source.spoken)) == source.text)
                }
            }
            Run.start = .infinity
        }
    }.value
}

/// Chrome joins the paragraphs of a selection and doesn't say where it is. The elements know both.
@Test @MainActor func captureFindsTheElementsOfAWebSelection() async throws {
    let group = kAXGroupRole, link = "AXLink", bold = "AXStrongStyleGroup", code = "AXCodeStyleGroup", button = kAXButtonRole
    // Each block has its own row, and a plus is the padding of a style. The selection leaves out what Chrome hides, and has a sign for an image.
    let blocks: [[(role: String?, text: String, selected: String)]] = [
        [(nil, "The green parrot flew over the ", ""), (link, "quiet harbor", ""), (nil, " before ", ""), (bold, "sunrise", ""), (nil, ".", "")],
        [(nil, "• ", ""), (nil, "Fresh ", ""), (link, "bread", "")],
        [(nil, "• ", ""), (nil, "Two eggs", "")],
        [(nil, "Press ", ""), (button, "Save", ""), (nil, " now. ", ""), (nil, "", "\u{FFFC}"), (nil, " Save it all, all, all.", "")],
        [(link, "docs", ""), (link, " (external)", "-"), (nil, " here", "here"), (link, " (external)", "")],
        [("protected", "Secret", ""), (nil, "The end.", "")],
        [(nil, "Eat ", ""), (link, "a ", "-"), (nil, "apple", ""), (nil, " ", ""), (bold, "pie", ""), (nil, " ", "")],
        [(nil, "Go to ", ""), (button, "orange", ""), (nil, " or ", ""), (link, "red", ""), (nil, " soon.", "")],
        [(nil, "Choose ", ""), (button, "Canada", ""), (bold, " Can ", ""), (nil, "I?", "")],
        [(nil, "Some code", ""), (button, "Copy", "")],
        [(nil, "Then run it.", "")],
        [(nil, "Begin ", ""), (button, "Agree", "")],
        [(nil, "Agree", "")],
        [(nil, "Returns ", ""), (code, "+Promise", ""), (nil, "+s. Blue", ""), (group, "+berry", ""), (nil, "+ pie", "")],
        [(link, "a", "-"), (nil, "an", ""), (nil, " end", "")],
        [(nil, "let a\nlet b", "")],
        [(nil, "—", "")],
        [(nil, "One row", ""), (nil, "\n", ""), (nil, "+and the next", "")], // <br>
        [("AXSuperscriptStyleGroup", "[1]", ""), (nil, " A note.", "")],
        [(nil, "Sent", ""), (group, "+to", ""), ("protected", "PIN", "")],
        [(nil, "Unlock ", ""), (button, "Open", ""), ("toolbar", "Password", ""), (nil, " it", "")],
        [(link, "plumage", ""), (nil, " et un ", "et un "), (group, "+nid", ""), (nil, " vide", "vide")],
        [(kAXTextAreaRole, "Dear ", ""), (kAXTextAreaRole, "Anna,", "")],
        [("field", "Fresh pears", "")],
        [(nil, "After it", "")],
        [("deep", "Down here", "")],
        [(nil, "Pay ", ""), (button, "Now", "")],
        [("field", "123456", "")]
    ]
    let window = hiddenWindow(), page = SelectedPage(), whole = window.frame
    show(page, "AXWebArea", in: window.contentView)
    for (row, runs) in blocks.enumerated() {
        var frame = CGRect(x: whole.minX, y: whole.maxY - CGFloat(row * 40 + 30), width: 700, height: 20)
        let block = page.addBlock(id: row, frame: frame)
        frame.size.width = 0
        for (role, padded, selected) in runs {
            let text = padded.filter { $0 != "+" }
            frame.origin.x = frame.maxX + (padded.hasPrefix("+") ? 3 : 0)
            frame.size.width = text.isEmpty ? 60 : CGFloat(text.count * 10)
            let roles = role == "deep" ? Array(repeating: group, count: CaptureAccessibility.maximumDepth)
                : role == "toolbar" ? [kAXToolbarRole, "protected"] : role.map { [$0] } ?? []
            page.add(text, selected: selected == "-" ? "" : selected.isEmpty ? text : selected, in: roles, of: (block, row), frame: frame)
            if selected == "-" { frame.size.width = 0 }
        }
    }
    window.orderFrontRegardless()
    defer { window.close() }
    func read(_ from: (String, Int), _ to: (String, Int), ignoring: Int? = nil) async throws -> CaptureResult? {
        func place(_ spot: (text: String, index: Int)) throws -> SelectedPage.Place {
            // A name such as "3" is the block itself.
            let block = Int(spot.text).map { n in page.runs.indices.filter { page.runs[$0].view.superview === page }[n] }
            return .init(run: try #require(block ?? page.runs.lastIndex { $0.value == spot.text }), index: spot.index)
        }
        (page.start, page.end) = (try place(from), try place(to))
        return try await page.reading(ignoring: ignoring).value
    }
    let parrot = "The green parrot flew over the ", save = " Save it all, all, all."
    let cases: [(from: (String, Int), to: (String, Int), text: String, sources: [String])] = [
        ((parrot, 4), (parrot, 9), "green", ["green"]),
        ((parrot, 18), ("sunrise", 3), "lew over the quiet harbor before sun", ["lew over the ", "quiet harbor", " before ", "sun"]),
        (("sunrise", 3), ("bread", 5), "rise.\n\n• Fresh bread", ["rise", ".", "Fresh ", "bread"]),
        (("bread", 0), ("Two eggs", 3), "bread\n\n• Two", ["bread", "Two"]),
        // A triple click also selects the start of the next block.
        (("Two eggs", 0), ("Press ", 0), "Two eggs", ["Two eggs"]),
        (("1", 0), ("3", 0), "• Fresh bread\n\n• Two eggs", ["Fresh ", "bread", "Two eggs"]),
        // The same words before, in and after a button
        (("Press ", 0), (save, 13), "Press Save now. \u{FFFC} Save it all,", ["Press ", " now. ", " Save it all,"]),
        (("Press ", 0), ("Save", 2), "Press Sa", ["Press "]),
        ((save, 14), (save, 17), "all", ["all"]),
        // The space at a wrap isn't in Chrome's text, but the element has it. The first "(external)" isn't selected.
        (("docs", 0), (" (external)", 11), "docs here (external)", ["docs", "here", " (external)"]),
        (("plumage", 0), (" vide", 5), "plumage et un nid vide", ["plumage", "et un ", "nid", "vide"]),
        ((" et un ", 0), ("nid", 3), "et un nid", ["et un ", "nid"]),
        ((" now. ", 1), ("docs", 4), "now. \u{FFFC} Save it all, all, all.\n\ndocs", ["now. ", save, "docs"]),
        (("Eat ", 0), ("pie", 3), "Eat apple pie", ["Eat ", "apple", "pie"]),
        (("Go to ", 0), (" soon.", 6), "Go to orange or red soon.", ["Go to ", " or ", "red", " soon."]),
        (("Choose ", 0), ("I?", 2), "Choose Canada Can I?", ["Choose ", " Can ", "I?"]),
        (("Some code", 0), ("Then run it.", 12), "Some codeCopy\n\nThen run it.", ["Some code", "Then run it."]),
        // Only the button is selected, not the same word in the next block.
        (("Begin ", 0), ("12", 0), "Begin Agree", ["Begin "]),
        (("Begin ", 0), ("Agree", 5), "Begin Agree\n\nAgree", ["Begin ", "Agree"]),
        // Padding isn't a space, and a hidden "a" isn't the start of "an".
        (("Returns ", 0), (" end", 4), "Returns Promises. Blueberry pie\n\nan end", ["Returns ", "Promise", "s. Blue", "berry", " pie", "an", " end"]),
        ((" end", 0), ("One row", 0), " end\n\nlet a\nlet b\n\n—", [" end", "let a\nlet b", "—"]),
        (("One row", 0), ("and the next", 12), "One row\nand the next", ["One row", "and the next"]),
        // Someone who selects a reference mark wants to hear it.
        (("and the next", 8), (" A note.", 8), "next\n\n[1] A note.", ["next", "[1]", " A note."]),
        (("[1]", 1), (" A note.", 8), "1] A note.", ["1]", " A note."]),
        // From an editor and through a text field
        (("Dear ", 0), ("After it", 5), "Dear Anna,\n\nFresh pears\n\nAfter", ["Dear ", "Anna,", "Fresh pears", "After"]),
        (("Fresh pears", 6), ("Fresh pears", 11), "pears", ["pears"]),
        // Select All starts inside a button at the top of a page.
        (("Save", 0), (save, 13), "Save now. \u{FFFC} Save it all,", [" now. ", " Save it all,"])
    ]
    // Nobody has tried this with the real Firefox. A selection of an item has the bullet too, and one in an editor has no elements.
    let others = ["1", "Two eggs", "Dear ", "Fresh pears"], firefox = [
        (from: ("Fresh ", 0), to: ("Press ", 0), text: "• Fresh bread\n\n• Two eggs", sources: ["Fresh ", "bread", "Two eggs"]),
        (("Dear ", 0), ("After it", 5), "Dear Anna,Fresh pearsAfter", ["After"]),
        (("\n", 0), ("[1]", 0), "\nand the next", ["and the next"])
    ]
    for (isBackwards, isFirefox) in [(false, false), (true, false), (false, true)] {
        (page.isBackwards, page.isSafari, page.isFirefox) = (isBackwards, isFirefox, isFirefox)
        for (from, to, text, sources) in isFirefox ? cases.filter { !others.contains($0.from.0) } + firefox : cases {
            guard case .found(let passage) = try await read(from, to) else { Issue.record("Nothing selected in “\(text)”"); continue }
            #expect(passage.text == text && passage.isSelection)
            #expect(page.isRead(as: passage.text))
            #expect(passage.sources.map(\.text) == sources)
            for source in passage.sources {
                #expect((passage.text as NSString).substring(with: NSRange(source.spoken)) == source.text)
                #expect(try await Task.detached { try source.element.string(in: source.range) }.value == source.text)
            }
        }
    }
    // Any other selection, also from or to the middle of a word
    (page.isBackwards, page.isSafari, page.isFirefox) = (false, false, false)
    for from in page.runs.indices.dropLast() {
        for to in from..<min(from + 9, page.runs.count - 1) {
            for (start, end) in [(0, page.runs[to].value.utf16.count), (page.runs[from].value.utf16.count / 2, min(1, page.runs[to].value.utf16.count))] {
                (page.start, page.end) = (.init(run: from, index: start), .init(run: to, index: end))
                if page.text.allSatisfy(\.isWhitespace) { continue }
                guard case .found(let passage) = try await page.reading().value else { Issue.record("Nothing selected in “\(page.text)”"); continue }
                #expect(page.isRead(as: passage.text), "“\(page.text)” is read as “\(passage.text)”")
            }
        }
    }
    // Nothing is asked after the end, even if a space is left.
    _ = try await read((parrot, 4), ("sunrise", 3))
    #expect(!SelectedText.requests.contains(".") && !SelectedText.requests.contains("Fresh "))
    let end = try #require(page.runs.firstIndex { $0.value == "pie" }) + 2
    page.runs.insert(.init(view: page, value: "end", text: "", block: 6), at: end)
    _ = try await read(("Eat ", 0), ("end", 0))
    #expect(page.text == "Eat apple pie " && !SelectedText.requests.contains("Go to "))
    page.runs.remove(at: end)
    // Protected text keeps its place in the selection, but parry doesn't ask for it or for anything after it.
    guard case .found(let around) = try await read(("docs", 0), ("The end.", 8)) else { Issue.record("Missing selection"); return }
    #expect(around.text == "docs here (external)SecretThe end." && around.sources.map(\.text) == ["docs", "here", " (external)"])
    #expect(!SelectedText.requests.contains("Secret") && !page.asked.contains { $0.contains("Secret") })
    _ = try await read(("Sent", 0), ("to", 2))
    #expect(!page.asked.contains { $0.contains("PIN") })
    // The next text comes after a password that isn't selected.
    guard case .found(let unlock) = try await read(("Unlock ", 0), ("Open", 4)) else { Issue.record("Missing selection"); return }
    #expect(unlock.text == "Unlock Open" && !page.asked.contains { $0.contains("Password") })
    // A code to pay with is private, even if the last part of the selection has no text of its own.
    guard case .found(let pay) = try await read(("Pay ", 0), ("Now", 3)) else { Issue.record("Missing selection"); return }
    #expect(pay.text == "Pay Now" && !SelectedText.requests.contains("123456") && !page.asked.contains { $0.contains("123456") })
    #expect(page.strays.isEmpty)
    // The page can name itself instead of an element.
    page.isFirst = true
    guard case .found(let green) = try await read((parrot, 4), (parrot, 9)) else { Issue.record("Missing selection"); return }
    #expect(green.text == "green" && green.sources.map(\.text) == ["green"])
    page.isFirst = false
    // Without an answer, the text is read as before.
    for (from, to) in [(("Secret", 0), ("The end.", 8)), (("docs", 0), ("Secret", 6)), (("Down here", 0), ("Down here", 4))] {
        guard case .found(let passage) = try await read(from, to) else { Issue.record("Missing selection"); return }
        #expect(passage.text == page.text.replacing("docshere", with: "docs here") && !SelectedText.requests.contains("Secret"))
        #expect(passage.sources.map(\.text) == (to.0 == "Secret" ? ["docs", "here", " (external)"] : [page.text]))
    }
    // No answer isn't an empty one. Without knowing about the button, "Agree" could be the paragraph after it.
    page.isLost = { page.asked.last == "Agree" }
    for (from, to) in [(("Begin ", 0), ("12", 0)), (("Begin ", 0), ("Agree", 5))] {
        guard case .found(let passage) = try await read(from, to) else { Issue.record("Missing selection"); return }
        #expect(passage.text == page.text && passage.sources.map(\.text) == ["Begin "])
    }
    // The page can change in the meantime.
    let now = try #require(page.runs.firstIndex { $0.value == " now. " }), old = page.runs[now]
    (page.start, page.end) = (.init(run: now - 1), .init(run: now, index: 4))
    let selected = page.text
    page.isLost = {
        page.runs[now] = .init(view: old.view, value: old.value, text: "now", block: old.block)
        return false
    }
    guard case .found(let changed) = try await page.reading().value else { Issue.record("Missing selection"); return }
    #expect(changed.text == selected)
    page.isLost = { false }
    page.runs[now] = old
    // Hovering reads a selection once, although its text has more breaks than Chrome's.
    var dwell = Dwell()
    guard case .found(let list) = try await read(("bread", 0), ("Two eggs", 8)) else { Issue.record("Missing selection"); return }
    #expect(dwell.remember(list) && !dwell.remember(list) && list.text != page.text)
    guard case .blocked = try await read(("bread", 0), ("Two eggs", 8), ignoring: dwell.selectionToSkip(for: .hover)) else {
        Issue.record("A duplicate must stop capture")
        return
    }
    // A slow page doesn't hold up the reading. The rest is read as Chrome joined it.
    SelectedText.delay = 0.25
    let start = ContinuousClock.now
    guard case .found(let slow) = try await read((parrot, 0), ("The end.", 8)) else { Issue.record("Missing selection"); return }
    #expect(.now - start < .milliseconds(1100))
    #expect(page.isRead(as: slow.text) && slow.text.hasSuffix("Press Save now. \u{FFFC} Save it all, all, all.docshere (external)SecretThe end."))
    #expect((1...3).contains(slow.sources.count))
    // The limit includes the search for the first and last element.
    (SelectedText.delay, page.delay) = (0, 0.3)
    let search = ContinuousClock.now
    guard case .found(let plain) = try await read((parrot, 0), ("The end.", 8)) else { Issue.record("Missing selection"); return }
    #expect(.now - search < .milliseconds(1500) && plain.text == page.text)
    // A request that starts before the limit is the last one.
    page.delay = 0.126
    let few = ContinuousClock.now
    guard case .found = try await read(("Press ", 0), (save, 13)) else { Issue.record("Missing selection"); return }
    #expect(.now - few < .milliseconds(1100))
    let stopped = page.reading()
    try await Task.sleep(for: .milliseconds(100))
    stopped.cancel()
    await #expect(throws: CancellationError.self) { try await stopped.value }
}

/// After a text field, Chrome starts a selection in the group around the field, or at the end of the text that the field has but doesn't list.
@Test @MainActor func captureFindsASelectionAfterAField() async throws {
    let window = hiddenWindow(), page = SelectedPage()
    defer { window.close() }
    show(page, "AXWebArea", in: window.contentView)
    let block = page.addBlock(id: 0, frame: window.frame)
    for (text, roles) in [("Name", []), ("Private", [kAXTextAreaRole]), ("After it", []), ("Then", ["AXLink"])] {
        page.add(text, selected: text, in: roles, of: (block, 0), frame: window.frame)
    }
    let field = try #require(page.runs[2].view.superview)
    field.setAccessibilityChildren([])
    page.runs.insert(.init(view: field, value: "", text: "", block: 0), at: 2)
    page.runs.insert(.init(view: block, value: " ", text: "", block: 0), at: 4)
    window.orderFrontRegardless()
    page.end = .init(run: 6, index: 4)
    for start in [SelectedPage.Place(run: 4), .init(run: 3, index: 7)] {
        page.start = start
        guard case .found(let passage) = try await page.reading().value else { Issue.record("Missing selection"); return }
        #expect(passage.text == page.text && passage.sources.map(\.text) == ["After it", "Then"], "\(start)")
        #expect(!page.asked.contains { $0.contains("Private") }, "\(start)")
    }
}

/// The system's answer about the focus
private final class Focus: NSView {
    var element: Any?
    @available(*, deprecated) override func accessibilityAttributeNames() -> [NSAccessibility.Attribute] { [.focusedUIElement] }
    @available(*, deprecated) override func accessibilityAttributeValue(_ attribute: NSAccessibility.Attribute) -> Any? { element }

    /// Reads the selection of the element.
    func read(isChrome: Bool = false) throws -> CaptureAccessibility.Attempt {
        let title = window?.title, windows = try #require(AXUIElementCreateApplication(getpid()).value(kAXWindowsAttribute) as? [AXUIElement])
        let target = try #require(windows.first { $0.value(kAXTitleAttribute) as? String == title })
        let system = try #require((target.value(kAXChildrenAttribute) as? [AXUIElement])?.last)
        return CaptureAccessibility.read(at: nil, detail: .words, trusted: true, system: system, isBrowser: { _ in isChrome })
    }
}

@Test @MainActor func captureAsksAPageForItsSelectionOnce() throws {
    let window = hiddenWindow(), page = SelectedPage(), focus = Focus()
    defer { window.close() }
    show(page, "AXWebArea", in: window.contentView)
    let block = page.addBlock(id: 0, frame: window.frame)
    page.add("Nothing selected", selected: "Nothing selected", in: [kAXTextAreaRole], of: (block, 0), frame: window.frame)
    show(focus, kAXGroupRole, in: window.contentView)
    window.orderFrontRegardless()
    for element in [page, page.runs[1].view.superview] {
        (focus.element, page.selections) = (element, 0)
        guard case .complete(.unavailable) = try focus.read() else { Issue.record("Found a selection"); continue }
        #expect(page.selections == 1)
    }
}

/// Pages have text that only a screen reader should find, in a box of one pixel. The frames are the ones of Chrome.
@Test @MainActor func captureSkipsTextThatAPageHides() async throws {
    final class Text: WebText {
        var place = CGRect.zero
        override func accessibilityFrame(for range: NSRange) -> NSRect { place }
    }
    let window = hiddenWindow(), page = NSView()
    defer { window.close() }
    show(page, "AXWebArea", in: window.contentView, frame: window.frame)
    func add(_ value: String, _ role: String = kAXGroupRole, box: CGRect, text: CGRect, cut: CGRect? = nil) {
        let group = NSView(), run = Text()
        show(group, role, in: page, frame: box)
        show(run, kAXStaticTextRole, in: group, frame: cut ?? text)
        run.setAccessibilityValue(value)
        run.place = text
    }
    let top = window.frame.maxY, edge = window.frame.minY // Nothing below it has a height.
    func rect(_ x: Int, _ y: Int, _ width: Int, _ height: Int = 17) -> CGRect { CGRect(x: 200 + x, y: Int(top) - y - height, width: width, height: height) }
    func below(_ x: Int, _ width: Int) -> CGRect { CGRect(x: CGFloat(200 + x), y: edge, width: CGFloat(width), height: 0) }
    add("Alpha starts here.", box: rect(10, 10, 300, 21), text: rect(10, 12, 118))
    add("Skip advertisement", box: rect(9, 34, 1, 1), text: rect(9, 35, 128), cut: rect(10, 35, 0, 0))
    add("Zoomed label", "AXHeading", box: rect(8, 33, 2, 3), text: rect(8, 35, 182, 35), cut: rect(10, 35, 0, 1))
    add("תווית", box: rect(310, 33, 1, 2), text: rect(227, 35, 85), cut: rect(311, 34, 0, 1))
    add("Beta goes on.", box: rect(10, 35, 300, 21), text: rect(10, 37, 90))
    add("Below the edge.", box: below(10, 300), text: rect(10, 1500, 99), cut: below(10, 99))
    add("Label below", box: below(9, 1), text: rect(9, 1530, 80), cut: below(10, 0))
    add("i", "AXLink", box: below(10, 3), text: rect(10, 1560, 4), cut: below(10, 3))
    add("Axis label", box: rect(10, 60, 1, 2), text: rect(10, 60, 60)) // It flows out of its box.
    add("Axis below", "AXLink", box: below(10, 1), text: rect(10, 1580, 70), cut: below(10, 70))
    add("Next slide", box: below(200, 0), text: rect(200, 1600, 121), cut: below(200, 0))
    add("Scrolled to the left", box: below(0, 1), text: rect(-300, 1600, 121), cut: below(0, 1))
    add("Scrolled to the right", box: below(200, 0), text: rect(380, 1600, 121), cut: below(200, 0))
    window.orderFrontRegardless()
    let title = window.title, height = NSScreen.screens[0].frame.height, point = CGPoint(x: 215, y: height - top + 20)
    try await Task.detached {
        let windows = try #require(AXUIElementCreateApplication(getpid()).value(kAXWindowsAttribute) as? [AXUIElement])
        var hit = try #require(windows.first { $0.value(kAXTitleAttribute) as? String == title })
        while hit.role != kAXStaticTextRole { hit = try #require((hit.value(kAXChildrenAttribute) as? [AXUIElement])?.first) }
        guard case .complete(.found(let passage)) = try CaptureAccessibility.pointed(at: point, hit: hit, detail: .lines)
        else { Issue.record("Missing text"); return }
        #expect(passage.sources.map(\.text) == ["Alpha starts here.", "Beta goes on.", "Below the edge.", "i", "Axis label", "Axis below", "Next slide",
                                                 "Scrolled to the left", "Scrolled to the right"])
        #expect(passage.text.hasPrefix("Alpha starts here.\n\nBeta goes on.\n\nBelow the edge.\n\ni"))
    }.value
}

/// Chrome's page can have the text of a selection without its place. Safari's editors can be a letter off.
@Test @MainActor func captureAsksAnEditorInChromeIfThePageHasNoPlace() throws {
    let window = hiddenWindow(), page = SelectedPage(), focus = Focus(), editor = NSTextView()
    defer { window.close() }
    show(page, "AXWebArea", in: window.contentView)
    page.add("Best wishes", selected: "Best wishes", in: [], of: (page.addBlock(id: 0, frame: window.frame), 0), frame: window.frame)
    show(editor, kAXTextAreaRole, in: page)
    show(focus, kAXGroupRole, in: window.contentView)
    window.orderFrontRegardless()
    (page.start, page.end, page.isLost, page.extra) = (.init(run: 1), .init(run: 1, index: 11), { true }, 1)
    (editor.string, focus.element) = ("Dear Anna, Best wishes", editor)
    for (selected, isChrome, location) in [("Best wishes", true, 11), ("Best wishes", false, nil), ("Dear Anna", true, nil)] {
        editor.setSelectedRange((editor.string as NSString).range(of: selected))
        guard case .complete(.found(let passage)) = try focus.read(isChrome: isChrome) else { Issue.record("Missing selection"); continue }
        #expect(passage.text == "Best wishes" && passage.sources.first?.location == location)
    }
}

/// Safari selects a sign instead of a text field, here at the start. Then the caret moves while parry reads.
@Test @MainActor func captureOnlyAsksForWhatSafariSelected() async throws {
    let window = hiddenWindow(), page = SelectedPage()
    defer { window.close() }
    show(page, "AXWebArea", in: window.contentView)
    let block = page.addBlock(id: 0, frame: window.frame)
    page.add("123456", selected: "\u{FFFC}", in: ["field"], of: (block, 0), frame: window.frame)
    for text in ["Read this", "Private"] { page.add(text, selected: text, in: [], of: (block, 0), frame: window.frame) }
    window.orderFrontRegardless()
    (page.isSafari, page.start, page.end) = (true, .init(run: 1), .init(run: 2, index: 9))
    page.next = (.init(run: 3), .init(run: 3, index: 7))
    guard case .found(let passage) = try await page.reading().value else { Issue.record("Missing selection"); return }
    #expect(passage.text == "\u{FFFC}Read this" && passage.sources.map(\.text) == ["Read this"])
    #expect(SelectedText.requests == ["Read this"] && !page.asked.contains { $0.contains("Private") })
}

/// After a field, Safari's marker is one letter inside the field, but none of its text is selected. Any answer can get lost,
/// and the page can change before the next one.
@Test @MainActor func captureNeverAsksForTheFieldNextToASelection() async throws {
    let window = hiddenWindow(), page = SelectedPage()
    defer { (window.close(), Part.isLost = { false }) }
    show(page, "AXWebArea", in: window.contentView)
    let block = page.addBlock(id: 0, frame: window.frame)
    for (value, text, role) in [("Private", "Private", [kAXTextFieldRole]), ("After", "After", []), ("", "\u{FFFC}", []), ("Then", "Then", []),
                                ("S", "\u{FFFC}", [kAXTextAreaRole]), ("Last", "Last", [])] {
        page.add(value, selected: text, in: role, of: (block, 0), frame: window.frame)
    }
    window.orderFrontRegardless()
    page.isSafari = true
    // Up to the second field, where Safari shares the rest of the page too, without any field, then after the first one
    for (start, end, text) in [((2, 0), (5, 1), "After\u{FFFC}Then"), ((2, 0), (4, 4), "After\u{FFFC}Then"), ((1, 1), (2, 5), "After")] {
        (page.start, page.end, page.goesOn) = (.init(run: start.0, index: start.1), .init(run: end.0, index: end.1), end.0 == 5)
        let hasField = end.0 != 4
        var silent = 0
        for lost in (-1)... {
            var left = lost
            let isLost = {
                left -= 1
                let last = page.runs.removeLast()
                page.runs.append(.init(view: last.view, value: last.value, text: "Last \(left)", block: last.block))
                return left == -1
            }
            (page.isLost, Part.isLost, page.isBackwards) = (isLost, isLost, start.0 == 1 && lost % 2 == 0)
            let result = try? await page.reading().value
            // Next to a field, less or nothing is fine.
            if case .found(let passage) = result { #expect(passage.text == text || hasField && lost >= 0 && text.hasPrefix(passage.text), "\(lost)") }
            else { #expect(lost >= 0); silent += 1 }
            if lost < 0, case .found(let passage) = result { #expect(passage.sources.map(\.text).joined() == text.filter { $0 != "\u{FFFC}" }) }
            #expect(!(page.asked + SelectedText.requests).contains { $0.contains(#/rivate|S/#) }, "\(lost)")
            if left >= 0 { break }
        }
        // Without a field, only the text itself is missed, even if Safari never says what's around it.
        #expect(hasField || silent == 1, "\(silent)")
        (page.isLost, Part.isLost) = ({ false }, { true })
        if !hasField { #expect(try await page.reading().value.map { if case .found(let passage) = $0 { passage.text } else { "" } } == text) }
    }
    // Firefox has text markers too, but may not name an element for one. It can still share the text.
    var requests = 0
    (page.start, page.isBackwards, page.isFirefox, Part.isLost) = (.init(run: 2), false, true, { false })
    page.isLost = { requests += 1; return requests > 1 }
    guard case .found(let firefox) = try await page.reading().value else { Issue.record("Missing selection"); return }
    #expect(firefox.text == "After")
}

/// The words after a lot of white space still have places when the time for finding them is over.
@Test @MainActor func captureSkipsTheSpaceInASelectionAtOnce() async throws {
    let window = hiddenWindow(), page = SelectedPage(), long = String(repeating: "wörd ", count: 12_000)
    defer { window.close() }
    show(page, "AXWebArea", in: window.contentView)
    let block = page.addBlock(id: 0, frame: window.frame)
    for text in [String(repeating: " ", count: 100_000), long, "The end"] { page.add(text, selected: text, in: [], of: (block, 0), frame: window.frame) }
    window.orderFrontRegardless()
    (page.start, page.end) = (.init(run: 1), .init(run: 3, index: 7))
    guard case .found(let passage) = try await page.reading().value else { Issue.record("Missing selection"); return }
    #expect(passage.sources.map(\.text) == [long, "The end"])
}

/// Safari only shares a selection as text markers. The old kind of web view has the same tree, but in this process.
@available(*, deprecated) @Test @MainActor func captureFindsTheElementsOfASafariSelection() async throws {
    let window = hiddenWindow(), focus = Focus()
    let web = try #require(WebView(frame: CGRect(x: 0, y: 0, width: 420, height: 600), frameName: nil, groupName: nil))
    defer { window.close() }
    window.contentView?.addSubview(web)
    show(focus, kAXGroupRole, in: window.contentView)
    window.orderFrontRegardless()
    web.mainFrame.loadHTMLString("""
        <style>.arrow li::marker { content: "→" }</style>
        <p id=a>The green parrot flew over the <a href="#x">quiet harbor</a> before <b>sunrise</b>.</p><ul><li id=b>Fresh bread<li id=c>Two eggs</ul>
        <div id=mail contenteditable><p>Dear Anna,</p><p id=d>Best wishes</p></div><textarea id=note>One row\n\nAnother row</textarea>
        <p id=hidden>one <span aria-hidden=true>one </span>one two</p><p id=hebrew dir=rtl>שלום עולם Latin words here ועוד</p>
        <ul id=list><li>First <b>bold</b> item that is so long that it goes on in a second row<li><a href="#x">Linked</a><li>Last</ul>
        <ol id=ten start=10><li>Tenth<li>I</ol><ol id=kanji style="list-style: cjk-ideographic"><li>Whole</ol><ul id=arrow class=arrow><li>Pointed</ul>
        <p id=wrap style="width: 150px">Some green parrots flew <a href="#x">over the quiet harbor</a> before it <b>dawned</b></p>
        <p id=fields>Name <input size=4 value=and> and <textarea cols=4>or</textarea> or so</p>
        <div id=blocks>Code <div><input value=done></div><div>done</div><textarea style="display: block">here</textarea><div>here too</div></div>
        <table><tr>\n<td id=cell>Rome</td>\n<td><p>Sunny</p></td></tr>\n<tr>\n<td><p>Oslo</p></td>\n<td id=last>Snowy</table><div id=top></div>
        <script>
        const texts = id => { const all = [], walker = document.createTreeWalker(id ? document.getElementById(id) : document.body, 4)
            while (walker.nextNode()) all.push(walker.currentNode)
            return all }
        const select = (a, i, b, j) => getSelection().setBaseAndExtent(texts(a)[0], i, texts(b)[0], j)
        const all = (a, b = a) => { const end = texts(b).pop(); getSelection().setBaseAndExtent(texts(a)[0], 0, end, end.data.length)
            document.getElementById(a).scrollIntoView() }
        // The place of each selected word
        const words = () => { const range = getSelection().getRangeAt(0), all = []
            for (const text of texts()) if (range.intersectsNode(text) && text.parentNode.nodeName != "TEXTAREA")
                for (const match of text.data.matchAll(/[\\p{L}\\p{N}]+/gu)) { const word = document.createRange()
                    word.setStart(text, match.index); word.setEnd(text, match.index + match[0].length)
                    const box = word.getBoundingClientRect(); all.push([match[0], box.x, box.y, box.width, box.height].join()) }
            return all.join(";") }
        </script>
        """, baseURL: nil)
    for _ in 0..<500 where web.isLoading { try await Task.sleep(for: .milliseconds(10)) }
    func find(_ id: String, in object: Any?) -> NSObject? {
        guard let object = object as? NSObject else { return nil }
        func value(_ name: String) -> Any? { object.accessibilityAttributeValue(.init(rawValue: name)) }
        if value("AXDOMIdentifier") as? String == id || value(kAXRoleAttribute) as? String == id { return object }
        return (value(kAXChildrenAttribute) as? [Any])?.lazy.compactMap { find(id, in: $0) }.first
    }
    func read(_ script: String, focus name: String = "AXWebArea") throws -> Passage {
        focus.element = find(name, in: web.mainFrame.frameView.documentView)
        web.stringByEvaluatingJavaScript(from: (name == "AXWebArea" ? "" : "document.getElementById('\(name)').focus();") + script)
        guard case .complete(.found(let passage)) = try focus.read() else { throw CaptureAccessibility.UnavailableElement() }
        for source in passage.sources {
            #expect((passage.text as NSString).substring(with: NSRange(source.spoken)) == source.text)
        }
        return passage
    }
    let cases: [(focus: String, script: String, text: String, sources: [String])] = [
        ("AXWebArea", "select('a', 4, 'a', 9)", "green", ["green"]),
        ("AXWebArea", "select('c', 3, 'a', 10)", "", ["parrot flew over the ", "quiet harbor", " before sunrise.", "• Fresh bread", "• Two"]),
        // Safari's own answer for the editor is a letter off.
        ("mail", "select('d', 0, 'd', 11)", "Best wishes", ["Best wishes"]),
        ("mail", "select('mail', 5, 'd', 4)", "", ["Anna,", "Best"]),
        ("note", "document.getElementById('note').setSelectionRange(4, 16)", "row\n\nAnother", ["row\n\nAnother"]),
        ("AXWebArea", "all('fields')", "Name \u{FFFC} and \u{FFFC} or so", ["Name ", " and ", " or so"]),
        // An item can be shorter than its number.
        ("AXWebArea", "all('ten')", "10. Tenth\n\n\n11. I", ["10. Tenth", "11. I"]),
        ("AXWebArea", "all('cell', 'last')", "", ["Rome", "Sunny", "Oslo", "Snowy"])
    ]
    for (name, script, text, sources) in cases {
        let passage = try read(script, focus: name)
        #expect(passage.sources.map(\.text) == sources)
        if !text.isEmpty { #expect(passage.text == text) }
    }
    // What starts the selection isn't always on the page.
    for (first, sources) in [("<br>", []), ("<br><br><br>", []), ("<img alt=''>", []), ("<table><tr><td>A<td>First</table>", ["A", "First"]), ("<table role=presentation><tr><td>Cell</table>", ["Cell"]),
                             ("<div style='height: 9px'></div><br>", []), ("<br><img alt=Photo>", []), ("<br><button>Save</button>", []), ("<br><input value=private>", []), ("<br><textarea>private</textarea>", []),
                             ("<table><tr><td><input value=private><td>Cell</table>", ["Cell"]), ("<br><div contenteditable><p>One</p><p>Two</p></div>", ["One", "Two"]), ("<br><ul><li>Item</ul>", ["• Item"])] {
        let passage = try read("document.getElementById('top').innerHTML = `\(first)<p>First</p><p>Last</p>`; getSelection().selectAllChildren(document.getElementById('top'))")
        #expect(passage.sources.map(\.text) == sources + ["First", "Last"], "\(first)")
        #expect(!passage.text.contains("private"))
    }
    // Each marker is on the right word, or absent: a hidden word, words of the other direction, and what the page puts before an item
    let top = NSScreen.screens[0].frame.height - window.frame.maxY
    for (id, absent) in [("a", []), ("hidden", ["one"]), ("hebrew", ["Latin", "here"]), ("list", []), ("ten", ["10", "11"]), ("kanji", ["一"]),
                         ("arrow", []), ("wrap", []), ("fields", []), ("blocks", [])] {
        let passage = try read("all('\(id)')"), shown = web.stringByEvaluatingJavaScript(from: "words()") ?? ""
        var places = shown.split(separator: ";").map { $0.split(separator: ",") }, missing = [String](), shifts = [Int: Int]()
        (passage.text as NSString).enumerateSubstrings(in: NSRange(location: 0, length: passage.text.utf16.count), options: .byWords) { word, range, _, _ in
            guard let word else { return }
            let place = places.first?.first.map(String.init) == word ? places.removeFirst().dropFirst().compactMap { Double($0) } : []
            let source = passage.sources.first { $0.spoken.contains(range.location) }
            guard let source, let (box, shift) = try? source.place(of: source.own(source.part(range.lowerBound..<range.upperBound)),
                                                                   in: source.element.value(kAXValueAttribute) as? NSString,
                                                                   shift: shifts[source.start] ?? 0) else { return missing.append(word) }
            shifts[source.start] = shift
            guard place.count == 4 else { Issue.record("“\(word)” isn't on the page"); return }
            let center = CGPoint(x: window.frame.minX + place[0] + place[2] / 2, y: top + place[1] + place[3] / 2)
            // The last letter before a wrap can be missing.
            #expect(box.contains(center) && (-12..<4).contains(box.width - place[2]), "\(word) in \(id)")
        }
        #expect(places.isEmpty)
        #expect(missing == absent, "\(id)")
    }
    // Next to a field, Safari's marker is inside the field, but no text of the field is selected. An editor's text can be.
    func ink(_ text: String?) -> String { text?.filter { !$0.isWhitespace && $0 != "\u{FFFC}" } ?? "" }
    let after = "div, div.childNodes.length - 1"
    let pages = [
        "<input value=private>", "<input value=p>", "<input placeholder=private>", "<input type=search value=private>", "<input type=number value=1234>",
        "<textarea>private</textarea>", "<textarea>private\n\nnote\n</textarea>", "<input><input value=private>", "<span contenteditable>note</span>"
    ].map { ("<p>First</p><div id=div>before \($0) after</div><p>Last</p>", [(after, "...at('Last')"), ("...at('First')", after), (after, "div, div.childNodes.length"), ("div, 1", after)]) } + [
        ("<div contenteditable><p contenteditable>alpha beta</p><p contenteditable>gamma delta</p></div>", [("...at('beta')", "...at('delta')")]),
        ("<div role=textbox aria-multiline=true aria-readonly=true><div>alpha beta</div><div>gamma</div></div><p>Last</p>", [("...at('beta')", "...at('Last')")]),
        ("<p>First</p><p><span contenteditable>alpha beta</span> gamma delta</p><p>Last</p>", [("...at('delta')", "...at('Last')"), ("...at('First')", "...at('delta')")]),
        ("<ul><li id=div><button>Save</button> alpha beta<input value=private> </li><li></li></ul>", [("...at('beta')", "div, 3")]),
        ("<p>First</p><div id=div><img alt=Bird width=9 height=9> before <input type=search value=private> after</div><p>Last <input></p>", [("...at('First')", "div, 3")]),
        ("<p>First</p><div contenteditable>note</div><div id=div><input type=search value=private> after</div>", [("...at('First')", "div, 1")]),
        ("<p>First</p><div id=div><img alt=Bird width=9 height=9> before<iframe></iframe><input type=search value=private> after</div>", [("...at('First')", "div, 4")])
    ]
    for (html, selections) in pages {
        web.mainFrame.loadHTMLString(html + """
            <script>const at = word => { const all = document.createTreeWalker(document.body, 4)
                while (all.nextNode()) if (all.currentNode.data.includes(word)) return [all.currentNode, all.currentNode.data.indexOf(word) + 1] }</script>
            """, baseURL: nil)
        for _ in 0..<500 where web.isLoading { try await Task.sleep(for: .milliseconds(10)) }
        for (from, to) in selections {
            for ends in ["\(from), \(to)", "\(to), \(from)"] {
                let passage = try? read("getSelection().setBaseAndExtent(\(ends))")
                let selected = ink(web.stringByEvaluatingJavaScript(from: "getSelection().toString()"))
                #expect(web.stringByEvaluatingJavaScript(from: "getSelection().rangeCount") == "1" && ink(passage?.text) == selected, "\(html), \(ends)")
                #expect(ink(passage?.sources.map(\.text).joined()) == selected, "\(html), \(ends)")
            }
        }
    }
}

/// Chrome's own words and spaces stay the same whatever a page looks like. parry only adds breaks between
/// paragraphs and the spaces that a wrap hides.
@Test @MainActor func captureOnlyPartsTheParagraphsOfAnySelection() async throws {
    struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 33)
        }
        mutating func pick<T>(_ from: [T]) -> T { from.randomElement(using: &self)! }
    }
    var dice = Dice(state: 7), losses = Dice(state: 11), breaks = 0, spaces = 0
    let words = ["a", "an", "apple", "New", "New York", "1", "100", "Agree", "(", ".", "s", "- x", "喜欢", "喜", "one two one"]
    let group = kAXGroupRole, link = "AXLink", button = kAXButtonRole, styles = ["AXCodeStyleGroup", "AXStrongStyleGroup"]
    let window = hiddenWindow(), left = window.frame.minX
    let pages = (0..<12).map { _ in
        let page = SelectedPage()
        show(page, "AXWebArea", in: window.contentView)
        var frame = CGRect(x: left, y: window.frame.maxY, width: 0, height: 20), block: NSView?
        for id in 0..<8 {
            // The next row, a list in an item, or the next column
            let role = dice.pick([group, group, "AXHeading", kAXCellRole]), isNested = dice.pick([true, false, false, false])
            frame.origin = role == kAXCellRole ? CGPoint(x: frame.maxX + 30, y: frame.minY) : CGPoint(x: left, y: frame.minY - 40)
            block = page.addBlock(role, id: id, in: isNested ? block : nil, frame: frame)
            if dice.pick([true, false, false]) { page.add("• ", selected: "• ", in: [], of: (block!, id), frame: frame) }
            for _ in 0..<dice.pick([1, 2, 4, 6]) {
                // A plain group can be a style too, such as a mark.
                let roles = dice.pick([[], [], [], [link], [link, styles[0]], [styles[1]], [group], [button], dice.pick([[], ["protected"]])])
                let value = roles == ["protected"] ? "Secret" : dice.pick([" ", ""]) + dice.pick(words) + dice.pick([" ", "", ""])
                let isWrapped = dice.pick([true, false, false, false]), isImage = roles.isEmpty && dice.pick([true] + Array(repeating: false, count: 7))
                frame.origin = isWrapped ? CGPoint(x: left, y: frame.minY - 22) : CGPoint(x: frame.maxX + dice.pick([0, 0, 0, 3, 15, 30]), y: frame.minY)
                frame.size.width = CGFloat(value.count * 10)
                // A wrap can hide the space before it, and Chrome can hide a text for screen readers.
                let shown = isWrapped && dice.pick([true, false]) ? String(value.drop(while: \.isWhitespace)) : value
                page.add(isImage ? "" : value, selected: isImage ? "\u{FFFC}" : dice.pick([true] + Array(repeating: false, count: 7)) ? "" : shown,
                         in: roles, of: (block!, id), frame: frame)
            }
        }
        return page
    }
    window.orderFrontRegardless()
    defer { window.close() }
    for round in 0..<480 {
        let page = pages[round % pages.count], isFirefox = round >= 360, isLossy = !isFirefox && round % 3 == 0
        (page.isSafari, page.isFirefox) = (isFirefox, isFirefox)
        page.isLost = { isLossy && Int.random(in: 0..<30, using: &losses) == 0 }
        let ends = (0..<2).map { _ in
            let run = (isFirefox ? page.leaves : Array(page.runs.indices)).randomElement(using: &dice)!
            return SelectedPage.Place(run: run, index: Int.random(in: 0...page.runs[run].value.utf16.count, using: &dice))
        }.sorted { ($0.run, $0.index) < ($1.run, $1.index) }
        (page.start, page.end) = (ends[0], ends[1])
        let parts = page.parts
        if page.text.allSatisfy(\.isWhitespace) { continue }
        guard case .found(let passage) = try await page.reading().value else { Issue.record("Nothing selected in “\(page.text)”"); continue }
        #expect(page.isRead(as: passage.text), "\(page.text.debugDescription) is read as \(passage.text.debugDescription)")
        breaks += passage.text.components(separatedBy: "\n\n").count - 1
        // Each source is the selected part of its element, in the right place.
        let ids = await Task.detached { passage.sources.map { ($0.element.value(kAXIdentifierAttribute) as? String).flatMap { Int($0) } } }.value
        func ink(_ text: String) -> Int { text.count { !$0.isWhitespace } }
        for case (let source, let id?) in zip(passage.sources, ids) {
            #expect(source.text == parts[id] && (page.runs[id].value as NSString).substring(with: source.range) == source.text)
            #expect((passage.text as NSString).substring(with: NSRange(source.spoken)) == source.text)
            #expect(ink((passage.text as NSString).substring(to: source.start)) == ink(parts[..<id].joined()), "“\(source.text)” in “\(passage.text)”")
        }
        // In Firefox, the first one is the text of the selection.
        #expect(!SelectedText.requests.contains("Secret") && !page.asked.dropFirst(isFirefox ? 1 : 0).contains { $0.contains("Secret") } && page.strays.isEmpty)
        if isLossy || page.runs[ends[0].run...ends[1].run].contains(where: { $0.value == "Secret" }) { continue }
        // With every answer, nothing is left out but a button, a bullet and an image.
        let all = parts.indices.filter { i in
            ink(parts[i]) > 0 && page.runs[i].view.accessibilityRole() == .staticText && page.runs[i].view.superview?.accessibilityRole() != .button
        }
        #expect(ids.compactMap(\.self).filter { ink(parts[$0]) > 0 } == all, "“\(passage.text)”")
        // Neither is the space that a wrap hides.
        for (last, source) in zip(passage.sources, passage.sources.dropFirst()) where source.location > 0 && last.text.last?.isWhitespace == false {
            #expect(last.spoken.upperBound < source.start, "“\(source.text)” in “\(passage.text)”")
            spaces += 1
        }
    }
    #expect(breaks > 300 && spaces > 10)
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
    let stack = Pages(), window = try await hittableWindow(CGSize(width: 700, height: 600), stack, at: CGPoint(x: 180, y: top - 400))
    func add(_ view: NSView, _ role: String, to parent: NSView?, style: String? = nil) {
        view.frame = CGRect(x: 0, y: 0, width: 700, height: 600)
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
        ([(nil, "Ask ", 200), (link, "@parry", 240), (nil, " here", 300)], nil, "Ask @parry here"),
        ([(nil, "A well", 200), (bold, "-known bird", 260)], nil, "A well-known bird"),
        ([(nil, "Find x", 200), (bold, "-5 here", 260)], nil, "Find x-5 here"),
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
            return line.rect.union(pages[page].runs[0].text == "T" ? letter : .null).intersection(CGRect(x: 180, y: 100, width: 700, height: 600))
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
            let detail = preferences.captureDetail
            for (page, run, x, expected) in [(0, 3, 320, "parrot"), (2, 1, 235, "red and blue bird flew."),
                                              (8, 1, 215, "The end"), (marked + 1, 1, 275, "here"),
                                              (marked + 3, 1, 245, ", blue"), (marked + 5, 1, 295, "Next row."), (marked + 7, 1, 285, "are green."),
                                              (marked, 2, 291, "here"), (marked - 3, 1, 265, "@parry here"), (marked - 3, 1, 245, "@parry here"),
                                              (marked - 2, 1, 265, "well-known bird"), (marked - 1, 1, 265, "x-5 here")] {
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
            for detail in [CaptureDetail.words, .lines, Preferences().captureDetail] {
                var dwell = Dwell(), readings = 0
                for (x, y) in stride(from: start, to: end, by: start < end ? 10 : -10).map({ ($0, 190) }) + [(start, 260), (start, 190)] {
                    let point = CGPoint(x: x, y: y)
                    guard dwell.moved(to: point), y == 190, let run = pages[page].runs.lastIndex(where: { $0.x <= x && !$0.text.hasPrefix("/") }),
                          let line = try read(run, of: page, at: point, detail) else { continue }
                    let passage = detail.startAtWord ? line.startingAtPointedWord() : line
                    #expect(passage.lines.first?.rect == line.lines.first?.rect)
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
