import CoreGraphics
import Foundation

/// Bounds are in global Quartz points (origin at the top left of the primary display).
/// Ranges are UTF-16 offsets into the passage, as used by Accessibility and AVSpeechSynthesizer.
public struct TextBox: Equatable, Sendable {
    public let range: NSRange
    public let rect: CGRect
    public init(range: NSRange, rect: CGRect) {
        self.range = range
        self.rect = rect
    }

    /// Two text runs may have different font sizes and either writing direction.
    /// Ignore a couple of points of rounding at a style boundary.
    static func gapOnSameLine(_ a: CGRect, _ b: CGRect) -> CGFloat? {
        let overlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        guard overlap > min(a.height, b.height) / 2 else { return nil }
        let gap = max(a.minX - b.maxX, b.minX - a.maxX)
        return gap <= 2 ? 0 : gap
    }

    static func areNeighbors(_ a: CGRect, _ b: CGRect) -> Bool {
        gapOnSameLine(a, b) == 0
    }
}

public struct Passage: Equatable, Sendable {
    public let text: String
    public let words: [TextBox]
    public let lines: [TextBox]
    public let isSelection: Bool
    /// Recognizes a selection that was read before. The passage can have more line breaks than the app's own text.
    package var selectionHash: Int?

    /// The elements to ask where the text is now. Empty if its boxes are all there is, as in an image.
    package var sources: [TextSource] = []
    /// The window that an image shows.
    var window: CGWindowID?

    // Resolved before web runs are joined.
    var pointedCharacter: Int?

    public init(text: String, words: [TextBox] = [], lines: [TextBox] = [], isSelection: Bool = false) {
        self.text = text
        self.words = words
        self.lines = lines
        self.isSelection = isSelection
        selectionHash = isSelection ? text.hashValue : nil
    }

    /// Prefer an exact box to a caret at a word boundary. Overlapping boxes or
    /// a host returning the whole line for a partial range need a native hit.
    func locatingWord(under point: CGPoint, fallback: Int? = nil) -> Passage {
        guard let line = lines.first else { return self }
        var result = self
        result.pointedCharacter = fallback.flatMap { NSLocationInRange($0, line.range) ? $0 : nil }
        // A glyph at a web wrap can span two rows.
        let boxes = words.filter {
            NSLocationInRange($0.range.location, line.range) && $0.rect.height <= line.rect.height * 1.5
                && ($0.range == line.range || !$0.rect.contains(line.rect))
        }
        guard let first = boxes.first, let last = boxes.last else { return result }
        // Allow the same vertical rounding as the row hit, without extending words into the gaps.
        // The signs of “"$45-65"” can be on both sides of it in a Hebrew line, so prefer the narrowest box.
        let hits = boxes.filter { $0.rect.insetBy(dx: 0, dy: -3).contains(point) }.sorted { $0.rect.width < $1.rect.width }
        // Chrome always answers with the element's first character.
        if hits.count != 1, let index = result.pointedCharacter, index > line.range.location { return result }
        // In a gap, take the word before it. Hebrew text can have English words, so compare the words on both sides.
        let left = boxes.filter { $0.rect.minX <= point.x }.max { $0.rect.minX < $1.rect.minX }
        let right = boxes.filter { $0.rect.maxX >= point.x }.min { $0.rect.maxX < $1.rect.maxX }
        let isRightToLeft = if let left, let right { left.range.location > right.range.location } else { first.rect.midX > last.rect.midX }
        let word = hits.first ?? (isRightToLeft ? right : left)
        result.pointedCharacter = word?.range.location ?? line.range.location
        return result
    }

    func shiftedSources(by offset: Int) -> [TextSource] {
        sources.map { source in
            var source = source
            source.start += offset
            return source
        }
    }

    /// Where a word starts, with the signs in front of it.
    static func start(ofWordAt location: Int, in text: String) -> Int {
        var start = location, prefix = String.Index(utf16Offset: start, in: text)
        // “1 000” with a no-break space is one number.
        if text[prefix...].first?.isNumber == true, let groups = text[..<prefix].suffix(40).firstRange(of: #/([0-9]+[\u{A0}\u{202F}])+$/#) {
            prefix = groups.lowerBound
            start = prefix.utf16Offset(in: text)
        }
        // Keep signs in “−5” and “$100”, but leave the hyphen in “well-known” behind.
        if text[prefix...].first?.isNumber == true, text[..<prefix].last?.isCurrencySymbol == true {
            let currency = ["US$", "R$"].first { text[..<prefix].hasSuffix($0) }
            text.formIndex(&prefix, offsetBy: -(currency?.count ?? 1))
            // In “$10–$20” the dash separates amounts, but “$” belongs to the second one.
            if let c = text[..<prefix].last, c.isPunctuation || c.isMathSymbol { start = prefix.utf16Offset(in: text) }
        }
        while let c = text[..<prefix].last, c.isPunctuation || c.isMathSymbol || c.isCurrencySymbol {
            text.formIndex(before: &prefix)
        }
        if text[..<prefix].last?.isWhitespace != false { start = prefix.utf16Offset(in: text) }
        return start
    }

    /// Resolve the word after joining web runs. A style change can split one
    /// word into several boxes, and a preceding link can shift all the offsets.
    package func startingAtPointedWord() -> Passage {
        guard !isSelection, let line = lines.first, let index = pointedCharacter,
              NSLocationInRange(index, line.range) else { return self }
        let source = text as NSString
        var start = 0
        source.enumerateSubstrings(in: line.range, options: [.byWords, .substringNotRequired]) { _, range, _, stop in
            stop.pointee = ObjCBool(range.location > index)
            // The index can be on the “$” of “$100”.
            if range.location <= index || Self.start(ofWordAt: range.location, in: text) <= index { start = range.location }
        }
        if source.character(at: index) == 0x2005 { start = index } // On a reference mark
        start = Self.start(ofWordAt: start, in: text)
        guard start > 0 else { return self }
        // Keep the entire first row's rectangle for line highlighting and dwell
        // suppression. Only the text and its UTF-16 offsets change.
        func rebased(_ box: TextBox) -> TextBox? {
            let end = NSMaxRange(box.range) - start
            let location = max(0, box.range.location - start)
            guard end > location else { return nil }
            return TextBox(range: NSRange(location: location, length: end - location), rect: box.rect)
        }
        var result = Passage(text: source.substring(from: start), words: words.compactMap(rebased), lines: lines.compactMap(rebased))
        result.sources = shiftedSources(by: -start)
        result.window = window
        return result
    }

    /// Whether the highlight can mark a place, or also covers another window there. The image has all rows of its window.
    @MainActor package func isUncovered(at rect: CGRect, windowAt: (CGPoint) -> CGWindowID? = TextCapture.window) -> Bool {
        let edge = min(2, rect.width / 4)
        return window == nil || [rect.minX + edge, rect.midX, rect.maxX - edge].allSatisfy {
            windowAt(CGPoint(x: $0, y: rect.midY)) == window
        }
    }
}
