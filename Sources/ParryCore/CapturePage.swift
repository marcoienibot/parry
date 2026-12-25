import ApplicationServices
import Foundation

/// Browsers often expose a separate static-text element per paragraph or
/// inline run. Follow subsequent siblings in reading order, up to the nearest
/// document. Never search an entire window or read values from form controls.
enum CapturePage {
    private static let nodeLimit = 16_384
    private static let documents: Set<String> = ["AXWebArea", "AXDocument", "AXPDFDocument"]
    private static let containers: Set<String> = [
        kAXGroupRole, "AXLink", "AXHeading", "AXParagraph", "AXSection", "AXArticle",
        kAXListRole, "AXListItem", kAXTableRole, kAXRowRole, kAXCellRole, kAXScrollAreaRole
    ]

    /// Links and styling can split even a single word into several AX runs.
    /// Keep their original text within a block. For unstructured static text,
    /// use vertical overlap to distinguish inline runs from separate paragraphs.
    private struct Flow {
        var block: AXUIElement?
        var paragraph = false
        var linked = false

        func inside(_ element: AXUIElement, role: String) -> Flow {
            switch role {
            case "AXHeading", "AXParagraph": Flow(block: element, paragraph: true)
            case "AXListItem", kAXCellRole: Flow(block: element)
            case "AXLink": Flow(block: block, paragraph: paragraph, linked: true)
            default: self
            }
        }

        func separator(after previous: Flow, from old: CGRect?, to next: CGRect?,
                       last: Character?, first: Character?) -> String {
            guard previous.block == block else { return "\n\n" }
            if let old, let next, let gap = TextBox.gapOnSameLine(old, next) {
                if gap == 0 { return "" }
                // Tall paragraph frames in adjacent columns can overlap vertically.
                if gap > 24 { return "\n\n" }
            } else if !paragraph {
                // In a group, list item or table cell, a link can wrap onto
                // the next row. A larger vertical gap starts a new paragraph.
                guard linked || previous.linked, let old, let next,
                      max(old.minY - next.maxY, next.minY - old.maxY) <= 8 else { return "\n\n" }
            }
            if last?.isWhitespace == true || first?.isWhitespace == true || first?.isPunctuation == true {
                return ""
            }
            return " "
        }
    }

    static func read(path: [AXUIElement], at point: CGPoint, detail: CaptureDetail) -> Passage? {
        guard let hit = path.first, hit.role == kAXStaticTextRole else { return nil }
        var ancestors = [(element: AXUIElement, role: String)]()
        for ancestor in path.dropFirst() {
            guard let role = ancestor.role, !Task.isCancelled else { return nil }
            ancestors.append((ancestor, role))
            if documents.contains(role) { break }
            guard containers.contains(role) else { return nil }
        }
        guard let root = ancestors.last, documents.contains(root.role),
              let first = CaptureAccessibility.pointedText(in: hit, at: point, detail: detail)
                ?? CaptureAccessibility.label(in: hit, at: point, detail: detail)
                ?? staticText(in: hit, at: point, detail: detail) else { return nil }

        // Collect speech before measuring any more words. A long or offscreen
        // paragraph still belongs in the reading even when geometry runs out.
        var text = first.text
        var length = text.utf16.count
        var fragments = [(element: AXUIElement, text: String, offset: Int, frame: CGRect?)]()
        let deadline = ContinuousClock.now + .milliseconds(750)
        var seen = Set(path)
        var canContinue: Bool { !Task.isCancelled && .now < deadline && seen.count < nodeLimit }
        var previous = Flow()
        let flows = ancestors.reversed().map { parent in
            previous = previous.inside(parent.element, role: parent.role)
            return previous
        }
        var lastFrame = hit.frame

        func visit(_ element: AXUIElement, depth: Int, flow: Flow) {
            // Descending uses the worker's stack. The iterative ancestry walk can go deeper.
            guard depth < 96, canContinue, seen.insert(element).inserted,
                  let attributes = try? element.pageAttributes() else { return }
            if attributes.role == kAXStaticTextRole {
                guard let run = element.value(kAXValueAttribute) as? String, !run.isEmpty else { return }
                if run.allSatisfy(\.isWhitespace) {
                    text.append(run)
                    length += run.utf16.count
                    return
                }
                let separator = flow.separator(after: previous, from: lastFrame, to: attributes.frame,
                                               last: text.last, first: run.first)
                text.append(separator)
                length += separator.utf16.count
                if detail != .none { fragments.append((element, run, length, attributes.frame)) }
                text.append(run)
                length += run.utf16.count
                previous = flow
                lastFrame = attributes.frame
            } else if containers.contains(attributes.role) {
                _ = children(of: element, role: attributes.role, after: nil, depth: depth + 1,
                             flow: flow.inside(element, role: attributes.role))
            }
        }

        // Page through an ancestor's preceding children without visiting their
        // contents. Start the reading budget at the hit, even on a long page.
        func children(of parent: AXUIElement, role: String, after current: AXUIElement?,
                      depth: Int, flow: Flow) -> Bool {
            let header = role == kAXTableRole ? try? parent.element(kAXHeaderAttribute) : nil
            let count = 256
            var found = current == nil
            for offset in stride(from: 0, to: 65_536, by: count) {
                var raw: CFArray?
                guard canContinue,
                      AXUIElementCopyAttributeValues(parent, kAXChildrenAttribute as CFString,
                                                     offset, count, &raw) == .success,
                      let batch = raw as? [AXUIElement] else { break }
                for child in batch {
                    guard canContinue else { return false }
                    if !found { found = child == current; continue }
                    if child != header { visit(child, depth: depth, flow: flow) }
                }
                if batch.count < count { break }
            }
            return found
        }

        var current = hit
        for (parent, flow) in zip(ancestors, flows.reversed()) {
            guard children(of: parent.element, role: parent.role, after: current, depth: 0, flow: flow) else { break }
            current = parent.element
        }

        let page = root.element
        var lines = Array(first.lines.prefix(1)) // The hit confirms this row even when the host clips it.
        guard detail != .none, !Task.isCancelled, var viewport = page.frame else {
            return Passage(text: text, lines: lines)
        }
        // A web area can extend far beyond the browser's visible content.
        for ancestor in path.drop(while: { $0 != page }).dropFirst() {
            if let clip = ancestor.frame { viewport = viewport.intersection(clip) }
        }
        lines += first.lines.dropFirst().filter { viewport.contains($0.rect) }
        var words = first.words.filter { viewport.contains($0.rect) }
        let limit = ContinuousClock.now + .milliseconds(300)
        for (element, run, offset, frame) in fragments {
            guard !Task.isCancelled, .now < limit, lines.count < 128, words.count < 512 else { break }
            guard let frame, viewport.intersects(frame) else { continue }
            let range = NSRange(location: 0, length: run.utf16.count)
            let layout = CaptureLayout.selection(text: run, range: range, visible: nil, detail: detail,
                                                 deadline: limit, lineAt: { index in
                visualLine(at: index, text: run as NSString, in: element)
            }, bounds: element.bounds)
            func shifted(_ box: TextBox) -> TextBox? {
                guard viewport.contains(box.rect) else { return nil }
                return TextBox(range: NSRange(location: offset + box.range.location, length: box.range.length),
                               rect: box.rect)
            }
            lines += layout.lines.compactMap(shifted).prefix(128 - lines.count)
            words += layout.words.compactMap(shifted).prefix(512 - words.count)
        }
        return Passage(text: text, words: words, lines: lines)
    }

    /// Web static text often supports AXBoundsForRange but not AXRangeForLine.
    /// Locate the physical row by its glyphs instead of guessing from the
    /// paragraph's height. CaptureLayout still verifies the horizontal hit.
    private static func staticText(in element: AXUIElement, at point: CGPoint, detail: CaptureDetail) -> Passage? {
        guard let value = element.value(kAXValueAttribute) as? NSString,
              let row = line(at: point.y, text: value, bounds: element.bounds) else { return nil }
        return CaptureLayout.pointed(at: point, line: row, raw: value.substring(with: row), detail: detail,
                                     textFrom: value.substring(from:), visible: nil,
                                     lineAt: { visualLine(at: $0, text: value, in: element) },
                                     bounds: element.bounds)
    }

    private static func visualLine(at index: Int, text: NSString, in element: AXUIElement) -> NSRange? {
        if let range = element.line(at: index) { return range }
        guard let glyph = element.bounds(for: text.rangeOfComposedCharacterSequence(at: index)) else { return nil }
        return line(at: glyph.midY, text: text, bounds: element.bounds)
    }

    static func line(at y: CGFloat, text: NSString, bounds: (NSRange) -> CGRect?) -> NSRange? {
        func boundary(before: (CGRect) -> Bool) -> Int? {
            var low = 0, high = text.length
            while low < high {
                let glyph = text.rangeOfComposedCharacterSequence(at: low + (high - low) / 2)
                guard !Task.isCancelled else { return nil }
                var box = bounds(glyph)
                // Browsers can omit the bounds of a collapsed space at a
                // wrap. Assign it to the preceding visible character's row.
                if box?.isEmpty != false {
                    guard text.rangeOfCharacter(from: .whitespacesAndNewlines, range: glyph).location != NSNotFound
                    else { return nil }
                    let previous = text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted,
                                                         options: .backwards,
                                                         range: NSRange(location: 0, length: glyph.location))
                    if previous.location == NSNotFound { low = NSMaxRange(glyph); continue }
                    box = bounds(text.rangeOfComposedCharacterSequence(at: previous.location))
                }
                guard let rect = box, !rect.isEmpty else { return nil }
                if before(rect) { low = NSMaxRange(glyph) } else { high = glyph.location }
            }
            return low
        }
        guard let start = boundary(before: { $0.maxY <= y }),
              let end = boundary(before: { $0.minY <= y }), end > start else { return nil }
        return NSRange(location: start, length: end - start)
    }
}
