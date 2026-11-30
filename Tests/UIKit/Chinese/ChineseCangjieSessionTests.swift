import UIKit
import XCTest

@MainActor
final class ChineseCangjieSessionTests: XCTestCase {
    private static let user = FileManager.default.temporaryDirectory
        .appendingPathComponent("ChineseCangjieSessionTests-\(UUID().uuidString)")

    private func makeSession(layout: ChineseKeyboardLayout = .cangjie) throws -> ChineseInputSession {
        let data = try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled")
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: Self.user))
        session.setChineseLanguageModel(true)
        session.setChineseLayout(layout)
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

    func testCangjieComposeSelectBackspaceAndSwitchBackToPinyin() throws {
        let session = try makeSession(layout: .cangjie)
        var committed: [KeyboardEdit] = []
        session.onCommittedEdits = { committed += $0.edits }

        type(session, "etcu")
        XCTAssertEqual(session.markedText?.text, "水廿金山")
        XCTAssertEqual(session.candidatePresentations.first?.text, "港")
        XCTAssertTrue(session.leadingSyllables.isEmpty, "Shape-code mode hides the syllable rail")
        XCTAssertFalse(session.inputTraits.supportsPrimaryVariant)

        // Backspace peels one radical at a time.
        _ = session.backspace()
        waitUntilCurrent(session)
        XCTAssertEqual(session.markedText?.text, "水廿金")

        type(session, "u")
        XCTAssertEqual(session.candidatePresentations.first?.text, "港")
        let token = try XCTUnwrap(session.candidatePresentations.first?.selectionToken)
        committed += session.chooseCandidate(token)
        waitUntilCurrent(session)
        XCTAssertEqual(committed, [.insert("港")])
        XCTAssertFalse(session.isComposing)

        // Switch back to full pinyin and verify normal pinyin input.
        session.setChineseLayout(.fullPinyin)
        type(session, "nihao")
        XCTAssertEqual(session.candidatePresentations.first?.text, "你好")
        session.reset(preservingContext: false)
    }

    func testQuickComposeAndSpaceSelectsLead() throws {
        let session = try makeSession(layout: .quick)
        var committed: [KeyboardEdit] = []
        session.onCommittedEdits = { committed += $0.edits }

        type(session, "eu")
        XCTAssertEqual(session.markedText?.text, "水山")
        XCTAssertTrue(session.candidatePresentations.prefix(9).contains { $0.text == "港" })

        let lead = try XCTUnwrap(session.candidatePresentations.first?.text)
        committed += session.space()
        waitUntilCurrent(session)
        XCTAssertEqual(committed, [.insert(lead)])
        XCTAssertFalse(session.isComposing)
    }

    func testReturnCommitsRawLettersAndSpaceWithNoCandidatesDoesNotCommitLetters() throws {
        let session = try makeSession(layout: .cangjie)
        var committed: [KeyboardEdit] = []
        session.onCommittedEdits = { committed += $0.edits }

        // Return commits raw ASCII code letters, not radical glyphs.
        type(session, "etcu")
        XCTAssertEqual(session.markedText?.text, "水廿金山")
        XCTAssertEqual(session.enter(), [.insert("etcu")])
        XCTAssertFalse(session.isComposing)

        // Space with no candidates matches iOS system Cangjie/Quick: does not commit ASCII letters.
        session.setChineseLayout(.quick)
        committed = []
        type(session, "xxxx")
        XCTAssertTrue(session.candidatePresentations.isEmpty, "Expected no candidates for 'xxxx' in Quick")
        committed += session.space()
        waitUntilCurrent(session)
        XCTAssertTrue(committed.isEmpty, "Space with no candidates must not commit ASCII letters")
        XCTAssertTrue(session.isComposing)
        session.reset(preservingContext: false)
    }

    func testFiveCodeAutoSelectCommitsCleanlyWithoutSessionConflict() throws {
        let session = try makeSession(layout: .cangjie)
        var committed: [KeyboardEdit] = []
        session.onCommittedEdits = { committed += $0.edits }

        // 謝 = yrhhi (5 codes, unique candidate -> Rime auto_select commits on 5th key).
        type(session, "yrhh")
        XCTAssertEqual(session.markedText?.text, "卜口竹竹")
        XCTAssertTrue(committed.isEmpty)

        type(session, "i")
        XCTAssertEqual(committed, [.insert("謝")])
        XCTAssertFalse(session.isComposing)
        XCTAssertNil(session.markedText)
        XCTAssertTrue(session.candidatePresentations.isEmpty)

        // Rapid burst: 5-code auto-select followed immediately by the next character's code.
        committed = []
        for ch in "yrhhia" { _ = session.type(String(ch)) }
        waitUntilCurrent(session)
        XCTAssertEqual(committed, [.insert("謝")])
        XCTAssertTrue(session.isComposing)
        XCTAssertEqual(session.markedText?.text, "日")
        XCTAssertEqual(session.candidatePresentations.first?.text, "日")
        session.reset(preservingContext: false)
    }

    func testVKeyDoesNotOpenNumericModeInCangjie() throws {
        let session = try makeSession(layout: .cangjie)
        type(session, "v")
        XCTAssertEqual(session.markedText?.text, "女")
        _ = session.type("1")
        XCTAssertEqual(session.markedText?.text, "v1")
        session.reset(preservingContext: false)
    }

    func testKeyboardViewUsesCangjieKeycapsAndDisablesPinyinHitPrior() throws {
        let suite = "ChineseCangjieKeyboardViewTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = KeyboardPreferences(defaults: defaults, heightDefaults: defaults)
        preferences.inputLanguage = .chinese
        preferences.chineseLayout = .cangjie

        let session = try makeSession(layout: .cangjie)
        let view = KeyboardView(frame: CGRect(x: 0, y: 0, width: 390, height: 260), session: session, preferences: preferences)
        view.layoutIfNeeded()

        XCTAssertTrue(view.cangjieActive)
        XCTAssertNil(view.chinesePrior(after: "etc"), "Pinyin hit-correction prior must be disabled in Cangjie")

        let aKey = view.letterKeys.first { $0.accessibilityIdentifier == "vime.key.a" }
        XCTAssertEqual(aKey?.title(for: .normal), "日")
        XCTAssertEqual(aKey?.accessibilityLabel, "日，A")
        XCTAssertNil(aKey?.footnote)
    }
}
