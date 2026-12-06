import XCTest

final class KeyboardSettingsBackupTests: XCTestCase {
    private var cleanup: [() -> Void] = []
    override func tearDown() { cleanup.forEach { $0() }; super.tearDown() }

    private func device() throws -> (UserDefaults, JapaneseUserDictionaryStore, ChineseUserDictionaryStore) {
        let suite = "KeyboardSettingsBackupTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        cleanup.append { UserDefaults.standard.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        return (defaults, JapaneseUserDictionaryStore(directory: directory.appendingPathComponent("ja"), defaults: defaults),
                ChineseUserDictionaryStore(directory: directory.appendingPathComponent("zh"), defaults: defaults))
    }

    func testABackupMovesSettingsAndDictionaries() throws {
        let (old, oldJapanese, oldChinese) = try device()
        let preferences = KeyboardPreferences(defaults: old, sharedDefaults: old)
        preferences.kanaLayout = true
        preferences.japanesePunctuation = .comma
        preferences.chineseLayout = .shuangpin
        preferences.chooseEmojiTone("👍🏽", for: "👍")
        old.set("skin-1", forKey: "vime.customSkinID")
        try oldChinese.save([.init(pinyin: "wei mai", text: "维麦")])
        let data = try KeyboardSettingsBackup.make(defaults: old, japanese: oldJapanese, chinese: oldChinese)

        let (new, japanese, chinese) = try device()
        try chinese.save([.init(pinyin: "ci yu", text: "词语")])
        let summary = try KeyboardSettingsBackup.restore(data, defaults: new, japanese: japanese, chinese: chinese)
        XCTAssertEqual(summary.chineseWords, 1)
        XCTAssertEqual(summary.japaneseWords, 0)
        XCTAssertGreaterThanOrEqual(summary.settings, 4)
        let restored = KeyboardPreferences(defaults: new, sharedDefaults: new)
        XCTAssertTrue(restored.kanaLayout)
        XCTAssertEqual(restored.japanesePunctuation, .comma)
        XCTAssertEqual(restored.chineseLayout, .shuangpin)
        XCTAssertEqual(restored.emojiTones, ["👍": "👍🏽"])
        XCTAssertNil(new.object(forKey: "vime.customSkinID"), "skins travel on their own")
        XCTAssertEqual(Set(try chinese.entries().map(\.text)), ["词语", "维麦"], "merged, not replaced")
    }

    func testClipboardReadingStaysAsItIsOnThisDevice() throws {
        let (old, oldJapanese, oldChinese) = try device()
        KeyboardPreferences(defaults: old, sharedDefaults: old).clipboardSuggestions = true
        let data = try KeyboardSettingsBackup.make(defaults: old, japanese: oldJapanese, chinese: oldChinese)
        let (new, japanese, chinese) = try device()
        new.set(false, forKey: "vime.clipboardSuggestions")
        _ = try KeyboardSettingsBackup.restore(data, defaults: new, japanese: japanese, chinese: chinese)
        XCTAssertFalse(KeyboardPreferences(defaults: new, sharedDefaults: new).clipboardSuggestions,
                       "turning reading on asks for consent here")
        // Nor an older backup that still carries it.
        var archive = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        archive["settings"] = try PropertyListSerialization.data(fromPropertyList: ["vime.clipboardSuggestions": true], format: .binary, options: 0)
            .base64EncodedString()
        let summary = try KeyboardSettingsBackup.restore(try JSONSerialization.data(withJSONObject: archive),
                                                         defaults: new, japanese: japanese, chinese: chinese)
        XCTAssertEqual(summary.settings, 0)
        XCTAssertFalse(new.bool(forKey: "vime.clipboardSuggestions"))
    }

    func testOnlyVimeBackupsAreRead() throws {
        let (defaults, japanese, chinese) = try device()
        XCTAssertThrowsError(try KeyboardSettingsBackup.restore(Data("{}".utf8), defaults: defaults, japanese: japanese, chinese: chinese))
        XCTAssertThrowsError(try KeyboardSettingsBackup.restore(Data("hello".utf8), defaults: defaults, japanese: japanese, chinese: chinese))
        var archive = try JSONSerialization.jsonObject(with: try KeyboardSettingsBackup.make(defaults: defaults, japanese: japanese, chinese: chinese)) as! [String: Any]
        archive["version"] = KeyboardSettingsBackup.version + 1
        XCTAssertThrowsError(try KeyboardSettingsBackup.restore(try JSONSerialization.data(withJSONObject: archive),
                                                                defaults: defaults, japanese: japanese, chinese: chinese)) {
            XCTAssertEqual($0 as? KeyboardSettingsBackup.Failure, .newerVersion)
        }
    }

    func testUnknownKeysAreIgnored() throws {
        let (defaults, japanese, chinese) = try device()
        var archive = try JSONSerialization.jsonObject(with: try KeyboardSettingsBackup.make(defaults: defaults, japanese: japanese, chinese: chinese)) as! [String: Any]
        archive["settings"] = try PropertyListSerialization.data(fromPropertyList: ["vime.kanaLayout": true, "other.key": 1], format: .binary, options: 0)
            .base64EncodedString()
        let summary = try KeyboardSettingsBackup.restore(try JSONSerialization.data(withJSONObject: archive),
                                                         defaults: defaults, japanese: japanese, chinese: chinese)
        XCTAssertEqual(summary.settings, 1)
        XCTAssertNil(defaults.object(forKey: "other.key"))
    }

    func testABadChineseSectionChangesNothing() throws {
        let (old, oldJapanese, oldChinese) = try device()
        try oldJapanese.save([JapaneseUserDictionaryEntry(reading: "ゔぃめ", surface: "Vime")])
        old.set(true, forKey: "vime.kanaLayout")
        var archive = try JSONSerialization.jsonObject(with: try KeyboardSettingsBackup.make(defaults: old, japanese: oldJapanese,
                                                                                             chinese: oldChinese)) as! [String: Any]
        archive["chineseDictionary"] = Data("{ not json".utf8).base64EncodedString()
        let (defaults, japanese, chinese) = try device()
        XCTAssertThrowsError(try KeyboardSettingsBackup.restore(try JSONSerialization.data(withJSONObject: archive),
                                                                defaults: defaults, japanese: japanese, chinese: chinese))
        XCTAssertEqual(try japanese.entries(), [], "the Japanese words must not be written before the Chinese ones fail")
        XCTAssertNil(defaults.object(forKey: "vime.kanaLayout"))
    }
}
