import XCTest

@MainActor
final class JapanesePunctuationTests: XCTestCase {
    func testStylesMapCommaAndFullStop() {
        XCTAssertEqual(JapanesePunctuationStyle.comma.apply("はい、そう。"), "はい，そう．")
        XCTAssertEqual(JapanesePunctuationStyle.toutenPeriod.apply("、。"), "、．")
        XCTAssertEqual(JapanesePunctuationStyle.commaKuten.apply("、。"), "，。")
        XCTAssertEqual(JapanesePunctuationStyle.touten.apply("、。"), "、。")
        XCTAssertEqual(JapanesePunctuationStyle.comma.apply("abc"), "abc")
    }

    func testTheSessionTypesTheChosenStyle() {
        let session = KeyboardSession()
        session.setJapanesePunctuation(.comma)
        XCTAssertEqual(session.inputTraits.comma, "，")
        XCTAssertEqual(session.inputTraits.period, "．")
        _ = session.type("hai")
        _ = session.type("、")
        XCTAssertEqual(session.preedit, "はい，")
        XCTAssertEqual(session.enter(), [.insert("はい，")])
        XCTAssertEqual(session.insertLiteral("。"), [.insert("．")], "the kana pad's punctuation key too")
        _ = session.toggleEnglish()
        XCTAssertEqual(session.insertLiteral("。"), [.insert("。")], "English leaves symbols as they are")
    }

    func testTheFullWidthPeriodEndsASentence() {
        XCTAssertEqual(VimeLanguageModel.sentenceContext("はい，そう．つぎは"), "つぎは")
        XCTAssertEqual(KeyboardSentMessage.generationContext(after: "はい，そう．"), "はい，そう，")
    }

    func testPreferenceDefaultsToToutenKuten() throws {
        let suite = "JapanesePunctuationTests." + UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let preferences = KeyboardPreferences(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertEqual(preferences.japanesePunctuation, .touten)
        preferences.japanesePunctuation = .toutenPeriod
        XCTAssertEqual(preferences.snapshot.japanesePunctuation, .toutenPeriod)
    }
}
