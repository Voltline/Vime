import UIKit
import XCTest

/// 五笔 86: codes, 顶字 at the fifth key, the 简/繁 toggle, suggestions after
/// a commit and the z pinyin lookup.
@MainActor
final class ChineseWubiTests: XCTestCase {
    private static let user = FileManager.default.temporaryDirectory
        .appendingPathComponent("ChineseWubiTests-\(UUID().uuidString)")

    // MARK: Engine

    private func engine(traditional: Bool = false) throws -> RimeEngine {
        let engine = RimeEngine(data: try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled"),
                                userDirectory: Self.user)
        _ = engine.sendAndWait(.setLayoutSchema(ChineseShapeLayout.wubiSchema))
        _ = engine.sendAndWait(.setTraditional(traditional))
        _ = engine.sendAndWait(.clear)
        return engine
    }

    func testCodesTypeTheirCharactersAndWords() throws {
        let engine = try engine()
        let cases: [(code: String, expected: String)] = [
            ("g", "一"), ("q", "我"), ("k", "中"), ("wqiy", "你"), ("khlg", "中国"),
        ]
        for (code, expected) in cases {
            let state = engine.sendAndWait(.type(code))
            XCTAssertEqual(state.input, code)
            XCTAssertEqual(state.candidates.first?.text, expected, "\(code): \(state.candidates.prefix(5).map(\.text))")
            _ = engine.sendAndWait(.clear)
        }
        // A full code with one candidate commits it at once (四码唯一自动上屏).
        for (code, expected) in [("icpb", "汉字"), ("ltif", "输入法"), ("iawn", "港")] {
            let state = engine.sendAndWait(.type(code))
            XCTAssertEqual(state.commit, expected, code)
            XCTAssertEqual(state.input, "")
            _ = engine.sendAndWait(.clear)
        }
    }

    func testFifthCodeKeyCommitsTheFirstCandidate() throws {
        let engine = try engine()
        // 你 = wqiy, which other words share; k starts the next character.
        let state = engine.sendAndWait(.type("wqiyk"))
        XCTAssertEqual(state.commit, "你")
        XCTAssertEqual(state.input, "k")
        XCTAssertEqual(state.candidates.first?.text, "中")
        _ = engine.sendAndWait(.clear)
        // A full code with no word of its own (Rime offers the sentence 之多) commits nothing.
        let empty = engine.sendAndWait(.type("ppqqk"))
        XCTAssertNil(empty.commit)
        _ = engine.sendAndWait(.clear)
    }

    func testTraditionalOptionConvertsTheSimplifiedTable() throws {
        let simplified = try engine()
        XCTAssertEqual(simplified.sendAndWait(.type("khlg")).candidates.first?.text, "中国")
        _ = simplified.sendAndWait(.setTraditional(true))
        _ = simplified.sendAndWait(.clear)
        let texts = simplified.sendAndWait(.type("khlg")).candidates.map(\.text)
        XCTAssertEqual(texts.first, "中國")
        XCTAssertFalse(texts.contains("中国"), "\(texts.prefix(5))")
    }

    func testZAndPinyinLooksUpACharacterWithItsCode() throws {
        for traditional in [false, true] {
            let engine = try engine(traditional: traditional)
            let state = engine.sendAndWait(.type("zguo"))
            XCTAssertNil(state.commit, "four letters of pinyin must not commit")
            let expected = traditional ? "國" : "国"
            let found = try XCTUnwrap(state.candidates.first { $0.text == expected },
                                      "\(state.candidates.prefix(10).map(\.text))")
            XCTAssertTrue(found.comment?.contains("lgyi") == true, "comment: \(found.comment ?? "nil")")
            // Longer pinyin goes on looking up, with no code topping it.
            let longer = engine.sendAndWait(.type("jia"))
            XCTAssertNil(longer.commit)
            XCTAssertEqual(longer.input, "zguojia")
            _ = engine.sendAndWait(.clear)
        }
    }

    // MARK: Session

    private func makeSession(traditional: Bool = false) throws -> ChineseInputSession {
        let data = try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled")
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: Self.user))
        session.setChineseLanguageModel(true)
        session.setTraditionalChinese(traditional)
        session.setChineseLayout(.wubi)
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

    private func waitForSuggestions(_ session: ChineseInputSession) -> [String] {
        let deadline = Date().addingTimeInterval(5)
        while session.suggestionTexts.isEmpty && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return session.suggestionTexts
    }

    func testPreeditShowsLettersAndReturnCommitsThem() throws {
        let session = try makeSession()
        type(session, "wqiy")
        XCTAssertEqual(session.markedText?.text, "wqiy")
        XCTAssertEqual(session.candidatePresentations.first?.text, "你")
        XCTAssertTrue(session.inputTraits.supportsPrimaryVariant, "五笔 has the 简/繁 toggle")
        XCTAssertEqual(session.enter(), [.insert("wqiy")])
        XCTAssertFalse(session.isComposing)
    }

    func testFifthKeyCommitsThroughTheSession() throws {
        let session = try makeSession()
        var committed: [KeyboardEdit] = []
        session.onCommittedEdits = { committed += $0.edits }
        type(session, "wqiyk")
        XCTAssertEqual(committed, [.insert("你")])
        XCTAssertEqual(session.markedText?.text, "k")
        XCTAssertEqual(session.candidatePresentations.first?.text, "中")
        session.reset(preservingContext: false)
    }

    func testScriptToggleTurnsWubiTraditional() throws {
        let session = try makeSession()
        XCTAssertFalse(session.inputTraits.traditionalChinese, "五笔 starts simplified")
        _ = session.togglePrimaryVariant()
        XCTAssertTrue(session.inputTraits.traditionalChinese)
        type(session, "khlg")
        XCTAssertEqual(session.candidatePresentations.first?.text, "中國")
        session.reset(preservingContext: false)
    }

    /// Like 仓颉's, 五笔 words are continued from the pinyin dictionary by
    /// their readings, in the chosen script.
    func testCommittedWordGetsSuggestionsInTheChosenScript() throws {
        for traditional in [false, true] {
            let session = try makeSession(traditional: traditional)
            var committed: [KeyboardEdit] = []
            session.onCommittedEdits = { committed += $0.edits }
            // 港 is the only word of iawn, so the fourth key commits it.
            type(session, "iawn")
            XCTAssertEqual(committed, [.insert("港")])
            let texts = waitForSuggestions(session)
            XCTAssertTrue(texts.contains("口"), "港 should be continued, traditional \(traditional): \(texts)")
            XCTAssertFalse(texts.contains(traditional ? "湾" : "灣"), "\(texts)")
            session.reset(preservingContext: false)
        }
    }

    func testZLookupShowsTheCodeAndCommitsTheCharacter() throws {
        let session = try makeSession()
        var committed: [KeyboardEdit] = []
        session.onCommittedEdits = { committed += $0.edits }
        type(session, "zguo")
        XCTAssertEqual(session.markedText?.text, "zguo")
        let index = try XCTUnwrap(session.candidatePresentations.firstIndex { $0.text == "国" },
                                  "\(session.candidatePresentations.prefix(10).map(\.text))")
        let candidate = session.candidatePresentations[index]
        XCTAssertTrue(candidate.detailAnnotation?.contains("lgyi") == true, "annotation: \(candidate.detailAnnotation ?? "nil")")
        committed += session.chooseCandidate(try XCTUnwrap(candidate.selectionToken))
        waitUntilCurrent(session)
        XCTAssertEqual(committed, [.insert("国")])
        XCTAssertFalse(session.isComposing)
        XCTAssertFalse(waitForSuggestions(session).isEmpty, "国 typed by its reading is continued too")
        session.reset(preservingContext: false)
    }

    // MARK: Layout and preferences

    func testWubiIsAvailableAndSharesPinyinsScriptChoice() throws {
        XCTAssertTrue(ChineseKeyboardLayout.available.contains(.wubi))
        XCTAssertFalse(ChineseKeyboardLayout.wubi.traditionalByDefault)
        let suite = "ChineseWubiScriptPreferenceTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = KeyboardPreferences(defaults: defaults, heightDefaults: defaults)
        preferences.chineseLayout = .wubi
        XCTAssertFalse(preferences.traditionalChinese)
        preferences.traditionalChinese = true
        XCTAssertTrue(preferences.traditionalChinese(for: .fullPinyin))
        XCTAssertTrue(preferences.traditionalChinese(for: .cangjie), "仓颉 keeps its own choice")
    }

    func testKeysShowTheKeyNamesAndSwitchingFromCangjieRebuildsThem() throws {
        let suite = "ChineseWubiKeyboardViewTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = KeyboardPreferences(defaults: defaults, heightDefaults: defaults)
        preferences.inputLanguage = .chinese
        preferences.chineseLayout = .cangjie

        let session = try makeSession()
        session.setChineseLayout(.cangjie)
        let view = KeyboardView(frame: CGRect(x: 0, y: 0, width: 390, height: 260), session: session, preferences: preferences)
        view.layoutIfNeeded()
        func key(_ letter: String) -> KeyboardKey? { view.letterKeys.first { $0.accessibilityIdentifier == "vime.key." + letter } }
        XCTAssertEqual(key("g")?.title(for: .normal), "土")

        preferences.chineseLayout = .wubi
        session.setChineseLayout(.wubi)
        view.refresh()
        view.layoutIfNeeded()
        XCTAssertTrue(view.cangjieActive)
        XCTAssertNil(view.chinesePrior(after: "wqi"), "no pinyin hit-correction prior in 五笔")
        XCTAssertEqual(key("g")?.title(for: .normal), "王")
        XCTAssertEqual(key("g")?.accessibilityLabel, "王，G")
        XCTAssertEqual(key("x")?.title(for: .normal), "纟")
        XCTAssertNotEqual(key("z")?.title(for: .normal), "重", "五笔's Z has no root")
    }

    func testRootsCoverEveryCodeKey() {
        XCTAssertEqual(Set(WubiRoots.mapping.keys), Set("abcdefghijklmnopqrstuvwxy"))
        let layout = ChineseShapeLayout(schema: ChineseShapeLayout.wubiSchema)
        XCTAssertFalse(layout.showsRadicals)
        XCTAssertEqual(layout.readings(ofPreedit: "wqiy"), ["wqiy"])
        XCTAssertEqual(ChineseShapeLayout(schema: "vime_cangjie5").display(code: "etcu"), "水廿金山")
    }
}
