import Foundation

/// Rewrites amounts and times that eSpeak reads in the wrong order. Anything unclear stays as written.
enum SpeechNumber {
    /// What to say for one unit, and after any other amount, by two-letter language.
    /// French isn't here because it writes the symbol after the number.
    private static let currencies: [String: [String: (one: String, many: String)]] = [
        "en": ["$": ("1 dollar", "dollars"), "US$": ("1 US dollar", "US dollars"), "€": ("1 euro", "euros"),
               "£": ("1 pound", "pounds"), "₹": ("1 rupee", "rupees")],
        "es": ["$": ("un dólar", "dólares"), "US$": ("un dólar", "dólares"), "€": ("un euro", "euros"),
               "£": ("una libra", "libras")],
        "hi": ["₹": ("1 रुपया", "रुपये"), "$": ("1 डॉलर", "डॉलर"), "€": ("1 यूरो", "यूरो"), "£": ("1 पाउंड", "पाउंड")],
        "it": ["$": ("un dollaro", "dollari"), "€": ("un euro", "euro"), "£": ("una sterlina", "sterline")],
        "pt": ["R$": ("1 real", "reais"), "$": ("1 dólar", "dólares"), "US$": ("1 dólar", "dólares"),
               "€": ("1 euro", "euros"), "£": ("uma libra", "libras")],
    ]
    private static let scales: [String: Set<String>] = [
        "en": ["hundred", "thousand", "million", "billion", "trillion", "lakh", "lakhs", "crore", "crores"],
        "es": ["mil", "millón", "millones", "billón", "billones"],
        "hi": ["हज़ार", "हजार", "लाख", "करोड़", "अरब", "मिलियन", "बिलियन"],
        "it": ["mila", "milione", "milioni", "miliardo", "miliardi"],
        "pt": ["mil", "milhão", "milhões", "bilhão", "bilhões", "trilhão", "trilhões"],
    ]
    private static let attached = ["k": "thousand", "m": "million", "b": "billion", "bn": "billion"]
    /// Millions and more are nouns in these languages.
    private static let links = ["es": (one: "un", of: "de"), "it": (one: "un", of: "di"), "pt": (one: "um", of: "de")]
    private static let anyScale = Set(scales.values.flatMap { $0 } + attached.keys + ["mln", "mld", "mrd", "mi", "bi"])
    private static let currencyWords = Set(currencies.values.flatMap(\.values).flatMap {
        [String($0.one.split(separator: " ").last!), $0.many]
    } + ["peso", "pesos", "रुपए", "रु"])

    /// In “$5 to nearly 10 million” and “$5, $6 or $7 million” the first amount is in millions too.
    private static let sharedScale =
        #/(?:(?:,?\s(?:(?:to|up|and|or|y|o|hasta|से|और|या|e|ad?|fino|até|ou)(?:\s\p{L}+){1,3}|\p{L}+)\s|,\s?|\s?[-–−]\s?)(?:US\$|R\$|[$€£₹])?\s?[0-9०-९]++(?:[.,][0-9०-९]++)*+)++\s?(\p{L}+)/#

    /// `isCut` says whether the sentence goes on before or after `text`.
    static func spoken(_ text: String, in language: String, isCut: (start: Bool, end: Bool)) -> String {
        times(in: amounts(in: text, language: language, isCut: isCut), language: language)
    }

    /// Whether a scale or a currency follows, as in “million” or “de pesos”.
    private static func continuesAmount(_ rest: Substring) -> Bool {
        let words = Substring(rest.unicodeScalars.prefix(48)).prefix { !$0.isNumber }.split { !$0.isLetter }.prefix(2)
        return words.first.map { anyScale.contains($0.lowercased()) || $0.wholeMatch(of: #/[A-Z]{3}/#) != nil } == true
            || words.contains { currencyWords.contains($0.lowercased()) }
    }

    /// eSpeak reads a symbol where it stands, as in “dollar forty two million”.
    private static func amounts(in text: String, language: String, isCut: (start: Bool, end: Bool)) -> String {
        guard let names = currencies[language], let scales = scales[language] else { return text }
        // A sign or a code can precede the symbol.
        let amount = #/(?:^|[\s("“‘«'’])(US\$|R\$|[$€£₹])\s?([0-9०-९]+(?:[.,][0-9०-९]+)*)/#
        var result = "", position = text.startIndex
        for match in text.matches(of: amount) where match.1.startIndex >= position {
            let before = text[position..<match.1.startIndex]
            var words = [String(match.2)], after = text[match.range.upperBound...]
            while let word = after.prefixMatch(of: #/(\s?)(\p{L}+)/#), case let key = word.2.lowercased(),
                  let scale = word.1.isEmpty ? (language == "en" ? attached[key] : nil) : (scales.contains(key) ? key : nil) {
                words.append(scale)
                after = after[word.range.upperBound...]
            }
            if words.count == 1, let range = after.prefixMatch(of: sharedScale), anyScale.contains(range.1.lowercased()) {
                result += text[position..<range.range.upperBound]
                position = range.range.upperBound
                continue
            }
            // The rest of “$42 to ∥ 45 million” or “6 ∥ € 4 pizzas” can be in another phrase.
            if isCut.start && match.1.startIndex == text.startIndex
                || isCut.end && after.split(whereSeparator: { !$0.isLetter }).count < (words.count == 1 ? 6 : 3) { continue }
            // In “6 € 4 pizzas” the number isn't its own. After it can come a range, a fraction, a sum or a code.
            guard let name = names[String(match.1)], before.firstMatch(of: #/\p{N}\s$/#) == nil, !continuesAmount(after),
                  after.prefixMatch(of: #/\s?(?:[+=]\s?)?\p{N}|[.,:]?[\p{L}\p{N}]|[-–−+%$€£₹]|\/\P{L}/#) == nil else { continue }
            let isOne = ["1", "१"].contains(words[0])
            if isOne, words.count == 1 {
                words = [name.one]
            } else if words.count > 1, words.last!.count > 5, let link = links[language] {
                // “un millón de dólares”, but “5 mil dólares”.
                if isOne { words[0] = link.one }
                words += [link.of, name.many]
            } else {
                // English uses the singular in “a $5 bill”.
                let isAdjective = language == "en" && before.firstMatch(of: #/\b[Aa]n?\s$/#) != nil
                words.append(isAdjective ? String(name.many.dropLast()) : name.many)
            }
            result += before + words.joined(separator: " ")
            position = after.startIndex
        }
        return result + text[position...]
    }

    private static func times(in text: String, language: String) -> String {
        if language == "en" {
            // Otherwise “10:00 a.m.” is “ten zero zero”.
            return text.replacing(#/(^|[^0-9:=\[])([0-9]{1,2}):0([0-9])(?=\s?[AaPp]\.?[Mm]\b)/#) { time in
                "\(time.1)\(time.2)" + (time.3 == "0" ? "" : " oh \(time.3)")
            }
        }
        guard ["es", "fr", "it", "pt"].contains(language) else { return text }
        var text = text
        if let unit = ["fr": "heure", "pt": "hora"][language] {
            // eSpeak reads the “h” of “10h30” as a letter.
            text.replace(#/(^|[^\w.,:\/=\[])([0-9]{1,2})\s?h(?:\s?([0-5][0-9]))?(?!\w)/#) { time in
                "\(time.1)\(time.2) \(unit)" + (time.2 == "1" ? "" : "s") + (time.3.map { $0 == "00" ? "" : " \($0)" } ?? "")
            }
        }
        // It reads the colon as a decimal comma. Skip ranges, seconds and anything beside another number.
        return text.replacing(#/(^|[^\w\s.,:\/+–−=\[-]|[^0-9]\s)([0-9]{1,2}):([0-5][0-9])(?![\w:–−-]|[.,][0-9]|\s[0-9]|\s?min)/#) { time in
            "\(time.1)\(time.2)" + (time.3 == "00" ? "" : " \(time.3)")
        }
    }
}
