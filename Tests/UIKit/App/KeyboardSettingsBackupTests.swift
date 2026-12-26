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

    func testSettingsAtTheirDefaultGoBackToIt() throws {
        let (defaults, japanese, chinese) = try device()
        let preferences = KeyboardPreferences(defaults: defaults, sharedDefaults: defaults)
        preferences.kanaLayout = true
        let data = try KeyboardSettingsBackup.make(defaults: defaults, japanese: japanese, chinese: chinese)
        // Changed after the backup: one stored setting and one that was at its default.
        preferences.kanaLayout = false
        preferences.autoCapitalize = !preferences.autoCapitalize
        defaults.set(true, forKey: "vime.clipboardSuggestions")

        _ = try KeyboardSettingsBackup.restore(data, defaults: defaults, japanese: japanese, chinese: chinese)
        XCTAssertTrue(preferences.kanaLayout)
        XCTAssertNil(defaults.object(forKey: "vime.autoCapitalize"), "back to the default, as when the backup was made")
        XCTAssertEqual(defaults.object(forKey: "vime.clipboardSuggestions") as? Bool, true, "settings a backup leaves out stay")

        // A backup from before the list of defaults leaves such settings as they are.
        var archive = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        archive["defaultSettings"] = nil
        preferences.autoCapitalize = !preferences.autoCapitalize
        let older = try JSONSerialization.data(withJSONObject: archive)
        _ = try KeyboardSettingsBackup.restore(older, defaults: defaults, japanese: japanese, chinese: chinese)
        XCTAssertNotNil(defaults.object(forKey: "vime.autoCapitalize"))
    }

    func testACustomThemeKeepsThisDevicesTheme() throws {
        let (old, oldJapanese, oldChinese) = try device()
        let preferences = KeyboardPreferences(defaults: old, sharedDefaults: old)
        preferences.theme = .custom
        let custom = try KeyboardSettingsBackup.make(defaults: old, japanese: oldJapanese, chinese: oldChinese)
        preferences.theme = .sakura
        let sakura = try KeyboardSettingsBackup.make(defaults: old, japanese: oldJapanese, chinese: oldChinese)

        let (new, japanese, chinese) = try device()
        let restored = KeyboardPreferences(defaults: new, sharedDefaults: new)
        restored.theme = .ocean
        _ = try KeyboardSettingsBackup.restore(custom, defaults: new, japanese: japanese, chinese: chinese)
        XCTAssertEqual(restored.theme, .ocean, "the skin a custom theme needs is not in the backup")
        _ = try KeyboardSettingsBackup.restore(sakura, defaults: new, japanese: japanese, chinese: chinese)
        XCTAssertEqual(restored.theme, .sakura)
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
            guard case .newerVersion? = $0 as? KeyboardSettingsBackup.Failure else {
                return XCTFail("Expected newerVersion, got \($0)")
            }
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
