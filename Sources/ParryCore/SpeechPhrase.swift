import Foundation

struct SpeechPhrase {
    let text: String
    let range: NSRange

    /// Flatten hard wraps only for synthesis. Highlight offsets stay relative
    /// to the original text, including both UTF-16 units of a CRLF.
    var spokenText: String { String(text.map { $0.isNewline ? " " : $0 }) }

    /// The model emits an unaligned waveform. Estimate onsets using word length
    /// and punctuation, resetting the clock at each actual phrase boundary.
    var onsets: [(range: NSRange, fraction: Double)] {
        var marks: [(NSRange, Double)] = []
        var weight = 0.0
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { _, word, enclosed, _ in
            var span = NSRange(word, in: text)
            span.location += range.location
            marks.append((span, weight))
            weight += 2 + Double(text[word].count)
            if text[word.upperBound..<enclosed.upperBound].contains(where: { $0.isPunctuation }) {
                weight += 2
            }
        }
        if marks.isEmpty { return [(range, 0)] }
        return marks.map { ($0.0, $0.1 / weight) }
    }
}

/// Split on demand, so a long Select All doesn't block the main thread or
/// allocate an array of every phrase. Indices always advance by a whole character.
struct SpeechPhrases: Sequence, IteratorProtocol {
    private var remaining: Substring
    private var offset = 0
    private var budget = 36

    init(_ text: String = "") { remaining = text[...] }

    mutating func next() -> SpeechPhrase? {
        while let initial = remaining.first {
            if isSpace(initial) {
                offset += remaining.removeFirst().utf16.count
                continue
            }
            let end = boundary()
            var piece = remaining[..<end]
            let start = offset
            offset += piece.utf16.count
            remaining = remaining[end...]
            while let last = piece.last, isSpace(last) { piece.removeLast() }
            let text = String(piece)
            if text.rangeOfCharacter(from: .alphanumerics) != nil {
                // Inference for the next phrase overlaps this one's playback. Avoid
                // following a short phrase with a disproportionately expensive one.
                budget = Swift.min(40, Swift.max(24, text.reduce(0) { $0 + cost($1) } + 6))
                return SpeechPhrase(text: text, range: NSRange(location: start, length: text.utf16.count))
            }
        }
        return nil
    }

    private func isSpace(_ character: Character) -> Bool {
        character.isWhitespace || character == "\u{200B}"
    }

    // Digits and Han characters can expand to several phonemes each.
    private func cost(_ character: Character) -> Int {
        character.isNumber || character.unicodeScalars.first?.properties.isIdeographic == true ? 3 : 1
    }

    private func boundary() -> String.Index {
        var end = remaining.startIndex
        var clause: String.Index?
        var word: String.Index?
        var length = 0
        var lineBreak = false
        var afterTitle = false
        while end < remaining.endIndex {
            let current = remaining[end]
            end = remaining.index(after: end)
            length += cost(current)
            if isSpace(current) {
                if current.isNewline && lineBreak { return end }
                lineBreak = lineBreak || current.isNewline
                if !afterTitle && (word == nil || (budget / 3...budget).contains(length)) { word = end }
            } else {
                lineBreak = false
                afterTitle = false
                if "。！？।".contains(current) { return end }
                let atSpace = end == remaining.endIndex || isSpace(remaining[end])
                if atSpace && ".!?".contains(current) {
                    let token = remaining[..<end].split(whereSeparator: isSpace).last?.lowercased() ?? ""
                    afterTitle = ["dr.", "mr.", "mrs.", "ms.", "prof.", "e.g.", "i.e."].contains(token)
                    if !afterTitle && (length >= 10 || end == remaining.endIndex || remaining[end].isNewline) { return end }
                }
                if length >= budget / 3 && ("，；—".contains(current) || (atSpace && ",;:".contains(current))) {
                    clause = end
                }
            }
            // Look a few characters past the target for a natural ending.
            if length >= budget + 8 && end != remaining.endIndex {
                if let pause = clause ?? word { return pause }
                // Allow a long token to finish, but bound unbroken input.
                if length >= 52 { return end }
            }
        }
        return end
    }
}
