import XCTest

/// 拆字: u followed by the pinyin of a character's components finds it, its
/// reading shown with it (radical_lookup in vime_pinyin).
@MainActor
final class ChineseRadicalLookupTests: XCTestCase {
    private static let user = FileManager.default.temporaryDirectory
        .appendingPathComponent("ChineseRadicalLookupTests-\(UUID().uuidString)")

    private func session(model: Bool = false) throws -> ChineseInputSession {
        let data = try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled")
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: Self.user))
        session.setChineseLanguageModel(model)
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

    private func type(_ session: ChineseInputSession, _ letters: String) {
        for letter in letters { _ = session.type(String(letter)) }
        waitUntilCurrent(session)
    }

    func testComponentsSpellTheCharacterWithItsReading() throws {
        let session = try session()
        type(session, "uwuniao")
        // Second is the letters typed; the characters come around them.
        let shown = try XCTUnwrap(session.candidatePresentations.prefix(4).first { $0.text == "鹜" },
                                  "敄 + 鸟 = 鹜")
        XCTAssertTrue(shown.detailAnnotation?.contains("wu") ?? false, "reading: \(shown.detailAnnotation ?? "none")")
    }

    func testCharactersWithAReadingComeFirst() throws {
        let session = try session()
        type(session, "uwangyan")
        let shown = session.candidatePresentations.filter { $0.text != "uwangyan" }
        XCTAssertTrue(shown.prefix(5).contains { $0.text == "琰" }, "王 + 炎 = 琰")
        let readings = shown.map { !($0.detailAnnotation ?? "").isEmpty }
        XCTAssertEqual(readings, readings.sorted { $0 && !$1 }, "no reading-less character before one with a reading")
    }

    func testOnlyDrawableCharactersAreShown() throws {
        let session = try session()
        // Partial input lists components and extension characters too.
        for input in ["uwang", "ukou", "uyuye", "ushui"] {
            type(session, input)
            let undrawn = session.candidatePresentations.map(\.text).filter { !SystemGlyphs.draws($0) }
            XCTAssertEqual(undrawn, [], input)
            for _ in input { _ = session.backspace() }
            waitUntilCurrent(session)
        }
    }

    func testChoosingCommitsTheCharacter() throws {
        let session = try session(model: true)
        var committed: [KeyboardEdit] = []
        session.onCommittedEdits = { committed += $0.edits }
        type(session, "uyuye")
        let token = try XCTUnwrap(session.candidatePresentations.first { $0.text == "颙" }?.selectionToken, "禺 + 页 = 颙")
        committed += session.chooseCandidate(token)
        waitUntilCurrent(session)
        XCTAssertEqual(committed, [.insert("颙")])
        XCTAssertFalse(session.isComposing)
    }

    func testTheLettersTypedComeSecondAndKeepTheirU() throws {
        let session = try session()
        var committed: [KeyboardEdit] = []
        session.onCommittedEdits = { committed += $0.edits }
        type(session, "uwuniao")
        XCTAssertEqual(session.markedText?.text, "uwuniao", "the marked text keeps the u")
        let shown = session.candidatePresentations.map(\.text)
        XCTAssertEqual(shown.dropFirst().first, "uwuniao", "\(shown.prefix(4))")
        XCTAssertNotEqual(shown.first, "uwuniao", "a 拆字 character still leads")
        let token = try XCTUnwrap(session.candidatePresentations.first { $0.text == "uwuniao" }?.selectionToken)
        committed += session.chooseCandidate(token)
        waitUntilCurrent(session)
        XCTAssertEqual(committed, [.insert("uwuniao")])
        XCTAssertFalse(session.isComposing)
    }

    func testWithLookupOffOnlyTheLettersAreOffered() throws {
        let session = try session()
        session.setRadicalLookup(false)
        var committed: [KeyboardEdit] = []
        session.onCommittedEdits = { committed += $0.edits }
        type(session, "uwuniao")
        XCTAssertEqual(session.candidatePresentations.map(\.text), ["uwuniao"])
        XCTAssertEqual(session.markedText?.text, "uwuniao")
        committed += session.space()
        waitUntilCurrent(session)
        XCTAssertEqual(committed.compactMap { if case .insert(let text) = $0 { text } else { nil } }.joined(), "uwuniao")
        XCTAssertFalse(session.isComposing)
    }

    func testPlainPinyinIsUnchanged() throws {
        let session = try session()
        type(session, "nihao")
        XCTAssertEqual(session.candidatePresentations.first?.text, "你好")
        XCTAssertNil(session.candidatePresentations.first?.detailAnnotation)
    }

    func testShuangpinKeepsUAsAnInitial() throws {
        let session = try session()
        session.setChineseLayout(.shuangpin, shuangpin: .flypy)
        defer { session.setChineseLayout(.fullPinyin) }
        // Xiaohe u is sh: ui = shi.
        type(session, "uiui")
        XCTAssertTrue(session.candidatePresentations.prefix(5).contains { $0.text == "事实" })
    }
}
