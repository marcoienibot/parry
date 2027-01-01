import ApplicationServices
import Foundation

/// Browsers often expose a separate static-text element per paragraph or
/// inline run. Follow subsequent siblings in reading order, up to the nearest
/// document. Never search an entire window or read values from form controls
/// that aren't pointed at or selected.
enum CapturePage {
    private static let nodeLimit = 16_384
    private static let reach = 12
    private static let superscript = "AXSuperscriptStyleGroup"
    private static let documents: Set<String> = ["AXWebArea", "AXDocument", "AXPDFDocument"]
    private static let editable: Set<String> = [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole]
    private static let containers: Set<String> = [
        kAXGroupRole, "AXLink", "AXHeading", "AXParagraph", "AXSection", "AXArticle",
        kAXListRole, "AXListItem", kAXTableRole, kAXRowRole, kAXCellRole, kAXScrollAreaRole
    ]

    /// Infer spaces and paragraph breaks from the enclosing roles and gaps
    /// between runs. Touching runs can be parts of a single styled word.
    private struct Flow {
        var block: AXUIElement?
        var paragraph = false
        var linked = false
        /// Whether a selection that starts outside goes through a text field here
        var isField = false
        /// The nearest element that isn't a link or a style
        var group: AXUIElement?

        func inside(_ element: AXUIElement, role: String) -> Flow {
            switch role {
            case "AXHeading", "AXParagraph": Flow(block: element, paragraph: true, isField: isField, group: group)
            case "AXListItem", kAXCellRole: Flow(block: element, isField: isField, group: group)
            case "AXLink": Flow(block: block, paragraph: paragraph, linked: true, isField: isField, group: group)
            default: self
            }
        }

        func separator(after previous: Flow, from old: CGRect?, to next: CGRect?,
                       last: Character?, run: String, apart: Bool) -> String {
            guard previous.block == block else { return "\n\n" }
            let first = run.first, space = Flow.space(between: last, and: first)
            // A hyphen that belongs to the word before doesn't start a row or follow a gap.
            let dash = last?.isWhitespace != true && first.map("-‐‑".contains) == true
            if let old, let next, let gap = TextBox.gapOnSameLine(old, next) {
                if gap == 0 { return "" }
                // Tall paragraph frames in adjacent columns can overlap vertically.
                if gap > 24 { return "\n\n" }
                // Without a space, a clear gap parts cells or items. Inline styles can have some padding.
                if !paragraph, apart || !(linked && previous.linked), gap > max(10, min(old.height, next.height) * 0.6),
                   dash || space == " ", last.map("([{“‘«‹„（［｛「『【《〈".contains) != true { return "\n\n" }
            } else if !paragraph {
                // Next to a space, the text continues. Browsers drop the ones at the edges of a block,
                // unless they indent a row.
                let indented = run.hasPrefix("  ") || [last, first].contains("\u{A0}") || [last, first].contains("\u{3000}")
                let continues = last?.isNewline != true && space == ""
                // In a group, list item or table cell, a link can also wrap onto
                // the next row. A larger vertical gap starts a new paragraph.
                // Text that spans several rows can start in the last row of the text before.
                let below = old.flatMap { old in next.map { $0.minY > old.maxY - 6 } } ?? true
                guard !apart, !(below && (dash || indented)), continues || linked || previous.linked else { return "\n\n" }
                if let old, let next {
                    if max(old.minY - next.maxY, next.minY - old.maxY) > (continues ? 24 : 8) { return "\n\n" }
                } else if !continues { return "\n\n" }
            }
            return space
        }

        static func space(between last: Character?, and first: Character?) -> String {
            if last?.isWhitespace == true || first?.isWhitespace == true { return "" }
            if let first, ".,!?:;…)]}’”»›-‐‑。，！？：；、）］｝」』】》〉،؛؟।".contains(first) { return "" }
            return " "
        }
    }

    /// Chrome shares the text of a selection, but not where it is, and it joins the paragraphs. Ask it what each element
    /// shows. The rest of the text stays as it is once an answer is missing or doesn't match.
    struct Selection {
        typealias Part = (start: AXTextMarker, end: AXTextMarker)
        let page: AXUIElement
        let text: NSString
        /// Safari only has text markers for the selection. Its ranges inside an element can be wrong.
        let isSafari: Bool
        /// Firefox has text markers too, but no `AXTextMarkerForPosition`, and it finds the end of a paragraph in another way.
        /// Its elements know where their text is.
        var isFirefox = false
        /// The element that the selection starts in
        let first: AXUIElement
        /// The end of the text that was found
        var marker: AXTextMarker
        var found = 0, isDone = false
        /// The text found last
        var last: Part?
        /// Whether it starts after the first element, like after a field in Safari
        var isAfter = false

        private func string(from start: AXTextMarker, to end: AXTextMarker) -> String? {
            page.value("AXStringForTextMarkerRange", AXTextMarkerRangeCreate(kCFAllocatorDefault, start, end)) as? String
        }

        /// The selected part of an element's text, what was selected before it, and the element's own text with the place of the
        /// part. What follows the selection can be private, so check for its end before asking for any text.
        mutating func next(in element: AXUIElement, isField: Bool) -> (run: String, skipped: String, value: String, place: NSRange, extra: Int)? {
            isDone = true
            guard let own = page.markers("AXTextMarkerRangeForUIElement", element) else { return nil }
            let start = element == first ? marker : AXTextMarkerRangeCopyStartMarker(own), end = AXTextMarkerRangeCopyEndMarker(own)
            let gap = element == first ? 0 : page.length(from: marker, to: start)
            // After a text field, Chrome can start a selection in the group around it. Skip what's in front of the marker.
            if last == nil, let gap, gap > 0,
               let sorted = page.markers("AXTextMarkerRangeForUnorderedTextMarkers", [marker, start] as CFArray),
               CFEqual(AXTextMarkerRangeCopyStartMarker(sorted), start) {
                isDone = false
                return nil
            }
            guard let gap, gap < text.length - found,
                  let before = gap == 0 ? "" : string(from: marker, to: start), let index = index(after: before, from: found),
                  !isBlank(from: index) else { return nil }
            isDone = false
            // Safari selects a sign instead of a text field, like the one for an image. A selection can start with it.
            if isSafari, isField || editable.contains(element.role ?? ""),
               (before.last { !$0.isWhitespace } ?? text.substring(from: index).first { !$0.isWhitespace }) == "\u{FFFC}" { return nil }
            guard let shown = string(from: start, to: end), let value = element.value(kAXValueAttribute) as? String,
                  let length = isSafari ? page.length(from: AXTextMarkerRangeCopyStartMarker(own), to: end) : 0 else {
                isDone = true
                return nil
            }
            // Chrome leaves out hidden text, and the space at the start of a row. Safari adds the bullet of a list item.
            // Firefox does too, also if the text before has it.
            let bullet = shown.hasSuffix(value) ? shown.dropLast(value.count) : "", shownPart = String(shown.dropFirst(bullet.count))
            let place = (value as NSString).range(of: shownPart, options: [.backwards, .literal])
            guard !shownPart.allSatisfy(\.isWhitespace), place.length > 0,
                  let part = self.index(after: before.hasSuffix(bullet) ? "" : bullet, from: index).flatMap({ range(of: shownPart, from: $0) }) else { return nil }
            let skipped = text.substring(with: NSRange(location: found, length: part.location - found))
            (found, marker, last) = (NSMaxRange(part), end, (start, end))
            isDone = isBlank(from: found)
            return (text.substring(with: part), skipped, value, place, length - value.utf16.count)
        }

        private func isSpace(_ index: Int) -> Bool { Unicode.Scalar(text.character(at: index))?.properties.isWhitespace == true }

        private func isBlank(from index: Int) -> Bool { (index..<text.length).allSatisfy(isSpace) }

        /// The place after the next letters of the selection. Safari can have other spaces between two texts than inside a selection.
        private func index(after letters: some StringProtocol, from start: Int) -> Int? {
            var index = start
            for letter in letters.utf16 where Unicode.Scalar(letter)?.properties.isWhitespace != true {
                while index < text.length, isSpace(index) { index += 1 }
                guard index < text.length, text.character(at: index) == letter else { return nil }
                index += 1
            }
            return index
        }

        /// The place of an element's text, after any other white space.
        private func range(of part: String, from start: Int) -> NSRange? {
            let space = part.utf16.prefix { Unicode.Scalar($0)?.properties.isWhitespace == true }.count
            guard let ink = (start..<text.length).first(where: { !isSpace($0) }), ink - space >= start else { return nil }
            let range = NSRange(location: ink - space, length: min(part.utf16.count, text.length - ink + space))
            return text.substring(with: range) == (part as NSString).substring(to: range.length) ? range : nil
        }

        /// Puts a separator into what follows a text if a paragraph ends there. For Chrome, a line break inside the text and
        /// an image in a sentence end one too.
        func parting(_ skipped: String, after last: Part, with separator: String) -> String {
            // In Safari, this leaves out the bullet of a list item.
            guard !skipped.contains("\u{FFFC}"), let own = page.length(from: last.start, to: last.end) else { return skipped }
            var end = last.start, rest = -1
            while rest < 0 {
                // At the end of the page, Firefox stays there.
                guard let next = isFirefox ? page.markers("AXParagraphTextMarkerRangeForTextMarker", end).map(AXTextMarkerRangeCopyEndMarker)
                        : page.marker("AXNextParagraphEndTextMarkerForTextMarker", end), next != end,
                      // The rest of a paragraph can be protected, so only ask for its length.
                      let length = page.length(from: last.start, to: next) else { return skipped }
                (end, rest) = (next, length - own)
            }
            guard (0...skipped.utf16.count).contains(rest) else { return skipped }
            return (skipped as NSString).replacingCharacters(in: NSRange(location: rest, length: 0), with: separator)
        }
    }

    /// The text of a selection in Safari, and where it is. In the blank space after a text field, Safari's marker is one letter
    /// inside the field. At the start, Safari would share the rest of the field's text, so start at the end of that `field`.
    /// At the end, it can go on to the end of the page instead of stopping at the sign for the field.
    static func selected(_ range: AXTextMarkerRange, in page: AXUIElement) throws -> (text: String?, markers: AXTextMarkerRange, field: AXUIElement?) {
        // Firefox has text markers too, but doesn't always say where one is.
        if page.lacks("AXTextMarkerForPosition") { return (try page.checkedValue("AXStringForTextMarkerRange", range) as? String, range, nil) }
        func elements(around marker: AXTextMarker) throws -> [(element: AXUIElement, role: String)] {
            guard let element = page.value("AXUIElementForTextMarker", marker), CFGetTypeID(element) == AXUIElementGetTypeID()
            else { throw CaptureAccessibility.UnavailableElement() }
            let path = try CaptureAccessibility.ancestry(of: (element as! AXUIElement), upTo: [page])
            // Without a parent or a role, the field could be missing.
            guard try path.isEmpty || path.last?.element(kAXParentAttribute) == page else { throw CaptureAccessibility.UnavailableElement() }
            return try path.map { ($0, try known($0.role)) }
        }
        // An answer can get lost, so ask twice.
        func path(to marker: AXTextMarker) throws -> [(element: AXUIElement, role: String)] {
            try (try? elements(around: marker)) ?? elements(around: marker)
        }
        func field(at marker: AXTextMarker, without other: AXTextMarker) throws -> AXUIElement? {
            // If nothing says that there's a field, read what Safari shares. Once there is one, a missing answer means reading nothing.
            guard let own = try? path(to: marker), let field = own.dropFirst().first(where: { editable.contains($0.role) })?.element,
                  try !path(to: other).dropFirst().contains(where: { $0.element == field }) else { return nil }
            let text = try known(page.markers("AXTextMarkerRangeForUIElement", own[0].element))
            return try known(page.length(from: AXTextMarkerRangeCopyStartMarker(text), to: marker)) == 1 ? field : nil
        }
        let sorted = page.sorted(AXTextMarkerRangeCopyStartMarker(range), AXTextMarkerRangeCopyEndMarker(range)) ?? range
        let start = AXTextMarkerRangeCopyStartMarker(sorted), end = AXTextMarkerRangeCopyEndMarker(sorted)
        let before = try field(at: start, without: end), first = try before.map { try known(page.end(of: $0)) } ?? start
        let markers = before == nil ? range : AXTextMarkerRangeCreate(kCFAllocatorDefault, first, end)
        let text = try page.checkedValue("AXStringForTextMarkerRange", markers) as? String
        // Safari has a sign for a field.
        guard let text, text.contains("\u{FFFC}"), let field = try field(at: end, without: start) else { return (text, markers, before) }
        return (try self.text(text, from: first, before: field, in: page), markers, before)
    }

    /// The part of a text that's in front of a field. The next sign after the start of the element before the field is the end.
    private static func text(_ text: String, from start: AXTextMarker, before field: AXUIElement, in page: AXUIElement) throws -> String {
        let path = try CaptureAccessibility.ancestry(of: field, upTo: [page]) + [page]
        var elements = try zip(path, path.dropFirst()).reversed().flatMap { element, parent in
            let children = try known(parent.checkedValue(kAXChildrenAttribute) as? [AXUIElement])
            return try children[..<known(children.firstIndex(of: element))]
        }
        var length = 0
        // On a page that keeps changing, no part may match.
        let deadline = ContinuousClock.now + .milliseconds(250)
        while .now < deadline, let element = elements.popLast() {
            // The markers of a frame belong to another page.
            if element.role == kAXScrollAreaRole { continue }
            // The children of a table have every cell twice.
            let children = (element.value(kAXRowsAttribute) ?? element.value(kAXChildrenAttribute)) as? [AXUIElement] ?? []
            elements += children
            // The bullet of a list has no place.
            guard children.isEmpty, let own = try page.checkedValue("AXTextMarkerRangeForUIElement", element),
                  CFGetTypeID(own) == AXTextMarkerRangeGetTypeID() else { continue }
            let before = try known(page.sorted(start, AXTextMarkerRangeCopyStartMarker(own as! AXTextMarkerRange)))
            // The element is in front of the selection.
            guard CFEqual(AXTextMarkerRangeCopyStartMarker(before), start) else { break }
            let part = try known(page.checkedValue("AXStringForTextMarkerRange", before) as? String)
            // In another field, this can go on to the end of the page too. Or the page changed.
            if text.hasPrefix(part), text.count - part.count > 1 { length = part.count; break }
        }
        return String(text.prefix(length) + text.dropFirst(length).prefix { $0 != "\u{FFFC}" })
    }

    private static func known<T>(_ answer: T?) throws -> T {
        guard let answer else { throw CaptureAccessibility.UnavailableElement() }
        return answer
    }

    /// `markers` are where the text came from, if the page has no range for it. By now, something else can be selected.
    /// After a `field` in Safari, nothing in the field is.
    static func read(selection text: String, markers: AXTextMarkerRange?, after field: AXUIElement?, in page: AXUIElement) throws -> Passage? {
        if let field, let markers {
            guard let path = try CaptureAccessibility.unprotectedPath(from: field, upTo: [page]) else { return nil }
            return read(path: path + [page], selection: Selection(page: page, text: text as NSString, isSafari: true, first: field,
                                                                  marker: AXTextMarkerRangeCopyStartMarker(markers), isAfter: true))
        }
        guard let range = markers ?? page.markers("AXSelectedTextMarkerRange"),
              // Someone can select backwards.
              let sorted = page.markers("AXTextMarkerRangeForUnorderedTextMarkers", [AXTextMarkerRangeCopyStartMarker(range),
                                                                                     AXTextMarkerRangeCopyEndMarker(range)] as CFArray)
        else { return nil }
        let marker = AXTextMarkerRangeCopyStartMarker(sorted), isFirefox = markers != nil && page.lacks("AXTextMarkerForPosition")
        // For the start of a text, Firefox names the one before it.
        guard let place = isFirefox ? page.marker("AXNextTextMarkerForTextMarker", marker) : marker,
              let first = try first(from: place, within: text.utf16.count, in: page),
              let path = try CaptureAccessibility.unprotectedPath(from: first, upTo: [page]),
              // The page itself has no place for the text.
              let first = path.first else { return nil }
        // Select All can start inside a button.
        let outside = path.lastIndex { !containers.union(editable).contains($0.role ?? "") } ?? 0
        return read(path: path[outside...] + [page],
                    selection: Selection(page: page, text: text as NSString, isSafari: markers != nil && !isFirefox, isFirefox: isFirefox,
                                         first: first, marker: marker))
    }

    /// The element that a selection starts in. In Safari, that can be one that the page leaves out, like a line break, an image
    /// without a name or a table that only lays things out. Then it's the next one, but never a part of a field or a button.
    /// In Firefox, a line break has none.
    private static func first(from marker: AXTextMarker, within length: Int, in page: AXUIElement) throws -> AXUIElement? {
        var place = marker
        while true {
            if let raw = page.value("AXUIElementForTextMarker", place), CFGetTypeID(raw) == AXUIElementGetTypeID() {
                let element = raw as! AXUIElement
                if element.role == kAXStaticTextRole {
                    return CFEqual(place, marker) ? element
                        : try CaptureAccessibility.ancestry(of: element, upTo: [page]).last { !containers.contains($0.role ?? "") }
                }
                let siblings = try element.element(kAXParentAttribute)?.value(kAXChildrenAttribute) as? [AXUIElement]
                if siblings?.contains(element) == true { return element }
            }
            guard let next = page.marker("AXNextTextMarkerForTextMarker", place), !CFEqual(next, place),
                  let gap = page.length(from: marker, to: next), gap < length else { return nil }
            place = next
        }
    }

    /// Whether a path starts at a text field of a page in Chrome. An editor has elements for its text, but a field only has
    /// the text itself. Chrome says that the pointer is at its first letter, and that a wrapped paragraph is a single line.
    static func isField(_ path: [AXUIElement]) -> Bool {
        guard let field = path.first, editable.contains(field.role ?? ""), field.isLeaf else { return false }
        return path.contains { $0.role == "AXWebArea" }
    }

    static func read(path: [AXUIElement], at point: CGPoint = .zero, character: Int? = nil, detail: CaptureDetail = .lines,
                     selection: Selection? = nil) -> Passage? {
        guard let hit = path.first else { return nil }
        if selection == nil, isField(path) {
            return CaptureAccessibility.pointedText(in: hit, at: point, character: character, detail: detail)
                ?? staticText(in: hit, at: point, character: character, detail: detail)
        }
        guard selection != nil || hit.role == kAXStaticTextRole else { return nil }
        var ancestors = [(element: AXUIElement, role: String)]()
        for ancestor in path.dropFirst() {
            guard let role = ancestor.role, !Task.isCancelled else { return nil }
            ancestors.append((ancestor, role))
            // A reading that starts in an editor ends there. A selection can go on, and any other reading skips it.
            if documents.contains(role) || selection == nil && editable.contains(role) { break }
            guard containers.contains(role) || editable.contains(role) else { return nil }
        }
        guard let root = ancestors.last, !containers.contains(root.role) else { return nil }
        guard var first = selection.map({ _ in Passage(text: "", isSelection: true) })
                ?? CaptureAccessibility.pointedText(in: hit, at: point, character: character, detail: detail)
                ?? CaptureAccessibility.label(in: hit, at: point, character: character, detail: detail)
                ?? staticText(in: hit, at: point, character: character, detail: detail) else { return nil }

        var text = first.text
        var length = text.utf16.count
        var sources = first.sources
        var selection = selection
        let deadline = CaptureAccessibility.deadline ?? .now + .milliseconds(750)
        var seen = Set(selection == nil ? path : Array(path.dropFirst()))
        var canContinue: Bool { !Task.isCancelled && .now < deadline && seen.count < nodeLimit && selection?.isDone != true }
        var previous = Flow()
        let flows = ancestors.reversed().map { parent in
            previous = previous.inside(parent.element, role: parent.role)
            if selection != nil, !inline(parent.element, role: parent.role) { previous.group = parent.element }
            return previous
        }
        var lastFrame = selection == nil ? hit.frame : nil
        // Chrome cuts frames off at the edge of the visible part, but not the bounds of text.
        var cut: (element: AXUIElement, run: String)? = selection != nil ? nil
            : (hit.value(kAXValueAttribute) as? String).map { (hit, $0) }
        func bounds(of run: String, in element: AXUIElement) -> CGRect? {
            element.bounds(for: visible(NSRange(location: 0, length: run.utf16.count), in: run as NSString))
        }
        var left = false, apart = false // Out of one group and into the next since the last text
        var last = text.last // Of what the page shows, also after a reference mark
        var levels = [Level](), inMark = 0

        /// Whether a page cuts a text off to a pixel because only a screen reader should find it, up to a zoom of 300 %. Below the
        /// visible part, Chrome says that nothing has a height. Text that is scrolled away to the side is cut off too, but its box
        /// has no width, or the text starts somewhere else.
        func isHidden(_ text: String, in element: AXUIElement) -> Bool {
            guard let box = (try? element.element(kAXParentAttribute))?.frame, (1..<4).contains(box.width), box.height < 4,
                  let whole = bounds(of: text, in: element) else { return false }
            // A linked “i” fits into its box.
            return whole.width > box.width * 2 && min(abs(whole.minX - box.minX), abs(whole.maxX - box.maxX)) < 3
        }

        // A feed can wrap each post in its own group. Keep the end of the outer article
        // unless the rest of the same page section contains another article.
        var article: (String, [TextSource])?
        func isArticle(_ role: String, _ subrole: String?) -> Bool {
            role == "AXArticle" || subrole == "AXDocumentArticle"
        }

        func add(_ part: String) {
            text.append(part)
            length += part.utf16.count
        }

        func append(_ element: AXUIElement, frame: CGRect?, flow: Flow) {
            let part = selection?.last, next = selection?.next(in: element, isField: flow.isField)
            guard let value = selection != nil ? next?.value : element.value(kAXValueAttribute) as? String, !value.isEmpty else { return }
            let run = next?.run ?? value, skipped = next?.skipped ?? ""
            if selection == nil, let frame, frame.width < 4, frame.height < 4, isHidden(value, in: element) { return }
            defer { (left, apart, last) = (false, false, run.last) }
            if value.allSatisfy(\.isWhitespace) {
                add(value)
                return
            }
            var place = frame
            if selection == nil ? frame?.isEmpty == true : flow.group != previous.group {
                place = bounds(of: value, in: element)
                if let cut { lastFrame = bounds(of: cut.run, in: cut.element) ?? lastFrame }
                cut = nil
            } else { cut = (element, value) }
            var separator = flow.separator(after: previous, from: lastFrame, to: place,
                                           last: last, run: run, apart: apart)
            if let selection {
                // Only a new block adds something to Chrome's text.
                if let part, !separator.isEmpty, flow.group != previous.group {
                    separator = selection.parting(skipped, after: part, with: separator)
                } else { separator = skipped }
                // Chrome leaves out the space that a wrap after a link hides, but the element still has it.
                if separator.isEmpty, last?.isWhitespace == false, run.first?.isWhitespace == false,
                   value.first?.isWhitespace == true { separator = " " }
            }
            add(separator)
            var source = TextSource(element: element, text: run, location: next?.place.location ?? 0, start: length)
            if let next, selection?.isSafari == true { (source.rest, source.extra) = (next.value.utf16.count - NSMaxRange(next.place), next.extra) }
            sources.append(source)
            add(run)
            previous = flow
            lastFrame = place
        }

        func blankMark(_ element: AXUIElement, from start: Int) {
            let run = String(text[text.utf8.index(text.startIndex, offsetBy: start)...].drop(while: \.isWhitespace))
            guard let match = run.wholeMatch(of: reference),
                  match.1 == nil || (previous.linked || last?.isNumber != true)
                    && isMark(element, subrole: superscript, on: root.element, while: canContinue)
            else { return }
            text.removeLast(run.count)
            text.append(blank(run))
        }

        func isText(_ element: AXUIElement, role: String) -> Bool {
            role == kAXStaticTextRole || selection != nil && editable.contains(role) && element.isLeaf
        }

        func hasText(_ role: String) -> Bool { containers.contains(role) || selection != nil && editable.contains(role) }

        func visit(_ element: AXUIElement, depth: Int, flow: Flow) {
            // Descending uses the worker's stack, so keep this small. The iterative ancestry walk can go deeper.
            guard depth < 96, canContinue, seen.insert(element).inserted,
                  let attributes = try? element.pageAttributes() else { selection?.isDone = true; return }
            if isText(element, role: attributes.role) {
                append(element, frame: attributes.frame, flow: flow)
            } else if hasText(attributes.role) {
                let inline = inline(role: attributes.role, subrole: attributes.subrole)
                let start = selection == nil && attributes.subrole == superscript ? text.utf8.count : nil
                if isArticle(attributes.role, attributes.subrole) { article = nil }
                if left, !inline { apart = true }
                var inner = flow.inside(element, role: attributes.role)
                if !inline { inner.group = element }
                if editable.contains(attributes.role) { inner.isField = true }
                _ = children(of: element, role: attributes.role, after: nil, depth: depth + 1, flow: inner)
                if !inline { left = true }
                if let start { blankMark(element, from: start) }
            }
        }

        // Page through an ancestor's preceding children without visiting their
        // contents. Start the reading budget at the hit, even on a long page.
        func children(of parent: AXUIElement, role: String, after current: AXUIElement?,
                      depth: Int, flow: Flow) -> Bool {
            let header = role == kAXTableRole ? try? parent.element(kAXHeaderAttribute) : nil
            let count = 256
            var found = current == nil
            var skipped = [AXUIElement]() // The last ones of the previous batch
            for offset in stride(from: 0, to: 65_536, by: count) {
                var raw: CFArray?
                guard canContinue,
                      AXUIElementCopyAttributeValues(parent, kAXChildrenAttribute as CFString,
                                                     offset, count, &raw) == .success,
                      let batch = raw as? [AXUIElement] else { break }
                if found, current != nil, let level = levels.indices.last {
                    levels[level].after += batch.prefix(reach - levels[level].after.count)
                }
                for (i, child) in batch.enumerated() {
                    guard canContinue else { return false }
                    if !found {
                        found = child == current
                        if found {
                            levels.append(Level(parent: parent, role: role, before: (skipped + batch[..<i]).suffix(reach),
                                                after: Array(batch[(i + 1)...].prefix(reach))))
                        }
                        continue
                    }
                    if child != header { visit(child, depth: depth, flow: flow) }
                }
                if batch.count < count { break }
                skipped = batch.suffix(reach)
            }
            return found
        }

        if selection?.isAfter == false { visit(hit, depth: 0, flow: previous) }
        var current = hit
        for (parent, flow) in zip(ancestors, flows.reversed()) {
            // A text field in Chrome doesn't list its text, but a selection can start at the end of it.
            guard children(of: parent.element, role: parent.role, after: current, depth: 0, flow: flow)
                    || selection?.isSafari == false && editable.contains(parent.role) else { break }
            current = parent.element
            let subrole = parent.role == kAXGroupRole ? parent.element.value(kAXSubroleAttribute) as? String : nil
            if selection == nil, root.role == "AXWebArea" {
                if subrole == "AXLandmarkMain" { break }
                if isArticle(parent.role, subrole) { article = (text, sources) }
            }
            if !inline(role: parent.role, subrole: subrole) { left = true }
            if selection == nil, isMark(parent.element, subrole: subrole, on: root.element, while: canContinue) {
                (text, inMark, first.pointedCharacter) = (blank(text), levels.count, 0)
            }
        }

        if let article { (text, sources) = article }
        if let selection {
            guard !sources.isEmpty else { return nil }
            add(selection.text.substring(from: selection.found))
        }
        var passage = Passage(text: text, lines: first.lines, isSelection: first.isSelection)
        passage.sources = sources
        guard selection == nil else { return passage }
        // Joining runs changes the line's frame. Never retry a missed hit against it.
        passage.pointedCharacter = first.pointedCharacter
        return wholeLine(of: passage, first: first, hit: hit, levels: levels, inMark: inMark, page: root.element)
    }

    /// The elements next to the pointed one, or next to one of its ancestors.
    private struct Level {
        let parent: AXUIElement
        let role: String
        let before: [AXUIElement]
        var after: [AXUIElement]
    }

    /// Links and inline styles belong to the text around them. Any other group
    /// may be a paragraph, a column or a control.
    private static func inline(_ element: AXUIElement, role: String) -> Bool {
        inline(role: role, subrole: role == kAXGroupRole ? element.value(kAXSubroleAttribute) as? String : nil)
    }

    private static func inline(role: String, subrole: String?) -> Bool {
        role == "AXLink" || role == kAXGroupRole && [
            "AXTimeGroup", "AXStrongStyleGroup", "AXEmphasisStyleGroup", "AXCodeStyleGroup", "AXInsertStyleGroup",
            "AXDeleteStyleGroup", "AXSubscriptStyleGroup", "AXSuperscriptStyleGroup"
        ].contains(subrole)
    }

    /// A number or letter that points to a note, like “[1]”, “[a]”, “[note 2]” or a linked “3”, or the comma or the page
    /// after it. Anything else says something itself, like “2nd”, “10²”, “[May 2024]” or “[citation needed]”.
    private static let reference =
        #/\s*(?:\[(?:(?:(?i:notes?|nb?)|注釈?)?[.\s]*\d[\d\s,;–-]*|\p{L}{1,2}|[ivx]+)\][\s,]*)+|:\s[\d\s,–-]+|,|(\s*\d[\d\s,;–-]*)/#

    /// Whether a superscript is a reference mark. A bare number has to link to a note on the same page.
    private static func isMark(_ element: AXUIElement, subrole: String?, on page: AXUIElement,
                               while canContinue: @autoclosure () -> Bool) -> Bool {
        guard subrole == superscript, let children = element.value(kAXChildrenAttribute) as? [AXUIElement] else { return false }
        var text = "", links = [AXUIElement?]()
        var pending = children.reversed().map { ($0, nil as AXUIElement?) }
        for _ in 0..<64 {
            guard let (part, link) = pending.popLast() else { break }
            guard canContinue(), let role = try? part.pageAttributes()?.role, canContinue() else { return false }
            if role == kAXStaticTextRole, let run = part.value(kAXValueAttribute) as? String {
                text += run
                if run.contains(where: \.isNumber) { links.append(link) }
            } else {
                guard containers.contains(role), let children = part.value(kAXChildrenAttribute) as? [AXUIElement] else { return false }
                pending += children.reversed().map { ($0, role == "AXLink" ? part : link) }
            }
        }
        guard pending.isEmpty, let match = text.wholeMatch(of: reference) else { return false }
        guard match.1 != nil else { return true }
        // The link can also be around the superscript. In a linked “km²” it has other text.
        if links.allSatisfy({ $0 == nil }), canContinue(), let link = try? element.element(kAXParentAttribute), link.role == "AXLink",
           (link.value(kAXChildrenAttribute) as? [AXUIElement])?.count == 1 { links = [link] }
        // An exponent can link to another page, even to a section of it.
        func address(_ element: AXUIElement?) -> [Substring] {
            canContinue() ? (element?.value(kAXURLAttribute) as? URL)?.absoluteString.split(separator: "#", maxSplits: 1) ?? [] : []
        }
        return links.allSatisfy { let link = address($0); return link.count == 2 && link[0] == address(page).first }
    }

    /// The text of a reference mark isn't read. Spaces of a kind that other text hardly has keep the offsets of the text after it.
    private static func blank(_ text: String) -> String { String(repeating: "\u{2005}", count: text.utf16.count) }

    /// A link or a style splits its line into several elements. Walk over the
    /// pieces that touch the pointed one, back to the start of the line and on
    /// to its end. Hovering anywhere on it must not start another reading.
    private static func wholeLine(of passage: Passage, first: Passage, hit: AXUIElement, levels: [Level], inMark: Int,
                                  page: AXUIElement) -> Passage {
        let deadline = ContinuousClock.now + .milliseconds(100)
        var canContinue: Bool { !Task.isCancelled && .now < deadline }
        guard canContinue, let pointed = passage.lines.first,
              let value = hit.value(kAXValueAttribute) as? NSString else { return passage }
        let start = value.length - first.text.utf16.count
        // Comparing whole texts takes too long in a huge paragraph.
        guard start >= 0, first.text.hasPrefix(value.substring(with: NSRange(location: start, length: pointed.range.length)))
        else { return passage }
        // The outermost link or style around the hit
        let depth = levels.prefix { canContinue && inline($0.parent, role: $0.role) }.count
        let group = depth > 0 ? levels[depth - 1].parent : nil
        var frame = pointed.rect, top = frame.minY
        var prefix = ""
        var sources = passage.sources

        func gap(_ a: CGRect, _ b: CGRect) -> CGFloat { max(a.minX, b.minX) - min(a.maxX, b.maxX) }

        for forward in [false, true] {
            // The row can also start or end inside the hit.
            let end = start + pointed.range.length
            let rest = forward ? NSRange(location: end, length: value.length - end) : NSRange(location: 0, length: start)
            guard value.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, range: rest).length == 0 else { continue }
            if !forward { prefix = value.substring(with: rest) } // Pointed capture trims it.
            var pending = levels.prefix(depth + 1).enumerated().reversed().flatMap { i, level in
                (forward ? level.after.reversed() : level.before).map { ($0, i < depth ? group : nil, i < inMark) }
            }
            var inner = group
            var edge = inMark > 0 ? " " : forward ? (value as String).last : (value as String).first
            var steps = reach
            while steps > 0 {
                guard canContinue, let (element, outer, isPart) = pending.popLast(),
                      let attributes = try? element.pageAttributes(), canContinue else { break }
                if !isPart { steps -= 1 }
                let isMark = isPart || isMark(element, subrole: attributes.subrole, on: page, while: canContinue)
                if inline(role: attributes.role, subrole: attributes.subrole) {
                    guard let children = element.value(kAXChildrenAttribute) as? [AXUIElement] else { break }
                    pending += (forward ? children.reversed() : children).map { ($0, outer ?? element, isMark) }
                    continue
                }
                guard attributes.role == kAXStaticTextRole, let run = element.value(kAXValueAttribute) as? NSString else { break }
                if (run as String).allSatisfy(\.isWhitespace) {
                    if !forward { prefix = (run as String) + prefix }
                    edge = " "
                    continue
                }
                func bounds(_ range: NSRange) -> CGRect? { canContinue ? element.bounds(for: range) : nil }
                // Text beside a much larger number is in the lower part of the frame.
                guard let row = line(at: frame.midY, text: run, bounds: bounds)
                        ?? line(at: frame.minY + frame.height * 0.7, text: run, bounds: bounds),
                      forward ? row.location == 0 : NSMaxRange(row) == run.length else { break }
                let piece = run.substring(with: row), spoken = isMark ? blank(piece) : piece
                let near = forward ? spoken.first : spoken.last
                let content = run.range(of: piece.trimmingCharacters(in: .whitespacesAndNewlines), options: .literal, range: row)
                guard content.length > 0, let rect = bounds(content),
                      // A mark is smaller than the text beside it.
                      (-2...max(pointed.rect.height, inMark > 0 ? rect.height : 0) * 0.9).contains(gap(rect, frame)) else { break }
                // Without a space, only the padding of a link or a style can part
                // two pieces of a sentence. Adjacent links are separate items.
                if edge?.isWhitespace != true, near?.isWhitespace != true, outer != inner || gap(rect, frame) > 0 {
                    guard canContinue, outer == nil || inner == nil, let box = (outer ?? inner)?.frame,
                          gap(box, outer == nil ? rect : frame) <= 0 else { break }
                }
                if !forward {
                    prefix = spoken + (gap(rect, frame) > 2 ? Flow.space(between: near, and: edge) : "") + prefix
                    sources.insert(TextSource(element: element, text: piece, location: row.location, start: -prefix.utf16.count), at: 0)
                }
                // A drop cap or a large number can also span the next rows. Next
                // to a subscript or a superscript, normal text isn't large.
                let large = rect.height > frame.height * 1.5 && !levels.prefix(depth).contains {
                    canContinue && ["AXSubscriptStyleGroup", "AXSuperscriptStyleGroup"]
                        .contains($0.parent.value(kAXSubroleAttribute) as? String)
                }
                let band = large ? frame : rect
                if rect.midY < frame.midY { top = min(top, rect.minY) } // A drop cap mostly reaches down.
                frame = frame.union(CGRect(x: rect.minX, y: band.minY, width: rect.width, height: band.height))
                inner = outer
                edge = forward ? spoken.last : spoken.first
                if row.length < run.length { break }
            }
        }
        guard frame != pointed.rect else { return passage }
        let head = prefix.drop(while: \.isWhitespace), offset = head.utf16.count
        frame = frame.union(CGRect(x: frame.minX, y: top, width: 0, height: 0))
        let line = TextBox(range: NSRange(location: 0, length: offset + pointed.range.length), rect: pointed.rect.union(frame))
        var result = Passage(text: head + passage.text, lines: [line])
        result.sources = sources
        result.sources = result.shiftedSources(by: offset)
        result.pointedCharacter = passage.pointedCharacter.map { $0 + offset }
        return result
    }

    /// Web static text often supports AXBoundsForRange but not AXRangeForLine.
    /// Locate the physical row by its glyphs instead of guessing from the
    /// paragraph's height. CaptureLayout still verifies the horizontal hit.
    private static func staticText(in element: AXUIElement, at point: CGPoint, character: Int?,
                                   detail: CaptureDetail) -> Passage? {
        guard let value = element.value(kAXValueAttribute) as? NSString, value.length > 0 else { return nil }
        let deadline = ContinuousClock.now + .milliseconds(750)
        var canContinue: Bool { !Task.isCancelled && .now < deadline }
        func bounds(_ range: NSRange) -> CGRect? { canContinue ? element.bounds(for: range) : nil }
        func read(_ row: NSRange) -> Passage? {
            guard canContinue else { return nil }
            return CaptureLayout.pointed(at: point, line: row, raw: value.substring(with: row), detail: detail,
                                         character: character, in: element, textFrom: value.substring(from:),
                                         bounds: { bounds(visible($0, in: value)) })
        }
        var start = 0
        while let row = line(at: point.y, from: start, text: value, bounds: bounds) {
            if let passage = read(row) { return passage }
            // The pointer can be in a later column, or past the end of a tightly spaced row.
            start = NSMaxRange(row)
        }
        // A drop cap also reaches down beside the next rows.
        guard bounds(value.rangeOfComposedCharacterSequence(at: 0))?.contains(point) == true,
              let row = row(from: 0, text: value, bounds: bounds) else { return nil }
        return read(row.range)
    }

    /// The row that shows a character, for an element without lines of its own.
    static func row(at index: Int, from start: Int = 0, of text: NSString?, bounds: (NSRange) -> CGRect?) -> NSRange? {
        guard let text, index < text.length,
              let glyph = bounds(text.rangeOfComposedCharacterSequence(at: index)) else { return nil }
        // The letter before a wrap can span both rows in Safari. Look just below its top.
        var start = start
        while let row = line(at: glyph.minY + min(3, glyph.height / 2), from: start, text: text, bounds: bounds) {
            if NSLocationInRange(index, row) { return row }
            start = NSMaxRange(row) // The same height in a later column.
        }
        return nil
    }

    /// Rows go down the page, but each column starts at the top again.
    static func line(at y: CGFloat, from index: Int = 0, text: NSString, bounds: (NSRange) -> CGRect?) -> NSRange? {
        var index = index
        // Safari can measure a whole row a point shorter than its letters.
        while let next = end(from: index, text: text, bounds: bounds, while: { $0.maxY <= y - 2 }) {
            let skipped = visible(NSRange(location: index, length: next - index), in: text).length > 0
            guard let row = row(from: skipped ? next : index, text: text, bounds: bounds) else { return nil }
            index = NSMaxRange(row.range)
            if row.box.minY > y {
                index = end(from: index, text: text, bounds: bounds, while: { $0.minY > y }) ?? text.length
            } else if row.box.maxY > y { return row.range }
        }
        return nil
    }

    private static func row(from start: Int, text: NSString,
                            bounds: (NSRange) -> CGRect?) -> (range: NSRange, box: CGRect)? {
        let rest = visible(NSRange(location: start, length: text.length - start), in: text)
        guard rest.length > 0 else { return nil }
        var first = text.rangeOfComposedCharacterSequence(at: rest.location)
        guard var box = bounds(first) else { return nil }
        let top = box.origin
        // In Safari, a drop cap or the letter at a wrap can span several rows. Measure from the next one.
        if NSMaxRange(first) < text.length {
            let next = text.rangeOfComposedCharacterSequence(at: NSMaxRange(first))
            if let second = bounds(next), second.height * 1.5 < box.height { (first, box) = (next, second) }
        }
        guard let end = end(from: first.location, text: text, bounds: bounds, while: {
            $0.height < box.height * 1.5 && TextBox.gapOnSameLine($0, box) != nil
        }), end > start else { return nil }
        return (NSRange(location: start, length: end - start), box.union(CGRect(origin: top, size: .zero)))
    }

    /// Extend a range from `start` while its bounds fit. Chrome places the rows
    /// of later columns over the first column, so the position of one glyph
    /// can't tell which row it belongs to. A growing range only gets larger.
    private static func end(from start: Int, text: NSString, bounds: (NSRange) -> CGRect?,
                            while fits: (CGRect) -> Bool) -> Int? {
        var low = start, high = text.length, step = 64
        var last: (glyph: NSRange, box: CGRect)?
        while low < high {
            guard !Task.isCancelled else { return nil }
            let glyph = text.rangeOfComposedCharacterSequence(at: low + min(step, (high - low) / 2))
            // Include the last letter that fits. In Safari, the next one can span a wrap when measured alone.
            let from = last?.glyph.location ?? low
            let range = visible(NSRange(location: from, length: NSMaxRange(glyph) - from), in: text)
            if NSMaxRange(range) > low {
                guard let box = bounds(range) else { return nil } // Moving on could leave out this letter.
                guard fits(box) else { high = glyph.location; continue }
                last = (text.rangeOfComposedCharacterSequence(at: NSMaxRange(range) - 1), box)
            }
            low = NSMaxRange(glyph)
            step *= 2
        }
        // Safari can also leave the first letter of the next row out of the bounds.
        if let last, last.glyph.location > start, let own = bounds(last.glyph),
           TextBox.gapOnSameLine(own, last.box) == nil { return last.glyph.location }
        return low
    }

    /// Leave out the spaces around the text. At a wrap, Chrome has no bounds for
    /// a space, and Safari's span both rows.
    static func visible(_ range: NSRange, in text: NSString) -> NSRange {
        let ink = CharacterSet.whitespacesAndNewlines.inverted
        let first = text.rangeOfCharacter(from: ink, range: range)
        guard first.length > 0 else { return NSRange(location: range.location, length: 0) }
        return first.union(text.rangeOfCharacter(from: ink, options: .backwards, range: range))
    }
}
