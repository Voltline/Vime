#if canImport(VimeNative)
import Foundation
import XCTest
@testable import VimeCore

/// The keyboard's session protocol over the native engine. Needs a compiled
/// dictionary: set VIME_TEST_PACK to an all-language `.vdict`.
@MainActor
final class NativeInputSessionTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("native-session-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func engine(store: Bool = false) throws -> NativeEngine {
        guard let path = ProcessInfo.processInfo.environment["VIME_TEST_PACK"] else {
            throw XCTSkip("Set VIME_TEST_PACK to a compiled all-language dictionary")
        }
        var next: UInt64 = 0
        return try NativeEngine(dictionary: URL(fileURLWithPath: path), privateCache: folder,
                                personalStore: store ? folder.appendingPathComponent("user.vusr") : nil,
                                eventIDs: { next += 1; return next })
    }

    private func token(_ text: String, in session: NativeInputSession,
                       file: StaticString = #filePath, line: UInt = #line) throws -> CandidateSelectionToken {
        let item = try XCTUnwrap(session.stripPresentations.first { $0.text == text },
                                 "missing \(text) in \(session.stripPresentations.map(\.text))", file: file, line: line)
        return try XCTUnwrap(item.selectionToken)
    }

    func testChineseTypesAndCommitsAChoice() throws {
        let session = NativeInputSession(language: .chinese, engine: try engine())
        session.reset(preservingContext: false)
        XCTAssertEqual(session.type("nihao"), [])
        XCTAssertTrue(session.isComposing)
        XCTAssertEqual(session.markedText?.text.isEmpty, false)
        XCTAssertTrue(session.showsStrip)
        XCTAssertEqual(session.inputTraits.language, .chinese)
        XCTAssertEqual(session.inputTraits.modeLabel, "简")
        let edits = session.chooseCandidate(try token("你好", in: session))
        XCTAssertEqual(edits, [.insert("你好")])
        XCTAssertFalse(session.isComposing)
        XCTAssertNil(session.markedText)
    }

    /// Behaviour the old sessions had: kana delete whole, a conversion
    /// undoes first, pinyin shows its syllables apart, a typo inside a
    /// sentence is corrected, and digits join the pinyin.
    func testMatchesTheOldSessions() throws {
        let engine = try engine()
        let japanese = NativeInputSession(language: .japanese, engine: engine)
        japanese.reset(preservingContext: false)
        _ = japanese.type("t"); _ = japanese.type("e")
        _ = japanese.backspace()
        XCTAssertEqual(japanese.markedText?.text ?? "", "")
        for key in ["k", "y", "o"] { _ = japanese.type(key) }
        _ = japanese.backspace()
        XCTAssertEqual(japanese.markedText?.text, "き")
        japanese.reset(preservingContext: false)
        for key in ["k", "y", "o", "u"] { _ = japanese.type(key) }
        _ = japanese.space()
        _ = japanese.backspace()
        XCTAssertEqual(japanese.markedText?.text, "きょう")

        let chinese = NativeInputSession(language: .chinese, engine: engine)
        chinese.reset(preservingContext: false)
        for key in "nihaoshijie" { _ = chinese.type(String(key)) }
        XCTAssertEqual(chinese.markedText?.text, "ni\u{2006}hao\u{2006}shi\u{2006}jie")
        XCTAssertEqual(chinese.composition, "nihaoshijie")
        XCTAssertTrue(chinese.acceptsCompositionSymbol("1"))
        chinese.reset(preservingContext: false)
        for key in "beiwozhaodoa" { _ = chinese.type(String(key)) }
        XCTAssertEqual(chinese.stripPresentations.first?.text, "被我找到")
        XCTAssertEqual(chinese.stripPresentations.first?.source, .typoCorrection)
        chinese.reset(preservingContext: false)
        for key in "nih" { _ = chinese.type(String(key)) }
        XCTAssertNotEqual(chinese.stripPresentations.first?.source, .typoCorrection)
        // A capital composes and stays as typed.
        chinese.reset(preservingContext: false)
        for key in "woyongGPT" { _ = chinese.type(String(key)) }
        XCTAssertEqual(chinese.stripPresentations.first?.text, "我用GPT")
        chinese.reset(preservingContext: false)
        _ = chinese.type("N"); _ = chinese.type("i")
        XCTAssertEqual(chinese.enter(), [.insert("Ni")])
        // 九宫格 Return commits the pinyin shown.
        chinese.setChineseLayout(.nineKey, shuangpin: .flypy)
        chinese.reset(preservingContext: false)
        _ = chinese.type("64426")
        XCTAssertEqual(chinese.enter(), [.insert("nihao")])
    }

    func testDiagnosticLogKeepsTimingsButNothingTyped() throws {
        let logs = folder.appendingPathComponent("logs")
        KeyboardDiagnosticLog.directoryOverride = logs
        defer { KeyboardDiagnosticLog.stop(); KeyboardDiagnosticLog.directoryOverride = nil }
        KeyboardDiagnosticLog.start(.keyboard)
        XCTAssertTrue(KeyboardDiagnosticLog.isActive)
        KeyboardDiagnosticLog.setVisible(true)
        let session = NativeInputSession(language: .chinese, engine: try engine())
        session.reset(preservingContext: false)
        _ = session.type("nihao")
        _ = session.chooseCandidate(try token("你好", in: session))
        _ = session.type("zhongwen")
        _ = session.backspace()
        KeyboardDiagnosticLog.record(.memoryWarning, KeyboardDiagnosticLog.memory())
        KeyboardDiagnosticLog.flush()

        let text = try KeyboardDiagnosticLog.files().filter { $0.pathExtension == "jsonl" }
            .map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        let lines = text.split(separator: "\n").map { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        XCTAssertFalse(lines.contains { $0 == nil }, "every line is JSON")
        let kinds = Set(lines.compactMap { $0?["t"] as? String })
        XCTAssertTrue(kinds.isSuperset(of: ["header", "event", "sample", "timing"]), "\(kinds)")
        let timing = try XCTUnwrap(lines.compactMap { $0 }.last { $0["t"] as? String == "timing" })
        let native = try XCTUnwrap(timing["native"] as? [String: [String: Double]])
        XCTAssertEqual(native["type"]?["count"], 2)
        XCTAssertEqual(native["select"]?["count"], 1)
        XCTAssertNotNil((timing["counters"] as? [String: Int])?["select.composition.index.0"] ?? (timing["counters"] as? [String: Int])?.keys.first { $0.hasPrefix("select.composition.index.") }.map { _ in 1 })
        XCTAssertTrue(text.contains("memory_warning"))
        for typed in ["nihao", "你好", "zhongwen", "中文", "zhong", "中"] {
            XCTAssertFalse(text.contains(typed), "the log holds \(typed)")
        }
    }

    func testJapaneseKatakanaModeAndKanaEdits() throws {
        let session = NativeInputSession(language: .japanese, engine: try engine())
        session.reset(preservingContext: false)
        XCTAssertTrue(session.inputTraits.supportsPrimaryVariant)
        _ = session.togglePrimaryVariant()
        XCTAssertEqual(session.inputTraits.modeLabel, "ア")
        _ = session.type("kyou")
        XCTAssertEqual(session.markedText?.text, "キョウ")
        XCTAssertEqual(session.stripPresentations.first?.text, "キョウ")
        XCTAssertEqual(session.enter(), [.insert("キョウ")])
        _ = session.togglePrimaryVariant()
        XCTAssertEqual(session.inputTraits.modeLabel, "あ")
        _ = session.type("か")
        XCTAssertEqual(session.markedText?.text, "か")
        XCTAssertEqual(session.replaceLastKana { $0 == "か" ? "が" : nil }, [])
        XCTAssertEqual(session.markedText?.text, "が")
        XCTAssertNil(session.replaceLastKana { _ in nil })
    }

    func testSystemReplacementsAndContactsAreOffered() throws {
        ChineseSystemLexicon.update(replacements: [("yx", "me@example.com"), ("おつ", "x")], contacts: ["倪浩"])
        JapaneseSystemShortcuts.update([("おつ", "お疲れ様です")])
        defer {
            ChineseSystemLexicon.update(replacements: [], contacts: [])
            JapaneseSystemShortcuts.update([])
        }
        let engine = try engine()
        let chinese = NativeInputSession(language: .chinese, engine: engine)
        chinese.reset(preservingContext: false)
        _ = chinese.type("yx")
        XCTAssertEqual(chinese.stripPresentations.first?.text, "me@example.com")
        XCTAssertEqual(chinese.chooseCandidate(try token("me@example.com", in: chinese)), [.insert("me@example.com")])
        _ = chinese.type("nihao")
        XCTAssertTrue(chinese.stripPresentations.prefix(4).contains { $0.text == "倪浩" })
        chinese.reset(preservingContext: false)
        let japanese = NativeInputSession(language: .japanese, engine: engine)
        japanese.reset(preservingContext: false)
        _ = japanese.type("otsu")
        XCTAssertEqual(japanese.stripPresentations.first?.text, "お疲れ様です")
        japanese.reset(preservingContext: false)
        ChineseSystemLexicon.update(replacements: [], contacts: [])
        _ = chinese.type("yx")
        XCTAssertFalse(chinese.stripPresentations.contains { $0.text == "me@example.com" })
    }

    func testSelectionReconvertsInEveryLayout() throws {
        let session = NativeInputSession(language: .chinese, engine: try engine())
        session.selectedTextProvider = { "你好" }
        for layout in [ChineseKeyboardLayout.fullPinyin, .nineKey, .shuangpin] {
            session.setChineseLayout(layout, shuangpin: .flypy)
            session.reset(preservingContext: false)
            _ = session.reconvert(["ni", "hao"], chineseLayout: layout, shuangpin: .flypy)
            XCTAssertTrue(session.isComposing, "\(layout)")
            XCTAssertEqual(session.stripPresentations.first?.text, "你好", "\(layout)")
            XCTAssertEqual(session.space(), [.insert("你好")], "\(layout)")
        }
        // Without the selection, full pinyin types the reading.
        session.selectedTextProvider = nil
        session.setChineseLayout(.fullPinyin, shuangpin: .flypy)
        _ = session.reconvert(["ni", "hao"], chineseLayout: .fullPinyin, shuangpin: .flypy)
        XCTAssertEqual(session.stripPresentations.first?.text, "你好")
    }

    func testAnOldListCannotBeChosen() throws {
        let session = NativeInputSession(language: .chinese, engine: try engine())
        session.reset(preservingContext: false)
        _ = session.type("ni")
        let old = try token("你", in: session)
        _ = session.type("hao")
        XCTAssertEqual(session.chooseCandidate(old), [], "a touch on a replaced list writes nothing")
        XCTAssertTrue(session.isComposing)
    }

    func testCaretMovesInsideThePinyin() throws {
        let session = NativeInputSession(language: .chinese, engine: try engine())
        session.reset(preservingContext: false)
        _ = session.type("nihaoshijie")
        XCTAssertNotNil(session.moveCaret(toPreeditOffset: 2))
        XCTAssertEqual(session.markedText?.selectedRange.location, 2)
        _ = session.backspace()
        XCTAssertEqual(session.markedText?.selectedRange.location, 1)
    }

    func testScriptToggleShowsTraditional() throws {
        let session = NativeInputSession(language: .chinese, engine: try engine())
        session.reset(preservingContext: false)
        _ = session.togglePrimaryVariant()
        XCTAssertEqual(session.inputTraits.modeLabel, "繁")
        XCTAssertTrue(session.inputTraits.traditionalChinese)
        _ = session.type("guojia")
        XCTAssertNotNil(session.stripPresentations.first { $0.text == "國家" })
        _ = session.confirmAll()
        _ = session.togglePrimaryVariant()
        XCTAssertEqual(session.inputTraits.modeLabel, "简")
    }

    func testLanguagesShareOneHost() throws {
        let engine = try engine()
        let chinese = NativeInputSession(language: .chinese, engine: engine)
        let japanese = NativeInputSession(language: .japanese, engine: engine)
        chinese.reset(preservingContext: false)
        _ = chinese.type("ni")
        XCTAssertTrue(chinese.isComposing)
        _ = chinese.confirmAll()

        japanese.prepareForInput()
        _ = japanese.type("kana")
        XCTAssertEqual(japanese.inputTraits.language, .japanese)
        XCTAssertEqual(japanese.chooseCandidate(try token("仮名", in: japanese)), [.insert("仮名")])

        chinese.prepareForInput()
        _ = chinese.type("nihao")
        XCTAssertEqual(chinese.chooseCandidate(try token("你好", in: chinese)), [.insert("你好")])
    }

    func testKoreanComposesSyllables() throws {
        let session = NativeInputSession(language: .korean, engine: try engine())
        session.reset(preservingContext: false)
        for jamo in ["ㅎ", "ㅏ", "ㄴ"] { _ = session.type(jamo) }
        XCTAssertEqual(session.composition, "한")
        XCTAssertEqual(session.inputTraits.language, .korean)
        let edits = session.space()
        XCTAssertTrue(edits.contains(.insert("한")) || edits.contains(.insert("한 ")), "\(edits)")
    }

    func testEnglishGoesStraightToTheField() throws {
        let session = NativeInputSession(language: .chinese, engine: try engine())
        session.reset(preservingContext: false)
        _ = session.toggleEnglish()
        XCTAssertEqual(session.inputTraits.language, .english)
        let edits = session.type("h")
        XCTAssertEqual(edits, [.insert("h")])
        _ = session.toggleEnglish()
        XCTAssertEqual(session.inputTraits.language, .chinese)
    }

    func testExpandedListCanBeChosen() throws {
        let session = NativeInputSession(language: .chinese, engine: try engine())
        session.reset(preservingContext: false)
        _ = session.type("shi")
        let strip = Array(session.stripPresentations.prefix(8).map(\.text))
        session.setExpandedCandidates(true)
        XCTAssertGreaterThan(session.candidateCount, 60, "every character read shi")
        XCTAssertEqual(Array(session.candidatePage(offset: 0, limit: 8).map(\.text)), strip,
                       "the best paths keep their places")
        for text in ["湿", "诗", "失", "十"] {
            XCTAssertTrue(session.candidatePage(offset: 0, limit: 512).contains { $0.text == text }, text)
        }
        let page = session.candidatePage(offset: 0, limit: 20)
        let item = try XCTUnwrap(page.dropFirst(5).first)
        let edits = session.chooseCandidate(try XCTUnwrap(item.selectionToken))
        XCTAssertEqual(edits, [.insert(item.text)])
    }

    func testLearningWaitsForTheEditor() throws {
        let engine = try engine(store: true)
        let store = folder.appendingPathComponent("user.vusr")
        let session = NativeInputSession(language: .chinese, engine: engine)
        var before = ""
        session.learningContextProvider = { KeyboardLearningContext(document: before, before: before, after: "") }
        session.reset(preservingContext: false)

        _ = session.type("nihao")
        let edits = session.chooseCandidate(try token("你好", in: session))
        XCTAssertEqual(edits, [.insert("你好")])
        session.didApplyEdits(edits)
        session.finishLearningFeedback()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.path), "the field does not show the choice")

        _ = session.type("nihao")
        let shown = session.chooseCandidate(try token("你好", in: session))
        before = "你好"
        session.didApplyEdits(shown)
        session.finishLearningFeedback()
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.path), "learned once the field shows it")
    }

    func testPrivateFieldsLearnNothing() throws {
        let engine = try engine(store: true)
        let store = folder.appendingPathComponent("user.vusr")
        let session = NativeInputSession(language: .chinese, engine: engine)
        session.allowsLearning = false
        session.learningContextProvider = { KeyboardLearningContext(document: "你好", before: "你好", after: "") }
        session.reset(preservingContext: false)
        _ = session.type("nihao")
        let edits = session.chooseCandidate(try token("你好", in: session))
        session.didApplyEdits(edits)
        session.finishLearningFeedback()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.path))
    }

    func testModelScoresOrderTheList() {
        let step = NativeModelRanking.step
        // 先 (third) beats 县 (first) by more than two places' penalty.
        XCTAssertEqual(NativeModelRanking.adjustments([-9, -8, -5, nil], placePenalty: 1),
                       [1 * step, 2 * step, 0, 3 * step])
        // Within the penalty the dictionary order stands.
        XCTAssertEqual(NativeModelRanking.adjustments([-5, -4.5], placePenalty: 1), [0, step])
        XCTAssertNil(NativeModelRanking.adjustments([nil, nil], placePenalty: 1))
    }
}
#endif
