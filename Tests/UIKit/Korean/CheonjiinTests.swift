import XCTest

@MainActor
final class CheonjiinTests: XCTestCase {
    private var tempDir: URL!
    private var suites: [String] = []

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("CheonjiinTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
        super.tearDown()
    }

    /// Taps one after another, each `gap` seconds after the last.
    private func spell(_ keys: String, gap: TimeInterval = 0.1) -> CheonjiinComposer {
        var composer = CheonjiinComposer()
        for (index, key) in keys.enumerated() {
            XCTAssertTrue(composer.input(key, at: Double(index) * gap), String(key))
        }
        return composer
    }

    func testVowelsFromThreeStrokes() {
        let expected: [String: String] = [
            "ㅣㆍ": "ㅏ", "ㅣㆍㆍ": "ㅑ", "ㆍㅣ": "ㅓ", "ㆍㆍㅣ": "ㅕ", "ㆍㅡ": "ㅗ", "ㆍㆍㅡ": "ㅛ",
            "ㅡㆍ": "ㅜ", "ㅡㆍㆍ": "ㅠ", "ㅡ": "ㅡ", "ㅣ": "ㅣ", "ㅣㆍㅣ": "ㅐ", "ㆍㅣㅣ": "ㅔ",
            "ㅣㆍㆍㅣ": "ㅒ", "ㆍㆍㅣㅣ": "ㅖ", "ㆍㅡㅣㆍ": "ㅘ", "ㆍㅡㅣㆍㅣ": "ㅙ", "ㆍㅡㅣ": "ㅚ",
            "ㅡㆍㆍㅣ": "ㅝ", "ㅡㆍㆍㅣㅣ": "ㅞ", "ㅡㆍㅣ": "ㅟ", "ㅡㅣ": "ㅢ",
        ]
        for (strokes, vowel) in expected {
            XCTAssertEqual(spell(strokes).text, vowel, strokes)
        }
    }

    func testSyllables() {
        XCTAssertEqual(spell("ㅇㅣㆍㄴㄴㆍㆍㅣ").text, "아려")
        XCTAssertEqual(spell("ㅇㅣㆍㄴ").text, "안")
        // 한글: ㅅㅅ = ㅎ, ㅣㆍ = ㅏ, ㄴ, ㄱ, ㅡ, ㄴㄴ = ㄹ
        XCTAssertEqual(spell("ㅅㅅㅣㆍㄴㄱㅡㄴㄴ").text, "한글")
        // 사랑: the ㄴ after 사 becomes 라's initial once its vowel comes.
        XCTAssertEqual(spell("ㅅㅣㆍㄴㄴㅣㆍㅇ").text, "사랑")
        // 했어: ㅅㅅ ㅣㆍㅣ ㅅㅅㅅ ㅇ ㆍㅣ
        XCTAssertEqual(spell("ㅅㅅㅣㆍㅣㅅㅅㅅㅇㆍㅣ").text, "했어")
        XCTAssertEqual(spell("ㄱㄱㄱㅣㆍ").text, "까")
        XCTAssertEqual(spell("ㄱㄱㄱㄱㅣㆍ").text, "가", "the cycle comes round again")
    }

    func testHeavenStrokesWaitForTheirVowel() {
        XCTAssertEqual(spell("ㄱㆍ").text, "ㄱㆍ")
        XCTAssertEqual(spell("ㄱㆍㆍ").text, "ㄱᆢ")
        XCTAssertEqual(spell("ㄱㆍㆍㅣ").text, "겨")
        XCTAssertEqual(spell("ㄱㆍㆍㆍ").text, "ㄱㆍ", "a third dot starts over")
        XCTAssertEqual(spell("ㄱㆍㆍㆍㅣ").text, "거", "the vowel follows the dot shown")
        XCTAssertEqual(spell("ㄱㆍㆍㆍㆍ").text, "ㄱᆢ")
        XCTAssertEqual(spell("ㄱㆍㆍㆍㆍㅣ").text, "겨")
        XCTAssertEqual(spell("ㄱㆍㆍㆍㆍㆍㅡ").text, "고")
        XCTAssertEqual(spell("ㄱㅣㆍㄱㆍ").text, "각ㆍ")
        XCTAssertEqual(spell("ㄱㅣㆍㄱㆍㅣ").text, "가거", "the final consonant moves on")
    }

    func testCyclingStopsAfterAPauseOrTheNextKey() {
        XCTAssertEqual(spell("ㄱㄱ", gap: 1.5).text, "ㄱㄱ")
        var composer = CheonjiinComposer()
        composer.input("ㄱ", at: 0)
        XCTAssertTrue(composer.endCycle())
        composer.input("ㄱ", at: 0.1)
        XCTAssertEqual(composer.text, "ㄱㄱ")
        var empty = CheonjiinComposer()
        XCTAssertFalse(empty.endCycle(), "nothing to end")
        XCTAssertFalse(composer.input("a", at: 0.2))
    }

    func testBackspaceTakesBackOneStroke() {
        var composer = spell("ㄱㅣㆍㆍ")
        XCTAssertEqual(composer.text, "갸")
        composer.backspace()
        XCTAssertEqual(composer.text, "가")
        composer.backspace()
        XCTAssertEqual(composer.text, "기")
        composer.backspace()
        composer.backspace()
        XCTAssertTrue(composer.isEmpty)
        XCTAssertFalse(composer.backspace())
    }

    private func makeSession() -> KoreanInputSession {
        let session = KoreanInputSession(learning: KoreanPersonalLearningStore(directory: tempDir),
                                         exclusions: LearningExclusionList(data: Data()), exclusionsApply: { false })
        var now: TimeInterval = 0
        session.clock = { now += 0.1; return now }
        return session
    }

    func testSessionComposesAndCommits() {
        let session = makeSession()
        for key in "ㅇㅣㆍㄴㄴㆍㆍㅣ" { XCTAssertEqual(session.typeCheonjiin(key), []) }
        XCTAssertEqual(session.markedText?.text, "아려")
        session.reset(preservingContext: false)
        for key in "ㅅㅅㅣㆍㄴ" { _ = session.typeCheonjiin(key) }
        XCTAssertEqual(session.markedText?.text, "한")
        XCTAssertFalse(session.candidatePresentations.isEmpty, "candidates as for 두벌식")
        _ = session.typeCheonjiin("ㄱ")
        _ = session.typeCheonjiin("ㆍ")
        XCTAssertEqual(session.markedText?.text, "한ㄱㆍ")
        XCTAssertEqual(session.backspace(), [])
        XCTAssertEqual(session.markedText?.text, "한ㄱ")
        XCTAssertEqual(session.backspace(), [])
        XCTAssertEqual(session.space(), [.insert("한 ")])
        XCTAssertFalse(session.isComposing)
        XCTAssertEqual(session.backspace(), [.deleteBackward])
    }

    func testOnlyAHeavenStrokeCommitsNothing() {
        let session = makeSession()
        _ = session.typeCheonjiin("ㆍ")
        XCTAssertEqual(session.markedText?.text, "ㆍ")
        XCTAssertEqual(session.space(), [.insert(" ")])
        _ = session.typeCheonjiin("ㆍ")
        XCTAssertEqual(session.insertLiteral("."), [.insert(".")])
        XCTAssertFalse(session.isComposing)
    }

    func testPunctuationKeyCyclesWithinTheWindow() {
        var now: TimeInterval = 100
        let session = makeSession()
        session.clock = { now }
        _ = session.typeCheonjiin("ㅇ")
        _ = session.typeCheonjiin("ㅣ")
        now += 0.5
        XCTAssertEqual(session.typeCheonjiinPunctuation(), [.insert("이"), .insert(".")], "the word commits first")
        now += 0.5
        XCTAssertEqual(session.typeCheonjiinPunctuation(), [.deleteBackward, .insert(",")])
        now += 0.5
        XCTAssertEqual(session.typeCheonjiinPunctuation(), [.deleteBackward, .insert("?")])
        now += 0.5
        XCTAssertEqual(session.typeCheonjiinPunctuation(), [.deleteBackward, .insert("!")])
        now += 0.5
        XCTAssertEqual(session.typeCheonjiinPunctuation(), [.deleteBackward, .insert(".")], "wraps around")
        now += 1.5
        XCTAssertEqual(session.typeCheonjiinPunctuation(), [.insert(".")], "a pause starts a new mark")
        XCTAssertTrue(session.endCheonjiinCycle(), "the next key ends the cycle")
        XCTAssertEqual(session.typeCheonjiinPunctuation(), [.insert(".")])
        XCTAssertEqual(session.space(), [.insert(" ")])
        XCTAssertEqual(session.typeCheonjiinPunctuation(), [.insert(".")], "never replaces the space")
        XCTAssertEqual(session.insertLiteral("~"), [.insert("~")])
        XCTAssertEqual(session.typeCheonjiinPunctuation(), [.insert(".")], "a swiped mark ends the cycle")
    }

    func testTheKeyboardShowsTheTenKeyPad() throws {
        let suite = "CheonjiinTests." + UUID().uuidString
        suites.append(suite)
        let preferences = KeyboardPreferences(defaults: UserDefaults(suiteName: suite)!)
        preferences.koreanInputEnabled = true
        preferences.koreanTenKey = true
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 390, height: 300), session: makeSession(), preferences: preferences)
        defer { keyboard.stopInteractions() }
        keyboard.frame.size.height = keyboard.preferredHeight(for: 390)
        keyboard.layoutIfNeeded()
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        func key(_ id: String) throws -> KeyboardKey {
            try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == id } as? KeyboardKey, id)
        }
        XCTAssertEqual(keyboard.rows.map(\.count), [5, 5, 5, 4])
        XCTAssertEqual(try key("vime.cheonjiin.c0").title(for: .normal), "ㄱㅋ")
        XCTAssertEqual(try key("vime.cheonjiin.c6").frame.midX, try key("vime.cheonjiin.dot").frame.midX, accuracy: 1)
        XCTAssertGreaterThan(try key("vime.key.return").frame.height, try key("vime.key.space").frame.height * 1.5, "return spans two rows")
        for id in ["vime.cheonjiin.c4", "vime.cheonjiin.c4", "vime.cheonjiin.i", "vime.cheonjiin.dot", "vime.cheonjiin.c1"] {
            try key(id).action?()
        }
        XCTAssertEqual(keyboard.session.markedText?.text, "한")
        let punctuation = try key("vime.cheonjiin.punctuation")
        XCTAssertEqual(punctuation.title(for: .normal), ".")
        XCTAssertEqual(punctuation.flickOutputs, KeyboardView.cheonjiinPunctuation, "swipes still enter one mark each")
        XCTAssertTrue(punctuation.showsFlickHints)

        preferences.koreanTenKey = false
        keyboard.refresh()
        XCTAssertNil(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.cheonjiin.c0" }, "두벌식 again")
        XCTAssertEqual(keyboard.rows.first?.count, 10)
    }
}
