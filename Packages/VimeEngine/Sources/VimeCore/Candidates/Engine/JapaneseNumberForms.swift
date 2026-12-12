import Foundation

/// Japanese written forms of a typed integer (百二十三, 一二三, 壱百弐拾参) and
/// unit symbols for kana unit readings (きろ → km, kg). Pure functions; the
/// engine turns them into special conversions.
public nonisolated enum JapaneseNumberForms {
    /// Up to 9999京: twenty digits, the largest unit in everyday use.
    static let maximumDigits = 20

    private static let digits: [Character] = ["〇", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
    private static let groupUnits = ["", "万", "億", "兆", "京"]

    /// The ASCII digits of a reading made only of half- or full-width digits.
    public static func digitString(_ reading: String) -> String? {
        guard !reading.isEmpty, reading.count <= maximumDigits else { return nil }
        var result = ""
        for scalar in reading.unicodeScalars {
            switch scalar.value {
            case 0x30...0x39: result.unicodeScalars.append(scalar)
            case 0xFF10...0xFF19: result.unicodeScalars.append(Unicode.Scalar(scalar.value - 0xFF10 + 0x30)!)
            default: return nil
            }
        }
        return result
    }

    /// Each digit as a kanji numeral: 2026 → 二〇二六, 007 → 〇〇七.
    public static func digitwise(_ number: String) -> String? {
        guard let ascii = digitString(number) else { return nil }
        return String(ascii.map { digits[Int(String($0))!] })
    }

    /// Positional kanji numerals: 123 → 百二十三, 10005 → 一万五, 0 → 〇.
    /// Nil for a leading zero (007), which has no positional reading.
    public static func positional(_ number: String) -> String? {
        grouped(number, ones: digits.map(String.init), tens: ["十", "百", "千"],
                groups: groupUnits, explicitOne: false, zero: "〇")
    }

    /// 大字 for receipts and formal documents: 123 → 壱百弐拾参, 10000 → 壱萬.
    /// Every place keeps its 壱 so no digit can be added later.
    public static func daiji(_ number: String) -> String? {
        grouped(number, ones: ["零", "壱", "弐", "参", "四", "五", "六", "七", "八", "九"],
                tens: ["拾", "百", "千"], groups: ["", "萬", "億", "兆", "京"], explicitOne: true, zero: "零")
    }

    private static func grouped(_ number: String, ones: [String], tens: [String], groups: [String],
                                explicitOne: Bool, zero: String) -> String? {
        guard let ascii = digitString(number) else { return nil }
        if ascii == "0" { return zero }
        guard ascii.first != "0" else { return nil }
        let values = ascii.map { Int(String($0))! }
        var result = ""
        // Four-digit groups from the most significant one.
        let groupCount = (values.count + 3) / 4
        for group in 0..<groupCount {
            let end = values.count - (groupCount - 1 - group) * 4
            let slice = values[max(0, end - 4)..<end]
            var text = ""
            for (offset, value) in slice.enumerated() where value != 0 {
                let place = slice.count - 1 - offset // 0 ones, 1 tens, 2 hundreds, 3 thousands
                if place == 0 { text += ones[value] }
                else { text += (value == 1 && !explicitOne ? "" : ones[value]) + tens[place - 1] }
            }
            guard !text.isEmpty else { continue }
            result += text + groups[groupCount - 1 - group]
        }
        return result
    }

    // MARK: Units

    /// Kana readings of common units and the symbols they stand for. An
    /// ambiguous reading lists each symbol, the most common first.
    static let units: [String: [String]] = [
        // Length, area and volume
        "きろ": ["km", "kg"], "きろめーとる": ["km"], "めーとる": ["m"], "せんち": ["cm"], "せんちめーとる": ["cm"],
        "みり": ["mm", "mg", "mL"], "みりめーとる": ["mm"], "へいほうめーとる": ["m²"], "へいべい": ["m²"],
        "へいほうきろめーとる": ["km²"], "りっぽうめーとる": ["m³"], "りゅうべい": ["m³"], "へくたーる": ["ha"],
        // Weight and capacity
        "ぐらむ": ["g"], "きろぐらむ": ["kg"], "みりぐらむ": ["mg"], "とん": ["t"],
        "りっとる": ["L"], "みりりっとる": ["mL"], "しーしー": ["cc"],
        // Money
        "えん": ["円", "¥", "￥"], "どる": ["$"], "ゆーろ": ["€"], "ぽんど": ["£"], "うぉん": ["₩"],
        // Ratio and temperature
        "ぱーせんと": ["%", "％"], "ど": ["℃", "°"], "せっし": ["℃"], "かし": ["℉"],
        // Speed and pressure
        "じそく": ["km/h"], "へくとぱすかる": ["hPa"],
        // Data, frequency and electricity
        "ばいと": ["B"], "きろばいと": ["KB"], "めがばいと": ["MB"], "ぎがばいと": ["GB"], "てらばいと": ["TB"],
        "へるつ": ["Hz"], "きろへるつ": ["kHz"], "めがへるつ": ["MHz"], "ぎがへるつ": ["GHz"],
        "わっと": ["W"], "きろわっと": ["kW"], "ぼると": ["V"], "あんぺあ": ["A"],
        "かろりー": ["cal"], "きろかろりー": ["kcal"], "でしべる": ["dB"],
    ]

    /// Symbols for a unit reading, optionally after a number: きろ → km, kg;
    /// 5きろ → 5km, 5kg. Full-width digits stay as typed.
    static func unitSymbols(_ reading: String) -> [String] {
        let number = String(reading.prefix { $0.isASCII ? $0.isNumber : ("０"..."９").contains($0) })
        // A hyphen typed for the long vowel (ぱ-せんと) reads as ー.
        let unit = String(reading.dropFirst(number.count).map { "-－‐".contains($0) ? "ー" : $0 })
        guard let symbols = units[unit] else { return [] }
        return symbols.map { number + $0 }
    }
}
