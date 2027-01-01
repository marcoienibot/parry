/// Periods that don't end a sentence, in the languages Kokoro offers.
enum SpeechAbbreviation {
    private static let titles: Set<String> = [
        "dr.", "mr.", "mrs.", "ms.", "prof.", "st.", "rev.", "gen.", "sen.", "rep.", "gov.",
        "dra.", "sr.", "sra.", "srta.", "sig.", "dott.", "avv.", "ing.", "mme.", "mlle.", "डॉ.", "प्रो.",
    ]
    private static let connectors: Set<String> = ["e.g.", "i.e.", "vs.", "ee."]
    /// “For example”, as in “p. ej.”, “p.ex.”, “ad es.” and “z. B.”.
    private static let examples = [
        "de": (start: "z.", end: "b.", spoken: ("zum", "Beispiel")), "es": ("p.", "ej.", ("por", "ejemplo")),
        "fr": ("p.", "ex.", ("par", "exemple")), "it": ("p.", "es.", ("per", "esempio")), "pt": ("p.", "ex.", ("por", "exemplo")),
    ]
    /// In German, a number before one of these is an ordinal, as in “am 3. Oktober”.
    private static let germanDates: Set<String> = [
        "Januar", "Jänner", "Februar", "März", "April", "Mai", "Juni", "Juli", "August", "September", "Oktober",
        "November", "Dezember", "Jahrhundert", "Jahrhunderts",
    ]
    /// Part of the number that follows. “no.”, “mar.” and “APR.” are also words.
    private static let numbered: Set<String> = [
        "No.", "n.", "núm.", "fig.", "p.", "pp.", "pag.", "pág.", "ch.", "cap.", "vol.", "art.", "approx.",
        "jan.", "feb.", "Mar.", "Apr.", "jun.", "jul.", "aug.", "sep.", "sept.", "oct.", "nov.", "dec.",
        "janv.", "févr.", "avr.", "juill.", "déc.", "reg.",
    ]
    /// Exceptions by language, as in “modern art.”, “the next gen.” or “John Smith Sr.”.
    private static let words: [String: Set<String>] = [
        "en": ["art.", "cap.", "fig.", "gen.", "rep.", "Sr."], "fr": ["art.", "cap.", "vol."], "es": ["gen."],
    ]
    /// These can end a sentence, like the initials of “U.S.” or “a.m.”, unless a lowercase word follows.
    private static let trailing: Set<String> = ["etc.", "ecc.", "inc.", "corp.", "ltd.", "jr.", "sr.", "uu.", "ee.uu.", "cf.", "esp.", "incl.", "bzw."]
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

    /// Abbreviations that eSpeak spells out or misreads, by its two-letter language.
    /// “Eh” is the letter A. Without a period eSpeak would read the article.
    private static let respelled = [
        "en": ["a.": "Eh", "ms.": "Miz", "no.": "number"],
        "es": ["no.": "número"],
        "fr": ["m.": "monsieur", "no.": "numéro"],
        "hi": ["डॉ.": "डॉक्टर", "प्रो.": "प्रोफ़ेसर"],
        "it": ["mr.": "mister", "dr.": "dottor", "dott.": "dottor", "sig.": "signor", "avv.": "avvocato",
               "ing.": "ingegner", "no.": "numero"],
        "pt": ["sr.": "senhor", "sra.": "senhora", "srta.": "senhorita", "no.": "número"],
    ]

    static func isInitials(_ word: String) -> Bool { word.wholeMatch(of: #/(?:\p{L}\.)+/#) != nil }

    /// Whether the sentence goes on after the period ending `word`.
    static func continues(_ word: String, after previous: String, before next: String, in language: String) -> Bool {
        let word = String(stem(word)), key = word.lowercased()
        let isWord = words[language]?.contains(word) == true
        // “Conoces otras, p. ej.? Madrid” has a sentence end after the abbreviation.
        let example = example(word, after: previous, before: next, in: language)
        if connectors.contains(key) || example?.last?.isLetter == true { return true }
        if ["pte.", "pty.", "pvt.", "co."].contains(key) && next.hasPrefix("Ltd") || hasTimeZone(word, before: next) { return true }
        if language == "de", word.wholeMatch(of: #/[0-9]{1,2}\./#) != nil { return germanDates.contains(String(next.prefix { $0.isLetter })) }
        // “Dort lehrt u. a. Berlin”, but “Äpfel u. a. Die Ernte”.
        if language == "de", ["u.a.", "v.a.", "d.h."].contains(where: (previous + word).hasSuffix) { return !["Der", "Die", "Das"].contains(next) }
        if !isWord, titles.contains(key) { return next == "He" || !opensSentence(next) }
        guard let first = next.first else { return false }
        if key == "al.", previous.lowercased() == "et" {
            return first.isLowercase || next.prefixMatch(of: #/[12][0-9]{3}(?![0-9])/#) != nil
        }
        // “(es. 2, 4)” or “(es. senza glutine)”. Before a number, “es.” can also be an exercise. “Arts” and “para” are words elsewhere.
        if ["en": ["para."], "es": ["ej.", "arts."], "it": ["es."], "pt": ["arts."]][language]?.contains(key) == true,
           first.isNumber || first.isLowercase { return true }
        if first.isNumber { return !isWord && (numbered.contains(word) || numbered.contains(key)) }
        if first.isLowercase { return isInitials(word) || trailing.contains(key) || word.hasSuffix("...") }
        // “M.” is a French title.
        return isNameInitial(word, after: previous, before: next, orTitle: language == "fr" && word == "M.")
    }

    /// What to send for `word`, or nil to leave it alone. Before a name or a number,
    /// eSpeak pauses at the period as if the sentence had ended.
    static func spoken(_ word: String, after previous: String, before next: String, in language: String) -> String? {
        if let number = number(word, in: language) { return number }
        let stem = String(stem(word)), key = stem.lowercased()
        if let example = example(stem, after: previous, before: next, in: language) { return word.dropLast(stem.count) + example }
        if language == "pt", word.contains("§") { return word.replacing("§§", with: "parágrafos").replacing("§", with: "parágrafo") }
        if hasTimeZone(stem, before: next) { return String(word.dropLast()) }
        guard word.last == ".", stem.filter({ $0 == "." }).count == 1, next.first?.isLowercase == false,
              continues(word, after: previous, before: next, in: language) else { return nil }
        // “Main St.”, “with MS.”, “20 ms.” and “mon prof.” can end a sentence. English and French titles have one capital.
        if key == "st.", previous.first?.isLowercase == false { return nil }
        if titles.contains(key), stem != key.capitalized,
           stem != key || key == "ms." || ["en", "fr"].contains(language) { return nil }
        // “Jean M. Dupont” and “M. C. Escher” have an initial, “selon M. Dupont” has a title.
        let isForename = key == "m." && (previous.first?.isUppercase == true || isInitial(next))
        if !isForename, let respelling = respelled[language]?[key] { return word.dropLast(stem.count) + respelling }
        // Outside English a lone vowel can be a word, such as “e” in Italian.
        if language != "en", stem.count == 2, "aeiouyé".contains(key.prefix(1)) { return nil }
        return String(word.dropLast())
    }

    /// The word past an opening quote or an elided article, as in “l’avv.”.
    private static func stem(_ word: String) -> Substring { word.split { "\"'“‘’«([".contains($0) }.last ?? "" }

    private static func opensSentence(_ word: String) -> Bool {
        word.first?.isUppercase == true && !isInitial(word) && openers.contains(word.prefix { $0.isLetter }.lowercased())
    }

    private static func isInitial(_ word: String) -> Bool {
        word.count == 2 && word.first!.isUppercase && word.last == "."
    }

    /// As in “5 a.m. PDT”.
    private static func hasTimeZone(_ word: String, before next: String) -> Bool {
        ["a.m.", "p.m."].contains(word) && next.prefixMatch(of: #/(?:[PMCE][SD]?T|CES?T|BST|GMT|UTC)\b/#) != nil
    }

    /// The full words for one or both parts of “p. ej.”.
    private static func example(_ word: String, after previous: String, before next: String, in language: String) -> String? {
        guard let (start, end, spoken) = examples[language] else { return nil }
        let key = word.lowercased(), previous = previous.lowercased()
        if key == start, next.lowercased().hasPrefix(end) { return spoken.0 }
        if key.hasPrefix(start + end) { return "\(spoken.0) \(spoken.1)\(word.dropFirst(start.count + end.count))" }
        let isEnd = key.hasPrefix(end) && (previous == start || ["ad", "per", "par", "por"].contains(previous))
        return isEnd ? spoken.1 + word.dropFirst(end.count) : nil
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

    /// eSpeak reads “n.º” as “ene o”, “1.er” as “uno punto er” and “1.º” as “uno punto o”.
    /// In Hindi it drops the decimals of a number with commas. Nobody says those of “1,500.00”.
    private static func number(_ word: String, in language: String) -> String? {
        guard word.contains(where: { $0.isNumber || $0 == "º" || $0 == "°" }) else { return nil }
        let number = switch language {
        case "es", "pt":
            word.replacing(#/^(\P{L}*)[Nn]\.?[º°](?=([0-9]?))/#) { "\($0.1)número\($0.2.isEmpty ? "" : " ")" }
                .replacing(#/(^|[^\w.,])([13])\.?er(?!\w)/#) { language == "pt" ? String($0.0) : "\($0.1)\($0.2 == "1" ? "primer" : "tercer")" }
                .replacing(#/([0-9])\.([ºª])/#) { "\($0.1)\($0.2)" }
        case "hi":
            word.replacing(#/(?:^|[^0-9०-९.,])[0-9०-९]{1,3},(?:[0-9०-९]{2,3},)*[0-9०-९]{3}\.(?![0०]+(?![0-9०-९]))[0-9०-९]/#) {
                $0.output.filter { $0 != "," }
            }
        default: word
        }
        return number == word ? nil : number
    }
}
