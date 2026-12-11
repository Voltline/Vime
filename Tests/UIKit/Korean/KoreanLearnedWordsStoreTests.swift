import XCTest

final class KoreanLearnedWordsStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KoreanLearnedStoreTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    func testAllWordsSortedByFrequencyAndExportFormat() {
        let store = KoreanPersonalLearningStore(directory: tempDir)
        XCTAssertTrue(store.record(word: "학교"))
        XCTAssertTrue(store.record(word: "친구"))
        XCTAssertTrue(store.record(word: "친구"))
        XCTAssertTrue(store.record(word: "친구"))
        XCTAssertTrue(store.record(word: "시간"))
        XCTAssertTrue(store.record(word: "시간"))
        store.flushSync()

        let words = store.allWords()
        XCTAssertEqual(words.map(\.surface), ["친구", "시간", "학교"])
        XCTAssertEqual(words.map(\.count), [3, 2, 1])

        let exported = String(data: store.exportText(), encoding: .utf8)
        XCTAssertEqual(exported, "친구\t3\n시간\t2\n학교\t1\n")
    }

    func testCrossProcessAppDeletionIsNotOverwrittenByKeyboard() {
        let keyboardStore = KoreanPersonalLearningStore(directory: tempDir)
        XCTAssertTrue(keyboardStore.record(word: "학교"))
        XCTAssertTrue(keyboardStore.record(word: "친구"))
        keyboardStore.flushSync()

        // Ensure a distinct file modification timestamp for the app's write.
        let fileURL = tempDir.appendingPathComponent("KoreanPersonalLearning.json")
        let olderDate = Date().addingTimeInterval(-10)
        try? FileManager.default.setAttributes([.modificationDate: olderDate], ofItemAtPath: fileURL.path)

        // Keyboard loads with older mtime.
        keyboardStore.release()
        XCTAssertEqual(keyboardStore.allWords().count, 2)

        // App process opens the same file and deletes "친구".
        let appStore = KoreanPersonalLearningStore(directory: tempDir)
        appStore.forgetAndPersist(word: "친구")
        XCTAssertEqual(appStore.allWords().map(\.surface), ["학교"])

        // Keyboard resets/reloads: sees the deletion and does not resurrect "친구".
        keyboardStore.reloadIfModified()
        XCTAssertEqual(keyboardStore.allWords().map(\.surface), ["학교"])

        // Keyboard records a new word and flushes: "친구" must stay deleted.
        XCTAssertTrue(keyboardStore.record(word: "시간"))
        keyboardStore.flushSync()

        let reloaded = KoreanPersonalLearningStore(directory: tempDir)
        let surfaces = Set(reloaded.allWords().map(\.surface))
        XCTAssertEqual(surfaces, ["학교", "시간"])
        XCTAssertFalse(surfaces.contains("친구"))
    }

    func testForgettingAWordDropsTheNextWordsLearnedAfterIt() {
        let store = KoreanPersonalLearningStore(directory: tempDir)
        XCTAssertTrue(store.record(word: "친구", exclusionsActive: false))
        XCTAssertTrue(store.record(word: "만나요", previousWord: "친구", exclusionsActive: false))
        XCTAssertTrue(store.record(word: "학교", previousWord: "만나요", exclusionsActive: false))
        XCTAssertEqual(store.nextWords(after: "친구").map(\.next), ["만나요"])
        store.forgetAndPersist(word: "친구")
        XCTAssertTrue(store.nextWords(after: "친구").isEmpty)
        XCTAssertEqual(store.nextWords(after: "만나요").map(\.next), ["학교"])
    }

    func testCrossProcessClearAllIsObservedByKeyboard() {
        let keyboardStore = KoreanPersonalLearningStore(directory: tempDir)
        XCTAssertTrue(keyboardStore.record(word: "한국어"))
        keyboardStore.flushSync()
        XCTAssertEqual(keyboardStore.frequency(of: "한국어"), 1)

        let appStore = KoreanPersonalLearningStore(directory: tempDir)
        appStore.clearAllAndPersist()
        XCTAssertFalse(appStore.hasStoredRecords)

        keyboardStore.reloadIfModified()
        XCTAssertEqual(keyboardStore.frequency(of: "한국어"), 0)
        XCTAssertTrue(keyboardStore.allWords().isEmpty)
    }

    func testArchiveWithRepeatedWordsLoadsKeepingTheHigherCount() throws {
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        // The same word precomposed and as conjoining jamo: equal Swift strings.
        let precomposed = "학교", decomposed = precomposed.decomposedStringWithCanonicalMapping
        XCTAssertNotEqual(Array(precomposed.unicodeScalars), Array(decomposed.unicodeScalars))
        let words: [[String: Any]] = [
            ["surface": precomposed, "jamo": "ㅎㅏㄱㄱㅛ", "count": 2, "updatedAt": 1],
            ["surface": decomposed, "jamo": "ㅎㅏㄱㄱㅛ", "count": 5, "updatedAt": 2],
        ]
        let bigrams: [[String: Any]] = [
            ["prevHash": 7, "next": precomposed, "count": 1, "updatedAt": 1],
            ["prevHash": 7, "next": decomposed, "count": 3, "updatedAt": 2],
        ]
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "words": words, "bigrams": bigrams])
        try data.write(to: tempDir.appendingPathComponent("KoreanPersonalLearning.json"))

        let store = KoreanPersonalLearningStore(directory: tempDir)
        XCTAssertEqual(store.frequency(of: precomposed), 5)
    }

    func testAFullStoreStillLearnsNewWordsAndDropsStaleOnes() {
        let store = KoreanPersonalLearningStore(directory: nil)
        let none = LearningExclusionList(data: Data())
        func word(_ i: Int) -> String { String(UnicodeScalar(0xAC00 + i * 3)!) + String(UnicodeScalar(0xB098 + i % 400)!) }
        let now = Date()
        let old = now.addingTimeInterval(-120 * 86_400)
        // A full store of words each used twice, four months ago.
        for i in 0..<KoreanPersonalLearningStore.maxWords {
            for _ in 0..<2 { XCTAssertTrue(store.record(word: word(i), now: old, exclusionsActive: false, blocklist: none)) }
        }
        // A word learned today is kept, not trimmed as it arrives.
        let newcomer = word(KoreanPersonalLearningStore.maxWords + 1)
        XCTAssertTrue(store.record(word: newcomer, now: now, exclusionsActive: false, blocklist: none))
        XCTAssertEqual(store.frequency(of: newcomer), 1)
        XCTAssertLessThanOrEqual(store.allWords().count, KoreanPersonalLearningStore.maxWords)
        // Recent use outweighs an old count; an old count outweighs a stale single use.
        XCTAssertGreaterThan(KoreanPersonalLearningStore.retention(count: 1, updatedAt: now.timeIntervalSince1970, now: now.timeIntervalSince1970),
                             KoreanPersonalLearningStore.retention(count: 2, updatedAt: old.timeIntervalSince1970, now: now.timeIntervalSince1970))
        XCTAssertGreaterThan(KoreanPersonalLearningStore.retention(count: 4, updatedAt: old.timeIntervalSince1970, now: now.timeIntervalSince1970),
                             KoreanPersonalLearningStore.retention(count: 1, updatedAt: old.timeIntervalSince1970 - 86_400, now: now.timeIntervalSince1970))
    }
}
