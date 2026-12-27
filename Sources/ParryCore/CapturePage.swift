import ApplicationServices
import Foundation

/// Browsers often expose a separate static-text element per paragraph or
/// inline run. Follow subsequent siblings in reading order, up to the nearest
/// document. Never search an entire window or read values from form controls.
enum CapturePage {
    private static let nodeLimit = 16_384
    private static let reach = 12
    private static let documents: Set<String> = ["AXWebArea", "AXDocument", "AXPDFDocument"]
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

        func inside(_ element: AXUIElement, role: String) -> Flow {
            switch role {
            case "AXHeading", "AXParagraph": Flow(block: element, paragraph: true)
            case "AXListItem", kAXCellRole: Flow(block: element)
            case "AXLink": Flow(block: block, paragraph: paragraph, linked: true)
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

    static func read(path: [AXUIElement], at point: CGPoint, character: Int?, detail: CaptureDetail) -> Passage? {
        guard let hit = path.first, hit.role == kAXStaticTextRole else { return nil }
        var ancestors = [(element: AXUIElement, role: String)]()
        for ancestor in path.dropFirst() {
            guard let role = ancestor.role, !Task.isCancelled else { return nil }
            ancestors.append((ancestor, role))
            if documents.contains(role) { break }
            guard containers.contains(role) else { return nil }
        }
        guard let root = ancestors.last, documents.contains(root.role) else { return nil }
        guard let first = CaptureAccessibility.pointedText(in: hit, at: point, character: character, detail: detail)
                ?? CaptureAccessibility.label(in: hit, at: point, character: character, detail: detail)
                ?? staticText(in: hit, at: point, character: character, detail: detail) else { return nil }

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
        // Chrome cuts frames off at the edge of the visible part, but not the bounds of text.
        var cut: (element: AXUIElement, run: String)? = (hit.value(kAXValueAttribute) as? String).map { (hit, $0) }
        func bounds(of run: String, in element: AXUIElement) -> CGRect? {
            element.bounds(for: visible(NSRange(location: 0, length: run.utf16.count), in: run as NSString))
        }
        var left = false, apart = false // Out of one group and into the next since the last text
        var levels = [Level]()

        func append(_ element: AXUIElement, frame: CGRect?, flow: Flow) {
            guard let run = element.value(kAXValueAttribute) as? String, !run.isEmpty else { return }
            defer { (left, apart) = (false, false) }
            if run.allSatisfy(\.isWhitespace) {
                text.append(run)
                length += run.utf16.count
                return
            }
            var place = frame
            if frame?.isEmpty == true {
                place = bounds(of: run, in: element)
                if let cut { lastFrame = bounds(of: cut.run, in: cut.element) ?? lastFrame }
                cut = nil
            } else { cut = (element, run) }
            let separator = flow.separator(after: previous, from: lastFrame, to: place,
                                           last: text.last, run: run, apart: apart)
            text.append(separator)
            length += separator.utf16.count
            if detail.measureLines { fragments.append((element, run, length, frame)) }
            text.append(run)
            length += run.utf16.count
            previous = flow
            lastFrame = place
        }

        func visit(_ element: AXUIElement, depth: Int, flow: Flow) {
            // Descending uses the worker's stack, so keep this small. The iterative ancestry walk can go deeper.
            guard depth < 96, canContinue, seen.insert(element).inserted,
                  let attributes = try? element.pageAttributes() else { return }
            if attributes.role == kAXStaticTextRole {
                append(element, frame: attributes.frame, flow: flow)
            } else if containers.contains(attributes.role) {
                let inline = inline(role: attributes.role, subrole: attributes.subrole)
                if left, !inline { apart = true }
                _ = children(of: element, role: attributes.role, after: nil, depth: depth + 1,
                             flow: flow.inside(element, role: attributes.role))
                if !inline { left = true }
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

        var current = hit
        for (parent, flow) in zip(ancestors, flows.reversed()) {
            guard children(of: parent.element, role: parent.role, after: current, depth: 0, flow: flow) else { break }
            current = parent.element
            if !inline(parent.element, role: parent.role) { left = true }
        }

        let page = root.element
        var lines = Array(first.lines.prefix(1)) // The hit confirms this row even when the host clips it.
        func finish(words: [TextBox] = [], viewport: CGRect = .infinite) -> Passage {
            var passage = Passage(text: text, words: words, lines: lines)
            // Joining runs changes the line's frame. Never retry a missed hit against it.
            passage.pointedCharacter = first.pointedCharacter
            return wholeLine(of: passage, first: first, hit: hit, levels: levels, detail: detail, viewport: viewport)
        }
        guard detail.measureLines, !Task.isCancelled, var viewport = page.frame else {
            return finish()
        }
        // A web area can extend far beyond the browser's visible content.
        for ancestor in path.drop(while: { $0 != page }).dropFirst() {
            if let clip = ancestor.frame { viewport = viewport.intersection(clip) }
        }
        lines += first.lines.dropFirst().filter { viewport.contains($0.rect) }
        var words = detail.measureWords ? first.words.filter { viewport.contains($0.rect) } : []
        let limit = ContinuousClock.now + .milliseconds(300)
        for (element, run, offset, frame) in fragments {
            guard !Task.isCancelled, .now < limit, lines.count < 128, words.count < 512 else { break }
            guard let frame, viewport.intersects(frame) else { continue }
            let range = NSRange(location: 0, length: run.utf16.count)
            let layout = CaptureLayout.selection(text: run, range: range, visible: nil, detail: detail,
                                                 deadline: limit, lineAt: { index in
                visualLine(at: index, text: run as NSString, in: element)
            }, bounds: { element.bounds(for: visible($0, in: run as NSString)) })
            func shifted(_ box: TextBox) -> TextBox? {
                guard viewport.contains(box.rect) else { return nil }
                return Self.shifted(box, by: offset)
            }
            lines += layout.lines.compactMap(shifted).prefix(128 - lines.count)
            words += layout.words.compactMap(shifted).prefix(512 - words.count)
        }
        return finish(words: words, viewport: viewport)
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

    /// A link or a style splits its line into several elements. Walk over the
    /// pieces that touch the pointed one, back to the start of the line and on
    /// to its end. Hovering anywhere on it must not start another reading.
    private static func wholeLine(of passage: Passage, first: Passage, hit: AXUIElement, levels: [Level],
                                  detail: CaptureDetail, viewport: CGRect = .infinite) -> Passage {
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
        var words = [TextBox]()

        func prepend(_ text: String) {
            prefix = text + prefix
            words = words.map { shifted($0, by: text.utf16.count) }
        }
        func gap(_ a: CGRect, _ b: CGRect) -> CGFloat { max(a.minX, b.minX) - min(a.maxX, b.maxX) }

        for forward in [false, true] {
            // The row can also start or end inside the hit.
            let end = start + pointed.range.length
            let rest = forward ? NSRange(location: end, length: value.length - end) : NSRange(location: 0, length: start)
            guard value.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, range: rest).length == 0 else { continue }
            if !forward { prefix = value.substring(with: rest) } // Pointed capture trims it.
            var pending = levels.prefix(depth + 1).enumerated().reversed().flatMap { i, level in
                (forward ? level.after.reversed() : level.before).map { ($0, i < depth ? group : nil) }
            }
            var inner = group
            var edge = forward ? (value as String).last : (value as String).first
            for _ in 0..<reach {
                guard canContinue, let (element, outer) = pending.popLast(),
                      let attributes = try? element.pageAttributes(), canContinue else { break }
                if inline(element, role: attributes.role) {
                    guard canContinue, let children = element.value(kAXChildrenAttribute) as? [AXUIElement] else { break }
                    pending += (forward ? children.reversed() : children).map { ($0, outer ?? element) }
                    continue
                }
                guard attributes.role == kAXStaticTextRole, let run = element.value(kAXValueAttribute) as? NSString else { break }
                if (run as String).allSatisfy(\.isWhitespace) {
                    if !forward { prepend(run as String) }
                    edge = " "
                    continue
                }
                func bounds(_ range: NSRange) -> CGRect? { canContinue ? element.bounds(for: range) : nil }
                // Text beside a much larger number is in the lower part of the frame.
                guard let row = line(at: frame.midY, text: run, bounds: bounds)
                        ?? line(at: frame.minY + frame.height * 0.7, text: run, bounds: bounds),
                      forward ? row.location == 0 : NSMaxRange(row) == run.length else { break }
                let piece = run.substring(with: row), near = forward ? piece.first : piece.last
                let content = run.range(of: piece.trimmingCharacters(in: .whitespacesAndNewlines), options: .literal, range: row)
                guard content.length > 0, let rect = bounds(content),
                      (-2...pointed.rect.height * 0.9).contains(gap(rect, frame)) else { break }
                // Without a space, only the padding of a link or a style can part
                // two pieces of a sentence. Adjacent links are separate items.
                if edge?.isWhitespace != true, near?.isWhitespace != true, outer != inner || gap(rect, frame) > 0 {
                    guard canContinue, outer == nil || inner == nil, let box = (outer ?? inner)?.frame,
                          gap(box, outer == nil ? rect : frame) <= 0 else { break }
                }
                if !forward {
                    prepend(piece + (gap(rect, frame) > 2 ? Flow.space(between: near, and: edge) : ""))
                    if detail.measureWords {
                        words = CaptureLayout.selection(text: piece, range: row, visible: nil, deadline: deadline,
                                                        lineAt: { _ in nil }, bounds: bounds).words + words
                    }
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
                edge = forward ? piece.last : piece.first
                if row.length < run.length { break }
            }
        }
        guard frame != pointed.rect else { return passage }
        let head = prefix.drop(while: \.isWhitespace), offset = head.utf16.count, blank = prefix.utf16.count - offset
        var lines = passage.lines.dropFirst()
        var length = offset + NSMaxRange(pointed.range)
        while let next = lines.first, frame.minX...frame.maxX ~= next.rect.midX, TextBox.gapOnSameLine(frame, next.rect) != nil {
            length = offset + NSMaxRange(next.range)
            lines.removeFirst()
        }
        frame = frame.union(CGRect(x: frame.minX, y: top, width: 0, height: 0))
        let line = TextBox(range: NSRange(location: 0, length: length), rect: pointed.rect.union(frame.intersection(viewport)))
        words = words.filter { viewport.contains($0.rect) }.map { shifted($0, by: -blank) }
            + passage.words.map { shifted($0, by: offset) }
        var result = Passage(text: head + passage.text, words: Array(words.prefix(512)),
                             lines: [line] + lines.map { shifted($0, by: offset) })
        result.pointedCharacter = passage.pointedCharacter.map { $0 + offset }
        return result
    }

    private static func shifted(_ box: TextBox, by offset: Int) -> TextBox {
        TextBox(range: NSRange(location: box.range.location + offset, length: box.range.length), rect: box.rect)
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
                                         character: character, textFrom: value.substring(from:), visible: nil,
                                         lineAt: { visualLine(at: $0, text: value, in: element) },
                                         bounds: { element.bounds(for: visible($0, in: value)) })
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

    private static func visualLine(at index: Int, text: NSString, in element: AXUIElement) -> NSRange? {
        if let range = element.line(at: index) { return range }
        return row(from: index, text: text, bounds: element.bounds)?.range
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
    private static func visible(_ range: NSRange, in text: NSString) -> NSRange {
        let ink = CharacterSet.whitespacesAndNewlines.inverted
        let first = text.rangeOfCharacter(from: ink, range: range)
        guard first.length > 0 else { return NSRange(location: range.location, length: 0) }
        return first.union(text.rangeOfCharacter(from: ink, options: .backwards, range: range))
    }
}
