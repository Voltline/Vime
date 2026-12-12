import Foundation

/// One file with the keyboard settings and both user dictionaries, for moving
/// to a new device through Files. Learning records, skins, fonts and the
/// clipboard stay out. Restoring sets the settings it holds, puts the ones
/// that were at their default back to it, and merges the dictionaries with
/// what is already there.
public nonisolated enum KeyboardSettingsBackup {
    static let version = 1
    public static let fileExtension = "vimebackup"
    public static let maximumBytes = 8 << 20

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
        /// Settings still at their default when the backup was made: they are
        /// not stored, so restoring puts them back to the default. Absent in
        /// backups from before it, which leave such settings as they are.
        var defaultSettings: [String]?
        var japaneseDictionary: Data?
        var chineseDictionary: Data?
    }

    public struct Summary: Equatable {
        public var settings: Int
        public var japaneseWords: Int
        public var chineseWords: Int
    }

    public static func make(defaults: UserDefaults, japanese: JapaneseUserDictionaryStore, chinese: ChineseUserDictionaryStore,
                     now: Date = Date()) throws -> Data {
        var settings: [String: Any] = [:]
        var unchanged: [String] = []
        for key in KeyboardPreferences.backupKeys {
            if let value = defaults.object(forKey: key) { settings[key] = value } else { unchanged.append(key) }
        }
        let archive = Archive(version: version, created: now,
                              settings: try PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0),
                              defaultSettings: unchanged,
                              japaneseDictionary: try japanese.entries().isEmpty ? nil : japanese.exportData(),
                              chineseDictionary: try chinese.entries().isEmpty ? nil : chinese.exportData())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(archive)
    }

    /// Checks the whole file before changing anything.
    public static func restore(_ data: Data, defaults: UserDefaults, japanese: JapaneseUserDictionaryStore,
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
        var values = settings.filter { allowed.contains($0.key) }
        // Skins stay out of a backup: a custom theme would show whatever skin
        // this device chose last, or none at all, so the theme here stays.
        if values["vime.theme"] as? String == "custom" { values["vime.theme"] = nil }
        // Settings the backup had at their default go back to it, so the
        // phone ends up as it was when the backup was made; only the ones
        // changed since count as restored.
        let resets = Set(archive.defaultSettings ?? []).intersection(allowed).subtracting(settings.keys)
            .filter { defaults.object(forKey: $0) != nil }
        var summary = Summary(settings: values.count + resets.count, japaneseWords: 0, chineseWords: 0)
        // Both dictionaries are checked before either is written, so a bad
        // Chinese section cannot leave the Japanese words half restored.
        let japaneseWords = try archive.japaneseDictionary.map { try japanese.prepareImport($0) }
        let chineseWords = try archive.chineseDictionary.map { try chinese.prepareImport($0) }
        if let japaneseWords { try japanese.save(japaneseWords.merged); summary.japaneseWords = japaneseWords.added }
        if let chineseWords { try chinese.save(chineseWords.merged); summary.chineseWords = chineseWords.added }
        for (key, value) in values { defaults.set(value, forKey: key) }
        for key in resets { defaults.removeObject(forKey: key) }
        return summary
    }

    public static func suggestedFileName(on date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "Vime-" + formatter.string(from: date)
    }
}
