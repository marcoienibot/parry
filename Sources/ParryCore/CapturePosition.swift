import AppKit
import ApplicationServices

/// Part of a passage and the element that shows it.
package struct TextSource: Equatable, @unchecked Sendable {
    let element: AXUIElement
    let text: String
    /// In the element's own text.
    var location: Int
    /// In the passage. Negative for the part of the first line before the reading starts.
    var start: Int
    /// Where the text came from, for an app that doesn't share parts of it.
    var attribute = kAXValueAttribute
    /// How many letters of the element's own text follow the ones that the page shows, if only text markers know where they are.
    var rest: Int?
    /// How many more letters the element's markers had than its own text. Hidden text adds some, and a bullet can be missing.
    var extra = 0
    /// PDFKit can keep reporting the old page's positions after a page turn.
    var pdfPage: AXUIElement?

    var range: NSRange { NSRange(location: location, length: text.utf16.count) }
    var spoken: Range<Int> { start..<start + text.utf16.count }

    func own(_ part: NSRange) -> NSRange { NSRange(location: location + part.location, length: part.length) }

    /// The part of a range in the passage that this text covers.
    func part(_ range: Range<Int>) -> NSRange {
        let part = range.clamped(to: spoken)
        return NSRange(location: part.lowerBound - start, length: part.count)
    }

    /// Which element knows the places of Safari's text, where the text starts in it, and the length and the end of the text.
    /// Before macOS 27.3, an element's own ranges end at its first bold word, but the ones of its parent don't.
    func host() throws -> (element: AXUIElement, start: Int, length: Int, end: AXTextMarker)? {
        guard let own = element.markers("AXTextMarkerRangeForUIElement", element) else { return nil }
        let start = AXTextMarkerRangeCopyStartMarker(own), end = AXTextMarkerRangeCopyEndMarker(own)
        guard let length = element.length(from: start, to: end) else { return nil }
        // The last letter before a wrap has no width of its own either.
        if let letter = try element.checkedBounds(for: NSRange(location: max(0, length - 2), length: 1)), letter.width <= 2,
           let parent = try element.element(kAXParentAttribute), let all = element.markers("AXTextMarkerRangeForUIElement", parent),
           let before = element.length(from: AXTextMarkerRangeCopyStartMarker(all), to: start) { return (parent, before, length, end) }
        return (element, 0, length, end)
    }

    /// Safari's ranges can leave out a bullet or count hidden text, and be `shift` letters off. But the page knows how many
    /// letters follow a point, so check the box, and correct the range.
    func place(of range: NSRange, in text: NSString?, shift: Int = 0) throws -> (rect: CGRect, shift: Int)? {
        // The text can have grown, but hidden text that joined it would move the range.
        guard let rest, let text, let host = try host(), host.length - text.length == extra else { return nil }
        let end = text.length - rest
        func letters(after point: CGPoint) -> Int? {
            var point = point
            return AXValueCreate(.cgPoint, &point).flatMap { element.marker("AXTextMarkerForPosition", $0) }.flatMap { element.length(from: $0, to: host.end) }
        }
        // An item can be shorter than its number. What follows it is another text.
        let most = host.length - NSMaxRange(range)
        var shift = min(shift, most)
        for _ in 0..<3 where range.location + shift >= 0 {
            guard let rect = try host.element.checkedBounds(for: NSRange(location: host.start + range.location + shift, length: range.length)) else { return nil }
            // In Hebrew text, the ends of a Latin word can be right while the box has other words.
            let rests = [rect.minX + 1, rect.midX, rect.maxX - 1].compactMap { letters(after: CGPoint(x: $0, y: rect.midY)) }
            guard rests.count == 3, let first = rests.max(), let last = rests.min() else { return nil }
            let miss = first - (end - range.location)
            // Before a wrap, the last letter can be missing, or the space after it can count.
            if miss == 0, abs(first - last - range.length) <= 1 { return (rect, shift) }
            shift = min(shift + miss, most)
        }
        return nil
    }
}

extension AXUIElement {
    /// Whether it's in the window that someone uses now.
    package var isInFront: Bool {
        guard let window = try? element(kAXWindowAttribute), window.value(kAXMainAttribute) as? Bool == true else { return false }
        return window.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier
    }
}

/// Asks the elements where the words of one reading are on the screen now. A slow app only holds up its own reading.
package actor PositionFinder {
    private let passage: Passage
    private var next = ContinuousClock.now
    /// When the finder started to fill `open`, `rows` and `late`. It forgets them within a second.
    private var checked = ContinuousClock.now
    /// Elements without any protected content around them.
    private var open = Set<AXUIElement>()
    /// The last line of each source. Web text has no lines of its own, and finding them takes many requests.
    private var rows = [Int: TextBox]()
    /// Whether the letters of each source have the place of the next one.
    private var late = [Int: Bool]()
    /// How far the ranges of each source were off last time.
    private var shifts = [Int: Int]()
    /// The last verified position of each source after an edit. Deleting its beginning can move it before zero.
    private var locations = [Int: Int]()
    /// The whole text of an element that doesn't share parts of it, for one lookup.
    private var values = [AXUIElement: NSString]()
    /// The frame of the window at the last point that was checked.
    private var window = CGRect.null
    /// The last spoken word that could be seen, and what had the focus then. Nil once parry scrolled or someone did something.
    private var seen: (range: NSRange, wholeLine: Bool, rect: CGRect, focus: [AnyHashable?])?
    private let keyAge: @Sendable () -> Double, isInFront: @Sendable (AXUIElement) -> Bool, center: @Sendable (AXUIElement) -> Void

    package init(_ passage: Passage,
                 keyAge: @escaping @Sendable () -> Double = { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) },
                 isInFront: @escaping @Sendable (AXUIElement) -> Bool = { $0.isInFront },
                 center: @escaping @Sendable (AXUIElement) -> Void = { AXUIElementPerformAction($0, "AXScrollToVisible" as CFString) }) {
        (self.passage, self.keyAge, self.isInFront, self.center) = (passage, keyAge, isInFront, center)
    }

    /// The last check, because the requests before it take time. A key can type or scroll.
    static func mayScroll(until end: ContinuousClock.Instant, keyAge: Double) -> Bool { !Task.isCancelled && .now < end && keyAge > 1 }

    /// The box of a spoken word or its line, or nil if it can't be seen. Forget what may have changed since `moved`.
    /// If the reading just went past the end of the window, scroll to the word that `following` allows, the one that's spoken now.
    package func position(of range: NSRange, wholeLine: Bool, moved: ContinuousClock.Instant,
                          following: @MainActor () -> NSRange? = { nil }) async -> CGRect? {
        // Someone clicked or scrolled.
        if moved > checked { seen = nil }
        if let rect = await look(for: range, wholeLine: wholeLine, moved: moved) {
            // The voice can already be at a word that nobody can see.
            if await following() == range,
               let focus = try? CaptureAccessibility.$deadline.withValue(checked + .seconds(1), operation: focus),
               await following() == range { seen = (range, wholeLine, rect, focus) }
            return rect
        }
        guard let last = seen else { return nil }
        let rect = await look(for: last.range, wholeLine: last.wholeLine, moved: moved)
        guard let word = await following() else { return nil }
        // Leave the page alone once it moved, also with the keyboard.
        guard rect == last.rect else { seen = nil; return nil }
        // What `open` knows about protected content can't be older than a second.
        let end = checked + .seconds(1)
        guard let scroll = try? CaptureAccessibility.$deadline.withValue(end, operation: { try plan(for: word, after: last.focus) }),
              await following() == word, Self.mayScroll(until: end, keyAge: keyAge()) else { return nil }
        scroll()
        // Chrome needs a moment to move the page. An app can also do nothing, so `.now` forgets `seen`, to only ask once.
        try? await Task.sleep(for: .milliseconds(50))
        return await position(of: range, wholeLine: wholeLine, moved: .now, following: following)
    }

    /// The focused element and its selection. They change when someone types, selects or moves the cursor.
    private func focus() throws -> [AnyHashable?] {
        guard let pid = passage.sources.first?.element.pid,
              let element = try AXUIElementCreateApplication(pid).element(kAXFocusedUIElementAttribute) else { return [] }
        try check(element)
        return try [element] + [kAXSelectedTextRangeAttribute, "AXSelectedTextMarkerRange"].map { try element.checkedValue($0) as? AnyHashable }
    }

    private func look(for range: NSRange, wholeLine: Bool, moved: ContinuousClock.Instant) async -> CGRect? {
        // Chrome answers a hit test with an estimate, and looks up the real element for the next one.
        for delay in [Duration.zero, .milliseconds(50)] {
            // Leave a slow app most of its time.
            try? await Task.sleep(until: max(next, .now + delay), clock: .continuous)
            guard !Task.isCancelled else { return nil }
            let start = ContinuousClock.now
            defer { next = .now + (.now - start) * 2 }
            // A lookup needs some of that second for itself.
            if max(moved, start - .milliseconds(500)) > checked { (checked, open, rows, late) = (start, [], [:], [:]) }
            values = [:]
            do {
                let rect = try CaptureAccessibility.$deadline.withValue(checked + .seconds(1)) {
                    let rect = try box(of: range, wholeLine: wholeLine)
                    try CaptureAccessibility.checkTime()
                    return rect
                }
                if let rect { return rect }
            } catch { return nil } // No answer in time, or protected content.
        }
        return nil
    }

    /// How to ask the app for a word below its window, or nil to leave the page alone.
    private func plan(for range: NSRange, after focus: [AnyHashable?]) throws -> (() -> Void)? {
        guard let word = Range(range), let source = passage.sources.first(where: { $0.spoken.upperBound > word.lowerBound }) else { return nil }
        let element = source.element, own = source.own(source.part(word)), near = source.part(word.lowerBound - 8..<word.upperBound + 8)
        values = [:]
        try check(element)
        // An edit can have moved or replaced the word.
        guard try shows((source.text as NSString).rangeOfComposedCharacterSequences(for: near), of: source),
              isInFront(element), try self.focus() == focus else { seen = nil; return nil }
        // A text view can be in a pane that ends above its window.
        let parent = try element.element(kAXParentAttribute), role = parent?.role
        let pane = role == kAXScrollAreaRole ? parent?.frame?.intersection(window) ?? window : window
        guard let rect = try bounds(for: own, of: source), pane.minX...pane.maxX ~= rect.midX else { return nil }
        guard rect.midY > pane.maxY else {
            // If the page cuts the text off, it could only scroll inside of its box, and nobody could scroll that back.
            if element.frame?.contains(CGPoint(x: rect.midX, y: rect.midY)) != true { seen = nil }
            return nil
        }
        var isSettable = DarwinBoolean(false)
        AXUIElementIsAttributeSettable(element, kAXVisibleCharacterRangeAttribute as CFString, &isSettable)
        if isSettable.boolValue {
            // Keep the line above. A text view shows the start of a range that is longer than its window.
            let start = element.line(at: own.location).flatMap { element.line(at: max(0, $0.location - 1)) }?.location ?? own.location
            var rest = CFRange(location: start, length: min(4000, NSMaxRange(source.range) - start))
            return AXValueCreate(.cfRange, &rest).map { value in
                { AXUIElementSetAttributeValue(element, kAXVisibleCharacterRangeAttribute as CFString, value) }
            }
        }
        // A browser centers the whole text, so the word can end up outside if the text is taller than the window.
        let text = try value(of: element) ?? source.text as NSString, ink = CapturePage.visible(NSRange(location: 0, length: text.length), in: text)
        func letter(at index: Int) throws -> CGRect? { try bounds(for: text.rangeOfComposedCharacterSequence(at: index), of: source) }
        guard ink.length > 0, let first = try letter(at: ink.location), let last = try letter(at: NSMaxRange(ink) - 1),
              abs((first.minY + last.maxY) / 2 - rect.midY) < window.height / 3 else { return nil }
        // The paragraph can cut off its text. Asked for the text, Chrome would also scroll inside of the paragraph.
        let isAlone = try role != kAXScrollAreaRole && role != "AXWebArea" && parent?.checkedValue(kAXChildrenAttribute) as? [AXUIElement] == [element]
        return { [center] in center(isAlone ? parent ?? element : element) }
    }

    private func box(of range: NSRange, wholeLine: Bool) throws -> CGRect? {
        let text = passage.text as NSString
        guard range.location != NSNotFound, NSMaxRange(range) <= text.length else { return nil }
        // A voice can report “well-known” or “(hello”. Mark the part before the hyphen, which could wrap.
        var word: NSRange?
        text.enumerateSubstrings(in: range, options: [.byWords, .substringNotRequired]) { _, next, _, stop in
            if let before = word, next.location > NSMaxRange(before) { stop.pointee = true }
            else { word = word?.union(next) ?? next }
        }
        guard let spoken = Range(word ?? range),
              let index = passage.sources.firstIndex(where: { $0.spoken.upperBound > spoken.lowerBound }),
              var rect = try box(of: spoken, in: passage.sources[index]) else { return nil }
        // A voice can report the line breaks before a “…” with it.
        if wholeLine { return try line(from: max(spoken.lowerBound, passage.sources[index].start), in: index) ?? rect }
        // A spoken word may straddle an inline link or a style change.
        var previous = rect
        for source in passage.sources[(index + 1)...] {
            guard source.start < spoken.upperBound, let next = try box(of: spoken, in: source, isRest: true),
                  TextBox.areNeighbors(previous, next) else { break }
            rect = rect.union(next)
            previous = next
        }
        return rect
    }

    private func located(_ source: TextSource) -> TextSource {
        var source = source
        source.location = locations[source.start] ?? source.location
        return source
    }

    /// Only look for a new place after the usual check fails. The other copy of a deleted paragraph
    /// can be unique now, so the surrounding text must also have been unique before the edit.
    private func matching(_ word: Range<Int>, in original: TextSource) throws -> TextSource? {
        let text = original.text as NSString, element = original.element
        func around(_ count: Int) -> NSRange {
            text.rangeOfComposedCharacterSequences(for: original.part(word.lowerBound - count..<word.upperBound + count))
        }
        let part = original.part(word)
        var source = located(original)
        // At the edge of a moved selection, “bird” could now be part of “birdhouse”.
        func separate() throws -> Bool {
            guard source.location != original.location, part.location == 0 || NSMaxRange(part) == text.length else { return true }
            func joins(_ i: Int) throws -> Bool {
                guard i >= 0 else { return false }
                if let value = values[element] {
                    return i < value.length && UnicodeScalar(value.character(at: i)).map(CharacterSet.alphanumerics.contains) != false
                }
                let letter = try element.string(in: NSRange(location: i, length: 1), of: { nil })
                return letter?.rangeOfCharacter(from: .alphanumerics) != nil
            }
            return try (part.location > 0 || !joins(source.location - 1)) && (NSMaxRange(part) < text.length || !joins(NSMaxRange(source.range)))
        }
        let near = around(8)
        // A deletion can put the old range past the end, where some editors return an error.
        do {
            if source.own(near).location >= 0, try shows(near, of: source) { return try separate() ? source : nil }
        } catch is CaptureAccessibility.UnavailableElement {}
        guard source.rest == nil, source.attribute != kAXTitleAttribute else { return nil }
        let context = around(24), letters = text.substring(with: context)
        func unique(in value: NSString) -> NSRange? {
            let first = value.range(of: letters, options: .literal)
            return first.length > 0 && value.range(of: letters, options: [.literal, .backwards]) == first ? first : nil
        }
        guard context.length >= part.length + 8, unique(in: text) == context,
              !passage.sources.contains(where: { $0.start != source.start && $0.element == element && $0.text.contains(letters) }),
              let path = try CaptureAccessibility.unprotectedPath(from: element), !path.contains(where: { $0.role == "AXPage" }),
              let value = try value(of: element), let place = unique(in: value) else { return nil }
        source.location = place.location - context.location
        guard try shows(context, of: source), try separate() else { return nil }
        locations[source.start] = source.location == original.location ? nil : source.location
        (rows[source.start], late[source.start]) = (nil, nil)
        return source
    }

    private func box(of word: Range<Int>, in source: TextSource, isRest: Bool = false) throws -> CGRect? {
        // Leave out the line breaks before a “…”.
        let element = source.element, text = source.text as NSString, part = CapturePage.visible(source.part(word), in: text)
        guard part.length > 0 else { return nil }
        try check(element)
        guard let source = try matching(word, in: source) else { return nil }
        var exact = try bounds(for: source.own(part), of: source)
        // A long word or a few Japanese ones can wrap. A box around both rows covers other words, so mark the first one.
        // `place(of:)` only finds single rows. In vertical text, a word is taller than wide.
        let known = rows[source.start].flatMap { NSLocationInRange(part.location, $0.range) ? $0.rect : nil }
        if source.rest == nil, let whole = exact, whole.width > whole.height,
           let letter = try known ?? bounds(for: source.own(text.rangeOfComposedCharacterSequence(at: part.location)), of: source)
                ?? bounds(for: source.own(text.rangeOfComposedCharacterSequence(at: NSMaxRange(part) - 1)), of: source),
           whole.height > letter.height * 1.5 {
            guard let first = try row(at: part.location, in: source)?.range.intersection(part),
                  let rect = try bounds(for: source.own(first), of: source) else { return nil }
            exact = rect
        }
        guard exact != nil || source.rest == nil,
              let rect = try exact ?? row(at: part.location, in: source).flatMap({ try shows($0.range, of: source) ? $0.rect : nil }),
              try isVisible(element, at: CGPoint(x: rect.midX, y: rect.midY), isRest: isRest) else { return nil }
        return try exact ?? visible(rect, of: element)
    }

    /// Never ask an element for its text or position if it or a parent protects its content.
    private func check(_ element: AXUIElement) throws {
        guard try !element.isProtected, let path = try CaptureAccessibility.unprotectedPath(from: element, upTo: open)
        else { throw CaptureAccessibility.UnavailableElement() }
        open.formUnion(path)
    }

    /// Whether an element still has the same text in the same place.
    private func shows(_ part: NSRange, of source: TextSource) throws -> Bool {
        let element = source.element, own = source.own(part)
        if let page = source.pdfPage {
            guard let document = try page.element(kAXParentAttribute),
                  let visible = try document.checkedValue(kAXVisibleChildrenAttribute) as? [AXUIElement],
                  visible.contains(page) else { return false }
        }
        // PDFKit trims a line break at the end of a range.
        if source.pdfPage != nil || source.rest != nil, let value = try value(of: element) {
            return NSMaxRange(own) <= value.length && value.substring(with: own) == (source.text as NSString).substring(with: part)
        }
        if source.attribute != kAXTitleAttribute, let text = try element.string(in: own, of: { try value(of: element) }) {
            let shown = (source.text as NSString).substring(with: part)
            // At the start of a list item, Firefox adds the bullet, which the passage has too.
            return text == shown || own.location == 0 && text.hasSuffix(shown) && passage.text.contains(text)
        }
        if source.attribute == kAXValueAttribute, source.location != 0 { return false }
        // The same words can also be selected somewhere else.
        if source.attribute == kAXSelectedTextAttribute, try element.selectedRange() != source.range { return false }
        return try element.checkedValue(source.attribute) as? String == source.text
    }

    private func value(of element: AXUIElement) throws -> NSString? {
        if values[element] == nil { values[element] = try element.checkedValue(kAXValueAttribute) as? NSString }
        return values[element]
    }

    /// The place of a range in the element's own text.
    private func bounds(for range: NSRange, of source: TextSource) throws -> CGRect? {
        if source.rest != nil {
            let place = try source.place(of: range, in: value(of: source.element), shift: shifts[source.start] ?? 0)
            shifts[source.start] = place?.shift ?? shifts[source.start]
            return place?.rect
        }
        let shift = try range.location > 0 && isLate(source) ? 1 : 0
        return try source.element.checkedBounds(for: NSRange(location: range.location - shift, length: range.length))
    }

    /// A wrap can hide the space at the start of an element. Chrome leaves it out of the positions, so each letter has
    /// the place of the next one, and the last one has none.
    private func isLate(_ source: TextSource) throws -> Bool {
        if let known = late[source.start] { return known }
        let element = source.element, text = source.text as NSString
        // A selection can stop before the letters that would tell, but Chrome says what the element shows.
        if passage.isSelection, source.attribute == kAXValueAttribute, source.location > 0 || source.text.first?.isWhitespace == true,
           try (value(of: element) as String?)?.first?.isWhitespace == true {
            // Without an answer, the marker could be one letter off.
            guard let own = element.markers("AXTextMarkerRangeForUIElement", element),
                  let shown = element.value("AXStringForTextMarkerRange", own) as? String else { throw CaptureAccessibility.UnavailableElement() }
            let isHidden = shown.first?.isWhitespace != true
            late[source.start] = isHidden
            return isHidden
        }
        late[source.start] = false
        // Control characters such as a soft hyphen have no width.
        func last(without hidden: CharacterSet) -> NSRange {
            let letter = text.rangeOfCharacter(from: hidden.inverted, options: .backwards)
            return letter.length > 0 ? text.rangeOfComposedCharacterSequences(for: letter) : letter
        }
        let end = last(without: .controlCharacters), ink = last(without: .controlCharacters.union(.whitespacesAndNewlines))
        guard ink.length > 0, source.location > 0 || source.text.first?.isWhitespace == true,
              // Other apps count the letters and have a place for each.
              try element.checkedValue(kAXNumberOfCharactersAttribute) as? Int == 0,
              // The text can also have lost its end.
              try element.checkedBounds(for: source.own(end)) == nil, try shows(end, of: source),
              try element.string(in: NSRange(location: 0, length: 1), of: { try value(of: element) })?.first?.isWhitespace == true
        else { return false }
        // A wrap can also hide just the last space. Then the next text is on another row.
        if let place = try element.checkedBounds(for: source.own(ink)) {
            guard let next = passage.sources.first(where: { $0.start >= source.spoken.upperBound }), (try? check(next.element)) != nil,
                  let after = try? next.element.checkedBounds(for: next.own((next.text as NSString).rangeOfComposedCharacterSequence(at: 0))),
                  TextBox.gapOnSameLine(place, after) != nil else { return false }
        }
        late[source.start] = true
        return true
    }

    /// The part of a line that one element shows, without the spaces around it.
    private func row(at index: Int, in source: TextSource) throws -> TextBox? {
        let element = source.element, own = source.location + index
        // Text that wraps or zooms differently has another size.
        if let last = rows[source.start], NSLocationInRange(index, last.range),
           let rect = try bounds(for: source.own(last.range), of: source), rect.size == last.rect.size {
            return TextBox(range: last.range, rect: rect)
        }
        // `place(of:)` can only check a single row, so look for it without. A letter tells the shift.
        if source.rest != nil, shifts[source.start] == nil { _ = try bounds(for: NSRange(location: own, length: 1), of: source) }
        let shift = shifts[source.start] ?? 0
        let host = source.rest == nil ? nil : try source.host()
        func measure(_ range: NSRange) throws -> CGRect? {
            guard let host else { return try bounds(for: range, of: source) }
            return try range.location + shift < 0 ? nil
                : host.element.checkedBounds(for: NSRange(location: host.start + range.location + shift, length: range.length))
        }
        // Chrome answers with an empty line, or with a whole paragraph of a text field.
        func isRow(_ line: NSRange) throws -> Bool {
            guard line.length > 0 else { return false }
            if source.pdfPage != nil { return true } // A line on a rotated page can be vertical.
            guard let rect = try measure(line), let letter = try measure(NSRange(location: own, length: 1)) else { return true }
            return rect.height < letter.height * 1.5
        }
        let native = element.line(at: own + shift).map { NSRange(location: $0.location - shift, length: $0.length) }
        guard let line = try native.flatMap({ try isRow($0) ? $0 : nil })
                ?? CapturePage.row(at: own, from: max(0, -shift), of: value(of: element), bounds: { try? measure($0) }),
              let part = line.intersection(source.range) else { return nil }
        let ink = CapturePage.visible(NSRange(location: part.location - source.location, length: part.length), in: source.text as NSString)
        // A label on one line may only share its frame.
        guard ink.length > 0, let rect = try bounds(for: source.own(ink), of: source)
                ?? (line == source.range && line.location == 0 ? element.frame : nil) else { return nil }
        rows[source.start] = TextBox(range: ink, rect: rect)
        return rows[source.start]
    }

    /// The whole line, or nil if a part of it changed or can't be seen. A link or a style splits it into several elements.
    private func line(from index: Int, in position: Int) throws -> CGRect? {
        let sources = passage.sources, source = located(sources[position])
        guard let row = try row(at: index - source.start, in: source), try shows(row.range, of: source),
              var rect = try visible(row.rect, of: source.element) else { return nil }
        for step in [-1, 1] {
            var i = position + step, edge = source.start + (step < 0 ? row.range.location : NSMaxRange(row.range))
            while sources.indices.contains(i) {
                let next = sources[i], gap = step < 0 ? next.spoken.upperBound..<edge : edge..<next.start
                guard text(in: gap).allSatisfy({ $0.isWhitespace && !$0.isNewline }) else { break }
                // The run beside a moved word may still have its old position.
                guard source.location == sources[position].location else { return nil }
                try check(next.element)
                guard let piece = try self.row(at: step < 0 ? next.spoken.count - 1 : 0, in: next),
                      let space = TextBox.gapOnSameLine(piece.rect, rect), space <= rect.height,
                      piece.rect.intersects(window) else { break }
                guard try shows(piece.range, of: next), let part = try visible(piece.rect, of: next.element, beside: rect) else { return nil }
                rect = rect.union(part)
                edge = next.start + (step < 0 ? piece.range.location : NSMaxRange(piece.range))
                i += step
            }
        }
        return rect
    }

    private func text(in part: Range<Int>) -> String {
        let text = passage.text as NSString
        return text.substring(with: NSRange(part.clamped(to: 0..<text.length)))
    }

    /// The part of a line inside its window, or nil if another window or the next pane covers one of its ends.
    private func visible(_ line: CGRect, of element: AXUIElement, beside rest: CGRect? = nil) throws -> CGRect? {
        let rect = line.intersection(window), edge = min(2, rect.width / 4), frame = window
        let ends = [rect.minX + edge, rect.maxX - edge].map { CGPoint(x: $0, y: rect.midY) }
        // Don't ask the app about the end next to the rest of the line, unless a cut off title goes on under the rest.
        let near = rest.flatMap { rect.intersection($0).width <= 2 ? ends[rect.minX < $0.minX ? 1 : 0] : nil }
        return try ends.allSatisfy { try $0 == near ? app(at: $0) != nil && window == frame : isVisible(element, at: $0, isRest: true) }
            ? rect : nil
    }

    /// The app being read, if its window is on top.
    private func app(at point: CGPoint) -> pid_t? {
        guard let (owner, frame) = DispatchQueue.main.sync(execute: { TextCapture.windowOwner(at: point) }),
              open.contains(where: { $0.pid == owner }) else { return nil }
        window = frame
        return owner
    }

    /// Whether nothing else is on top: another tab, window, app or Space, or a bar over scrolled text.
    /// parry's own highlight lets clicks through, so it's never the answer.
    private func isVisible(_ element: AXUIElement, at point: CGPoint, isRest: Bool = false) throws -> Bool {
        // macOS could ask the user for access to another app, so only ask the one being read.
        guard let owner = app(at: point) else { return false }
        try CaptureAccessibility.checkTime()
        var found: AXUIElement?
        try CaptureAccessibility.check(AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(owner), Float(point.x),
                                                                        Float(point.y), &found))
        guard let found else { return false }
        if found == element { return true }
        // Chrome first answers with an estimate, often another part of the same line. Asking again for each end of a line and
        // the rest of a word takes too long. A sticky heading of the same reading really covers it, and so does the text after
        // a cut off title.
        let parts = passage.sources.filter { $0.element == element || $0.element == found }
        if parts.count == 2 {
            return isRest && !text(in: parts[0].spoken.upperBound..<parts[1].start).contains(where: \.isNewline)
                && element.frame?.contains(point) == true
        }
        let path = try CaptureAccessibility.ancestry(of: found)
        // A popover belongs to the text that it covers.
        if let index = path.firstIndex(of: element) { return !path[..<index].contains { $0.role == kAXPopoverRole } }
        // Some apps answer with a group around the text. Check that the text isn't scrolled out of it.
        let parents = try CaptureAccessibility.ancestry(of: element)
        guard let group = parents.firstIndex(of: found) else { return false }
        return parents[..<group].allSatisfy { $0.frame?.contains(point) == true }
    }
}
