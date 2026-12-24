import Foundation

struct SpeechPhrase {
    let text: String
    let range: NSRange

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
    private var first = true

    init(_ text: String = "") { remaining = text[...] }

    mutating func next() -> SpeechPhrase? {
        while let initial = remaining.first {
            if initial.isWhitespace {
                offset += remaining.removeFirst().utf16.count
                continue
            }
            let start = remaining.startIndex
            let end = boundary()
            let piece = remaining[start..<end]
            let text = String(piece).trimmingCharacters(in: .whitespacesAndNewlines)
            let range = NSRange(location: offset, length: text.utf16.count)
            remaining = remaining[end...]
            offset += piece.utf16.count
            if text.rangeOfCharacter(from: .alphanumerics) != nil {
                first = false
                return SpeechPhrase(text: text, range: range)
            }
        }
        return nil
    }

    private func boundary() -> String.Index {
        let limit = first ? 32 : 52
        var end = remaining.startIndex
        var lastBreak: String.Index?
        var cost = 0
        while end < remaining.endIndex {
            let current = remaining[end]
            end = remaining.index(after: end)
            // Digits and Han characters can expand to many more phonemes than letters.
            cost += current.isNumber || current.unicodeScalars.first?.properties.isIdeographic == true ? 3 : 1
            if current.isWhitespace && cost >= limit / 3 { lastBreak = end }
            if current.isNewline || "。！？".contains(current) ||
                (".!?;".contains(current) && (end == remaining.endIndex || remaining[end].isWhitespace)) ||
                (cost >= 22 && ",，:".contains(current)) { return end }
            if cost >= limit && end != remaining.endIndex {
                // Keep a short final word attached to the rest of the sentence.
                if first && remaining[end...].prefix(11).count <= 10 { continue }
                if remaining[end].isWhitespace { return end }
                return lastBreak ?? end
            }
        }
        return end
    }
}
