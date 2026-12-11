import XCTest
import KanaKanjiConverterModule

final class JapaneseNumberFormsTests: XCTestCase {
    func testPositionalKanjiNumerals() {
        let cases: [(String, String)] = [
            ("0", "〇"), ("1", "一"), ("10", "十"), ("11", "十一"), ("20", "二十"), ("100", "百"), ("101", "百一"),
            ("110", "百十"), ("123", "百二十三"), ("1000", "千"), ("1001", "千一"), ("2026", "二千二十六"),
            ("10000", "一万"), ("10005", "一万五"), ("11000", "一万千"), ("100000", "十万"),
            ("1000000", "百万"), ("12345678", "千二百三十四万五千六百七十八"), ("100000000", "一億"),
            ("100000005", "一億五"), ("100010000", "一億一万"), ("1000000000000", "一兆"),
            ("10000000000000000", "一京"), ("99999999999999999999", "九千九百九十九京九千九百九十九兆九千九百九十九億九千九百九十九万九千九百九十九"),
            ("１２３", "百二十三"),
        ]
        for (input, expected) in cases { XCTAssertEqual(JapaneseNumberForms.positional(input), expected, input) }
    }

    func testDigitwiseKanjiNumerals() {
        XCTAssertEqual(JapaneseNumberForms.digitwise("123"), "一二三")
        XCTAssertEqual(JapaneseNumberForms.digitwise("2026"), "二〇二六")
        XCTAssertEqual(JapaneseNumberForms.digitwise("0"), "〇")
        XCTAssertEqual(JapaneseNumberForms.digitwise("007"), "〇〇七")
        XCTAssertEqual(JapaneseNumberForms.digitwise("０８０"), "〇八〇")
    }

    func testDaiji() {
        let cases: [(String, String)] = [
            ("0", "零"), ("1", "壱"), ("2", "弐"), ("3", "参"), ("10", "壱拾"), ("11", "壱拾壱"), ("123", "壱百弐拾参"),
            ("1000", "壱千"), ("10000", "壱萬"), ("10005", "壱萬五"), ("30000", "参萬"), ("100000000", "壱億"),
            ("2350000", "弐百参拾五萬"),
        ]
        for (input, expected) in cases { XCTAssertEqual(JapaneseNumberForms.daiji(input), expected, input) }
    }

    func testLeadingZerosAndLimits() {
        XCTAssertNil(JapaneseNumberForms.positional("007"), "A leading zero has no positional reading")
        XCTAssertNil(JapaneseNumberForms.daiji("0123"))
        XCTAssertNil(JapaneseNumberForms.positional("00"))
        let tooLong = String(repeating: "1", count: JapaneseNumberForms.maximumDigits + 1)
        XCTAssertNil(JapaneseNumberForms.positional(tooLong))
        XCTAssertNil(JapaneseNumberForms.digitwise(tooLong))
        XCTAssertNil(JapaneseNumberForms.positional(""))
        for input in ["12a", "1.5", "1,000", "-3", "一二"] { XCTAssertNil(JapaneseNumberForms.digitString(input), input) }
    }

    func testUnitReadings() {
        XCTAssertEqual(JapaneseNumberForms.unitSymbols("きろ"), ["km", "kg"])
        XCTAssertEqual(JapaneseNumberForms.unitSymbols("めーとる"), ["m"])
        XCTAssertEqual(JapaneseNumberForms.unitSymbols("せんち"), ["cm"])
        XCTAssertEqual(JapaneseNumberForms.unitSymbols("ぐらむ"), ["g"])
        XCTAssertEqual(JapaneseNumberForms.unitSymbols("りっとる"), ["L"])
        XCTAssertEqual(JapaneseNumberForms.unitSymbols("どる"), ["$"])
        XCTAssertEqual(JapaneseNumberForms.unitSymbols("えん"), ["円", "¥", "￥"])
        XCTAssertEqual(JapaneseNumberForms.unitSymbols("ぱーせんと"), ["%", "％"])
        XCTAssertEqual(JapaneseNumberForms.unitSymbols("ぱ-せんと"), ["%", "％"])
        XCTAssertEqual(JapaneseNumberForms.unitSymbols("ど"), ["℃", "°"])
        XCTAssertEqual(JapaneseNumberForms.unitSymbols("5きろ"), ["5km", "5kg"])
        XCTAssertEqual(JapaneseNumberForms.unitSymbols("２５ど"), ["２５℃", "２５°"])
        XCTAssertEqual(JapaneseNumberForms.unitSymbols("きろめーとる"), ["km"])
        for reading in ["", "5", "きろめ", "ねこ", "きろ5"] {
            XCTAssertEqual(JapaneseNumberForms.unitSymbols(reading), [], reading)
        }
        for (reading, symbols) in JapaneseNumberForms.units {
            XCTAssertFalse(symbols.isEmpty, reading)
            XCTAssertEqual(Set(symbols).count, symbols.count, reading)
            XCTAssertTrue(reading.allSatisfy { ("ぁ"..."ゖ").contains($0) || $0 == "ー" }, reading)
        }
    }
}

@MainActor
final class JapaneseNumberFormRankingTests: XCTestCase {
    private func query(_ input: String) -> ComposingText {
        var value = ComposingText(); RomajiConverter.insert(input, into: &value); return value
    }

    func testNumberFormsFollowTheTypedDigits() throws {
        let engine = JapaneseCandidateEngine()
        for (input, forms) in [("123", ["百二十三", "一二三", "壱百弐拾参"]), ("10005", ["一万五", "一〇〇〇五", "壱萬五"]),
                               ("007", ["〇〇七"])] {
            engine.reset()
            let values = engine.candidates(for: query(input), revision: 1, includeCorrections: false)
            print("NUMBER_FORMS \(input) \(values.prefix(12).map(\.text))")
            let typed = try XCTUnwrap(values.firstIndex { $0.text == input })
            XCTAssertLessThanOrEqual(typed, 2, "The typed digits stay near the front")
            for (offset, form) in forms.enumerated() {
                let index = try XCTUnwrap(values.firstIndex { $0.text == form && $0.source == .specialConversion }, form)
                XCTAssertTrue(values[index].fullConsumption)
                XCTAssertFalse(values[index].learningEligible)
                if offset > 0 { XCTAssertGreaterThan(index, typed, "\(form) follows the typed digits") }
            }
        }
    }

    func testUnitSymbolsNeverDisplaceTheWord() throws {
        let engine = JapaneseCandidateEngine()
        for (input, word, symbols) in [("kiro", "キロ", ["km", "kg"]), ("guramu", "グラム", ["g"]), ("enn", "円", ["¥"]),
                                       ("pa-sento", nil, ["%"]), ("5kiro", nil, ["5km", "5kg"])] as [(String, String?, [String])] {
            engine.reset()
            let values = engine.candidates(for: query(input), revision: 1, includeCorrections: false)
            print("UNIT_FORMS \(input) \(values.prefix(12).map(\.text))")
            let first = try XCTUnwrap(values.first)
            XCTAssertNotEqual(first.source, .specialConversion, input)
            if let word { XCTAssertTrue(values.prefix(3).contains { $0.text == word }, input) }
            // A symbol the dictionary also has (g, ￥) may arrive under its source.
            for symbol in symbols { XCTAssertTrue(values.contains { $0.text == symbol }, symbol) }
        }
    }
}
