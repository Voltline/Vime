import XCTest
import KanaKanjiConverterModule

final class PhraseTemplateTests: XCTestCase {
    /// Saturday 2026-12-05 09:07 in the test's own time zone.
    private let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 9, minute: 7))!
    private let ja = Locale(identifier: "ja_JP"), zh = Locale(identifier: "zh_Hans_CN")

    func testVariablesFillInTheDateAndTime() {
        XCTAssertEqual(PhraseTemplate.expand("{date}", at: date, locale: ja), "2026-12-05")
        XCTAssertEqual(PhraseTemplate.expand("{time}", at: date, locale: ja), "09:07")
        XCTAssertEqual(PhraseTemplate.expand("{date:M/d(E)}", at: date, locale: ja), "12/5(土)")
        XCTAssertEqual(PhraseTemplate.expand("{date:M/d(E)}", at: date, locale: zh), "12/5(周六)", "Kept formatters are per locale")
        XCTAssertEqual(PhraseTemplate.expand("{date:M/d(E)}", at: date.addingTimeInterval(86400), locale: ja), "12/6(日)")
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
        XCTAssertEqual(japanese.nativeEntries().shortcuts.map(\.word), [today], "Asked again, the filled-in entries come back")
    }

    /// A filled-in date is right only today: choosing it must not teach the
    /// engine or the selection memory, or tomorrow brings back today's date.
    @MainActor func testAFilledInPhraseIsNotLearned() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let suite = "vime.template.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let memoryURL = root.appendingPathComponent("memory")
        try FileManager.default.createDirectory(at: memoryURL, withIntermediateDirectories: true)
        let dictionary = JapaneseUserDictionaryStore(directory: root, defaults: defaults)
        try dictionary.save([.init(reading: "ホシネコ", surface: "{date:M/d}星猫"), .init(reading: "ホシネコ", surface: "星猫連絡室")])
        var input = ComposingText(); RomajiConverter.insert("hoshineko", into: &input)
        let filled = PhraseTemplate.expand("{date:M/d}星猫", locale: JapaneseUserDictionaryStore.templateLocale)
        do {
            let engine = JapaneseCandidateEngine(memoryDirectoryURL: memoryURL, learningEnabled: true, userDictionary: dictionary)
            let values = engine.candidates(for: input, revision: 1, includeCorrections: false)
            let value = try XCTUnwrap(values.first { $0.text == filled && $0.fullConsumption })
            XCTAssertEqual(value.source, .userDictionary)
            XCTAssertFalse(value.learningEligible)
            XCTAssertNil(value.preferenceScope)
            XCTAssertTrue(try XCTUnwrap(values.first { $0.text == "星猫連絡室" }).learningEligible, "A plain entry is still learned")
            let event = CandidateLearningFeedback(id: UUID(), kind: .explicitCandidate, rank: 0, context: "", selectedAt: Date())
            engine.stageSelection(value, event: event)
            engine.resolveFeedback(event.id, accepted: true)
        }
        try dictionary.save([])
        let engine = JapaneseCandidateEngine(memoryDirectoryURL: memoryURL, learningEnabled: true, userDictionary: dictionary)
        XCTAssertFalse(engine.candidates(for: input, revision: 2, includeCorrections: false).contains { $0.text == filled })
    }
}
