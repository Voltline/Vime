import Foundation

/// One file with the keyboard settings and both user dictionaries, for moving
/// to a new device through Files. Learning records, skins, fonts and the
/// clipboard stay out. Restoring sets the settings it holds and merges the
/// dictionaries with what is already there.
nonisolated enum KeyboardSettingsBackup {
    static let version = 1
    static let fileExtension = "vimebackup"
    static let maximumBytes = 8 << 20

    enum Failure: LocalizedError {
        case unreadable, newerVersion
        var errorDescription: String? {
            switch self {
            case .unreadable: String(localized: "无法读取这个文件。请选择 Vime 导出的设置备份。")
            case .newerVersion: String(localized: "这个备份来自更新版本的 Vime，请先更新 App。")
            }
        }
    }

    struct Archive: Codable {
        var format = "vime-settings-backup"
        var version: Int
        var created: Date
        /// A property list of the settings.
        var settings: Data
        var japaneseDictionary: Data?
        var chineseDictionary: Data?
    }

    struct Summary: Equatable {
        var settings: Int
        var japaneseWords: Int
        var chineseWords: Int
    }

    static func make(defaults: UserDefaults, japanese: JapaneseUserDictionaryStore, chinese: ChineseUserDictionaryStore,
                     now: Date = Date()) throws -> Data {
        var settings: [String: Any] = [:]
        for key in KeyboardPreferences.backupKeys {
            if let value = defaults.object(forKey: key) { settings[key] = value }
        }
        let archive = Archive(version: version, created: now,
                              settings: try PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0),
                              japaneseDictionary: try japanese.entries().isEmpty ? nil : japanese.exportData(),
                              chineseDictionary: try chinese.entries().isEmpty ? nil : chinese.exportData())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(archive)
    }

    /// Checks the whole file before changing anything.
    static func restore(_ data: Data, defaults: UserDefaults, japanese: JapaneseUserDictionaryStore,
                        chinese: ChineseUserDictionaryStore) throws -> Summary {
        guard data.count <= maximumBytes else { throw Failure.unreadable }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let archive = try? decoder.decode(Archive.self, from: data), archive.format == "vime-settings-backup"
        else { throw Failure.unreadable }
        guard archive.version <= version else { throw Failure.newerVersion }
        guard let settings = try? PropertyListSerialization.propertyList(from: archive.settings, format: nil) as? [String: Any]
        else { throw Failure.unreadable }
        let allowed = Set(KeyboardPreferences.backupKeys)
        let values = settings.filter { allowed.contains($0.key) }
        var summary = Summary(settings: values.count, japaneseWords: 0, chineseWords: 0)
        // Both dictionaries are checked before either is written, so a bad
        // Chinese section cannot leave the Japanese words half restored.
        let japaneseWords = try archive.japaneseDictionary.map { try japanese.prepareImport($0) }
        let chineseWords = try archive.chineseDictionary.map { try chinese.prepareImport($0) }
        if let japaneseWords { try japanese.save(japaneseWords.merged); summary.japaneseWords = japaneseWords.added }
        if let chineseWords { try chinese.save(chineseWords.merged); summary.chineseWords = chineseWords.added }
        for (key, value) in values { defaults.set(value, forKey: key) }
        return summary
    }

    static func suggestedFileName(on date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "Vime-" + formatter.string(from: date)
    }
}
