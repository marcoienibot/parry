import ApplicationServices
import Foundation

/// PDFKit answers a hit test with the document. Its text elements have places, but can leave out
/// whole sentences around links. Only the page has the text in reading order.
enum CapturePDF {
    static func isDocument(_ element: AXUIElement) -> Bool {
        element.value(kAXSubroleAttribute) as? String == "AXSharedDocumentContainer"
    }

    // Asking for AXNextContentSibling scrolls PDFKit to that page.
    private static func pages(in document: AXUIElement, from index: Int, count: Int = 8) -> [AXUIElement] {
        var raw: CFArray?
        guard (try? CaptureAccessibility.checkTime()) != nil,
              AXUIElementCopyAttributeValues(document, kAXChildrenAttribute as CFString, index, count, &raw) == .success
        else { return [] }
        return raw as? [AXUIElement] ?? []
    }

    private static func visiblePages(in document: AXUIElement) -> [AXUIElement] {
        // PDFKit can leave the visible list empty until someone asks for a page.
        // Hidden pages can report the same positions as the visible one.
        _ = pages(in: document, from: 0, count: 1)
        return document.value(kAXVisibleChildrenAttribute) as? [AXUIElement] ?? []
    }

    static func pointed(at point: CGPoint, in document: AXUIElement, detail: CaptureDetail) -> CaptureResult? {
        guard let page = visiblePages(in: document).first(where: { $0.frame?.contains(point) == true }),
              var number = page.value("AXPageIndex") as? Int else { return nil }
        let text = NSMutableString(capacity: 0)
        var sources = [TextSource](), head: Passage?, start = 0
        var batch = [page], pagesRead = [Range<Int>]()
        while let current = batch.popLast(), current.role == "AXPage", current.value("AXPageIndex") as? Int == number {
            guard (try? current.isProtected) == false else {
                if head == nil { return .blocked }
                break
            }
            guard let string = pageText(current) else { break }
            if text.length > 0 { text.append("\n\n") }
            let offset = text.length
            text.append(string)
            pagesRead.append(offset..<text.length)
            // PDFKit replaces wraps with spaces on the page, but leaves them in the text elements.
            let flat = NSMutableString(string: string.replacingOccurrences(of: "\n", with: " "))
            var end = 0
            let covered = walk(current) { element, role, frame in
                // A form field can sit between two labels in one text element.
                guard role == kAXStaticTextRole else {
                    return current == page && role != kAXImageRole && frame?.contains(point) == true
                }
                guard head == nil ? frame?.contains(point) != false : !sources.isEmpty,
                      let run = element.value(kAXValueAttribute) as? String, !run.isEmpty else { return false }
                if head == nil {
                    guard let line = pointedLine(at: point, in: element, text: run as NSString, detail: detail) else { return false }
                    head = line
                }
                let match = run.replacingOccurrences(of: "\n", with: " ")
                guard let place = unique(match, in: flat, after: end) else { return false }
                end = NSMaxRange(place)
                let location = offset + place.location
                if sources.isEmpty, let head { start = location + head.sources[0].location }
                sources.append(TextSource(element: element, text: run, location: 0, start: location, pdfPage: current))
                return false
            }
            if covered { return .blocked }
            guard !sources.isEmpty, text.length - start < (detail.isHover ? 20_000 : 200_000) else { break }
            number &+= 1
            if batch.isEmpty { batch = pages(in: document, from: number).reversed() }
        }
        guard var head else { return nil }
        // A repeated heading still has a line, even when we can't tell where to continue.
        if sources.isEmpty {
            head.sources[0].pdfPage = page
            return .found(head)
        }
        let joined = join(text, pages: pagesRead, from: start, sources: &sources)
        var result = Passage(text: joined, lines: head.lines)
        result.pointedCharacter = head.pointedCharacter
        result.sources = sources
        return .found(result)
    }

    // Every element shares the selection's text. Only the selected ones have local ranges.
    static func selection(_ text: String, in document: AXUIElement) -> [TextSource] {
        let selected = NSMutableString(string: text)
        var sources = [TextSource](), end = 0
        for page in visiblePages(in: document) {
            guard page.role == "AXPage", (try? page.isProtected) == false else { break }
            let done = walk(page) { element, role, _ in
                // AXSelectedTextRange alone can be just the first of several disjoint ranges.
                guard role == kAXStaticTextRole, let ranges = element.value(kAXSelectedTextRangesAttribute) as? [CFTypeRef],
                      ranges.count == 1, let range = axRange(ranges[0]), range.length > 0,
                      let part = try? element.string(in: range, of: { nil }),
                      let place = unique(part, in: selected, after: end) else { return false }
                sources.append(TextSource(element: element, text: part, location: range.location, start: place.location,
                                          attribute: kAXSelectedTextAttribute, pdfPage: page))
                end = NSMaxRange(place)
                return end == selected.length
            }
            if done { break }
        }
        guard let current = document.value(kAXSelectedTextAttribute) as? String, current.utf16.elementsEqual(text.utf16) else { return [] }
        return sources
    }

    private static func unique(_ part: String, in text: NSString, after end: Int) -> NSRange? {
        let place = text.range(of: part, options: .literal)
        guard place.length > 0, place.location >= end,
              text.range(of: part, options: [.literal, .backwards]) == place else { return nil }
        return place
    }

    // The difference between a printed page number and its index stays the same across a run.
    private static func running(_ line: String, on index: Int) -> String? {
        // “Step 2” and “Invoice 2” are what the page is about.
        guard line.count < 150, !line.contains(#/\t| {2}|[.?!:;-]$|^(?!(?i:page|pagina|página|seite) )\p{L}+ \d+$/#) else { return nil }
        let roman = "i ii iii iv v vi vii viii ix x xi xii xiii xiv xv xvi xvii xviii xix xx".split(separator: " ")
        if let n = roman.firstIndex(of: line[...]) { return "roman \(n - index)" }
        if let digits = line.range(of: #"^[0-9]{1,6}(?= |$)|(?<= )[0-9]{1,6}(?=(?:(?: */ *| of )[0-9]+)?$)"#, options: .regularExpression),
           let n = Int(line[digits]) { return line.replacingCharacters(in: digits, with: "#\(n - index)") }
        // Leave possible column labels and repeated prose in place.
        return line.first?.isUppercase == true && line.contains(#/ \p{Ll}|[^\p{L}] /#) ? line : nil
    }

    static func join(_ original: NSString, pages: [Range<Int>], from start: Int, sources: inout [TextSource]) -> String {
        // An edge must be a separate line both on the page and after restoring wraps.
        let text = NSMutableString(string: original as String)
        for source in sources { text.replaceCharacters(in: NSRange(source.spoken), with: source.text) }
        var body = pages
        for top in [true, false] {
            let lines = pages.map { text.lineRange(for: NSRange(location: top ? $0.lowerBound : $0.upperBound - 1, length: 0)) }
            var last = [String: Int]()
            for (i, line) in lines.enumerated() {
                let edge = text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
                guard line.length < pages[i].count, let key = running(edge, on: i),
                      original.lineRange(for: NSRange(location: line.location, length: 0)) == line,
                      let old = last.updateValue(i, forKey: key), i - old <= 2 else { continue }
                // A title is read once, on its first page.
                for j in key == edge ? [i] : [old, i] where lines[j].location > start {
                    let lo = top ? NSMaxRange(lines[j]) : body[j].lowerBound
                    let hi = top ? body[j].upperBound : lines[j].location - 1
                    if max(lo, start) < hi { body[j] = lo..<hi }
                }
            }
        }
        let result = NSMutableString(capacity: text.length)
        var kept = [TextSource](), n = 0
        for (i, page) in pages.enumerated() {
            let range = max(start, body[i].lowerBound)..<body[i].upperBound
            let part = text.substring(with: NSRange(range))
            if i > 0 {
                let more = part.first?.isLowercase == true && ![".", "!", "?"].contains(where: result.hasSuffix)
                result.append(more ? "\n" : "\n\n")
            }
            while n < sources.count, sources[n].start < page.upperBound {
                let source = sources[n], cut = source.part(range)
                n += 1
                if cut.length == 0 { continue }
                kept.append(TextSource(element: source.element, text: (source.text as NSString).substring(with: cut), location: source.own(cut).location,
                                       start: result.length + max(0, source.start - range.lowerBound), pdfPage: source.pdfPage))
            }
            result.append(part)
        }
        sources = kept
        return result as String
    }

    private static func pageText(_ page: AXUIElement) -> String? {
        guard let count = page.value(kAXNumberOfCharactersAttribute) as? Int, (1...65_536).contains(count) else { return nil }
        var range = CFRange(location: 0, length: count)
        guard let parameter = AXValueCreate(.cfRange, &range),
              let text = page.value(kAXAttributedStringForRangeParameterizedAttribute, parameter) as? NSAttributedString,
              text.length == count else { return nil }
        // PDFKit can represent a scan with just an object replacement character.
        let string = text.string
        return string.contains { !$0.isWhitespace && $0 != "\u{FFFC}" } ? string : nil
    }

    private static func walk(_ page: AXUIElement, until stop: (AXUIElement, String, CGRect?) -> Bool) -> Bool {
        var pending = [page], seen = Set<AXUIElement>()
        while let element = pending.popLast(), seen.count < 16_384, (try? CaptureAccessibility.checkTime()) != nil {
            guard seen.insert(element).inserted, let attributes = try? element.pageAttributes() else { continue }
            if attributes.role == "AXPage" || CapturePage.containers.contains(attributes.role) {
                if let children = element.value(kAXChildrenAttribute) as? [AXUIElement] {
                    pending.append(contentsOf: children.reversed())
                }
            } else if stop(element, attributes.role, attributes.frame) { return true }
        }
        return false
    }

    // AXRangeForPosition can return an enormous range starting at zero, even on a later line.
    private static func pointedLine(at point: CGPoint, in element: AXUIElement, text: NSString, detail: CaptureDetail) -> Passage? {
        var start = 0, closest = CGFloat.infinity, best: (NSRange, CGRect)?
        while start < text.length, (try? CaptureAccessibility.checkTime()) != nil {
            let line = text.lineRange(for: NSRange(location: start, length: 0))
            start = NSMaxRange(line)
            let ink = CapturePage.visible(line, in: text)
            guard ink.length > 0, let box = element.bounds(for: ink), box.insetBy(dx: -3, dy: -3).contains(point) else { continue }
            let distance = box.width < box.height ? abs(box.midX - point.x) : abs(box.midY - point.y)
            if box.contains(point) { best = (ink, box); break }
            if distance < closest { closest = distance; best = (ink, box) }
        }
        guard let (ink, box) = best else { return nil }
        let line = CaptureLayout.singleLine(text: text.substring(with: ink), start: ink.location, frame: box,
                                            detail: detail, in: element, bounds: element.bounds)
        return detail.startAtWord ? line.locatingWord(under: point) : line
    }
}
