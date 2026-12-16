import XCTest

/// 外来语英文: English next to katakana loanwords, and katakana for typed English.
@MainActor
final class KatakanaEnglishTests: XCTestCase {
    private func table() throws -> KatakanaEnglish {
        try XCTUnwrap(KatakanaEnglish.shared, "KatakanaEnglish.tsv is not bundled")
    }

    private func type(_ input: String, enabled: Bool = true) -> KeyboardSession {
        let session = KeyboardSession()
        session.setKatakanaEnglishEnabled(enabled)
        for letter in input { _ = session.type(String(letter)) }
        return session
    }

    // MARK: Table

    func testTableParses() throws {
        let text = "H\tタクシー\ttaxi\nT\ttaxi\tタクシー|タキシー\nX\tbad\nH\tonly-two\n"
        let table = KatakanaEnglish(text: text)
        XCTAssertEqual(table.hint(for: "タクシー"), "taxi")
        XCTAssertEqual(table.katakana(forLetters: "Taxi"), ["タクシー", "タキシー"])
        XCTAssertEqual(table.katakana(forLetters: "bad"), [])
    }

    func testBundledTableHasCommonWordsWithTheMostCommonSpellingFirst() throws {
        let table = try table()
        XCTAssertEqual(table.hint(for: "コンピューター"), "computer")
        XCTAssertEqual(table.hint(for: "パソコン"), "personal computer")
        XCTAssertNil(table.hint(for: "サラリーマン"), "pure wasei-eigo has no English")
        XCTAssertEqual(table.katakana(forLetters: "taxi").first, "タクシー")
        XCTAssertEqual(table.katakana(forLetters: "mail").first, "メール")
        XCTAssertEqual(table.katakana(forLetters: "personalcomputer").first, "パソコン")
    }

    func testParsingTheBundledTableIsQuick() throws {
        let url = try XCTUnwrap(Bundle.keyboardResources.url(forResource: "KatakanaEnglish", withExtension: "tsv"))
        let text = try String(contentsOf: url, encoding: .utf8)
        let start = CFAbsoluteTimeGetCurrent()
        let table = KatakanaEnglish(text: text)
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
        print("KATAKANA parse \(String(format: "%.1f", elapsed)) ms")
        XCTAssertNotNil(table.hint(for: "ゲーム"))
        XCTAssertLessThan(elapsed, 100)
    }

    // MARK: Hints

    func testKatakanaCandidatesShowTheirEnglishWord() throws {
        let session = type("takushi-")
        let presentation = try XCTUnwrap(session.candidatePresentations.first { $0.text == "タクシー" },
                                         "\(session.candidates.prefix(8))")
        XCTAssertEqual(presentation.annotation, "taxi")
        XCTAssertTrue(presentation.accessibilityLabel.contains("taxi"))
        XCTAssertTrue(session.candidatePresentations.filter { $0.text != "タクシー" && !$0.text.contains("タクシ") }
            .allSatisfy { $0.annotation == nil || $0.annotation != "taxi" })
    }

    func testOffShowsNoHint() throws {
        let session = type("takushi-", enabled: false)
        let presentation = try XCTUnwrap(session.candidatePresentations.first { $0.text == "タクシー" })
        XCTAssertNil(presentation.annotation)
    }

    // MARK: Typing English

    func testEnglishThatCannotBeRomajiPutsTheKatakanaFirst() throws {
        for (input, word) in [("computer", "コンピュータ"), ("internet", "インターネット"), ("christmas", "クリスマス")] {
            let session = type(input)
            XCTAssertEqual(session.candidateSnapshots.first?.text, word, "\(input) → \(session.candidates.prefix(6))")
            XCTAssertEqual(session.candidateSnapshots.first?.source, .englishKatakana)
        }
    }

    func testEnglishThatReadsAsRomajiKeepsTheEngineFirst() throws {
        let session = type("game")
        let index = try XCTUnwrap(session.candidateSnapshots.firstIndex { $0.text == "ゲーム" }, "\(session.candidates.prefix(8))")
        XCTAssertLessThanOrEqual(index, EnglishKatakanaCandidates.lowInsertionIndex)
        XCTAssertNotEqual(session.candidateSnapshots.first?.source, .englishKatakana)
        // xi is ぃ, so taxi reads as romaji too.
        let taxi = type("taxi")
        XCTAssertEqual(taxi.candidateSnapshots.firstIndex { $0.source == .englishKatakana },
                       EnglishKatakanaCandidates.lowInsertionIndex, "\(taxi.candidates.prefix(6))")
        // On the way to セット, せt is still romaji, and too short to offer anything.
        XCTAssertFalse(type("set").candidateSnapshots.contains { $0.source == .englishKatakana })
    }

    func testOrdinaryJapaneseIsUnchangedAtTheTop() throws {
        for input in ["watashi", "kaisha", "denwa", "arigatou", "konnichiha", "sushi"] {
            let on = type(input), off = type(input, enabled: false)
            XCTAssertEqual(on.candidates.first, off.candidates.first, input)
            XCTAssertEqual(Array(on.candidates.prefix(EnglishKatakanaCandidates.lowInsertionIndex)),
                           Array(off.candidates.prefix(EnglishKatakanaCandidates.lowInsertionIndex)), input)
        }
    }

    func testChoosingCommitsTheKatakanaAndTeachesNothing() throws {
        let session = type("computer")
        let presentation = try XCTUnwrap(session.candidatePresentations.first)
        XCTAssertEqual(presentation.annotation, "computer")
        XCTAssertNil(session.candidateSnapshots.first?.preferenceScope)
        let token = try XCTUnwrap(presentation.selectionToken)
        XCTAssertEqual(session.chooseCandidate(token), [.insert("コンピュータ")])
        XCTAssertFalse(session.isComposing)
    }

    func testOffKeepsThePlainList() throws {
        let off = type("computer", enabled: false)
        XCTAssertFalse(off.candidateSnapshots.contains { $0.source == .englishKatakana })
        let on = type("computer")
        XCTAssertEqual(on.candidateSnapshots.filter { $0.source != .englishKatakana }.map(\.text), off.candidates)
        on.setKatakanaEnglishEnabled(false)
        XCTAssertEqual(on.candidates, off.candidates, "turning it off refreshes the composition")
    }
}
