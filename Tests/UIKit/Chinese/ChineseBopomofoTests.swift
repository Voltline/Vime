import XCTest

final class BopomofoTests: XCTestCase {
    func testZhuyin() {
        let expected = [
            "zhong": "ㄓㄨㄥ", "guo": "ㄍㄨㄛ", "ni": "ㄋㄧ", "hao": "ㄏㄠ", "yu": "ㄩ", "yue": "ㄩㄝ",
            "yun": "ㄩㄣ", "yong": "ㄩㄥ", "jiong": "ㄐㄩㄥ", "xian": "ㄒㄧㄢ", "ying": "ㄧㄥ", "wen": "ㄨㄣ",
            "weng": "ㄨㄥ", "zi": "ㄗ", "zhi": "ㄓ", "er": "ㄦ", "lve": "ㄌㄩㄝ", "you": "ㄧㄡ", "e": "ㄜ",
            "lun": "ㄌㄨㄣ", "jun": "ㄐㄩㄣ", "bin": "ㄅㄧㄣ", "dui": "ㄉㄨㄟ", "liu": "ㄌㄧㄡ", "ri": "ㄖ",
        ]
        for (syllable, zhuyin) in expected { XCTAssertEqual(Bopomofo.zhuyin(of: syllable), zhuyin, syllable) }
        XCTAssertNil(Bopomofo.zhuyin(of: "ng"))
    }

    func testEverySyllableHasItsOwnCode() {
        var seen: [String: String] = [:]
        for syllable in PinyinSpellingCorrection.syllables.sorted() where syllable.contains(where: { "aeiouv".contains($0) }) {
            guard let code = Bopomofo.code(of: syllable) else { return XCTFail(syllable) }
            XCTAssertNil(seen[code], "\(syllable) and \(seen[code] ?? "") share \(code)")
            seen[code] = syllable
        }
    }

    func testKeys() {
        let layout = Bopomofo.shared
        XCTAssertEqual(layout.rimeKeys(for: "ㄓ"), "5")
        XCTAssertEqual(layout.rimeKeys(for: "ㄥ"), "/")
        XCTAssertEqual(layout.rimeKeys(for: "ˇ"), "3")
        XCTAssertNil(layout.rimeKeys(for: "a"))
        XCTAssertNil(layout.rimeKeys(for: "1"))
        XCTAssertEqual(Set(Bopomofo.rows.joined()).count, 41, "37 symbols and four tones, once each")
    }

    func testReadings() {
        let layout = Bopomofo.shared
        XCTAssertEqual(layout.readings(ofPreedit: "5j/ eji"), ["ㄓㄨㄥ", "ㄍㄨㄛ"])
        XCTAssertEqual(layout.readings(ofPreedit: "vu03u"), ["ㄒㄧㄢˇ", "ㄧ"])
        XCTAssertEqual(layout.pinyin(ofKeys: "5j/eji"), "zhongguo")
        XCTAssertEqual(layout.pinyin(ofKeys: "vu4u.4"), "xiyou")
        XCTAssertNil(layout.pinyin(ofKeys: "=="))
        // Generation reads a last lone initial (ㄅ) as b after a break; the
        // plain reading, for phrases and contacts, has no such syllable.
        XCTAssertNil(layout.pinyin(ofKeys: "5j/eji1"))
        XCTAssertEqual(layout.pinyin(ofKeys: "5j/eji1", endingInitial: true), "zhongguo'b")
        XCTAssertNil(layout.pinyin(ofKeys: "5j/eji14", endingInitial: true), "a tone ends no syllable here")
        XCTAssertNil(layout.pinyin(ofKeys: "1", endingInitial: true), "an initial alone is no sentence")
        XCTAssertNil(layout.pinyin(ofKeys: "5j/1eji", endingInitial: true), "only at the end")
        XCTAssertEqual(layout.syllables(ofKeys: "5j/6eji"), ["zhong", "guo"])
        XCTAssertEqual(Bopomofo.neighbours(of: "1"), ["2", "q"])
        XCTAssertEqual(Set(Bopomofo.neighbours(of: "w")), ["q", "e", "2", "s"])
    }
}

@MainActor
final class ChineseBopomofoSessionTests: XCTestCase {
    private static let user = FileManager.default.temporaryDirectory
        .appendingPathComponent("ChineseBopomofoSessionTests-\(UUID().uuidString)")

    private func session() throws -> ChineseInputSession {
        let data = try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled")
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: Self.user))
        session.setChineseLanguageModel(false)
        session.setChineseLayout(.bopomofo)
        return session
    }

    private func waitUntilCurrent(_ session: ChineseInputSession, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(10)
        while !session.candidatesAreCurrent && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        XCTAssertTrue(session.candidatesAreCurrent, "Rime did not answer", file: file, line: line)
    }

    private func type(_ session: ChineseInputSession, _ symbols: String) {
        for symbol in symbols { _ = session.type(String(symbol)) }
        waitUntilCurrent(session)
    }

    func testSymbolsCompose() throws {
        let session = try session()
        type(session, "ㄋㄧˇㄏㄠˇ")
        XCTAssertEqual(session.candidatePresentations.first?.text, "你好")
        XCTAssertEqual(session.markedText?.text, "ㄋㄧˇ" + ChineseInputSession.syllableGap + "ㄏㄠˇ")
        XCTAssertEqual(session.enter(), [.insert("ㄋㄧˇㄏㄠˇ")], "Return commits the symbols")
    }

    func testSymbolsTypedOnDigitKeysShowAsSymbols() throws {
        // ㄅ, ㄉ and ㄓ sit on 1, 2 and 5; before a tone the preedit is only keys.
        for (symbols, shown) in [("ㄅㄨ", "ㄅㄨ"), ("ㄓㄜ", "ㄓㄜ")] {
            let session = try session()
            type(session, symbols)
            XCTAssertEqual(session.markedText?.text, shown)
            XCTAssertEqual(session.enter(), [.insert(shown)], "Return commits the symbols")
        }
    }

    func testTonesAreOptional() throws {
        let session = try session()
        type(session, "ㄓㄨㄥㄍㄨㄛ")
        XCTAssertTrue(session.candidatePresentations.prefix(3).contains { $0.text == "中国" })
    }

    func testToneSplitsSyllables() throws {
        let session = try session()
        // ㄒㄧㄢ is one syllable; a tone after ㄒㄧ makes it two, 西安.
        type(session, "ㄒㄧㄢ")
        XCTAssertFalse(session.candidatePresentations.prefix(3).contains { $0.text == "西安" })
        session.reset(preservingContext: false)
        type(session, "ㄒㄧ ㄢ".replacingOccurrences(of: " ", with: "˙"))
        XCTAssertTrue(session.candidatePresentations.prefix(3).contains { $0.text == "西安" })
    }

    func testInitialsAbbreviate() throws {
        let session = try session()
        type(session, "ㄓㄍ")
        XCTAssertTrue(session.candidatePresentations.prefix(5).contains { $0.text == "中国" })
    }

    func testDigitDoesNotOpenNumbers() throws {
        let session = try session()
        // ㄒ types the code v, which must not open the 人民币 buffer.
        type(session, "ㄒ")
        _ = session.type("1")
        XCTAssertEqual(session.markedText?.text, "ㄒ1")
    }

    func testTraditionalCharacters() throws {
        let session = try session()
        session.setTraditionalChinese(true)
        defer { session.setTraditionalChinese(false) }
        var committed: [KeyboardEdit] = []
        session.onCommittedEdits = { committed += $0.edits }
        type(session, "ㄊㄡˊㄈㄚˇ")
        XCTAssertEqual(session.candidatePresentations.first?.text, "頭髮")
        let token = try XCTUnwrap(session.candidatePresentations.first?.selectionToken)
        committed += session.chooseCandidate(token)
        waitUntilCurrent(session)
        XCTAssertEqual(committed, [.insert("頭髮")])
        XCTAssertFalse(session.isComposing)
    }

    func testTraditionalUsesTaiwanPhrasing() throws {
        let session = try session()
        session.setTraditionalChinese(true)
        defer { session.setTraditionalChinese(false) }
        type(session, "ㄖㄨㄢˇㄐㄧㄢˋ")
        XCTAssertTrue(session.candidatePresentations.prefix(3).contains { $0.text == "軟體" })
        XCTAssertFalse(session.candidatePresentations.contains { $0.text == "軟件" })
    }

    func testBackspaceTakesOneSymbol() throws {
        let session = try session()
        type(session, "ㄋㄧˇㄏㄠ")
        _ = session.backspace()
        waitUntilCurrent(session)
        XCTAssertEqual(session.markedText?.text, "ㄋㄧˇ" + ChineseInputSession.syllableGap + "ㄏ")
        _ = session.backspace()
        waitUntilCurrent(session)
        XCTAssertEqual(session.markedText?.text, "ㄋㄧˇ")
        _ = session.backspace()
        waitUntilCurrent(session)
        XCTAssertEqual(session.markedText?.text, "ㄋㄧ", "the tone goes on its own")
        _ = session.backspace()
        _ = session.backspace()
        waitUntilCurrent(session)
        XCTAssertFalse(session.isComposing)
    }

    func testSpaceTakesTheLead() throws {
        let session = try session()
        var committed: [KeyboardEdit] = []
        session.onCommittedEdits = { committed += $0.edits }
        type(session, "ㄋㄧˇㄏㄠˇ")
        committed += session.space()
        waitUntilCurrent(session)
        XCTAssertEqual(committed, [.insert("你好")])
        XCTAssertFalse(session.isComposing)
    }

    func testChoosingTheFirstWordLeavesTheRest() throws {
        let session = try session()
        var committed: [KeyboardEdit] = []
        session.onCommittedEdits = { committed += $0.edits }
        type(session, "ㄓㄨㄥㄍㄨㄛˊㄖㄣˊ")
        let index = try XCTUnwrap(session.candidatePresentations.firstIndex { $0.text == "中国" })
        let token = try XCTUnwrap(session.candidatePresentations[index].selectionToken)
        committed += session.chooseCandidate(token)
        waitUntilCurrent(session)
        XCTAssertTrue(session.isComposing, "人 is still to choose")
        XCTAssertTrue(session.candidatePresentations.prefix(3).contains { $0.text == "人" })
        let rest = try XCTUnwrap(session.candidatePresentations.first { $0.text == "人" }?.selectionToken)
        committed += session.chooseCandidate(rest)
        waitUntilCurrent(session)
        XCTAssertEqual(committed.map { if case .insert(let text) = $0 { text } else { "" } }.joined(), "中国人")
        XCTAssertFalse(session.isComposing)
    }

    func testFullPinyinAgain() throws {
        let session = try session()
        session.setChineseLayout(.fullPinyin)
        _ = session.type("nihao")
        waitUntilCurrent(session)
        XCTAssertEqual(session.candidatePresentations.first?.text, "你好")
    }
}
