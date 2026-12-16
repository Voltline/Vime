import XCTest
@testable import VimeCore

/// Japanese post-composition order on the native engine follows the old
/// engine: dictionary words stay as they are until the model or the user's
/// history adds a word, then the whole pool is reranked.
final class NativeNextWordRankingTests: XCTestCase {
    private func word(_ text: String, _ logP: Double) -> ScoredNextWord {
        ScoredNextWord(text: text, logProbabilitySum: logP, tokenCount: 1)
    }
    private let open = LearningExclusionList(bundle: Bundle(for: NativeNextWordRankingTests.self), resource: "NoSuchList")

    func testDictionaryOrderKeptWhenNothingNew() {
        var reranked = false
        let result = NativeInputSession.rankedJapaneseSuggestions(
            base: ["を", "が", "は"], generated: [word("が", -1)], history: [],
            userScores: [:], leftContext: "日本", blocklist: open
        ) { reranked = true; return $0 }
        XCTAssertEqual(result, ["を", "が", "は"])
        XCTAssertFalse(reranked)
    }

    func testNewWordsRerankWholePool() {
        var seen: [String] = []
        let result = NativeInputSession.rankedJapaneseSuggestions(
            base: ["を", "が"], generated: [word("の", -0.5), word("が", -1)], history: [],
            userScores: [:], leftContext: "日本", blocklist: open
        ) { pool in
            seen = pool.map(\.text)
            return pool.sorted { $0.text == "の" && $1.text != "の" }
        }
        XCTAssertEqual(Set(seen), ["を", "が", "の"])
        XCTAssertEqual(result.first, "の", "the rerank decides the order of dictionary words too")
    }

    func testUserScoreLiftsDictionaryWord() {
        let result = NativeInputSession.rankedJapaneseSuggestions(
            base: ["を", "が"], generated: [], history: [],
            userScores: ["が": 2], leftContext: "日本", blocklist: open
        ) { $0 }
        XCTAssertEqual(result, ["が", "を"])
    }

    func testHistoryNeedsAdmissionMargin() {
        let far = NativeInputSession.personalizedNextWords(
            [word("の", -1)], history: [word("へ", -1 - CandidatePreferenceMemory.Policy.historyAdmissionMargin - 0.1)],
            userScores: ["へ": 3])
        XCTAssertEqual(far.map(\.text), ["の"])
        let near = NativeInputSession.personalizedNextWords(
            [word("の", -1)], history: [word("へ", -2)], userScores: ["へ": 3])
        XCTAssertEqual(near.map(\.text), ["へ", "の"])
        XCTAssertEqual(near.first?.source, .userHistory)
    }

    func testReplacementScoredByAddedText() {
        var seen: [String] = []
        let result = NativeInputSession.rankedJapaneseSuggestions(
            base: ["を", "日本語"], replaces: ["日本語": "日本"], generated: [word("の", -1)], history: [],
            userScores: [:], leftContext: "日本", blocklist: open
        ) { pool in seen = pool.map(\.text); return pool }
        XCTAssertTrue(seen.contains("語") && !seen.contains("日本語"), "the model scores 語 after 日本, not 日本語")
        XCTAssertTrue(result.contains("日本語") && !result.contains("語"))
    }
}
