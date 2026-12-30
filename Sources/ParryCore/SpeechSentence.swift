import Foundation

/// Moves through a text by sentence, in any language.
enum SpeechSentence {
    /// Where the next sentence starts, or the one that contains `word`. From its first three words, it's the one before.
    static func start(in text: NSString, from word: NSRange, forward: Bool, language: String) -> Int? {
        let range = forward ? NSRange(word.location..<text.length) : NSRange(0..<NSMaxRange(word))
        var start: Int?
        // Foundation ends a sentence within “3. 10. 2025”, but not before the number or the name in “It grew. 2025 was good. eBay won.”
        let words = (text as String)
            .replacingOccurrences(of: #"([0-9])\.(\h[0-9]{1,2})\.(?=\h[0-9]{4})"#, with: "$1,$2,", options: .regularExpression)
            .replacingOccurrences(of: #"(\.[^\w\s]*\h+[^\w\s]*)(?:[0-9]|[a-z](?=[a-z]*[A-Z]))"#, with: "$1A", options: .regularExpression) as NSString
        words.enumerateSubstrings(in: range, options: forward ? .bySentences : [.bySentences, .reverse]) { _, range, _, stop in
            guard range.location != word.location || !forward, begins(range, in: text, language: language) else { return }
            if forward || start != nil || !hasJustBegun(at: range.location, in: text, before: word) { stop.pointee = true }
            start = range.location
        }
        return start ?? (forward ? nil : 0)
    }

    static func firstWord(in text: NSString, from start: Int) -> NSRange {
        var word = NSRange(location: start, length: 0)
        text.enumerateSubstrings(in: NSRange(start..<text.length), options: .byWords) { part, range, _, stop in
            guard part?.contains(where: { !$0.isWhitespace }) == true else { return }
            word = range
            stop.pointee = true
        }
        return word
    }

    private static func hasJustBegun(at start: Int, in text: NSString, before word: NSRange) -> Bool {
        var words = 0
        text.enumerateSubstrings(in: NSRange(start..<max(start, word.location)), options: [.byWords, .substringNotRequired]) { _, _, _, stop in
            words += 1
            if words == 3 { stop.pointee = true }
        }
        return words < 3
    }

    /// Foundation also ends a sentence at every line, an abbreviation, the number of an item and a quoted question.
    private static func begins(_ range: NSRange, in text: NSString, language: String) -> Bool {
        let start = range.location, sentence = text.substring(with: range)
        guard sentence.rangeOfCharacter(from: .alphanumerics) != nil else { return false }
        let before = text.substring(with: NSRange(max(0, start - 60)..<start))
        let breaks = before.reversed().prefix(while: \.isWhitespace).filter(\.isNewline).count
        let line = before.split(whereSeparator: \.isNewline).last ?? ""
        guard breaks < 2, let last = line.split(whereSeparator: \.isWhitespace).last else { return true }
        let words = line.split(whereSeparator: \.isWhitespace).suffix(2).map { $0.trimmingCharacters(in: SpeechPhrases.delimiters) }
        let next = (sentence.split(whereSeparator: \.isWhitespace).first ?? "").trimmingCharacters(in: SpeechPhrases.delimiters)
        if next.first?.isLowercase == true, breaks == 1 || "\"'”’»)]".contains(last.last ?? " ") { return false }
        if breaks == 0, line.wholeMatch(of: #/\s*[0-9]{1,3}[.)]\s*/#) != nil { return false }
        // A long line without an end goes on in the next one, unless that's an item of a list.
        if breaks == 1, line.utf16.count >= 45, line.firstMatch(of: #/[\p{Sentence_Terminal}…:：」』）]["'\p{Pi}\p{Pf}\p{Pe}]*\s*$/#) == nil,
           sentence.prefixMatch(of: #/[•◦‣▪●*-]\h|[0-9]{1,3}[.)]\h/#) == nil { return false }
        return !SpeechAbbreviation.continues(words.last ?? "", after: words.count > 1 ? words[0] : "", before: next, in: language)
    }
}
