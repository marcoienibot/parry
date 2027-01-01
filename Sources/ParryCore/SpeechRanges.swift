import Foundation

/// Corrects the ranges that some Mac voices report while they speak.
struct SpeechRanges {
    /// The text to give the voice.
    let text: String
    /// Where to continue if the voice stops after its last report, or nil before the first one.
    private(set) var next: Int?
    /// Whether the reports don't tell where to continue. Some voices report the whole text
    /// for each word, and Satu loses its place around “%”.
    private(set) var isLost = false
    private let isAhead: Bool
    private let isPartial: Bool
    private let hasPercent: Bool
    private var wordEnd = 0
    /// How many times a voice reported the whole text.
    private var count = 0

    // With any of these signs, Mac voices report the whole text for each word.
    // These are the spellings the voices already use, even “infinity” outside English.
    private static let signs: [Unicode.Scalar: String] = ["−": "-", "∕": "/", "∗": "*", "∙": "·", "∣": "|", "≠": "!=", "∞": "infinity"]
    private var offsets = [Int]()

    init(_ text: String = "", voice: String = "", language: String = "") {
        var text = text
        // On macOS 27.3, the Finnish voice Satu reports each word 17 bytes too far ahead.
        // Without spaces at the end, macOS would drop the last words.
        isAhead = voice.hasSuffix(".Satu")
        // It counts bytes, so the spaces of a reference mark have to be normal ones.
        if isAhead { text = text.replacingOccurrences(of: "\u{2005}", with: " ") }
        if text.unicodeScalars.contains(where: { Self.signs[$0] != nil }) {
            var spoken = "", offset = 0
            for scalar in text.unicodeScalars {
                if let spelling = Self.signs[scalar] {
                    spoken += spelling
                    offsets += repeatElement(offset, count: spelling.utf16.count)
                } else {
                    spoken.unicodeScalars.append(scalar)
                    offsets += offset..<(offset + scalar.utf16.count)
                }
                offset += scalar.utf16.count
            }
            if isAhead { offsets += offset..<(offset + 24) }
            text = spoken
        }
        hasPercent = isAhead && text.utf8.contains(UInt8(ascii: "%"))
        self.text = SpeechPhrases.hidingCitations(in: text) + (isAhead ? String(repeating: " ", count: 24) : "")
        // Arabic and Hebrew voices often report part of a word, such as “הב” in “הביתה”, or the space after it.
        isPartial = ["ar", "he"].contains(language.prefix(2))
    }

    /// Spaces and marks whose name a voice could say at the start of a text, but not inside it.
    static func isMark(_ character: Character) -> Bool {
        character.isWhitespace || ".,:;!?…。，、：；！？।،؛؟\"'“”„‘’«»()[]（）「」『』•·—".contains(character)
    }

    /// Drops the marks at the start, but not the one that touches a number in “.5”, “—5%” or “($45)”. A dash alone marks an empty cell.
    static func withoutMarks(_ text: Substring) -> Substring {
        let rest = text.allSatisfy { isMark($0) || "-–".contains($0) } ? "" : text.drop(while: isMark)
        guard let first = rest.first, first.isNumber || first.isCurrencySymbol,
              let mark = text[..<rest.startIndex].last, ".,—(".contains(mark) else { return rest }
        return text[text.index(before: rest.startIndex)...]
    }

    /// Where to end the part of a long text that starts here. Voices pause between two parts,
    /// so choose a place where they would pause anyway, if there is one.
    static func partEnd(in text: NSString, from start: Int, limit: Int = 50_000) -> Int {
        guard text.length - start > limit else { return text.length }
        let window = NSRange(location: start, length: limit)
        // A sentence can continue on the next line.
        let lines = text.replacingOccurrences(of: "\\v", with: " ", options: .regularExpression, range: window) as NSString
        for unit in [NSString.EnumerationOptions.bySentences, .byParagraphs, .byWords, .byComposedCharacterSequences] {
            var end = start
            // The last one may be incomplete, so leave it for the next part.
            (unit == .bySentences ? lines : text).enumerateSubstrings(
                in: window, options: [unit, .reverse, .substringNotRequired]) { _, last, _, stop in
                end = last.location
                stop.pointee = true
            }
            if unit == .byWords {
                // Keep a sign, a currency symbol and a decimal mark with their number.
                let before = NSRange(max(start, end - 16)..<end)
                let sign = text.range(of: "\\S*([\\p{S}\\p{Pd}]\\s?[.,]?|[.,])$", options: .regularExpression, range: before)
                if sign.length > 0 { end = text.rangeOfComposedCharacterSequence(at: sign.location).location }
            }
            if end > start { return end }
        }
        return start + limit
    }

    /// Where the cell that starts here ends, or where the next table starts. Voices would read a table without a pause.
    static func cellEnd(in text: NSString, from start: Int, limit: Int = 50_000) -> Int? {
        let window = NSRange(max(0, start - limit)..<min(text.length, start + limit))
        func cell(in range: NSRange) -> NSRange? {
            let match = text.range(of: SpeechPhrases.cell, options: .regularExpression, range: NSIntersectionRange(range, window))
            return match.length > 0 ? match : nil
        }
        let next = cell(in: NSRange(start + (text.character(at: start) == 9 ? 1 : 0)..<NSMaxRange(window))) // A cell can start with its tab.
        let row = text.lineRange(for: NSRange(location: start, length: 0)), end = NSMaxRange(row)
        if let next, next.location < end { return next.location }
        // Other text with a tab can go on in lowercase.
        if end < NSMaxRange(window), cell(in: row) != nil,
           text.range(of: "^\\p{Ll}", options: .regularExpression, range: NSRange(end..<text.length)).length == 0 { return end }
        return next.map { text.lineRange(for: $0).location }
    }

    /// The words to highlight, or nil to keep the current one.
    mutating func words(at range: NSRange) -> NSRange? {
        guard range.length > 0, let span = Range(range, in: text) else { return nil }
        if range.length == text.utf16.count { count += 1 }
        isLost = range.length == text.utf16.count || hasPercent
        var (start, end) = (span.lowerBound, span.upperBound)
        if isAhead {
            func back(_ index: String.Index) -> String.Index {
                text.utf8.index(index, offsetBy: -17, limitedBy: text.startIndex) ?? text.startIndex
            }
            start = back(start)
            end = max(back(end), text.index(after: start))
        }
        let reported = isAhead || isPartial ? wholeWords(in: text[start..<end]) : range
        let words = reported.map(original)
        if let words, !text[start..<end].allSatisfy(Self.isMark) {
            next = words.location
            wordEnd = NSMaxRange(words)
        } else {
            next = wordEnd
            // After a reference mark, voices report a period on its own. Nothing on the page matches it.
            if reported == NSRange(start..<end, in: text) { return nil }
        }
        return words
    }

    /// The word that is spoken now, if the voice reports the whole text for each one.
    var countedWord: NSRange? {
        var word: NSRange?, left = count
        guard left > 0 else { return nil }
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, range, _, stop in
            word = NSRange(range, in: text)
            left -= 1
            if left == 0 { stop = true }
        }
        return word.map(original)
    }

    /// Each UTF-16 unit of an expanded sign points back to the same character.
    private func original(_ range: NSRange) -> NSRange {
        offsets.isEmpty ? range : NSRange(offsets[range.location]...offsets[NSMaxRange(range) - 1])
    }

    private func wholeWords(in part: Substring) -> NSRange? {
        guard let first = part.firstIndex(where: { !$0.isWhitespace }) else { return nil }
        let before = text[..<first].lastIndex(where: \.isWhitespace)
        let last = part.lastIndex { !$0.isWhitespace } ?? first
        let after = text[last...].firstIndex(where: \.isWhitespace) ?? text.endIndex
        return NSRange((before.map(text.index(after:)) ?? text.startIndex)..<after, in: text)
    }
}
