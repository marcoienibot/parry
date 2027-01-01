import Foundation

/// Rewrites numbers that eSpeak misreads. Anything unclear stays as written.
enum SpeechNumber {
    // “m”, “g”, “l” and “in” can also be words or stand for something else.
    private static let units: [String: Unit] = [
        "kg": UnitMass.kilograms, "km": UnitLength.kilometers, "cm": UnitLength.centimeters, "mm": UnitLength.millimeters,
        "ml": UnitVolume.milliliters, "mL": UnitVolume.milliliters, "ft": UnitLength.feet,
        "km/h": UnitSpeed.kilometersPerHour, "mph": UnitSpeed.milesPerHour,
        "°C": UnitTemperature.celsius, "°F": UnitTemperature.fahrenheit,
    ]

    // English uses the singular before a noun, as in “35 mm film”.
    private static let afterUnit: Set<String> = [
        "of", "to", "in", "and", "or", "from", "per", "at", "for", "on", "with", "by", "is", "are", "was",
        "long", "wide", "high", "tall", "deep", "away", "above", "below", "warmer",
    ]

    static func measurements(in text: String, locale: String, isCut: (start: Bool, end: Bool)) -> String {
        guard text.contains(where: \.isNumber) else { return text }
        lazy var formatter: MeasurementFormatter = {
            let formatter = MeasurementFormatter()
            formatter.locale = Locale(identifier: locale)
            formatter.unitStyle = .long
            formatter.unitOptions = .providedUnit
            formatter.numberFormatter.usesGroupingSeparator = false
            formatter.numberFormatter.maximumFractionDigits = 6
            return formatter
        }()
        let measure = #/(^|[ (\[])([0-9०-९]{1,9}(?:[.,][0-9०-९]{1,6})?) ?([a-zA-Z°]{2,3}(?:\/h)?)(?=$|[ )\]!?;।]|[.,](?!\w))/#
        return text.replacing(measure) { match in
            let after = text[match.range.upperBound...]
            guard let unit = units[String(match.3)], !(match.3 == "ft" && after.first == "."),
                  !(isCut.start && match.2.startIndex == text.startIndex), !(isCut.end && after.isEmpty),
                  text[..<match.range.lowerBound].last?.isNumber != true else { return String(match.0) }
            if locale.hasPrefix("en"), let next = after.prefixMatch(of: #/ (?:\([^)]+\) )?(\p{L}+)/#),
               !afterUnit.contains(next.1.lowercased()) { return String(match.0) }
            guard let value = formatter.numberFormatter.number(from: String(match.2)) else { return String(match.0) }
            let name = formatter.string(from: Measurement(value: value.doubleValue, unit: unit))
            let words = name.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard words.count == 2 else { return String(match.0) }
            var number = String(match.2)
            if number == "1", let link = links[String(locale.prefix(2))] {
                number = link.one + (match.3 == "mph" && locale != "it" ? "a" : "")
            }
            return "\(match.1)\(number) \(words[1])"
        }
    }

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
        let measured = language == "en" ? fractions(in: phones(in: text, isCut: isCut.end), isCut: isCut.start) : text
        let ranged = ranges(in: measured, language: language, isCut: isCut)
        let text = language == "en" ? romans(in: years(in: ranged, isCut: isCut), isCut: isCut.end) : ranged
        return times(in: amounts(in: text, language: language, isCut: isCut), language: language, isCut: isCut)
    }

    /// eSpeak reads the digits separately with spaces, and pauses at each comma.
    private static func phones(in text: String, isCut: Bool) -> String {
        guard text.contains("+") || text.contains("-"), !text.contains(#/[`{}]|==/#) else { return text }
        let phone = #/(^|[ (\[])((?:\+?1[ -])?(?:\([2-9][0-9]{2}\) ?|[2-9][0-9]{2}-)[2-9][0-9]{2}-[0-9]{4}|\+[1-9][0-9]{0,2}(?: [0-9]{1,6}){2,6}(?! [0-9]))(?=$|[ !?;)\]]|[.,:](?!\w))/#
        return text.replacing(phone) { match in
            let groups = match.2.split { !$0.isNumber }, count = groups.joined().count
            // “+1 000 000 000” is an amount, and “+44 20 7946” can go on past a cut.
            guard (10...15).contains(count), count > 10 || groups.dropFirst().contains(where: { $0.count != 3 }),
                  match.2.contains("-") || !isCut || match.range.upperBound < text.endIndex else { return String(match.0) }
            let digits = groups.map { $0.map(String.init).joined(separator: " ") }
            return String(match.1) + (match.2.first == "+" ? "plus " : "") + digits.joined(separator: ", ")
                + (text[match.range.upperBound...].prefixMatch(of: #/ [(0-9]/#) == nil ? "" : ",")
        }
    }

    private static let signs: [String: (minus: String, less: String, greater: String)] = [
        "en": ("minus", "less than", "greater than"),
        "es": ("menos", "menor que", "mayor que"),
        "fr": ("moins", "inférieur à", "supérieur à"),
        "hi": ("माइनस", "", ""),
        "it": ("meno", "minore di", "maggiore di"),
        "pt": ("menos", "menor que", "maior que"),
    ]

    private static let colons = ["en": "colon", "es": "dos puntos", "fr": "deux points", "hi": "कोलन", "it": "due punti", "pt": "dois pontos"]

    /// In a subscript, “word[-1]” loses the minus and “s[:i]” sounds like “s[i:]”.
    private static func indexes(in text: String, language: String) -> String {
        guard text.contains("["), let minus = signs[language]?.minus, let colon = colons[language] else { return text }
        let index = #/\b([a-zA-Z_]\w*\[)(-\d+|(?:-?\d+|[a-zA-Z])?:|:(?:-?\d+|[a-zA-Z]))\](?!\()/#
        return text.replacing(index) { match in
            let value = match.2.replacing("-", with: minus + " ").replacing(":", with: " " + colon + " ")
            return match.1 + value.trimmingCharacters(in: .whitespaces) + "]"
        }
    }

    /// A hyphen must touch its number. A space after it can introduce a list item.
    static func signs(in text: String, language: String, isCut: (start: Bool, end: Bool)) -> String {
        let text = indexes(in: text, language: language)
        guard let words = signs[language], text.contains(where: { "-−<>".contains($0) }),
              !text.contains(#/[`{}]|==/#) else { return text }
        let sign = #/((?:^| )[(\[]?)([-−]|[<>] ?)((?:[0-9०-९]++(?:[.,][0-9०-९]++)?|\.[0-9]++)%?)(?=$|[ )\]!?;°।]|[.,](?!\w))/#
        let breadcrumb = text.contains(#/ > (?![0-9.])/#)
        return text.replacing(sign) { match in
            let word = match.2.first == "<" ? words.less : match.2.first == ">" ? words.greater : words.minus
            let after = text[match.range.upperBound...]
            if word.isEmpty || match.2 == "<" && match.3 == "3"
                || word == words.greater && (match.1.isEmpty || breadcrumb)
                || word == words.minus && match.1 == " " && text[..<match.range.lowerBound].contains(#/[\d%]$/#)
                || isCut.start && match.range.lowerBound == text.startIndex || isCut.end && after.isEmpty {
                return String(match.0)
            }
            // A hyphen can also belong to a list item or a name like “चंद्रयान -3”.
            if match.2 == "-", language == "hi" || match.1.isEmpty, match.3.last != "%",
               after.prefixMatch(of: #/ ?[°%]| डिग्री\b/#) == nil,
               !(language == "en" && after.prefixMatch(of: #/ to -\d/#) != nil) { return String(match.0) }
            let zero = match.3.first == "." ? "0" : ""
            return "\(match.1)\(word) \(zero)\(match.3)"
        }
    }

    /// eSpeak adds “Roman” even in “World War II”. A lone I can also be a pronoun.
    private static func romans(in text: String, isCut: Bool) -> String {
        let numerals = ["I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X",
                        "XI", "XII", "XIII", "XIV", "XV", "XVI", "XVII", "XVIII", "XIX", "XX"]
        let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth",
                        "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth", "eighteenth", "nineteenth", "twentieth"]
        let labels = ["World War", "Type", "Class", "Chapter", "Part", "Book", "Act", "Section", "Stage", "Volume", "Episode"]
        return text.replacing(#/\b(World War|[A-Z]\p{Ll}{2,}) ([IVX]{1,5})(?=$|[\s.,!?;:”)]|['’]s\b)/#) { match in
            guard match.1 != "The", let index = numerals.firstIndex(of: String(match.2)) else { return String(match.0) }
            let rest = text[match.range.upperBound...], next = rest.first
            if match.2 == "I", next?.isWhitespace ?? isCut, !rest.hasPrefix(" of "),
               !["World War", "Type", "Class"].contains(match.1) { return String(match.0) }
            if text[..<match.range.lowerBound].contains(#/\b(?:King|Queen|Pope|Emperor|Empress|Tsar) (?:\p{Lu}\p{Ll}+ )?$/#) {
                return "\(match.1) the \(ordinals[index])"
            }
            guard labels.contains(String(match.1)) || match.2.count > 1 && match.2 != "IV" else { return String(match.0) }
            // eSpeak drops the possessive in “14's”.
            if next == "’" || next == "'" {
                let words = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                             "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty"]
                return "\(match.1) \(words[index])"
            }
            return "\(match.1) \(index + 1)"
        }
    }

    /// A unit distinguishes “1/2 cup” from a score or a date.
    private static func fractions(in text: String, isCut: Bool) -> String {
        guard text.contains("/") else { return text }
        let names = ["1/2": "one half", "1/3": "one third", "2/3": "two thirds", "1/4": "one quarter", "3/4": "three quarters"]
        let fraction = #/(^|[ (])(?:([1-9][0-9]?) )?([1-3]/[2-4])(?= (?:(?:cup|teaspoon|tablespoon|ounce|pound)s?|inch(?:es)?)\b)/#
        return text.replacing(fraction) { match in
            guard let name = names[String(match.3)], !(isCut && match.range.lowerBound == text.startIndex) else { return String(match.0) }
            return match.1 + (match.2.map { "\($0) and " } ?? "") + name
        }
    }

    private static let durations: [String: (to: String, and: String, units: Set<String>)] = [
        "en": ("to", "and", ["seconds", "minutes", "hours", "days", "weeks", "months", "years"]),
        "es": ("a", "y", ["segundos", "minutos", "horas", "días", "semanas", "meses", "años"]),
        "fr": ("à", "et", ["secondes", "minutes", "heures", "jours", "semaines", "mois", "ans"]),
        "hi": ("से", "और", ["सेकंड", "मिनट", "घंटे", "दिन", "सप्ताह", "महीने", "साल"]),
        "it": ("a", "e", ["secondi", "minuti", "ore", "giorni", "settimane", "mesi", "anni"]),
        "pt": ("a", "e", ["segundos", "minutos", "horas", "dias", "semanas", "meses", "anos"]),
    ]

    /// Only durations and percentages. Scores, prices and codes also use dashes.
    private static func ranges(in text: String, language: String, isCut: (start: Bool, end: Bool)) -> String {
        guard text.contains("–") || text.contains("-"), let words = durations[language] else { return text }
        // A hyphen in a Portuguese date span or score sounds like “menos”.
        let spans = #/(^|[ (])((?:1[0-9]|20)[0-9]{2}|[0-9])-((?:1[0-9]|20)[0-9]{2}|[0-9])(?=$|[ )!?;]|[.,](?!\w))/#
        let text = language != "pt" ? text : text.replacing(spans) { match in
            let before = text[..<match.2.startIndex]
            guard !(isCut.start && match.1.isEmpty), !(isCut.end && match.range.upperBound == text.endIndex),
                  match.2.count == match.3.count,
                  match.2.count == 4 ? match.2 < match.3 : before.contains(#/\b(?:por|venceu|ganhou|perdeu|empatou|placar de|placar foi) $/#.ignoresCase())
            else { return String(match.0) }
            return "\(match.1)\(match.2) a \(match.3)"
        }
        let range = #/(^|[^\p{N}\p{Sc}–+−-] |[(\[])([0-9०-९]{1,3})[-–]([0-9०-९]{1,3})( ?%(?![\d=])| \p{L}+\b)/#
        return text.replacing(range) { match in
            guard !(isCut.start && match.range.lowerBound == text.startIndex), match.4.last == "%" || words.units.contains(String(match.4.dropFirst()))
            else { return String(match.0) }
            let between = text[..<match.2.startIndex].contains(#/\b(?:between|entre|tra|fra) [(\[]?$/#.ignoresCase())
            return "\(match.1)\(match.2) \(between ? words.and : words.to) \(match.3)\(match.4)"
        }
    }

    /// The date changes order in speech, so highlight it as one word. An underscore joins
    /// adjacent digits for word enumeration and takes the same space in UTF-16 as a hyphen.
    static func dates(in text: String, locale: String, isCut: (start: Bool, end: Bool), forHighlight: Bool = false) -> String {
        guard locale.hasPrefix("en"), text.contains("-"), !text.contains(#/[`{}=]/#) else { return text }
        let date = #/((?:^|\s)[(\[]?)((?:19|20)[0-9]{2})-([0-9]{2})-([0-9]{2})(?=$|\s(?!\h*[0-9]{1,2}:)|[)\]!?;]|[.,:](?!\w))/#
        return text.replacing(date) { match in
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = Locale(identifier: "en_US_POSIX")
            calendar.timeZone = .gmt
            let month = Int(match.3)!, day = Int(match.4)!
            guard !(isCut.start && match.range.lowerBound == text.startIndex || isCut.end && match.range.upperBound == text.endIndex),
                  !text[..<match.range.lowerBound].contains(#/\b(?:ID|SKU|part|code|version|build|product|model)[:#]?\h*$/#.ignoresCase()),
                  DateComponents(year: Int(match.2), month: month, day: day).isValidDate(in: calendar)
            else { return String(match.0) }
            if forHighlight { return match.0.replacingOccurrences(of: "-", with: "_") }
            let ordinal = NumberFormatter()
            ordinal.locale = calendar.locale
            ordinal.numberStyle = .ordinal
            let name = calendar.monthSymbols[month - 1], number = ordinal.string(from: NSNumber(value: day)) ?? String(day)
            let year = years(in: String(match.2), isCut: (false, false))
            return locale == "en-GB" ? "\(match.1)the \(number) of \(name) \(year)" : "\(match.1)\(name) \(number), \(year)"
        }
    }

    /// Avoid amounts, codes and measures. A bare year must fill an uncut phrase.
    private static func years(in text: String, isCut: (start: Bool, end: Bool)) -> String {
        let decades = ["hundreds", "tens", "twenties", "thirties", "forties", "fifties", "sixties", "seventies", "eighties", "nineties"]
        let text = text.replacing(#/(^|[\s(\[“"‘'«–]|\p{L}-)(1[0-9]|20)([0-9])0s\b/#) { decade in
            let isRange = decade.1 == "–" && text[..<decade.range.lowerBound].last?.isNumber == true // “1200–1440s”
            if isRange || ["10", "20"].contains(decade.2) && decade.3 == "0" { return String(decade.0) }
            return "\(decade.1)\(decade.2) \(decades[Int(decade.3)!])"
        }
        func say(_ year: Substring) -> String {
            let last = year.suffix(2)
            if ["10", "20"].contains(year.prefix(2)), last.first == "0" { return String(year) }
            let tail = last == "00" ? "hundred" : last.first == "0" ? "oh \(last.last!)" : String(last)
            return "\(year.prefix(2)) \(tail)"
        }
        // Check what follows the whole pair, as in “from 1024 to 2048 bytes”.
        let pair = #/\b((?:1[0-9]|20)[0-9]{2})(?:( to | and | or | ?[-–] ?)((?:1[0-9]|20)[0-9]{2}))?\b/#
        let lead = #/\b(?:in|by|since|from|until|during|before|after|around) $/#.ignoresCase()
        let date = #/\b(?:early |late |mid-|(?:January|February|March|April|May|June|July|August|September|October|November|December) (?:[0-9]{1,2}, )?)$/#.ignoresCase()
        return text.replacing(pair) { match in
            let before = text[..<match.range.lowerBound], after = text[match.range.upperBound...]
            if before.isEmpty && after.isEmpty && !isCut.start && !isCut.end && match.2 == nil { return say(match.1) }
            if before.last == "(", after.first == ")", let end = match.3, match.1 < end, match.2?.contains(#/[-–]/#) == true {
                return "\(say(match.1)) to \(say(end))"
            }
            let dated = before.contains(date)
            guard dated || before.contains(lead), !before.contains(#/\d by $/#.ignoresCase()), !(isCut.end && after.isEmpty),
                  after.isEmpty || dated && after.prefixMatch(of: #/:(?!\d)| [–—(]| (?:at|in|to|with|while|that)\b/#) != nil
                    || after.prefixMatch(of: #/[.,!?;)\]](?!\d)| (?:(?:by|and|or)(?! \d)|was|is|when|the|we|he|she|they|it)\b/#) != nil
            else { return String(match.0) }
            return say(match.1) + (match.3.map { String(match.2!) + say($0) } ?? "")
        }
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

    private static func times(in text: String, language: String, isCut: (start: Bool, end: Bool)) -> String {
        if language == "en" {
            // Otherwise “10:00 a.m.” is “ten zero zero”.
            let text = text.replacing(#/(^|[^0-9:=\[])([0-9]{1,2}):0([0-9])(?=\s?[AaPp]\.?[Mm]\b)/#) { time in
                "\(time.1)\(time.2)" + (time.3 == "0" ? "" : " oh \(time.3)")
            }
            // Without a lead like “at”, “8:00” could be a duration or a pace.
            let hour = #/\b(?:at|by|until|before|after|from) (?:1[0-2]|0?[1-9]):00(?: to (?:1[0-2]|0?[1-9]):00)?/#.ignoresCase()
            return text.replacing(hour) { time in
                let after = text[time.range.upperBound...]
                guard !(isCut.start && time.range.lowerBound == text.startIndex), !(isCut.end && after.isEmpty),
                      after.prefixMatch(of: #/$|[.,!?;)](?!\d)| (?!min|\d|o['’]clock|(?:hours?|hrs?|of|into|per)\b)/#.ignoresCase()) != nil
                else { return String(time.0) }
                return String(time.0).replacing(#/0?([0-9]+):00/#) { "\($0.1) o'clock" }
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
