import Foundation

/// The Mandarin frontend reads digits in English. Spell out dates, percentages, amounts and counted things.
enum SpeechMandarin {
    private static let currencies = ["$": "美元", "US$": "美元", "€": "欧元", "£": "英镑", "¥": "元", "￥": "元"]

    static func spoken(_ text: String, isCut: (start: Bool, end: Bool)) -> String {
        // The voice reads English text with English numbers.
        guard text.contains(#/\p{Han}/#) else { return text }
        let formatter = NumberFormatter()
        formatter.numberStyle = .spellOut
        formatter.locale = Locale(identifier: "zh-Hans")
        // The lexicon skips 〇.
        func spell(_ value: Int) -> String {
            (formatter.string(from: NSNumber(value: value)) ?? "").replacingOccurrences(of: "〇", with: "零")
        }
        func spell(digits: String) -> String { digits.compactMap(\.wholeNumberValue).map(spell).joined() }

        let number = #/([A-Za-z][\s-]?)?(?:(US\$|[$€£¥￥])\s?)?([0-9]+(?:,[0-9]{3})*)(?:\.([0-9]+))?(%|[百千万亿]*)/#
        // What a number counts, also at the end of “1到3个月”.
        let units = #/(?:[到至、]\s?[0-9.,]+)*\s?[多余]?(年(?!级)|[月日号个位名只条张本件次种天周家台辆倍岁人点分秒份杯层句部度吨块元米]|小时|公[里斤]|[美欧]元|英镑)/#
        var isClear = true
        let result = text.replacing(number) { number in
            let previous = text[..<number.range.lowerBound].last, after = text[number.range.upperBound...]
            // “iPhone 15” and “5G” are read in English.
            if number.1 != nil || after.prefixMatch(of: #/\s?[A-Za-z]/#) != nil { return String(number.0) }
            let digits = number.3.filter { $0 != "," }, unit = after.prefixMatch(of: units).map { String($0.1) }
            let isOrdinal = text[..<number.range.lowerBound].last { $0 != " " } == "第"
            let isDate = ["年", "月", "日", "号"].contains(unit), isYear = unit == "年" && (digits.count > 2 || digits.first == "0")
            // “302号” may be a room, “1200年” a duration and “007” a code. The formatter rounds long numbers.
            // “2000年1月” is a date, because a duration has “1个月”.
            let isAmbiguous = digits.count > (unit == "号" ? 2 : 12) || (digits.count > 1 && digits.first == "0" && !isDate)
                || (isYear && digits.wholeMatch(of: #/0[0-9]|(?:19|20)(?:0[1-9]|[1-9][0-9])/#) == nil
                    && text[number.range.lowerBound...].prefixMatch(of: #/(?:19|20)00\s?年\s?(?:1[0-2]|0?[1-9])\s?月/#) == nil)
            // Times, ranges and other notations, or a number that can go on past a cut.
            let isPart = previous.map { ".,:/~–−-".contains($0) } == true
                || isCut.start && number.range.lowerBound == text.startIndex || isCut.end && ["", "，"].contains(after)
            // “¥100元” names its currency. Otherwise add it only at the end of an amount, unlike “￥5至10万元”, “￥1，500” or “$100加元”.
            let currency = number.2.map { currencies[String($0), default: ""] }, isNamed = currency.map(after.hasPrefix) == true
            let isOpen = currency != nil && !isNamed && after.prefixMatch(of: #/$|，(?![0-9])|[。！？；：（）,.!?;:()\/]/#) == nil
            guard let value = Int(digits), !isAmbiguous, !isPart, !isOpen,
                  unit != nil || isOrdinal || currency != nil || !number.5.isEmpty else {
                isClear = false
                return ""
            }
            var spoken = isYear ? spell(digits: digits) : spell(value)
            // “1、2个” stays 二, unlike “1个、2个”.
            let isNext = text[..<number.range.lowerBound].suffix(2).wholeMatch(of: #/[0-9]、/#) != nil
            if digits == "2", number.4 == nil, !isOrdinal, !isNext, !isDate || unit == "年", !["%", "百"].contains(number.5) {
                spoken = "两"
            }
            if let fraction = number.4 { spoken += "点" + spell(digits: String(fraction)) }
            if number.5 == "%" { return "百分之" + spoken }
            spoken += number.5
            return isNamed ? spoken : spoken + (currency ?? "")
        }
        // “从一到ten” is harder to follow than English numbers throughout.
        return isClear ? result : text
    }
}
