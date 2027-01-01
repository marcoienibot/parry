import Foundation

/// The Mandarin frontend reads digits in English. Spell out dates, percentages, amounts and counted things.
enum SpeechMandarin {
    private static let currencies = ["$": "美元", "US$": "美元", "€": "欧元", "£": "英镑", "¥": "元", "￥": "元"]

    static func spoken(_ original: String, isCut: (start: Bool, end: Bool)) -> String {
        // The voice reads English text with English numbers.
        guard original.contains(#/\p{Han}/#) else { return original }
        let formatter = NumberFormatter()
        formatter.numberStyle = .spellOut
        formatter.locale = Locale(identifier: "zh-Hans")
        // The lexicon skips 〇.
        func spell(_ value: Int) -> String {
            (formatter.string(from: NSNumber(value: value)) ?? "").replacingOccurrences(of: "〇", with: "零")
        }
        func spell(digits: String) -> String { digits.compactMap(\.wholeNumberValue).map(spell).joined() }

        // A colon can also be a score. Require a time of day or a date, or both 点/时 and 分.
        let clock = #/((?:上午|下午|早上|中午|晚上|凌晨|[0-9][日号]) ?)?([01]?[0-9]|2[0-3])([:：点时])([0-5][0-9])(分?)(?![0-9:：分])/#
        let times = original.replacing(clock) { time in
            let colon = time.3 == ":" || time.3 == "："
            guard colon ? time.1 != nil && time.5.isEmpty : !time.5.isEmpty,
                  original[..<time.2.startIndex].last?.isNumber != true, !(isCut.start && time.2.startIndex == original.startIndex),
                  !(isCut.end && colon && time.range.upperBound == original.endIndex) else { return String(time.0) }
            let hour = Int(time.2)!, minute = Int(time.4)!
            let hours = (hour == 2 && time.3 != "时" ? "两" : spell(hour)) + (time.3 == "时" ? "时" : "点")
            return String(time.1 ?? "") + hours + (minute == 0 ? "" : (minute < 10 ? "零" : "") + spell(minute) + "分")
        }
        let measures = ["°C": "摄氏度", "℃": "摄氏度", "kg": "公斤", "km": "公里", "cm": "厘米", "km/h": "公里每小时"]
        let text = times.replacing(#/([0-9]) ?(°C|℃|kg|km\/h|km|cm)(?![a-zA-Z0-9\/²³])/#) { $0.1 + measures[String($0.2)]! }

        let number = #/([A-Za-z][\s-]?)?(?:(US\$|[$€£¥￥])\s?)?([0-9]+(?:,[0-9]{3})*)(?:\.([0-9]+))?(%|[百千万亿萬億]*)/#
        // What a number counts, also at the end of “1到3个月”.
        let units = #/(?:[到至、]\s?[0-9.,]+)*\s?[多余]?(年(?![级級])|[月日号號个個位名只隻条條张張本件次种種天周週家台臺辆輛倍岁歲人点點分秒份杯层層句部度吨噸块塊元米万萬亿億颗顆核款场場架座艘枚页頁章所季支户戶项項处處瓦套集]|世[纪紀]|型(?=糖尿病)|小[时時]|公[里斤]|[摄攝]氏度|英[里尺寸]|厘米|毫[米克升]|平方|立方|[美欧歐]元|英[镑鎊])/#
        var isClear = true
        let result = text.replacing(number) { number in
            let previous = text[..<number.range.lowerBound].last, after = text[number.range.upperBound...]
            // “iPhone 15” and “5G” are read in English.
            if number.1 != nil || after.prefixMatch(of: #/\s?[A-Za-z]/#) != nil { return String(number.0) }
            let digits = number.3.filter { $0 != "," }
            let unit = after.prefixMatch(of: units).map { $0.1 == "號" ? "号" : String($0.1) }
            let historic = unit == "年" && digits.wholeMatch(of: #/1[0-8][0-9]{2}/#) != nil
                && (text[..<number.range.lowerBound].contains(#/(?:公元|[于於在自从從至]) ?$/#)
                    || after.prefixMatch(of: #/ ?年 ?(?:1[0-2]|0?[1-9]) ?月/#) != nil
                    || number.range.lowerBound == text.startIndex && after.prefixMatch(of: #/ ?年[，代（]/#) != nil)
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
            guard let value = Int(digits), !isAmbiguous || historic, !isPart, !isOpen,
                  unit != nil || isOrdinal || currency != nil || !number.5.isEmpty else {
                isClear = false
                return ""
            }
            var spoken = isYear ? spell(digits: digits) : spell(value)
            // “1、2个” stays 二, unlike “1个、2个”.
            let isNext = text[..<number.range.lowerBound].suffix(2).wholeMatch(of: #/[0-9]、/#) != nil
            if digits == "2", number.4 == nil, !isOrdinal, !isNext, !isDate || unit == "年", !["%", "百"].contains(number.5),
               !["型", "世纪", "世紀"].contains(unit) {
                spoken = "两"
            }
            if let fraction = number.4 { spoken += "点" + spell(digits: String(fraction)) }
            if number.5 == "%" { return "百分之" + spoken }
            spoken += number.5
            return isNamed ? spoken : spoken + (currency ?? "")
        }
        // “从一到ten” is harder to follow than English numbers throughout.
        return isClear ? result : original
    }
}
