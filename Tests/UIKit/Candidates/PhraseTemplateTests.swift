import XCTest

final class PhraseTemplateTests: XCTestCase {
    /// Saturday 2026-12-05 09:07 in the test's own time zone.
    private let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 9, minute: 7))!
    private let ja = Locale(identifier: "ja_JP"), zh = Locale(identifier: "zh_Hans_CN")

    func testVariablesFillInTheDateAndTime() {
        XCTAssertEqual(PhraseTemplate.expand("{date}", at: date, locale: ja), "2026-12-05")
        XCTAssertEqual(PhraseTemplate.expand("{time}", at: date, locale: ja), "09:07")
        XCTAssertEqual(PhraseTemplate.expand("{date:M/d(E)}", at: date, locale: ja), "12/5(土)")
        XCTAssertEqual(PhraseTemplate.expand("今天是{date:M月d日 EEEE}", at: date, locale: zh), "今天是12月5日 星期六")
        XCTAssertEqual(PhraseTemplate.expand("{date} {time:H時m分}", at: date, locale: ja), "2026-12-05 9時7分")
    }

    func testOtherBracesStayAsTheyAre() {
        for text in ["{name}", "{date", "{}", "a{b}c", "{date:}", "{time:" + String(repeating: "H", count: 40) + "}", "{{date}"] {
            let expected = text == "{{date}" ? "{2026-12-05" : text
            XCTAssertEqual(PhraseTemplate.expand(text, at: date, locale: ja), expected, text)
        }
        XCTAssertFalse(PhraseTemplate.containsVariable("東京"))
    }

    func testDictionariesFillInVariablesWhenAsked() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let suite = "vime.template.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: directory); defaults.removePersistentDomain(forName: suite) }

        let chinese = ChineseUserDictionaryStore(directory: directory, defaults: defaults)
        try chinese.save([ChineseUserPhrase(pinyin: "jin tian", text: "今天是{date:M月d日}"), ChineseUserPhrase(pinyin: "jin tian", text: "今天")])
        XCTAssertEqual(chinese.phrases(spelledBy: "jt", at: date).map(\.text), ["今天是12月5日", "今天"])
        XCTAssertEqual(try chinese.entries().first?.text, "今天是{date:M月d日}", "The stored phrase keeps its variable")

        let japanese = JapaneseUserDictionaryStore(directory: directory, defaults: defaults)
        try japanese.save([.init(reading: "きょう", surface: "{date:M/d}", kind: .shortcut), .init(reading: "とうきょう", surface: "東京")])
        let native = japanese.nativeEntries()
        XCTAssertEqual(native.words.map(\.word), ["東京"])
        let today = PhraseTemplate.expand("{date:M/d}", locale: JapaneseUserDictionaryStore.templateLocale)
        XCTAssertEqual(native.shortcuts.map(\.word), [today])
    }
}
