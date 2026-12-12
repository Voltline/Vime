#if os(Android)
import Foundation

/// The same JSON envelope, binary property list and dictionary formats as the
/// iOS Files export. Android validates and commits its SharedPreferences itself.
public nonisolated enum AndroidSettingsArchive {
    private enum Failure: Error { case invalid }
    private typealias Backup = KeyboardSettingsBackup
    private static let allowed = Set(KeyboardPreferences.backupKeys)

    private static func make(_ input: [String: Any]) throws -> Data {
        var settings = input.filter { allowed.contains($0.key) }
        if let layout = settings["vime.keyLayout"] {
            settings["vime.keyLayout"] = try JSONSerialization.data(withJSONObject: layout)
        }
        let japanese = JapaneseUserDictionaryStore()
        let chinese = ChineseUserDictionaryStore()
        let plist = try PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0)
        let archive = Backup.Archive(version: Backup.version, created: Date(), settings: plist,
            defaultSettings: [], japaneseDictionary: try japanese.entries().isEmpty ? nil : japanese.exportData(),
            chineseDictionary: try chinese.entries().isEmpty ? nil : chinese.exportData())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(archive)
        guard bytes.count <= Backup.maximumBytes else { throw Failure.invalid }
        return bytes
    }

    private static func open(_ bytes: Data, merge: Bool) throws -> [String: Any] {
        guard bytes.count <= Backup.maximumBytes else { throw Failure.invalid }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let archive = try decoder.decode(Backup.Archive.self, from: bytes)
        guard archive.format == "vime-settings-backup", archive.version == Backup.version,
              let raw = try PropertyListSerialization.propertyList(from: archive.settings, format: nil) as? [String: Any]
        else { throw Failure.invalid }
        var settings = raw.filter { allowed.contains($0.key) }
        if let layout = settings["vime.keyLayout"] as? Data {
            settings["vime.keyLayout"] = try JSONSerialization.jsonObject(with: layout)
        }
        if settings["vime.theme"] as? String == "custom" { settings["vime.theme"] = nil }
        let resets = Set(archive.defaultSettings ?? []).intersection(allowed).subtracting(raw.keys)
        guard JSONSerialization.isValidJSONObject(settings) else { throw Failure.invalid }
        if merge {
            let japanese = JapaneseUserDictionaryStore()
            let chinese = ChineseUserDictionaryStore()
            let ja = try archive.japaneseDictionary.map { try japanese.prepareImport($0) }
            let zh = try archive.chineseDictionary.map { try chinese.prepareImport($0) }
            let previous = try japanese.entries()
            if let ja { try japanese.save(ja.merged) }
            do {
                if let zh { try chinese.save(zh.merged) }
            } catch {
                if ja != nil { try japanese.save(previous) }
                throw error
            }
        }
        return ["settings": settings, "defaults": Array(resets)]
    }

    public static func call(_ command: Int, _ text: String) -> String {
        do {
            let data = Data(text.utf8)
            if command == 0, let input = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return String(decoding: try make(input), as: UTF8.self)
            }
            guard command == 1 || command == 2 else { throw Failure.invalid }
            let result = try open(data, merge: command == 2)
            return String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
        } catch { return "{}" }
    }
}
#endif
