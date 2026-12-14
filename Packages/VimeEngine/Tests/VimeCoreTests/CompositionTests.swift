import XCTest
@testable import VimeCore

final class CompositionTests: XCTestCase {
    func testChinesePhoneticCodesRoundTrip() throws {
        let keys = try XCTUnwrap(Bopomofo.shared.rimeKeys(for: "ㄋㄧˇ"))
        XCTAssertEqual(Bopomofo.display(keys), "ㄋㄧˇ")
        XCTAssertNil(Bopomofo.shared.rimeKeys(for: "abc"))
    }

    func testKoreanCompositionAndDeletion() {
        var composer = HangulComposer()
        XCTAssertTrue(composer.input(string: "ㅎㅏㄴㄱㅡㄹ"))
        XCTAssertEqual(composer.text, "한글")
        XCTAssertTrue(composer.backspace())
        XCTAssertEqual(composer.text, "한그")
    }

    func testActiveSyllableFollowsTheComposedText() {
        // What HangulComposer itself reports after the same jamo.
        for jamos in ["ㄱ", "ㅏ", "ㄱㅏ", "ㅎㅏㄴ", "ㅎㅏㄴㄱ", "ㄱㅘ", "ㄲ"] {
            var composer = HangulComposer()
            for jamo in jamos { composer.input(jamo) }
            XCTAssertEqual(HangulComposer.ActiveSyllable(endOf: composer.text), composer.activeState, jamos)
        }
        XCTAssertNil(HangulComposer.ActiveSyllable(endOf: ""))
        XCTAssertNil(HangulComposer.ActiveSyllable(endOf: "a"))
    }

    func testEnglishWarmupPublishesLoadedWords() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try "hello\t520".write(to: directory.appendingPathComponent("EnglishGlideLexicon.txt"),
                                atomically: true, encoding: .utf8)
        let words = KoreanEnglishWords(bundle: try XCTUnwrap(Bundle(url: directory)))
        let loaded = expectation(description: "word list available")
        words.prewarm {
            XCTAssertEqual(words.exact("hello").first?.text, "hello")
            loaded.fulfill()
        }
        wait(for: [loaded], timeout: 5)
        words.release()
        XCTAssertFalse(words.isLoaded)
    }
}
