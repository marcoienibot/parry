import Foundation

/// Corrects the ranges that some Mac voices report while they speak.
struct SpeechRanges {
    /// The text to give the voice.
    let text: String
    /// Where to continue if the voice stops after its last report, or nil before the first one.
    private(set) var next: Int?
    /// Whether the reports don't tell where to continue. Voices report the whole text for each word
    /// if it contains a sign such as “−”, and Satu loses its place around “%”.
    private(set) var isLost = false
    private let isAhead: Bool
    private let isPartial: Bool
    private let hasPercent: Bool
    private var wordEnd = 0

    init(_ text: String = "", voice: String = "", language: String = "") {
        // On macOS 27.3, the Finnish voice Satu reports each word 17 bytes too far ahead.
        // Without spaces at the end, macOS would drop the last words.
        isAhead = voice.hasSuffix(".Satu")
        hasPercent = isAhead && text.utf8.contains(UInt8(ascii: "%"))
        self.text = SpeechPhrases.hidingCitations(in: text) + (isAhead ? String(repeating: " ", count: 24) : "")
        // Arabic and Hebrew voices often report part of a word, such as “הב” in “הביתה”, or the space after it.
        isPartial = ["ar", "he"].contains(language.prefix(2))
    }

    /// Spaces and marks whose name a voice could say at the start of a text, but not inside it.
    static func isMark(_ character: Character) -> Bool {
        character.isWhitespace || ".,:;!?…。，、：；！？।،؛؟\"'“”„‘’«»()[]（）「」『』".contains(character)
    }

    /// The words to highlight, or nil to keep the current one.
    mutating func words(at range: NSRange) -> NSRange? {
        guard range.length > 0, let span = Range(range, in: text) else { return nil }
        isLost = range.length == text.utf16.count || hasPercent
        var (start, end) = (span.lowerBound, span.upperBound)
        if isAhead {
            func back(_ index: String.Index) -> String.Index {
                text.utf8.index(index, offsetBy: -17, limitedBy: text.startIndex) ?? text.startIndex
            }
            start = back(start)
            end = max(back(end), text.index(after: start))
        }
        let words = isAhead || isPartial ? wholeWords(in: text[start..<end]) : range
        if let words, !text[start..<end].allSatisfy(Self.isMark) {
            next = words.location
            wordEnd = NSMaxRange(words)
        } else {
            next = wordEnd
        }
        return words
    }

    private func wholeWords(in part: Substring) -> NSRange? {
        guard let first = part.firstIndex(where: { !$0.isWhitespace }) else { return nil }
        let before = text[..<first].lastIndex(where: \.isWhitespace)
        let last = part.lastIndex { !$0.isWhitespace } ?? first
        let after = text[last...].firstIndex(where: \.isWhitespace) ?? text.endIndex
        return NSRange((before.map(text.index(after:)) ?? text.startIndex)..<after, in: text)
    }
}
