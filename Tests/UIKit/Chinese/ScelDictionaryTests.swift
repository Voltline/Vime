import XCTest

/// Cell dictionaries are built here byte by byte: no real dictionary file is
/// part of the repository.
final class ScelDictionaryTests: XCTestCase {
    func testReadsTheNameAndWordsWithTheirPinyin() throws {
        let contents = try ScelDictionary.read(Self.scel(name: "测试词库", syllables: ["zha", "ge", "mi", "man", "hong"],
                                                         groups: [([0, 1], ["栅格"]), ([2, 3], ["弥漫", "迷漫"])]))
        XCTAssertEqual(contents.name, "测试词库")
        XCTAssertEqual(contents.words, [.init(text: "栅格", pinyin: "zha ge"), .init(text: "弥漫", pinyin: "mi man"),
                                        .init(text: "迷漫", pinyin: "mi man")])
    }

    func testNewerFilesStartTheWordsLater() throws {
        let contents = try ScelDictionary.read(Self.scel(name: "新", syllables: ["hong"], groups: [([0], ["红"])], newer: true))
        XCTAssertEqual(contents.words, [.init(text: "红", pinyin: "hong")])
    }

    func testSkipsWordsWhosePinyinDoesNotMatch() throws {
        let contents = try ScelDictionary.read(Self.scel(name: "x", syllables: ["ni", "hao"],
                                                         groups: [([0, 1], ["你好", "你好啊"]), ([0, 9], ["你们"]), ([1], ["好"])]))
        XCTAssertEqual(contents.words.map(\.text), ["你好", "好"])
    }

    func testStopsAtTheLimit() throws {
        let contents = try ScelDictionary.read(Self.scel(name: "x", syllables: ["a"], groups: [([0], ["啊", "阿", "吖"])]), limit: 2)
        XCTAssertEqual(contents.words.map(\.text), ["啊", "阿"])
    }

    func testRejectsOtherFiles() {
        XCTAssertThrowsError(try ScelDictionary.read(Data("词语\tci yu\n".utf8)))
        var bytes = [UInt8](Self.scel(name: "x", syllables: ["a"], groups: [([0], ["啊"])]))
        bytes[0] = 0
        XCTAssertThrowsError(try ScelDictionary.read(Data(bytes)))
    }

    func testTruncatedFilesKeepTheWordsReadSoFar() throws {
        let data = Self.scel(name: "x", syllables: ["a", "ba"], groups: [([0], ["啊"]), ([1], ["吧"])])
        let contents = try ScelDictionary.read(data.prefix(data.count - 3))
        XCTAssertEqual(contents.words.map(\.text), ["啊"])
    }

    func testImportedWordsWaitForTheKeyboard() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ScelDictionaryTests-\(UUID().uuidString)"))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ScelDictionaryTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let learned = ChineseLearnedWords(userDirectory: root.appendingPathComponent("user"),
                                          pendingDirectory: root.appendingPathComponent("pending"), defaults: defaults)
        let imported = try learned.importCellDictionary(Self.scel(name: "地名", syllables: ["zha", "ge", "mi", "man"],
                                                                  groups: [([0, 1, 2, 3], ["栅格弥漫"])]))
        XCTAssertEqual(imported.name, "地名")
        XCTAssertEqual(imported.added, 1)
        XCTAssertEqual(imported.skipped, 0)
        let pending = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("pending"),
                                                                  includingPropertiesForKeys: nil)
        let text = try pending.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        XCTAssertTrue(text.contains("栅格弥漫\tzha ge mi man\t1"), text)

        XCTAssertThrowsError(try learned.importCellDictionary(Data("栅格\tzha ge\t1\n".utf8)))
    }

    func testALargeImportMergesInPartsThatCanStopForAKey() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ScelDictionaryTests-\(UUID().uuidString)"))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ScelDictionaryTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let pending = root.appendingPathComponent("pending")
        let learned = ChineseLearnedWords(userDirectory: root.appendingPathComponent("user"), pendingDirectory: pending, defaults: defaults)
        let syllables = ["ba", "ma", "zhong", "guo", "ren", "min"], characters = Array("巴马中国人民")
        let count = ChineseLearnedWords.pendingFileLines * 2 + 500
        let lines = (0..<count).map { index -> String in
            let digits = (0..<5).map { index / Int(pow(6, Double($0))) % 6 }
            return String(digits.map { characters[$0] }) + "\t" + digits.map { syllables[$0] }.joined(separator: " ") + "\t1\n"
        }
        XCTAssertEqual(try learned.importFile(Data(lines.joined().utf8)).added, count)
        func waiting() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: pending.path).sorted() }
        XCTAssertEqual(try waiting().count, 3, "split into parts")

        // A key comes after the first part: the rest waits.
        var parts = 0
        XCTAssertFalse(learned.applyPending { defer { parts += 1 }; return parts == 1 })
        XCTAssertEqual(try waiting().count, 2)
        XCTAssertTrue(learned.applyPending())
        XCTAssertEqual(try waiting(), [])
        XCTAssertEqual(try learned.words().count, count)
    }

    /// A .scel file as the format is described: a header with the name, the
    /// pinyin table at 0x1540 and the word groups from 0x2628 (0x26C4 when
    /// byte 4 is 0x45).
    static func scel(name: String, syllables: [String], groups: [([Int], [String])], newer: Bool = false) -> Data {
        func u16(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)] }
        func utf16(_ text: String) -> [UInt8] { text.utf16.flatMap { u16(Int($0)) } }
        let start = newer ? 0x26C4 : 0x2628
        var bytes = [UInt8](repeating: 0, count: start)
        bytes.replaceSubrange(0..<4, with: [0x40, 0x15, 0x00, 0x00])
        if newer { bytes[4] = 0x45 }
        let title = utf16(name)
        bytes.replaceSubrange(0x130..<0x130 + title.count, with: title)
        var table = u16(syllables.count) + [0, 0]
        for (index, syllable) in syllables.enumerated() {
            let text = utf16(syllable)
            table += u16(index) + u16(text.count) + text
        }
        bytes.replaceSubrange(0x1540..<0x1540 + table.count, with: table)
        for (indexes, words) in groups {
            bytes += u16(words.count) + u16(indexes.count * 2) + indexes.flatMap(u16)
            for word in words {
                let text = utf16(word)
                bytes += u16(text.count) + text + u16(10) + [UInt8](repeating: 0, count: 10)
            }
        }
        return Data(bytes)
    }
}
