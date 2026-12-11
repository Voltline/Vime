import XCTest

final class ChineseCandidateRankingTests: XCTestCase {
    private func sentence(_ text: String) -> RimeCandidate { RimeCandidate(text: text, comment: nil, sentence: true) }
    private func word(_ text: String, covers: Bool = false) -> RimeCandidate {
        RimeCandidate(text: text, comment: nil, coversInput: covers)
    }

    private var candidates: [RimeCandidate] {
        [sentence("突破只会起点"), sentence("突破智慧起点"), sentence("突破指挥起点"), sentence("突破智慧奇点"),
         word("突破"), word("土坡"), word("图")]
    }

    func testSentencesLeadAndOnlyTheFirstShowsWithoutTheModel() {
        let run = ChineseCandidateRanking.sentenceRun(candidates)
        XCTAssertEqual(run, 0..<4)
        XCTAssertEqual(ChineseCandidateRanking.order(count: candidates.count, sentences: run), [0, 4, 5, 6])
        XCTAssertEqual(ChineseCandidateRanking.order(count: 3, sentences: 0..<0), [0, 1, 2])
    }

    func testSlotsWeighEverySentence() {
        let slots = ChineseCandidateRanking.slots(candidates) { _ in true }
        XCTAssertEqual(slots.sentences, [0, 1, 2, 3])
        XCTAssertEqual(slots.others, [], "words cover only part of the input")
        XCTAssertEqual(ChineseCandidateRanking.slots(candidates, sentenceLimit: 2) { _ in true }.sentences, [0, 1])
        XCTAssertEqual(ChineseCandidateRanking.slots(candidates) { $0 != "突破只会起点" }.sentences, [],
                       "a first sentence the model may not move keeps the others out")
        XCTAssertEqual(ChineseCandidateRanking.slots(candidates) { $0 != "突破指挥起点" }.sentences, [0, 1, 3])
    }

    func testTheBestSentencesShowFirst() {
        let run = ChineseCandidateRanking.sentenceRun(candidates)
        let slots = ChineseCandidateRanking.slots(candidates) { _ in true }
        // 智慧奇点 wins; 智慧起点 next; the fourth sentence shows no more.
        let order = ChineseCandidateRanking.order(count: candidates.count, sentences: run, slots: slots,
                                                  scores: [-40, -35, -45, -30])
        XCTAssertEqual(order, [3, 1, 0, 4, 5, 6])
        // A small edge is enough between sentences: Rime's order says little there.
        XCTAssertEqual(ChineseCandidateRanking.order(count: candidates.count, sentences: run, slots: slots,
                                                     scores: [-30, -29.8, -40, -40]).first, 1)
        XCTAssertEqual(ChineseCandidateRanking.order(count: candidates.count, sentences: run, slots: slots,
                                                     scores: [-30, .nan, -40, -40]), [0, 4, 5, 6])
    }

    /// A nine-key word typed by its initials pays `initialsCost` wherever it
    /// stands; the others pay their places as if it were not there, and it
    /// does not take one of the `candidateLimit` places from them.
    func testInitialsWordsPayAFixedCost() {
        var initials = word("这个", covers: true)
        initials.initials = true
        let plain = ["一", "以", "已", "亿", "意", "义", "易", "依", "医"].map { word($0, covers: true) }
        let candidates = [plain[0], initials] + plain.dropFirst()
        let slots = ChineseCandidateRanking.slots(candidates) { _ in true }
        XCTAssertEqual(slots.initials, [1])
        XCTAssertEqual(slots.others.count, ChineseCandidateRanking.candidateLimit + 1, "the word joins the eight")
        func order(_ word: Double) -> [Int] {
            let scores = [-5.0, word, -5.5, -6.0] + Array(repeating: -20.0, count: slots.others.count - 4)
            return Array(ChineseCandidateRanking.order(count: candidates.count, sentences: 0..<0, slots: slots,
                                                       scores: scores).prefix(4))
        }
        // 以 at -5.5 is second of the characters: it pays one place, not two.
        XCTAssertEqual(order(-30), [0, 2, 3, 4], "a weak word drops behind")
        XCTAssertEqual(order(-4.4), [0, 1, 2, 3], "-4.4 - 2 beats 以's -5.5 - 1")
        XCTAssertEqual(order(-2.5), [1, 0, 2, 3], "a clear lead takes the first place")
    }

    func testWordsPickedAfterTheSameTextBeforeGainTheirBonus() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ChineseRankingPersonal-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ChinesePersonalRankingCache(directory: directory)
        // After 我们一起, 指挥 was picked twice (once is not enough).
        let words = [word("智慧", covers: true), word("指挥", covers: true), word("只会", covers: true)]
        let slots = ChineseCandidateRanking.slots(words) { _ in true }
        XCTAssertEqual(slots.others, [0, 1, 2])
        cache.record(prevText: "我们一起", committed: "指挥", exclusionsActive: false)
        XCTAssertEqual(ChineseCandidateRanking.personal(words, slots: slots, before: "我们一起", cache: cache), [:])
        cache.record(prevText: "我们一起", committed: "指挥", exclusionsActive: false)
        let personal = ChineseCandidateRanking.personal(words, slots: slots, before: "我们一起", cache: cache)
        XCTAssertEqual(Array(personal.keys), [1])
        XCTAssertEqual(ChineseCandidateRanking.personal(words, slots: slots, before: "明天", cache: cache), [:],
                       "only after the same text")
        func order(_ scores: [Double], personal: [Int: Double]) -> [Int] {
            ChineseCandidateRanking.order(count: words.count, sentences: 0..<0, slots: slots, scores: scores, personal: personal)
        }
        // An edge for 指挥 too small to beat Rime's order: the habit adds to it.
        XCTAssertEqual(order([-10, -9.2, -12], personal: [:]), [0, 1, 2])
        XCTAssertEqual(order([-10, -9.2, -12], personal: personal), [1, 0, 2], "bonus \(personal)")
        // A clear lead for the model stays.
        XCTAssertEqual(order([-10, -16, -12], personal: personal), [0, 2, 1])
    }

    func testSentencesKeepingTheLastLeadResistASmallEdge() {
        let run = ChineseCandidateRanking.sentenceRun(candidates)
        let slots = ChineseCandidateRanking.slots(candidates) { _ in true }
        // 突破智慧 was shown: each sentence keeps what it shares from the start.
        let kept = ChineseCandidateRanking.kept("突破智慧", by: candidates, run: run)
        XCTAssertEqual(kept, [0: 0.5, 1: 1, 2: 0.5, 3: 1])
        XCTAssertEqual(ChineseCandidateRanking.kept("", by: candidates, run: run), [:])
        func lead(_ scores: [Double], kept: [Int: Double]) -> Int? {
            ChineseCandidateRanking.order(count: candidates.count, sentences: run, slots: slots, scores: scores, kept: kept).first
        }
        // A small edge for 指挥 no longer flips it.
        XCTAssertEqual(lead([-40, -30.2, -30, -40], kept: [:]), 2)
        XCTAssertEqual(lead([-40, -30.2, -30, -40], kept: kept), 1)
        // A clear one still does.
        XCTAssertEqual(lead([-40, -32, -30, -40], kept: kept), 2)
    }

    func testWordsKeepTheirRule() {
        // No sentences: the first eight complete candidates, one log probability a place.
        let words = [word("世界", covers: true), word("视界", covers: true), word("事界", covers: true), word("是")]
        let slots = ChineseCandidateRanking.slots(words) { _ in true }
        XCTAssertEqual(slots, ChineseCandidateRanking.Slots(sentences: [], others: [0, 1, 2]))
        let order = ChineseCandidateRanking.order(count: words.count, sentences: 0..<0, slots: slots, scores: [-10, -9.5, -5])
        XCTAssertEqual(order, [2, 0, 1, 3])
        // One sentence competes with complete words as one more slot.
        let mixed = [sentence("你好吗"), word("你好嘛", covers: true), word("你")]
        let mixedSlots = ChineseCandidateRanking.slots(mixed) { _ in true }
        XCTAssertEqual(mixedSlots, ChineseCandidateRanking.Slots(sentences: [0], others: [1]))
        XCTAssertEqual(ChineseCandidateRanking.order(count: 3, sentences: 0..<1, slots: mixedSlots, scores: [-10, -9.5]), [0, 1, 2])
        XCTAssertEqual(ChineseCandidateRanking.order(count: 3, sentences: 0..<1, slots: mixedSlots, scores: [-10, -8]), [1, 0, 2])
    }

    func testTheBestSentenceCompetesWithWords() {
        let list = [sentence("你好吗"), sentence("你好嘛"), word("拟好吗", covers: true), word("你")]
        let slots = ChineseCandidateRanking.slots(list) { _ in true }
        XCTAssertEqual(slots, ChineseCandidateRanking.Slots(sentences: [0, 1], others: [2]))
        let order = ChineseCandidateRanking.order(count: list.count, sentences: 0..<2, slots: slots, scores: [-12, -10, -5])
        XCTAssertEqual(order, [2, 0, 1, 3], "the word beats the best sentence by more than a place")
    }

    func testAStitchedSentenceLeadsOnlyByMoreThanItsCost() {
        let slots = ChineseCandidateRanking.Slots(sentences: [0, 1], others: [2])
        // The second sentence keeps half the settled text: -20.1 + 1.0.
        let best = ChineseCandidateRanking.bestSentenceValue(slots: slots, scores: [-20, -20, -15],
                                                             kept: [1: 0.5], personal: [:])
        XCTAssertEqual(best ?? 0, -19.1, accuracy: 1e-9)
        XCTAssertNil(ChineseCandidateRanking.bestSentenceValue(slots: slots, scores: [-20], kept: [:], personal: [:]))
        let cost = ChineseCandidateRanking.stitchCost
        defer { ChineseCandidateRanking.stitchCost = cost }
        ChineseCandidateRanking.stitchCost = 1
        XCTAssertTrue(ChineseCandidateRanking.stitchLeads(stitched: -20, best: -19.1))
        XCTAssertFalse(ChineseCandidateRanking.stitchLeads(stitched: -20.2, best: -19.1))
        XCTAssertFalse(ChineseCandidateRanking.stitchLeads(stitched: -.infinity, best: -19.1))
    }
}
