import XCTest

@MainActor
final class JapanesePunctuationTests: XCTestCase {
    func testStylesMapCommaAndFullStop() {
        let marks = JapanesePunctuationStyle.allCases.map { $0.commaMark + $0.periodMark }
        XCTAssertEqual(marks, ["、。", "，．", "、．", "，。"])
    }

    func testTheSessionTypesTheChosenStyle() {
        let session = KeyboardSession()
        session.setJapanesePunctuation(.comma)
        XCTAssertEqual(session.inputTraits.comma, "，")
        XCTAssertEqual(session.inputTraits.period, "．")
        _ = session.type("hai")
        _ = session.type(session.inputTraits.comma)
        XCTAssertEqual(session.preedit, "はい，")
        XCTAssertEqual(session.enter(), [.insert("はい，")])
        // The keys type the style's marks (traits, japaneseMarks); a mark
        // picked from the symbol panel is kept as picked.
        XCTAssertEqual(session.insertLiteral("。"), [.insert("。")])
        _ = session.type("sou")
        _ = session.type("、")
        XCTAssertEqual(session.preedit, "そう、")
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
