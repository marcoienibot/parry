/// Periods that don't end a sentence, in the languages Kokoro offers.
enum SpeechAbbreviation {
    private static let titles: Set<String> = [
        "dr.", "mr.", "mrs.", "ms.", "prof.", "st.", "rev.", "gen.", "sen.", "rep.", "gov.",
        "dra.", "sr.", "sra.", "srta.", "sig.", "dott.", "avv.", "ing.", "mme.", "mlle.", "डॉ.", "प्रो.",
    ]
    private static let connectors: Set<String> = ["e.g.", "i.e.", "vs.", "ee."]
    /// Part of the number that follows. “no.”, “mar.” and “APR.” are also words.
    private static let numbered: Set<String> = [
        "No.", "n.", "núm.", "fig.", "p.", "pp.", "pag.", "pág.", "ch.", "cap.", "vol.", "art.", "approx.",
        "jan.", "feb.", "Mar.", "Apr.", "jun.", "jul.", "aug.", "sep.", "sept.", "oct.", "nov.", "dec.",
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

    private static let frenchOpeners: Set<String> = [
        "a", "à", "avec", "bonjour", "cher", "comme", "de", "et", "hier", "mais", "merci", "où", "par", "pour", "quand", "que",
        "selon", "si",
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
        if connectors.contains(key) { return true }
        if !isWord, titles.contains(key) { return next == "He" || !opensSentence(next) }
        guard let first = next.first else { return false }
        if key == "al.", previous.lowercased() == "et" {
            return first.isLowercase || next.prefixMatch(of: #/[12][0-9]{3}(?![0-9])/#) != nil
        }
        if first.isNumber { return !isWord && (numbered.contains(word) || numbered.contains(key)) }
        if first.isLowercase { return isInitials(word) || trailing.contains(key) || word.hasSuffix("...") }
        // “M.” is a French title.
        return isNameInitial(word, after: previous, before: next, orTitle: language == "fr" && word == "M.")
    }

    /// eSpeak adds “romain” in “Louis XIV” and spells out “XVIe” and “2e”, but it knows “16ème”.
    private static func frenchNumber(_ word: String, before next: String) -> String? {
        // The raised letter of “nº 5” can arrive as “no 5”.
        if next.first?.isNumber == true, stem(word).lowercased() == "no" { return word.dropLast(2) + "numéro" }
        guard word.contains(where: { $0.isNumber || "IVX°º".contains($0) }) else { return nil }
        // “2e-5” and “2e–” are formulas.
        return word.replacing(#/[Nn][°º]|(?=[0-9IVX])([0-9]+|X{0,3}(?:IX|IV|V?I{0,3}))(e|ème|er|re)?(?![\p{L}\p{N}]|[-+–−⁻](?!\p{L}|[0-9]+e))/#) { match in
            let before = word[..<match.range.lowerBound], after = word[match.range.upperBound...]
            guard before.last?.isLetter != true, !before.contains(#/[0-9]\.$/#) else { return String(match.0) }
            guard let numeral = match.1 else { return "numéro" + (after.first?.isNumber == true ? " " : "") }
            let isRoman = numeral.first!.isLetter
            let number = !isRoman ? String(numeral) : String(numeral.reduce(numeral.contains(#/I[VX]/#) ? -2 : 0) {
                $0 + ($1 == "X" ? 10 : $1 == "V" ? 5 : 1)
            })
            switch match.2 {
            case "e" where number != "1", "ème":
                // eSpeak says “9ème” with an f, and “dix-neuvième” without the z sound.
                return ["9": "neuvième", "19": "dizneuvième"][number] ?? number + "ème"
            case "er" where number == "1": return "1er"
            case "re" where number == "1": return "1ère"
            case nil where isRoman && numeral.count > 1:
                // In “126 IV 188”, eSpeak would join the last two numbers.
                return after.isEmpty && next.prefixMatch(of: #/[0-9]{3}(?![0-9])/#) != nil ? String(match.0) : number
            default: return String(match.0)
            }
        }
    }

    /// What to send for `word`, or nil to leave it alone. Before a name or a number,
    /// eSpeak pauses at the period as if the sentence had ended.
    static func spoken(_ word: String, after previous: String, before next: String, in language: String) -> String? {
        if let number = number(word, in: language) { return number }
        let stem = String(stem(word)), key = stem.lowercased()
        guard word.last == ".", stem.filter({ $0 == "." }).count == 1, next.first?.isLowercase == false,
              continues(word, after: previous, before: next, in: language)
        else { return language == "fr" && !previous.hasSuffix("iPhone") ? frenchNumber(word, before: next) : nil }
        // “Main St.”, “with MS.”, “20 ms.” and “mon prof.” can end a sentence. English and French titles have one capital.
        if key == "st.", previous.first?.isLowercase == false { return nil }
        if titles.contains(key), stem != key.capitalized,
           stem != key || key == "ms." || ["en", "fr"].contains(language) { return nil }
        // “Jean M. Dupont” and “M. C. Escher” have an initial. “Selon M. Dupont” and “Mme Roy, M. Dupont” have a title.
        let isForename = key == "m." && (next.prefixMatch(of: #/\p{Lu}\.(?!-)/#) != nil
            || previous.wholeMatch(of: #/\p{Lu}(?:\.|[\p{L}-]*)/#) != nil && !frenchOpeners.contains(previous.lowercased()))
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
