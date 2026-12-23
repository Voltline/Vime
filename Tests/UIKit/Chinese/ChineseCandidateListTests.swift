import XCTest

final class ChineseCandidateListTests: XCTestCase {
    private typealias List = ChineseCandidateList

    private func slots(_ rime: [String], order: [Int]? = nil, corrections: [String] = [], correctionLeads: Bool = false,
                       mixed: Int = 0, placement: List.MixedPlacement = .none, phrases: [String] = []) -> [List.Slot] {
        List.slots(rime: rime, order: order ?? Array(rime.indices), corrections: corrections, correctionLeads: correctionLeads,
                   mixed: mixed, placement: placement, phrases: phrases)
    }

    func testRimeAloneKeepsItsOrder() {
        XCTAssertEqual(slots(["你好", "你", "尼"], order: [0, 2, 1]), [.rime(0), .rime(2), .rime(1)])
        XCTAssertEqual(slots([]), [])
    }

    func testCorrectionsGoSecondAndMoveTheirPhraseUp() {
        XCTAssertEqual(slots(["可", "开", "可以"], corrections: ["可以"]), [.rime(0), .correction(0), .rime(1)])
        // One the same as Rime's first shows once, as Rime's.
        XCTAssertEqual(slots(["可以", "可"], corrections: ["可以", "开衣"]), [.rime(0), .correction(1), .rime(1)])
    }

    func testAClearSentenceCorrectionLeads() {
        XCTAssertEqual(slots(["是", "事", "时"], corrections: ["什么", "深么"], correctionLeads: true),
                       [.correction(0), .rime(0), .correction(1), .rime(1), .rime(2)])
        // Only the sentence correction (the first) may lead.
        XCTAssertEqual(slots(["什么", "是"], corrections: ["什么", "深么"], correctionLeads: true),
                       [.rime(0), .correction(1), .rime(1)])
    }

    func testReadingsKeepingCapitalsAllLead() {
        XCTAssertEqual(slots(["今天"], mixed: 2, placement: .leadAll), [.mixed(0), .mixed(1), .rime(0)])
    }

    func testReadingsGoingOnWhereRimeStopsLeadOnce() {
        XCTAssertEqual(slots(["进行", "进"], mixed: 3, placement: .leadFirst),
                       [.mixed(0), .rime(0), .mixed(1), .mixed(2), .rime(1)])
        // Rime has nothing for the rest.
        XCTAssertEqual(slots([], mixed: 2, placement: .leadFirst), [.mixed(0), .mixed(1)])
        // A typo: its correction keeps its place, the readings follow it.
        XCTAssertEqual(slots(["我", "无"], corrections: ["我想"], mixed: 1, placement: .leadFirst),
                       [.rime(0), .correction(0), .mixed(0), .rime(1)])
    }

    func testAReadingTheModelPrefersLeadsAlone() {
        XCTAssertEqual(slots(["这个不过我", "这个"], mixed: 1, placement: .overRime), [.mixed(0), .rime(0), .rime(1)])
        XCTAssertEqual(slots(["这个不过我"], mixed: 1, placement: .none), [.rime(0)])
    }

    func testASentenceThatBeatTheModelsReadingKeepsRankOne() {
        XCTAssertEqual(
            List.slots(rime: ["这个不过我", "这个"], order: [0, 1], corrections: [], correctionLeads: false,
                       mixed: 1, placement: .overRime, phrases: [], generated: ["这个不错哦"], generatedLeads: true),
            [.generated(0), .mixed(0), .rime(0), .rime(1)]
        )
        XCTAssertEqual(
            List.slots(rime: ["我像去", "我"], order: [0, 1], corrections: ["我想去"], correctionLeads: true,
                       mixed: 1, placement: .overRime, phrases: []),
            [.correction(0), .mixed(0), .rime(0), .rime(1)]
        )
    }

    func testUserPhrasesComeFirstAndOnce() {
        XCTAssertEqual(slots(["你好", "你"], phrases: ["你好呀", "你好"]), [.phrase(0), .phrase(1), .rime(1)])
    }

    func testPlacement() {
        XCTAssertEqual(List.placement(readings: 0, capitals: true, rimeShort: true, best: nil, rival: nil), .none)
        XCTAssertEqual(List.placement(readings: 2, capitals: true, rimeShort: false, best: nil, rival: nil), .leadAll)
        XCTAssertEqual(List.placement(readings: 2, capitals: false, rimeShort: true, best: nil, rival: nil), .leadFirst)
        // Rime read the whole input: only the model can tell a word from abbreviations.
        XCTAssertEqual(List.placement(readings: 2, capitals: false, rimeShort: false, best: nil, rival: nil), .none)
        XCTAssertEqual(List.placement(readings: 2, capitals: false, rimeShort: false, best: -10, rival: -12), .overRime)
        XCTAssertEqual(List.placement(readings: 2, capitals: false, rimeShort: false, best: -12, rival: -10), .none)
    }

    func testGeneratedSentencePlacementAndDeduplication() {
        // Leading generated sentence takes rank 1 and deduplicates matching lower Rime candidate.
        XCTAssertEqual(
            List.slots(rime: ["在美国的", "怎么搞的", "在"], order: [0, 1, 2], corrections: [], correctionLeads: false,
                       mixed: 0, placement: .none, phrases: [], generated: ["怎么搞的"], generatedLeads: true),
            [.generated(0), .rime(0), .rime(2)]
        )
        // Non-leading generated sentence goes to rank 2.
        XCTAssertEqual(
            List.slots(rime: ["在美国的", "在"], order: [0, 1], corrections: [], correctionLeads: false,
                       mixed: 0, placement: .none, phrases: [], generated: ["怎么搞的"], generatedLeads: false),
            [.rime(0), .generated(0), .rime(1)]
        )
        // Generated sentence matching Rime's lead is omitted.
        XCTAssertEqual(
            List.slots(rime: ["怎么搞的", "在"], order: [0, 1], corrections: [], correctionLeads: false,
                       mixed: 0, placement: .none, phrases: [], generated: ["怎么搞的"], generatedLeads: true),
            [.rime(0), .rime(1)]
        )
        // User phrases always stay ahead of generated candidates.
        XCTAssertEqual(
            List.slots(rime: ["在美国的", "在"], order: [0, 1], corrections: [], correctionLeads: false,
                       mixed: 0, placement: .none, phrases: ["自定词"], generated: ["怎么搞的"], generatedLeads: true),
            [.phrase(0), .generated(0), .rime(0), .rime(1)]
        )
    }

    func testGeneratedAndCorrectionDeduplicateSameCandidate() {
        let rime = ["我去伤害", "我去商海"]
        let order = [0, 1]

        // Generated leads and correction produces the same text (correctionLeads = false).
        XCTAssertEqual(
            List.slots(rime: rime, order: order, corrections: ["我去上海"], correctionLeads: false,
                       mixed: 0, placement: .none, phrases: [], generated: ["我去上海"], generatedLeads: true),
            [.generated(0), .rime(0), .rime(1)]
        )

        // Both generated and correction lead with the same text (correctionLeads = true).
        XCTAssertEqual(
            List.slots(rime: rime, order: order, corrections: ["我去上海"], correctionLeads: true,
                       mixed: 0, placement: .none, phrases: [], generated: ["我去上海"], generatedLeads: true),
            [.correction(0), .rime(0), .rime(1)]
        )

        // Neither leads, both produce the same text -> appears once at slot 1.
        XCTAssertEqual(
            List.slots(rime: rime, order: order, corrections: ["我去上海"], correctionLeads: false,
                       mixed: 0, placement: .none, phrases: [], generated: ["我去上海"], generatedLeads: false),
            [.rime(0), .generated(0), .rime(1)]
        )
    }
}

final class ChineseEmojiTests: XCTestCase {
    func testTableReadsWordsAndKeepsOrder() {
        let table = ChineseEmoji(text: "# comment\n开心\t😄 😆 🙂\n赞\t👍\nbroken line\n")
        XCTAssertEqual(table.count, 2)
        XCTAssertEqual(table.emoji(for: "开心"), ["😄", "😆", "🙂"])
        XCTAssertEqual(table.emoji(for: "赞"), ["👍"])
        XCTAssertEqual(table.emoji(for: "没有"), [])
    }

    func testBundledTablesCoverCommonWords() {
        XCTAssertGreaterThan(ChineseEmoji.simplified.count, 1000)
        XCTAssertGreaterThan(ChineseEmoji.traditional.count, 1000)
        XCTAssertTrue(ChineseEmoji.simplified.emoji(for: "开心").contains("😄"))
        XCTAssertEqual(ChineseEmoji.simplified.emoji(for: "赞").first, "👍")
        XCTAssertEqual(ChineseEmoji.traditional.emoji(for: "讚").first, "👍")
        // A flag comes with its place's name, not with 旗.
        XCTAssertEqual(ChineseEmoji.simplified.emoji(for: "中国").first, "🇨🇳")
        XCTAssertEqual(ChineseEmoji.simplified.emoji(for: "香港").first, "🇭🇰")
        XCTAssertEqual(ChineseEmoji.traditional.emoji(for: "中國").first, "🇨🇳")
        XCTAssertTrue(ChineseEmoji.simplified.emoji(for: "旗").allSatisfy { !$0.unicodeScalars.contains { (0x1F1E6...0x1F1FF).contains($0.value) } })
    }

    func testBundledPinyinKeysTheSameEmoji() {
        XCTAssertGreaterThan(ChineseEmoji.pinyin.count, 1000)
        XCTAssertTrue(ChineseEmoji.pinyin.emoji(for: "kaixin").contains("😄"))
        XCTAssertEqual(ChineseEmoji.pinyin.emoji(for: "zhongguo").first, "🇨🇳")
        // 烟 is rarely the lead for yan, but its pinyin still finds 🚬.
        XCTAssertTrue(ChineseEmoji.pinyin.emoji(for: "xiangyan").contains("🚬"))
        // 冰 means ice: 🧊 leads for it and for bing, ahead of 🐧 and 兵's ♟️.
        XCTAssertEqual(ChineseEmoji.simplified.emoji(for: "冰").first, "🧊")
        XCTAssertEqual(ChineseEmoji.pinyin.emoji(for: "bing").first, "🧊")
        XCTAssertFalse(ChineseEmoji.pinyin.emoji(for: "bing").contains("🐧"))
    }

    func testEmojiGoFourthAndOn() {
        typealias List = ChineseCandidateList
        let words: [List.Slot] = [.rime(0), .rime(1), .rime(2), .rime(3)]
        XCTAssertEqual(List.inserting(emoji: 2, into: words), [.rime(0), .rime(1), .rime(2), .emoji(0), .emoji(1), .rime(3)])
        XCTAssertEqual(List.inserting(emoji: 1, into: [.rime(0)]), [.rime(0), .emoji(0)])
        XCTAssertEqual(List.inserting(emoji: 0, into: words), words)
    }

    @MainActor
    func testTypingKaixinOffersEmojiAfterTheWordsAndChoosingOneReplacesTheInput() throws {
        guard let session = ChineseInputSession.bundled() else { throw XCTSkip("Bundled Rime data unavailable") }
        for letter in "kaixin" { _ = session.type(String(letter)) }
        let ready = expectation(description: "kaixin candidates ready")
        func poll() {
            if session.candidatesAreCurrent && session.candidatePresentations.contains(where: { $0.source == .emoji }) {
                ready.fulfill()
            } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { poll() } }
        }
        poll()
        wait(for: [ready], timeout: 5)
        let shown = session.candidatePresentations
        XCTAssertEqual(shown.first?.text, "开心")
        let index = try XCTUnwrap(shown.firstIndex { $0.source == .emoji })
        XCTAssertEqual(index, ChineseCandidateList.emojiPosition, "\(shown.prefix(6).map(\.text))")
        XCTAssertEqual(shown[index].text, "😄")
        let edits = session.chooseCandidate(try XCTUnwrap(shown[index].selectionToken))
        XCTAssertTrue(edits.contains(.insert("😄")), "\(edits)")
        XCTAssertFalse(session.isComposing)
    }

    /// A word's emoji show in the skin tone last chosen on the emoji panel.
    @MainActor
    func testWordEmojiFollowTheChosenSkinTone() throws {
        guard let session = ChineseInputSession.bundled() else { throw XCTSkip("Bundled Rime data unavailable") }
        session.emojiTonesProvider = { ["👍": "👍🏽"] }
        for letter in "dianzan" { _ = session.type(String(letter)) }
        let ready = expectation(description: "dianzan candidates ready")
        func poll() {
            if session.candidatesAreCurrent && session.candidatePresentations.contains(where: { $0.source == .emoji }) {
                ready.fulfill()
            } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { poll() } }
        }
        poll()
        wait(for: [ready], timeout: 5)
        let emoji = session.candidatePresentations.filter { $0.source == .emoji }.map(\.text)
        XCTAssertTrue(emoji.contains("👍🏽"), "\(emoji)")
        XCTAssertFalse(emoji.contains("👍"), "\(emoji)")
    }
}
