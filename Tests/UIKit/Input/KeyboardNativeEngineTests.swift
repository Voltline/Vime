import UIKit
import XCTest
@testable import Vime

/// The keyboard typing through the native engine, as the preview setting
/// turns it on: every language, the 천지인 pad, and switching engines.
@MainActor
final class KeyboardNativeEngineTests: XCTestCase {
    private var suite = ""

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipIf(NativeEngine.bundledDictionary == nil, "The keyboard carries no native dictionary (Scripts/build_native_dictionary.sh)")
        suite = "KeyboardNativeEngineTests-\(UUID().uuidString)"
    }

    override func tearDown() {
        if !suite.isEmpty { UserDefaults().removePersistentDomain(forName: suite) }
        super.tearDown()
    }

    private func makeKeyboard(_ language: KeyboardInputLanguage, configure: (KeyboardPreferences) -> Void = { _ in })
        throws -> (KeyboardView, KeyboardPreferences) {
        let preferences = KeyboardPreferences(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        preferences.japaneseInputEnabled = true
        preferences.chineseInputEnabled = true
        preferences.koreanInputEnabled = true
        preferences.inputLanguage = language
        preferences.nativeEngine = true
        // Model ranking and next-word suggestions run on their own timers.
        preferences.chineseLanguageModel = false
        preferences.phraseSuggestions = false
        configure(preferences)
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350),
                                    session: KeyboardView.session(for: language, native: preferences.nativeEngine),
                                    preferences: preferences, followsInputLanguage: true)
        keyboard.layoutIfNeeded()
        return (keyboard, preferences)
    }

    private func key(_ identifier: String, in keyboard: KeyboardView) throws -> KeyboardKey {
        try XCTUnwrap(Self.descendants(keyboard).first { $0.accessibilityIdentifier == identifier } as? KeyboardKey, identifier)
    }

    private func tap(_ identifiers: [String], in keyboard: KeyboardView) throws {
        for identifier in identifiers {
            try key(identifier, in: keyboard).sendActions(for: .touchUpInside)
        }
    }

    private static func descendants(_ view: UIView) -> [UIView] { view.subviews.flatMap { [$0] + descendants($0) } }

    private static func inserted(_ edits: [KeyboardEdit]) -> String {
        edits.map { if case .insert(let text) = $0 { text } else { "" } }.joined()
    }

    func testEveryLanguageTypesThroughTheNativeEngine() throws {
        let typing: [(KeyboardInputLanguage, [String], String)] = [
            (.chinese, ["n", "i", "h", "a", "o", "space"], "你好"),
            (.japanese, ["k", "y", "o", "u", "return"], "きょう"),
            (.korean, ["r", "k", "space"], "가 "),
        ]
        for (language, keys, expected) in typing {
            let (keyboard, _) = try makeKeyboard(language)
            defer { keyboard.stopInteractions() }
            XCTAssertTrue(keyboard.usesNativeEngine, "\(language)")
            XCTAssertEqual(keyboard.activePrimaryLanguage, language)
            var edits: [KeyboardEdit] = []
            keyboard.onEdit = { edits += $0 }
            try tap(keys.map { "vime.key." + $0 }, in: keyboard)
            XCTAssertEqual(Self.inserted(edits), expected, "\(language)")
            XCTAssertFalse(keyboard.session.isComposing, "\(language)")
        }
    }

    func testCheonjiinPadComposesAndItsNextKeyMovesTheCaret() throws {
        let (keyboard, _) = try makeKeyboard(.korean) { $0.koreanTenKey = true }
        defer { keyboard.stopInteractions() }
        var edits: [KeyboardEdit] = []
        keyboard.onEdit = { edits += $0 }
        // ㄱ then ㅣ ㆍ (ㅏ): 가, still composing.
        try tap(["vime.cheonjiin.c0", "vime.cheonjiin.i", "vime.cheonjiin.dot"], in: keyboard)
        XCTAssertEqual(keyboard.session.composition, "가")
        XCTAssertEqual(edits, [])
        try tap(["vime.key.space"], in: keyboard)
        XCTAssertEqual(Self.inserted(edits), "가 ")
        // With nothing to end, the next-character key moves the caret.
        edits = []
        try tap(["vime.cheonjiin.next"], in: keyboard)
        XCTAssertEqual(edits, [.moveCursor(horizontal: 1, vertical: 0)])
    }

    func testThePreferenceSwitchesEnginesInPlace() throws {
        let (keyboard, preferences) = try makeKeyboard(.chinese)
        defer { keyboard.stopInteractions() }
        XCTAssertTrue(keyboard.session is NativeInputSession)
        preferences.nativeEngine = false
        keyboard.reloadPreferences()
        XCTAssertFalse(keyboard.usesNativeEngine)
        XCTAssertEqual(keyboard.activePrimaryLanguage, .chinese)
        preferences.nativeEngine = true
        keyboard.reloadPreferences()
        XCTAssertTrue(keyboard.usesNativeEngine)
        XCTAssertEqual(keyboard.activePrimaryLanguage, .chinese)
    }

    func testKoreanHitCorrectionFollowsTheNativeComposition() throws {
        let (keyboard, _) = try makeKeyboard(.korean)
        defer { keyboard.stopInteractions() }
        try tap(["vime.key.r", "vime.key.k"], in: keyboard)
        XCTAssertEqual(keyboard.session.activeHangulSyllable, .syllable(cho: 0, jung: 0, jong: 0))
        XCTAssertNotNil(keyboard.hitCorrectionPrior(held: ""))
    }
}
