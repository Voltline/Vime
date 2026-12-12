import XCTest
@testable import Vime

@MainActor
final class AppOnboardingTests: XCTestCase {
    func testPracticeProgressCountsTheMatchingPrefix() {
        XCTAssertEqual(TypingPractice.matchedCount(typed: "", target: "今日は"), 0)
        XCTAssertEqual(TypingPractice.matchedCount(typed: "今日", target: "今日は"), 2)
        XCTAssertEqual(TypingPractice.matchedCount(typed: "今日が", target: "今日は"), 2)
        XCTAssertEqual(TypingPractice.matchedCount(typed: "  今日は\n", target: "今日は"), 3)
        XCTAssertFalse(TypingPractice.sentences.isEmpty)
    }

    /// The hint under a Korean sentence lists the 2-beolsik keys to press, so
    /// ㅘ is ㅗ then ㅏ and ㄶ is ㄴ then ㅎ: no key types them at once.
    func testKoreanPracticeHintsAreKeysThatTypeTheSentence() {
        let keys = Set(VimeCore.KoreanLayout.rows.flatMap { $0.flatMap { [$0.normal, $0.shifted] } })
        for practice in TypingPractice.koreanSentences {
            let words = practice.romaji.split(separator: " ")
            XCTAssertEqual(words.count, practice.target.split(separator: " ").count, practice.target)
            for (hint, word) in zip(words, practice.target.split(separator: " ")) {
                XCTAssertEqual(hint.filter { !keys.contains($0) }, "", practice.target)
                var composer = VimeCore.HangulComposer()
                composer.input(string: String(hint))
                XCTAssertEqual(composer.flush(), String(word))
            }
        }
    }

    func testSetupProgressReadsAddedKeyboardsAndTheExtensionReport() {
        XCTAssertEqual(KeyboardSetupProgress.load(keyboards: [], status: nil), .init(added: false, fullAccess: false))
        let keyboards = ["en_US@sw=QWERTY", KeyboardSetupProgress.extensionBundleID]
        XCTAssertEqual(KeyboardSetupProgress.load(keyboards: keyboards, status: nil), .init(added: true, fullAccess: false))
        let status = VimeCore.KeyboardExtensionStatus(lastSeen: Date(), fullAccess: true)
        XCTAssertEqual(KeyboardSetupProgress.load(keyboards: [], status: status), .init(added: true, fullAccess: true, reported: true))
        let withoutAccess = VimeCore.KeyboardExtensionStatus(lastSeen: Date(), fullAccess: false)
        XCTAssertEqual(KeyboardSetupProgress.load(keyboards: [], status: withoutAccess), .init(added: true, fullAccess: false, reported: true))
    }
}
