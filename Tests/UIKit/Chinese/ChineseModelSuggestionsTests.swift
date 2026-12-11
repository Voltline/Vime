import XCTest

final class ChineseModelSuggestionsTests: XCTestCase {
    private func item(_ text: String) -> RimeContinuation {
        RimeContinuation(text: text, genuine: text, code: "x")
    }

    func testModelScoresReorderDictionaryPhrases() {
        let rime = [item("天"), item("们"), item("的")]
        let merged = ChineseModelSuggestions.merged(rime: rime, scores: [-6, -1, -3], modelWords: [],
                                                    limit: 12, display: { $0 })
        XCTAssertEqual(merged.map(\.text), ["们", "的", "天"])
    }

    func testModelWordsJoinAndYieldToDictionary() {
        let rime = [item("们"), item("天")]
        let words = [ChineseModelSuggestions.ModelWord(text: "已经", logProbability: -1.5),
                     ChineseModelSuggestions.ModelWord(text: "们", logProbability: -0.5),
                     ChineseModelSuggestions.ModelWord(text: "可以", logProbability: -9)]
        let merged = ChineseModelSuggestions.merged(rime: rime, scores: [-2, -4], modelWords: words,
                                                    limit: 12, display: { "<\($0)>" })
        // 们 scores −2 + bonus 1 = −1, ahead of 已经 at −1.5; 们 appears once.
        XCTAssertEqual(merged.map(\.text), ["们", "<已经>", "天", "<可以>"])
        XCTAssertEqual(merged[1].genuine, "已经")
        XCTAssertEqual(merged[1].code, "", "model words carry no code: they continue by their text")
    }

    func testWithoutScoresRimeOrderStandsAndModelWordsFollow() {
        let rime = [item("天"), item("们")]
        let words = [ChineseModelSuggestions.ModelWord(text: "已经", logProbability: -0.1)]
        let merged = ChineseModelSuggestions.merged(rime: rime, scores: nil, modelWords: words,
                                                    limit: 2, display: { $0 })
        XCTAssertEqual(merged.map(\.text), ["天", "们"])
    }

    func testModelOnlyWordsAreCapped() {
        let words = (0..<8).map { ChineseModelSuggestions.ModelWord(text: "词\($0)", logProbability: -Double($0)) }
        let merged = ChineseModelSuggestions.merged(rime: [], scores: [], modelWords: words, limit: 12, display: { $0 })
        XCTAssertEqual(merged.count, ChineseModelSuggestions.modelOnlyLimit)
    }

    func testNextWordsKeepHanWordsAndLikelySingleCharacters() {
        let vocabulary: [Int32: String] = [4: "我们", 7: "的", 8: "abc", 9: "，", 10: "吗", 11: "一个", 12: "非常非常好"]
        var logits = [Float](repeating: -30, count: 16)
        logits[4] = 2   // reserved marker, never offered
        logits[7] = 5   // 的: one character, very likely
        logits[8] = 4
        logits[9] = 4
        logits[10] = -5 // 吗: one character, unlikely
        logits[11] = 3
        logits[12] = 3  // five characters
        let words = ChineseModelSuggestions.nextWords(logits: logits) { vocabulary[$0] }
        XCTAssertEqual(words.map(\.text), ["的", "一个"])
        XCTAssertTrue(words.allSatisfy { $0.logProbability < 0 })
    }

    @MainActor func testTheFirstWordInAnEmptyFieldFollowsTheMessageJustSent() {
        XCTAssertEqual(ChineseInputSession.suggestionContext(left: "我", after: "我", sent: "明天去看电影吗？"),
                       KeyboardSentMessage.generationContext(after: "明天去看电影吗？"))
        XCTAssertEqual(ChineseInputSession.suggestionContext(left: "今天我", after: "我", sent: "明天去看电影吗？"), "今天",
                       "text in the field comes first")
        XCTAssertEqual(ChineseInputSession.suggestionContext(left: "", after: "我", sent: nil), "")
    }
}
