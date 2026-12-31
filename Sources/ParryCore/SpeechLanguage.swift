import NaturalLanguage

public enum SpeechLanguage {
    /// Leaves out the region and the script. A Cantonese voice reads the same texts as a Mandarin one.
    public static func code(_ language: String) -> String {
        let code = String(language.prefix { $0 != "-" })
        return code == "yue" ? "zh" : code
    }

    /// The language that a text starts with, if a voice for `spoken` almost certainly can't read it.
    /// To miss one is the better mistake, so short texts, code and a mix of languages have none.
    public static func other(than spoken: String, in text: String) -> String? {
        let text = text.prefix(1000)
        // A Han or Hindi letter counts as three.
        guard text.filter(\.isLetter).utf8.count >= 30,
              text.count(where: { "{}=_<>\\|".contains($0) }) * 60 < text.count, isKnown(code(spoken)) else { return nil }
        let words = text.split { !$0.isLetter }
        // Names and addresses have no language.
        guard words.count < 3 || !words.allSatisfy({ $0.first!.isUppercase && $0.contains(where: \.isLowercase) }) else { return nil }
        // Foreign names or a quotation rarely fill both halves.
        let middle = text.index(text.startIndex, offsetBy: text.count / 2)
        let languages = [text[..<middle], text[middle...]].map { half in
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(String(half))
            let language = recognizer.languageHypotheses(withMaximum: 1).first { $0.value >= 0.8 }?.key.rawValue
            // It takes some Russian for Kazakh, which has more letters.
            return language == "kk" && !half.lowercased().contains(where: "әғқңөұүһі".contains) ? "ru" : language
        }
        guard let language = languages[0], language == languages[1], code(language) != code(spoken) else { return nil }
        let isLookalike = lookalikes[language].map { text.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
        return isLookalike == true ? nil : language
    }

    /// macOS takes Galician for Portuguese, Occitan for Catalan and Filipino for Indonesian. These words tell them apart.
    /// The chosen voice may be the better one for them.
    private static let lookalikes = ["pt": #"ñ|ción|\b(un|unha|non|máis)\b"#, "ca": #"(?<!-)\b(e|las|lo)\b"#, "id": #"\b(ang|mga|ng)\b"#]

    /// macOS has voices for languages that it doesn't recognize. It takes Slovenian for Croatian, for example.
    /// If it may only look for one of those, it finds nothing in any text.
    private static func isKnown(_ code: String) -> Bool {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [NLLanguage(code == "zh" ? "zh-Hans" : code)]
        recognizer.processString("a")
        return recognizer.dominantLanguage != nil
    }
}
