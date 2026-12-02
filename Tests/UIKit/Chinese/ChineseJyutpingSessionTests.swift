import UIKit
import XCTest

/// 粤拼 in the keyboard session: QWERTY letters, digits 1 to 6 as tones while
/// composing, Hong Kong traditional by default, and no Mandarin model.
@MainActor
final class ChineseJyutpingSessionTests: XCTestCase {
    private static let user = FileManager.default.temporaryDirectory
        .appendingPathComponent("ChineseJyutpingSessionTests-\(UUID().uuidString)")

    private func makeSession(traditional: Bool = true) throws -> ChineseInputSession {
        let data = try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled")
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: Self.user))
        session.setChineseLanguageModel(true)
        session.setTraditionalChinese(traditional)
        session.setChineseLayout(.jyutping)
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

    private func type(_ session: ChineseInputSession, _ text: String) {
        for ch in text { _ = session.type(String(ch)) }
        waitUntilCurrent(session)
    }

    private func commitFirst(_ session: ChineseInputSession) throws -> [KeyboardEdit] {
        var committed: [KeyboardEdit] = []
        session.onCommittedEdits = { committed += $0.edits }
        let token = try XCTUnwrap(session.candidatePresentations.first?.selectionToken)
        committed += session.chooseCandidate(token)
        waitUntilCurrent(session)
        return committed
    }

    func testTonedAndTonelessJyutpingType() throws {
        let session = try makeSession()
        type(session, "nei5hou2")
        XCTAssertEqual(session.markedText?.text, "nei5" + ChineseInputSession.syllableGap + "hou2",
                       "digits after a syllable are its tone")
        XCTAssertEqual(session.candidatePresentations.first?.text, "你好")
        XCTAssertEqual(try commitFirst(session), [.insert("你好")])

        type(session, "m4goi1")
        XCTAssertEqual(session.candidatePresentations.first?.text, "唔該")
        XCTAssertEqual(try commitFirst(session), [.insert("唔該")])

        type(session, "mgoi")
        XCTAssertEqual(session.candidatePresentations.first?.text, "唔該", "tones are optional")
        XCTAssertTrue(session.inputTraits.supportsPrimaryVariant, "粤拼 has the 简/繁 toggle")
        session.reset(preservingContext: false)
    }

    func testADigitWithNothingComposedIsADigit() throws {
        let session = try makeSession()
        XCTAssertEqual(session.type("5"), [.insert("5")])
        XCTAssertFalse(session.isComposing)
    }

    func testSimplifiedAndHongKongForms() throws {
        let simplified = try makeSession(traditional: false)
        type(simplified, "mgoi")
        XCTAssertEqual(simplified.candidatePresentations.first?.text, "唔该")
        simplified.reset(preservingContext: false)

        let traditional = try makeSession()
        type(traditional, "janwai")
        let texts = traditional.candidatePresentations.prefix(3).map(\.text)
        XCTAssertTrue(texts.contains("因為"), "Hong Kong forms: \(texts)")
        traditional.reset(preservingContext: false)
    }

    func testSwitchingBackToPinyinTypesMandarin() throws {
        let session = try makeSession(traditional: false)
        type(session, "neihou")
        XCTAssertEqual(session.candidatePresentations.first?.text, "你好")
        session.reset(preservingContext: false)
        session.setChineseLayout(.fullPinyin)
        type(session, "nihao")
        XCTAssertEqual(session.candidatePresentations.first?.text, "你好")
        session.reset(preservingContext: false)
    }

    /// Next-word suggestions come from the 粤拼 table itself, in the chosen script.
    func testSuggestionsContinueFromTheCantoneseTable() throws {
        for traditional in [true, false] {
            let session = try makeSession(traditional: traditional)
            type(session, "dimgaai")
            _ = try commitFirst(session)
            let deadline = Date().addingTimeInterval(5)
            while session.suggestionTexts.isEmpty && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            let texts = session.suggestionTexts
            XCTAssertFalse(texts.isEmpty, "點解 should be continued, traditional: \(traditional)")
            XCTAssertFalse(texts.joined().contains(traditional ? "么" : "麼"), "\(texts)")
            session.reset(preservingContext: false)
        }
    }

    func testLayoutIsListedWithItsTraditionalDefault() {
        XCTAssertTrue(ChineseKeyboardLayout.available.contains(.jyutping))
        XCTAssertTrue(ChineseKeyboardLayout.jyutping.traditionalByDefault)
        XCTAssertEqual(Jyutping.toneKeys(for: "4"), "vv")
        XCTAssertNil(Jyutping.toneKeys(for: "7"))
    }
}
