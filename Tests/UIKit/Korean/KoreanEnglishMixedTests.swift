import XCTest

/// Korean–English mixed typing: the 2-beolsik keys of a word also offer the
/// English word they spell.
@MainActor
final class KoreanEnglishMixedTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("KoreanEnglish-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    /// Frequencies in centibels below one per word, as in EnglishGlideLexicon.txt.
    private static let words = """
    the\t128
    to\t158
    go\t300
    I\t200
    hello\t520
    help\t420
    helped\t560
    helping\t580
    don't\t400
    computer\t600
    keyboard\t700
    zx\t1400
    """

    private func makeSession(words: KoreanEnglishWords = KoreanEnglishWords(text: words)) -> KoreanInputSession {
        KoreanInputSession(lexicon: KoreanLexicon.shared, learning: KoreanPersonalLearningStore(directory: tempDir),
                           exclusions: LearningExclusionList(data: Data()), exclusionsApply: { false },
                           englishWords: words)
    }

    /// Presses the 2-beolsik keys for `letters` (lower case; Shift is not used).
    private func press(_ letters: String, on session: KoreanInputSession) {
        for letter in letters {
            guard let jamo = KoreanLayout.byQWERTY[letter]?.normal else { return XCTFail("no key \(letter)") }
            _ = session.type(String(jamo))
        }
    }

    private func texts(_ session: KoreanInputSession) -> [String] {
        session.candidatePresentations.map(\.text)
    }

    func testLettersOfJamo() {
        XCTAssertEqual(KoreanEnglishWords.letters(of: Array("ㅗㄷㅣㅣㅐ")), "hello")
        // Shifted keys spell their letter; a compound vowel alone, its two keys.
        XCTAssertEqual(KoreanEnglishWords.letters(of: Array("ㄲㅒ")), "ro")
        XCTAssertEqual(KoreanEnglishWords.letters(of: Array("ㅘ")), "hk")
        XCTAssertNil(KoreanEnglishWords.letters(of: Array("ㅗa")))
    }

    func testIndexFindsExactWordsAndCompletions() {
        let index = KoreanEnglishWords(text: Self.words)
        XCTAssertEqual(index.exact("hello").map(\.text), ["hello"])
        XCTAssertEqual(index.exact("dont").map(\.text), ["don't"])
        XCTAssertEqual(index.completions("help", limit: 2).map(\.text), ["helped", "helping"])
        XCTAssertTrue(index.exact("i").isEmpty, "one letter is never offered")
    }

    func testEnglishLeadsWhenTheHangulIsNoKoreanWord() {
        let session = makeSession()
        press("hello", on: session)
        XCTAssertEqual(session.markedText?.text, "ㅗ디ㅣㅐ")
        XCTAssertEqual(texts(session).first, "hello")
    }

    func testCompletionsFollowTheWordWhileNoKoreanWordStarts() {
        let session = makeSession()
        press("help", on: session)
        XCTAssertEqual(Array(texts(session).prefix(3)), ["help", "helped", "helping"])
    }

    func testCommonEnglishWaitsBehindAKoreanWord() {
        let session = makeSession()
        press("go", on: session)  // 해
        let shown = texts(session)
        XCTAssertNotEqual(shown.first, "go")
        XCTAssertEqual(shown.firstIndex(of: "go"), min(KoreanInputSession.englishSlotAfterKorean, shown.count - 1))
    }

    func testRareEnglishIsNotShownBesideAKoreanWord() {
        let session = makeSession()
        press("zx", on: session)
        // ㅋㅌ is no Korean word, so even a rare word shows; beside Korean it would not.
        XCTAssertEqual(texts(session).first, "zx")
        let other = makeSession(words: KoreanEnglishWords(text: "gk\t1400"))  // 하: Korean
        press("gk", on: other)
        XCTAssertFalse(texts(other).contains("gk"))
    }

    func testChoosingEnglishCommitsItWithoutLearning() throws {
        let learning = KoreanPersonalLearningStore(directory: tempDir)
        let session = KoreanInputSession(lexicon: KoreanLexicon.shared, learning: learning,
                                         exclusions: LearningExclusionList(data: Data()), exclusionsApply: { false },
                                         englishWords: KoreanEnglishWords(text: Self.words))
        press("hello", on: session)
        let token = try XCTUnwrap(session.candidatePresentations.first { $0.text == "hello" }?.selectionToken)
        XCTAssertEqual(session.chooseCandidate(token), [.insert("hello ")])
        XCTAssertFalse(session.isComposing)
        XCTAssertTrue(learning.allWords().isEmpty)
        XCTAssertTrue(session.stripPresentations.isEmpty, "no Korean next words after English")
    }

    func testSpaceStillCommitsTheHangul() {
        let session = makeSession()
        press("hello", on: session)
        XCTAssertEqual(session.space(), [.insert("ㅗ디ㅣㅐ ")])
    }

    func testBackspaceUpdatesTheEnglish() {
        let session = makeSession()
        press("helped", on: session)
        XCTAssertEqual(texts(session).first, "helped")
        _ = session.backspace()
        _ = session.backspace()
        XCTAssertEqual(texts(session).first, "help")
    }

    func testOffSettingAndCheonjiinOfferNoEnglish() {
        let off = makeSession()
        off.setKoreanEnglishEnabled(false)
        press("hello", on: off)
        XCTAssertFalse(texts(off).contains("hello"))

        let tenKey = makeSession()
        for key in ["ㅇ", "ㅣ", "ㆍ"] { _ = tenKey.typeCheonjiin(Character(key)) }
        XCTAssertFalse(tenKey.candidatePresentations.contains { $0.text.allSatisfy(\.isASCII) })
    }

    func testBundledListLoadsAndSpellsCommonWords() {
        let bundled = KoreanEnglishWords.shared
        bundled.prewarm()
        let deadline = Date().addingTimeInterval(10)
        while !bundled.isLoaded, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(bundled.isLoaded)
        XCTAssertEqual(bundled.exact("computer").first?.text, "computer")
        XCTAssertEqual(bundled.exact("hello").first?.text, "hello")
    }
}
