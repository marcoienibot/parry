import Foundation

/// Corrects the ranges that some Mac voices report while they speak.
struct SpeechRanges {
    /// The text to give the voice.
    let text: String
    private let isAhead: Bool
    private let isPartial: Bool

    init(_ text: String = "", voice: String = "", language: String = "") {
        // On macOS 27.3, the Finnish voice Satu reports each word 17 bytes too far ahead.
        // Without spaces at the end, macOS would drop the last words.
        isAhead = voice.hasSuffix(".Satu")
        self.text = text + (isAhead ? String(repeating: " ", count: 24) : "")
        // Arabic and Hebrew voices often report part of a word, such as “הב” in “הביתה”, or the space after it.
        isPartial = ["ar", "he"].contains(language.prefix(2))
    }

    /// The words to highlight, or nil to keep the current one.
    func words(at range: NSRange) -> NSRange? {
        guard isAhead || isPartial else { return range }
        guard range.length > 0, let span = Range(range, in: text) else { return nil }
        var (start, end) = (span.lowerBound, span.upperBound)
        if isAhead {
            func back(_ index: String.Index) -> String.Index {
                text.utf8.index(index, offsetBy: -17, limitedBy: text.startIndex) ?? text.startIndex
            }
            start = back(start)
            end = max(back(end), text.index(after: start))
        }
        guard let first = text[start..<end].firstIndex(where: { !$0.isWhitespace }) else { return nil }
        let before = text[..<first].lastIndex(where: \.isWhitespace)
        let last = text[first..<end].lastIndex { !$0.isWhitespace } ?? first
        let after = text[last...].firstIndex(where: \.isWhitespace) ?? text.endIndex
        return NSRange((before.map(text.index(after:)) ?? text.startIndex)..<after, in: text)
    }
}
