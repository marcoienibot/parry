import Foundation

/// Where a phrase ends, which decides how long to pause after it.
enum SpeechBreak {
    case word, clause, sentence
}

struct SpeechPhrase {
    let text: String
    let range: NSRange
    var end = SpeechBreak.sentence
    /// The speed it was rendered at.
    var speed = 1.0
    /// Whether a long sentence was cut right before or after this part.
    var isCut = (start: false, end: false)
    var itemNumber: Int?

    /// Flatten hard wraps and rewrite what eSpeak misreads only for synthesis. Highlight offsets
    /// stay relative to the original text, including both UTF-16 units of a CRLF.
    func spokenText(for voice: SpeechVoice) -> String {
        // The helper rejects more than 4096 bytes.
        let original = String(text.map { $0.isNewline ? " " : $0 }), limit = 4096
        guard original.utf8.count <= limit else { return original }
        let language = String(voice.phonemizer.prefix(2))
        let dates = SpeechNumber.dates(in: text, locale: voice.language, isCut: isCut)
        // A soft hyphen only marks a wrap. A hard one may belong to a compound.
        var joined = dates.replacing(#/\u{AD}\R\h*/#, with: "")
        // A reference mark on a web page leaves these spaces. “1905 ,” is still a year, and Mandarin would pause.
        joined = joined.replacing(#/\u{2005}+(?=[,.;:!?)”»…।，。；：！？、）]|\p{Han})/#, with: "")
        if ["it", "es", "pt"].contains(language) {
            // Keep tabs, line breaks, telephone numbers and standards such as “EN 301 549” separate.
            let groups = #/(^|[\p{Zs}("“])([1-9][0-9]{0,2}(?:\p{Zs}[0-9]{3}){1,4})(?![0-9]|\p{Zs}[0-9])/#
            let quantity = #/(?:,[0-9]+)?\p{Zs}(?:d[ei]\p{Zs})?(?:euros?|EUR|€|m|km|metros?|metri|abitanti|habitantes|persone|personas|pessoas|dólares)\b/#
            joined = joined.replacing(groups) { match in
                let digits = match.2.filter(\.isNumber)
                let before = joined[..<match.range.lowerBound], after = joined[match.range.upperBound...]
                guard !before.contains(#/(?:[+0-9]|\bEN)$/#), !(isCut.start && match.1.isEmpty), !(isCut.end && after.isEmpty),
                      !match.2.contains(" ") && digits.count < 9 || after.prefixMatch(of: quantity) != nil
                else { return String(match.0) }
                return match.1 + digits
            }
        }
        if voice.language.hasPrefix("en") {
            let suffix = #/(\p{Ll})[-\u{2010}]\R\h*(?=(?:(?:[ct]?a)?tions?|tional|(?:ern)?ments?|ings?|ers?|ly|ness|ity|able|ible|ence|ance|ish|al|sions?|tures?)\b)/#
            joined = joined.replacing(suffix) { String($0.1) }
        }
        // Go line by line, like the splitter: “B. London” may be a new item, not the end of a name.
        let lines = joined.split(whereSeparator: \.isNewline).map { line in
            let words = line.split { $0.isWhitespace }.map(String.init)
            let bare = [""] + words.map { $0.trimmingCharacters(in: SpeechPhrases.delimiters) } + [""]
            let line = words.enumerated().map { index, word in
                SpeechAbbreviation.spoken(word, after: bare[index], before: bare[index + 2], in: language) ?? word
            }.joined(separator: " ")
            // A leading “>” can quote mail, and a hyphen can start a list.
            return voice.language == "zh-CN" ? line : SpeechNumber.signs(in: line, language: language, isCut: isCut)
        }
        var spoken = lines.joined(separator: " ")
        // Keep the marker out of the body's number rules, especially in Mandarin.
        let number = itemNumber.map(String.init)
        if let number { spoken = String(spoken.dropFirst(number.count + 1).drop(while: \.isWhitespace)) }
        // eSpeak drops an ellipsis and a long dash along with the space around them.
        if voice.language == "zh-CN" {
            // Mandarin needs its own comma. A mark beside a curly quote is read as an English word, like “colon”.
            // It would also read “100，200” as one number, so keep quoted numbers and ranges apart.
            spoken = spoken.replacing(#/”([，,]?)(?=“?[0-9])|”(?=“)/#) { ($0.1 ?? "") + " " }.filter { !"“”".contains($0) }
            spoken = spoken.replacing(#/([0-9]\s?[…—]++(?=\s?(?:US\$|[$€£¥￥])?\s?[0-9]))|[…—]++(?=[^。！？])/#) { $0.1 ?? "，" }
            spoken = spoken.replacing(#/(\p{Ideographic})：(?=\P{Ideographic})/#) { $0.1 + "，" }
            spoken = SpeechMandarin.spoken(spoken, isCut: isCut)
        } else {
            // Without a space, as in “1...5” or a URL, the dots aren't a pause.
            spoken = spoken.replacing(#/\s*(?:…+|\.{3,}+)\s+(?![.,;:!?])/#, with: ", ").replacing(#/\s*—+\s*/#, with: " – ")
            // Many people type “Rome - the city” or “Rome -- the city”. But “x - y”, “12 - x” and “5 - 3” can be sums.
            if !text.contains(where: { "=<>".contains($0) }) {
                let hyphen = #"(?<=[^\d\s]{2}) --? (?=[^\p{L}\d\s]?\p{L})|(?<=\S) --? (?=[^\p{L}\d\s]?\p{L}{2})"#
                spoken = spoken.replacingOccurrences(of: hyphen, with: " – ", options: .regularExpression)
            }
            spoken = SpeechNumber.spoken(spoken, in: language, isCut: isCut)
            spoken = SpeechNumber.measurements(in: spoken, locale: voice.language, isCut: isCut)
            // eSpeak says “è” like “e”, so “Roma è bella” would sound like “Roma e bella”. “E'” is typed for “È”.
            if language == "it" { spoken = spoken.replacing(#/(^|[\s(“"«]|c['’])(?:è|e['’]) /#.ignoresCase()) { $0.1 + "èh " } }
        }
        if let number {
            let prefix = voice.language == "zh-CN" ? SpeechMandarin.spoken("第" + number, isCut: (false, false)) + "，" : number + ", "
            spoken = prefix + spoken
        }
        // eSpeak cuts a name short before anything but a space, as in “🎉🎉” or “❤️”. Like Mac voices, count three or more.
        spoken = spoken.replacing(#/([^\x00-\x7F])\1*/#) { run in
            guard let emoji = run.1.first, emoji.isNamedEmoji else { return String(run.0) }
            let count = run.0.count, scalars = emoji.unicodeScalars.filter { $0 != "\u{FE0F}" && !$0.properties.isEmojiModifier }
            let name = " " + String(String.UnicodeScalarView(scalars)) + " "
            return count < 3 ? String(repeating: name, count: count) : " \(count)\(name)"
        }.split(separator: " ").joined(separator: " ")
        return spoken.utf8.count > limit ? original : spoken
    }

    func onsets(for voice: SpeechVoice) -> [(range: NSRange, fraction: Double)] {
        let words = SpeechNumber.dates(in: text, locale: voice.language, isCut: isCut, forHighlight: true)
        return SpeechPhrase(text: words, range: range).onsets
    }

    /// The model emits an unaligned waveform. Estimate onsets using word length
    /// and the punctuation between words, as fractions of the time spent speaking.
    var onsets: [(range: NSRange, fraction: Double)] {
        var marks: [(NSRange, Double)] = []
        // The names of the emoji before the first word, such as “three party popper”, take about 15 letters each.
        var weight = 15.0 * Double(Set(text.prefix { !$0.isLetter && !$0.isNumber }.filter(\.isNamedEmoji)).count)
        var total = 0.0
        // A digit takes about as long to say as five letters. In Mandarin, it's one or two syllables,
        // and each character is one.
        let digit = text.unicodeScalars.contains { $0.properties.isIdeographic } ? 2.0 : 5
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { _, word, enclosed, _ in
            if text[word].contains(where: { !$0.isWhitespace }) { // Mandarin also has spaces as words.
                var span = NSRange(word, in: text)
                span.location += range.location
                marks.append((span, weight))
                total = weight + text[word].unicodeScalars.reduce(1) { $0 + ($1.properties.numericType == .decimal ? digit : 1) }
                weight = total
            }
            let gap = text[word.upperBound..<enclosed.upperBound]
            if gap.contains(where: { $0.isPunctuation && !"-\u{2010}\u{2011}".contains($0) }) { // Not hyphens.
                weight += 4
            }
        }
        if marks.isEmpty { return [(range, 0)] }
        return marks.map { ($0.0, $0.1 / total) }
    }
}

private extension Character {
    /// Whether it’s an emoji that eSpeak has a name for. Its list ends with Unicode 11. It reads “1️⃣” and “❗” as “1” and “!”.
    var isNamedEmoji: Bool {
        guard let first = unicodeScalars.first, first.properties.isEmoji, !first.properties.isEmojiModifier,
              !"#*0123456789❗❓❕❔‼⁉".unicodeScalars.contains(first), let age = first.properties.age, age.major < 12 else { return false }
        return first.properties.isEmojiPresentation || unicodeScalars.contains("\u{FE0F}")
    }
}

/// Split on demand, so a long Select All doesn't block the main thread or
/// allocate an array of every phrase. Indices always advance by a whole character.
struct SpeechPhrases: Sequence, IteratorProtocol {
    static let delimiters = CharacterSet(charactersIn: "\"'“”‘’«»()[]")
    private static let citations = #/(?:\[[1-9][0-9]{0,2}\]){1,8}(?=\s|$)/#
    private static let labels = #/(?:ref|réf|eq|fig|sec|vol|no|ch)s?|pp?|cf|vs|g/#
    private var remaining: Substring
    private var offset = 0
    private let startsLine: Bool
    // Keep ordinary sentences intact. Only use the shorter, adaptive word
    // target when a long run has no sentence or clause break.
    private let sentenceLimit = 120
    private var wordTarget = 80
    private let language: String
    private var isCut = false
    private var nextItem: Int?
    private static let number = #/([1-9][0-9]{0,2})[.)]\h/#

    /// `language` is the two-letter code of the phonemizer. It decides which abbreviations are words.
    /// `offset` is where the text starts in the one that is read, and `startsLine` whether that's known to be the start of a line.
    init(_ text: String = "", language: String = "en", offset: Int = 0, startsLine: Bool = false) {
        remaining = Self.hidingCitations(in: text, with: "\u{2028}")[...]
        self.language = language
        self.offset = offset
        self.startsLine = startsLine
    }

    /// Keep word offsets in UTF-16 and Mac voice offsets in UTF-8. A line separator also
    /// keeps Kokoro from treating “Saturn V.[45] Seeing this” as the name “V. Seeing”.
    static func hidingCitations(in text: String, with first: String = " ") -> String {
        let text = hidingPhonetics(in: text)
        var result = "", start = text.startIndex
        let bytes = text.utf8
        for i in bytes.indices where bytes[i] == UInt8(ascii: "[") && i > start {
            let last = bytes[bytes.index(before: i)], next = bytes.index(after: i)
            guard last == UInt8(ascii: ".") || last >= 128, next < bytes.endIndex,
                  (UInt8(ascii: "1")...UInt8(ascii: "9")).contains(bytes[next]) else { continue }
            let stop = text.index(before: i)
            guard ".。।".contains(text[stop]), let mark = text[i...].prefixMatch(of: citations)?.0,
                  let c = text[..<stop].last(where: { !"\"'”’)%»]".contains($0) }), c.isLetter || c.isNumber else { continue }
            // In “see Fig.[2]” or “e.g.[2]” the number is part of the sentence.
            let word = text[..<stop].reversed().prefix(5).prefix { $0.isLetter }
            if String(word.reversed()).lowercased().wholeMatch(of: labels) != nil { continue }
            result += text[start..<i]
            result += first + String(repeating: " ", count: mark.utf8.count - 1)
            start = mark.endIndex
        }
        return start == text.startIndex ? text : result + text[start...]
    }

    mutating func next() -> SpeechPhrase? {
        while let initial = remaining.first {
            if isSpace(initial) {
                offset += remaining.removeFirst().utf16.count
                continue
            }
            let item = itemNumber(in: remaining)
            if let item { nextItem = item + 1 }
            let wasCut = isCut, end = boundary(item: item)
            var piece = remaining[..<end]
            let start = offset
            offset += piece.utf16.count
            remaining = remaining[end...]
            var newlines = 0
            while let last = piece.last, isSpace(last) {
                if last.isNewline { newlines += 1 }
                piece.removeLast()
            }
            let text = String(piece)
            if text.rangeOfCharacter(from: .alphanumerics) != nil || text.contains(where: \.isNamedEmoji) {
                // Shorter playback leaves less time to prepare the next phrase.
                // Count about two letters per hidden character, so a cut doesn't move into a name.
                let extra = remaining.first == "\u{2028}" ? remaining.dropFirst().prefix(40).prefix { $0 == " " }.count * 2 : 0
                let length = text.reduce(extra) { $0 + measure($1).weight }
                wordTarget = Swift.min(96, Swift.max(48, length + 24))
                let pause = newlines == 1 && !isCut ? SpeechBreak.clause : punctuation(endingAt: text)
                return SpeechPhrase(text: text, range: NSRange(location: start, length: text.utf16.count),
                                    end: newlines > 1 ? .sentence : pause,
                                    isCut: (wasCut, isCut), itemNumber: item)
            }
        }
        return nil
    }

    private func isSpace(_ character: Character) -> Bool {
        character.isWhitespace || character == "\u{200B}"
    }

    /// Voices spell “[ˈlɪzbən]” and “/ˈlɪzbən/” sign by sign. Single sounds such as “[ə]” stay, and so does a text without other words.
    private static func hidingPhonetics(in text: String) -> String {
        let result = NSMutableString(string: text), sign = "[\u{250}-\u{2AF}ˈˌː]"
        // At the start of a part, Mac voices don't get the “[”.
        let spelling = #"(?:\[|\A)(?=[^\[\]\v]{4,80}\])[^\]]*?\#(sign)[^\]]*\]|(?<![^\s(（:：])/(?=[^/\[\]\v]{4,80}/)[^/]*?\#(sign)[^/]*/(?![^\s\p{P}]|/)"#
        for match in try! NSRegularExpression(pattern: spelling).matches(in: text, range: NSRange(0..<result.length)) {
            result.replaceCharacters(in: match.range, with: String(repeating: " ", count: match.range.length))
        }
        return result.rangeOfCharacter(from: .alphanumerics).length > 0 ? result as String : text
    }

    // Digits and Han characters can expand to several phonemes each.
    private func measure(_ character: Character) -> (weight: Int, isIdeographic: Bool) {
        let isIdeographic = character.unicodeScalars.first?.properties.isIdeographic == true
        let weight = character.isNumber || isIdeographic ? 3 : 1
        return (Swift.max(weight, character.unicodeScalars.count), isIdeographic)
    }

    private func punctuation(endingAt text: String) -> SpeechBreak {
        guard let mark = text.trimmingCharacters(in: Self.delimiters).last else { return .word }
        return ".!?。！？।॥".contains(mark) ? .sentence : ",;:，；：、—–…".contains(mark) ? .clause : .word
    }

    /// The word ending a possible sentence, and the one before it. A word on the line above
    /// isn't a first name: “A. Paris” and “B. London” can be items in a list.
    private func sentenceWords(endingAt end: String.Index) -> (previous: String, last: String)? {
        let line = remaining[..<end].split(whereSeparator: \.isNewline).last ?? ""
        let words = line.split(whereSeparator: isSpace).suffix(2)
            .map { $0.trimmingCharacters(in: Self.delimiters) }
        guard let last = words.last, let mark = last.last, ".!?".contains(mark) else { return nil }
        return (words.count > 1 ? words[0] : "", last)
    }

    /// Hard wraps continue in lowercase. A capital or a number on a new line is more likely a new item.
    private func word(after end: String.Index) -> String {
        // One character can hold thousands of combining marks, so count scalars.
        let rest = Substring(remaining[end...].unicodeScalars.prefix(48))
        let word = rest.drop(while: isSpace).prefix { !isSpace($0) }.trimmingCharacters(in: Self.delimiters)
        let wrapped = rest.prefix(while: isSpace).contains { $0.isNewline }
        return wrapped && word.first?.isLowercase != true ? "" : word
    }

    /// “See Figure\n1.” is a hard wrap. After a blank line, a numbered list goes on only with its next item.
    private mutating func itemNumber(in line: Substring) -> Int? {
        let before = line.base[..<line.startIndex]
        func nonblank(_ c: Character) -> Bool { !c.isWhitespace || c.isNewline && c != "\u{2028}" }
        let last = before.lastIndex(where: nonblank)
        if let last, !before[last].isNewline { return nil }
        let previous = last.flatMap { before[..<$0].last(where: nonblank) }
        let n = line.first?.isNumber == true ? line.prefixMatch(of: Self.number).flatMap { Int($0.1) } : nil
        if previous?.isNewline == true, n != nextItem { nextItem = nil }
        guard let n else { return nil }
        return previous == nil || n == nextItem || n == 1 && (previous == ":" || previous?.isNewline == true) ? n : nil
    }

    private mutating func startsItem(_ rest: Substring) -> Bool {
        let line = rest.drop { $0 == " " || $0 == "\t" }
        guard let first = line.first else { return false }
        if "•◦‣▪●*-".contains(first), let next = line.dropFirst().first { return next.isWhitespace && !next.isNewline }
        return first.isNumber && itemNumber(in: line) != nil
    }

    /// Whether `line` is a heading or an item that ends without a mark. In a wrapped text, the first word of `next`
    /// wouldn't fit on it. Letters differ in width, so allow for a fifth. Nobody wraps at 20 letters.
    /// “King Louis” goes on with “XIV”, and “€5” with “Million”.
    static func isShort(_ line: some StringProtocol, before next: some StringProtocol) -> Bool {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines), next = next.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = line.trimmingCharacters(in: delimiters).last, !last.isPunctuation,
              next.trimmingCharacters(in: delimiters).first?.isUppercase == true else { return false }
        return line.count + next.prefix { !$0.isWhitespace }.count < Swift.max(20, next.count * 4 / 5)
            && next.range(of: #"^([VX]|[IVXLC]{2,}|([MB]|Tr)illi(on|ard)\p{L}*)\b"#, options: .regularExpression) == nil
    }

    private mutating func boundary(item: Int?) -> String.Index {
        isCut = false
        var end = remaining.startIndex
        var sentence: String.Index?
        var clause: String.Index?
        var word: String.Index?
        var length = 0
        var wordLength = 0
        var tokenLength = 0
        var lineBreak = false
        var keepTogether = false
        while end < remaining.endIndex {
            let current = remaining[end]
            end = remaining.index(after: end)
            let (weight, isIdeographic) = measure(current)
            length += weight
            if isSpace(current) {
                if current.isNewline, lineBreak || startsItem(remaining[end...]) { return end }
                if current.isNewline, let last = remaining[..<end].dropLast().last, "-\u{2010}\u{AD}".contains(last) {
                    keepTogether = true
                } else if current.isNewline {
                    let text = remaining.base, last = remaining.index(before: end), line = text.lineRange(for: last..<last)
                    // A reading can start at any word of a line, which only looks short then.
                    if startsLine || line.lowerBound > text.startIndex,
                       Self.isShort(text[line], before: text[text.lineRange(for: end..<end)]) { return end }
                }
                lineBreak = lineBreak || current.isNewline
                // Articles and prepositions belong to the next word. “II” and small words in Hindi belong to the one before,
                // and so do units: at a cut, “10 km” isn't read as “10 kilometers”.
                let isSmall = tokenLength <= 3 && remaining[..<end].dropLast().last?.isLowercase == true
                if !isSmall || remaining[..<(word ?? end)].suffix(8).contains(where: \.isNumber) { wordLength = length }
                tokenLength = 0
                if !keepTogether && (word == nil || length <= wordTarget && !(1..<20 ~= length - wordLength)) { word = end }
            } else {
                lineBreak = false
                keepTogether = false
                // Mandarin uses no spaces between words. Bound it by sentence length.
                tokenLength = isIdeographic ? 0 : tokenLength + weight
                if "。！？।".contains(current) { return end }
                let atSpace = end == remaining.endIndex || isSpace(remaining[end])
                if atSpace, current.isPunctuation, let (previous, token) = sentenceWords(endingAt: end) {
                    keepTogether = item.map { token == "\($0)." && remaining[..<end] == token } == true
                        || SpeechAbbreviation.continues(token, after: previous, before: self.word(after: end), in: language)
                    if !keepTogether {
                        if end == remaining.endIndex { return end }
                        if ".!?".contains(current) && (length >= 10 || remaining[end].isNewline) { return end }
                        // Keep short openings and quoted dialogue together when they fit.
                        // A lowercase continuation can be a dialogue tag or follow an initialism.
                        let next = remaining[end...].prefix(8).first { !isSpace($0) }
                        if next?.isLowercase == false && !SpeechAbbreviation.isInitials(token) { sentence = end }
                    }
                }
                if "，；—".contains(current) || (atSpace && ",;:".contains(current)) {
                    clause = end
                }
            }
            // Keep the tighter bound on unbroken input, including long numbers.
            if (length >= sentenceLimit || tokenLength >= 52) && end != remaining.endIndex {
                isCut = sentence == nil
                return sentence ?? clause ?? word ?? end
            }
        }
        return end
    }
}
