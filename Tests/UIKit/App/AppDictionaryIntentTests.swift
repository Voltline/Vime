import XCTest
@testable import Vime

final class AppDictionaryIntentTests: XCTestCase {
    private var directory: URL!
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        suite = "vime.intent.\(UUID())"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suite)
    }

    private var writer: Vime.DictionaryIntentWriter {
        Vime.DictionaryIntentWriter(japanese: VimeCore.JapaneseUserDictionaryStore(directory: directory, defaults: defaults),
                                    chinese: VimeCore.ChineseUserDictionaryStore(directory: directory, defaults: defaults))
    }

    func testAddsNormalizedWordsOnceToEachDictionary() throws {
        XCTAssertTrue(try writer.add(word: " 東京駅 ", reading: "toukyoueki", language: .japanese))
        XCTAssertFalse(try writer.add(word: "東京駅", reading: "とうきょうえき", language: .japanese),
                       "The same word in kana is a duplicate of the romaji one")
        let japanese = try writer.japanese.entries()
        XCTAssertEqual(japanese.map(\.surface), ["東京駅"])
        XCTAssertEqual(japanese.first?.reading, "トウキョウエキ")
        XCTAssertEqual(japanese.first?.kind, .word)

        XCTAssertTrue(try writer.add(word: "微麦", reading: "weimai", language: .chinese))
        XCTAssertFalse(try writer.add(word: "微麦", reading: "wei mai", language: .chinese))
        XCTAssertEqual(try writer.chinese.entries().map(\.pinyin), ["wei mai"])
    }

    func testRejectsReadingsTheDictionaryCannotUse() {
        XCTAssertThrowsError(try writer.add(word: "東京", reading: "123", language: .japanese))
        XCTAssertThrowsError(try writer.add(word: "微麦", reading: "xyzq", language: .chinese))
        XCTAssertThrowsError(try writer.add(word: "", reading: "wei", language: .chinese))
    }
}
