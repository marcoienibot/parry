/// Periods that don't end a sentence, in the languages Kokoro offers.
enum SpeechAbbreviation {
    private static let titles: Set<String> = [
        "dr.", "mr.", "mrs.", "ms.", "prof.", "st.", "rev.", "gen.", "sen.", "rep.", "gov.",
        "dra.", "sr.", "sra.", "srta.", "sig.", "dott.", "avv.", "ing.", "mme.", "mlle.", "डॉ.", "प्रो.",
    ]
    private static let connectors: Set<String> = ["e.g.", "i.e.", "vs.", "ee."]
    /// Part of the number that follows. “no.”, “mar.” and “APR.” are also words.
    private static let numbered: Set<String> = [
        "No.", "n.", "núm.", "fig.", "p.", "pp.", "pag.", "pág.", "ch.", "cap.", "vol.", "art.",
        "jan.", "feb.", "Mar.", "Apr.", "jun.", "jul.", "aug.", "sep.", "sept.", "oct.", "nov.", "dec.",
    ]
    /// Exceptions by language, as in “modern art.”, “the next gen.” or “John Smith Sr.”.
    private static let words: [String: Set<String>] = [
        "en": ["art.", "cap.", "fig.", "gen.", "rep.", "Sr."], "fr": ["art.", "cap.", "vol."], "es": ["gen."],
    ]
    /// These can end a sentence, like the initials of “U.S.” or “a.m.”, unless a lowercase word follows.
    private static let trailing: Set<String> = ["etc.", "ecc.", "inc.", "corp.", "ltd.", "jr.", "sr.", "uu.", "ee.uu."]
    /// A letter after one of these is a label, as in “Plan B”, and not an initial.
    private static let labels: Set<String> = [
        "plan", "option", "group", "type", "class", "grade", "team", "part", "section", "appendix", "annex", "schedule",
        "figure", "table", "exhibit", "vitamin", "series", "model", "gate", "terminal", "hepatitis", "generation",
        "building", "exit", "room", "panel", "ward",
        "serie", "série", "grupo", "gruppo", "groupe", "vitamina", "opción", "opzione", "opção",
    ]
    /// Words that start a sentence and aren't likely surnames, unlike “So” or “Le”.
    private static let openers: Set<String> = [
        "the", "this", "that", "these", "those", "i", "you", "she", "it", "we", "they", "his", "her", "its",
        "our", "their", "there", "in", "at", "for", "from", "with", "as", "if", "and", "but", "or", "then", "when",
        "while", "after", "what", "how", "he", "il",
    ]

    static func isInitials(_ word: String) -> Bool { word.wholeMatch(of: #/(?:\p{L}\.)+/#) != nil }

    /// Whether the sentence goes on after the period ending `word`.
    static func continues(_ word: String, after previous: String, before next: String, in language: String) -> Bool {
        // Look past an elided article, as in “l’avv.”.
        let word = word.split { "'’".contains($0) }.last.map(String.init) ?? "", key = word.lowercased()
        let isWord = words[language]?.contains(word) == true
        if connectors.contains(key) { return true }
        if !isWord, titles.contains(key) { return next == "He" || !opensSentence(next) }
        guard let first = next.first else { return false }
        if first.isNumber { return !isWord && (numbered.contains(word) || numbered.contains(key)) }
        if first.isLowercase { return isInitials(word) || trailing.contains(key) }
        // “M.” is a French title.
        return isNameInitial(word, after: previous, before: next, orTitle: language == "fr" && word == "M.")
    }

    private static func opensSentence(_ word: String) -> Bool {
        word.first?.isUppercase == true && !isInitial(word) && openers.contains(word.prefix { $0.isLetter }.lowercased())
    }

    private static func isInitial(_ word: String) -> Bool {
        word.count == 2 && word.first!.isUppercase && word.last == "."
    }

    /// Accept “J. K. Rowling” and “Jane A. Smith”. A lone letter after a lowercase
    /// word is ambiguous: “vitamin C. Doctors” looks the same as “by J. Smith”.
    private static func isNameInitial(_ word: String, after previous: String, before next: String,
                                      orTitle isTitle: Bool) -> Bool {
        guard isInitial(word), !labels.contains(previous.lowercased()) else { return false }
        if isInitial(next) { return true }
        guard next.count > 1, next.first!.isUppercase, !opensSentence(next) else { return false }
        // “I” is also a pronoun and a numeral. “Answer: B.” has no first name.
        return isTitle || isInitial(previous)
            || (previous.first?.isUppercase == true && previous.last != ":" && word != "I.")
    }
}
