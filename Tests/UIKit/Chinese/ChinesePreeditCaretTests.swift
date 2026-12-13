import XCTest

/// The caret placed inside open pinyin: keys and BackSpace act there, the
/// candidates cover the input before it, and choosing one sends it to the end.
@MainActor
final class ChinesePreeditCaretTests: XCTestCase {
    private static let user = FileManager.default.temporaryDirectory
        .appendingPathComponent("ChinesePreeditCaretTests-\(UUID().uuidString)")
    private var batches: [KeyboardCommitBatch] = []

    private func session() throws -> ChineseInputSession {
        let data = try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled")
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: Self.user))
        session.setChineseLanguageModel(false)
        session.onCommittedEdits = { [weak self] in self?.batches.append($0) }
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

    private func choose(_ text: String, in session: ChineseInputSession, file: StaticString = #filePath,
                        line: UInt = #line) throws -> [KeyboardEdit] {
        let token = try XCTUnwrap(session.candidatePresentations.first { $0.text == text }?.selectionToken,
                                  "\(session.candidatePresentations.prefix(12).map(\.text))", file: file, line: line)
        return session.chooseCandidate(token)
    }

    /// The UTF-16 offset in the marked text just after the first `text` in it.
    private func offset(after text: String, in session: ChineseInputSession) throws -> Int {
        let marked = try XCTUnwrap(session.markedText?.text)
        let range = try XCTUnwrap(marked.range(of: text), "\(marked)")
        return marked.utf16.distance(from: marked.utf16.startIndex, to: range.upperBound)
    }

    private func caret(_ session: ChineseInputSession) -> Int? { session.markedText?.selectedRange.location }
    private func committed() -> String {
        batches.flatMap(\.edits).compactMap { if case .insert(let text) = $0 { text } else { nil } }.joined()
    }

    func testFullPinyinEditsBeforeTheCaret() throws {
        let session = try session()
        _ = session.type("nihaoshijie")
        waitUntilCurrent(session)
        let start = try XCTUnwrap(session.markedText)
        XCTAssertEqual(start.selectedRange.location, start.text.utf16.count, "the caret starts at the end")
        let afterHao = try offset(after: "hao", in: session)
        XCTAssertEqual(session.moveCaret(toPreeditOffset: afterHao), [])
        XCTAssertEqual(session.raw, "nihaoshijie", "the composition stays open")
        let marked = try XCTUnwrap(session.markedText)
        XCTAssertEqual(caret(session), marked.text.utf16.count - "shijie".count, "\(marked.text)")

        XCTAssertEqual(session.backspace(), [])
        XCTAssertEqual(session.raw, "nihashijie", "BackSpace takes the key before the caret")
        XCTAssertEqual(session.type("i"), [])
        XCTAssertEqual(session.raw, "nihaishijie", "keys go in at the caret")
        XCTAssertEqual(caret(session), try XCTUnwrap(session.markedText).text.utf16.count - "shijie".count)
        XCTAssertTrue(session.candidatePresentations.contains { $0.text == "你还" },
                      "\(session.candidatePresentations.prefix(10).map(\.text))")

        _ = try choose("你还", in: session)
        waitUntilCurrent(session)
        XCTAssertTrue(session.isComposing)
        let rest = try XCTUnwrap(session.markedText)
        XCTAssertEqual(rest.selectedRange.location, rest.text.utf16.count, "choosing sends the caret to the end")
        _ = try choose("世界", in: session)
        waitUntilCurrent(session)
        XCTAssertEqual(committed(), "你还世界")
        XCTAssertFalse(session.isComposing)
    }

    func testCaretAtTheEndChangesNothing() throws {
        let session = try session()
        _ = session.type("nihao")
        waitUntilCurrent(session)
        let marked = try XCTUnwrap(session.markedText)
        XCTAssertEqual(session.moveCaret(toPreeditOffset: marked.text.utf16.count), [])
        XCTAssertEqual(session.markedText, marked)
        _ = session.type("a")
        waitUntilCurrent(session)
        XCTAssertEqual(session.raw, "nihaoa")
    }

    func testShuangpinCaretStopsBetweenSyllables() throws {
        let session = try session()
        session.setChineseLayout(.shuangpin, shuangpin: .flypy)
        _ = session.type("nihcuiji")
        waitUntilCurrent(session)
        XCTAssertEqual(session.markedText?.text.replacingOccurrences(of: ChineseInputSession.syllableGap, with: " "),
                       "ni hao shi ji")
        // Inside "hao" the caret goes to a syllable's edge: after hao, the nearer one.
        let insideHao = try offset(after: "ha", in: session)
        XCTAssertEqual(session.moveCaret(toPreeditOffset: insideHao), [])
        XCTAssertEqual(caret(session), try offset(after: "hao", in: session))

        _ = session.backspace()
        _ = session.backspace()
        XCTAssertEqual(session.raw, "niuiji", "BackSpace takes the syllable's keys before the caret")
        _ = session.type("hd")
        XCTAssertEqual(session.raw, "nihduiji")
        XCTAssertEqual(session.markedText?.text.replacingOccurrences(of: ChineseInputSession.syllableGap, with: " ")
                           .hasSuffix("shi ji"), true, "the keys after the caret still read as syllables")
        XCTAssertEqual(caret(session), try offset(after: "hai", in: session))
        _ = try choose("你还", in: session)
        waitUntilCurrent(session)
        XCTAssertTrue(session.isComposing)
        XCTAssertEqual(session.raw, "nihduiji")
        let rest = try XCTUnwrap(session.markedText)
        XCTAssertTrue(rest.text.hasPrefix("你还"), rest.text)
        XCTAssertEqual(rest.selectedRange.location, rest.text.utf16.count)
    }

    func testCaretStaysAfterChosenText() throws {
        let session = try session()
        _ = session.type("nihaoshijie")
        waitUntilCurrent(session)
        _ = try choose("你好", in: session)
        waitUntilCurrent(session)
        let marked = try XCTUnwrap(session.markedText)
        XCTAssertTrue(marked.text.hasPrefix("你好"), marked.text)
        XCTAssertEqual(session.moveCaret(toPreeditOffset: 0), [])
        XCTAssertEqual(caret(session), "你好".utf16.count, "the caret cannot go into chosen text")
        _ = session.type("a")
        XCTAssertEqual(session.raw, "nihaoashijie", "keys go in after the chosen text")
    }

    func testOtherLanguagesKeepTheirCaretAtTheEnd() {
        let session = KeyboardSession()
        _ = session.type("a")
        XCTAssertNil(session.moveCaret(toPreeditOffset: 0))
    }
}
