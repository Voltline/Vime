import CRime
import Foundation

public nonisolated struct ChineseLearnedWord: Identifiable, Hashable, Sendable {
    public var text: String
    /// Syllables separated by spaces, as Rime keeps them.
    public var pinyin: String
    public var commits: Int
    public var id: String { pinyin + "\t" + text }
}

/// What pinyin input learned, kept by the keyboard in Rime's user
/// dictionary. The app reads a copy of the database, since the keyboard may
/// hold it open, and leaves changes as files the keyboard merges the next
/// time it starts Rime (`RimeEngine`), so only one process ever writes it.
public nonisolated struct ChineseLearnedWords: @unchecked Sendable {
    enum Failure: LocalizedError {
        case unreadable, invalidFile, tooLarge, invalidCellDictionary, cellDictionaryTooLarge
        var errorDescription: String? {
            switch self {
            case .invalidCellDictionary: String(localized: "无法读取这个文件。请选择 .scel 格式的细胞词库。")
            case .cellDictionaryTooLarge: String(localized: "细胞词库不能超过 32 MB。")
            case .unreadable: String(localized: "暂时无法读取学到的词，请稍后再试。")
            case .invalidFile: String(localized: "无法读取文件。支持 Rime 用户词典导出的文本：每行“词语 + Tab + 拼音 + Tab + 次数”。")
            case .tooLarge: String(localized: "导入文件不能超过 4 MB。")
            }
        }
    }

    static let dictionary = "vime_pinyin"
    public static let maximumImportBytes = 4 * 1024 * 1024
    public static let maximumCellDictionaryBytes = 32 * 1024 * 1024
    /// The keyboard merges an import when it next starts Rime, so one file
    /// adds this many words at most.
    static let maximumCellDictionaryWords = 50_000
    static let revisionKey = "vime.chineseLearnedWordsRevision"
    /// The keyboard's dictionary folder, which `ChineseInputSession.userDirectory` gives inside the extension.
    let userDirectory: URL
    /// Changes waiting for the keyboard, merged in name order.
    let pendingDirectory: URL
    let defaults: UserDefaults

    init(userDirectory: URL, pendingDirectory: URL, defaults: UserDefaults) {
        self.userDirectory = userDirectory
        self.pendingDirectory = pendingDirectory
        self.defaults = defaults
    }

    /// The keyboard's, in the App Group.
    public static func shared() -> ChineseLearnedWords {
        let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup)
        let root = (group ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
            .appendingPathComponent("Vime", isDirectory: true)
        return ChineseLearnedWords(userDirectory: root.appendingPathComponent("Rime", isDirectory: true),
                                   pendingDirectory: root.appendingPathComponent("RimePending", isDirectory: true),
                                   defaults: group == nil ? .standard : UserDefaults(suiteName: KeyboardPreferences.appGroup) ?? .standard)
    }

    private var database: URL { userDirectory.appendingPathComponent(Self.dictionary + ".userdb", isDirectory: true) }
    var revision: String? { defaults.string(forKey: Self.revisionKey) }

    // MARK: App

    /// Learned words, most used first, with the changes still waiting applied.
    public func words() throws -> [ChineseLearnedWord] {
        var words: [String: ChineseLearnedWord] = [:]
        let files = FileManager.default
        if files.fileExists(atPath: database.path) {
            let copy = files.temporaryDirectory.appendingPathComponent("VimeLearned-" + UUID().uuidString, isDirectory: true)
            defer { try? files.removeItem(at: copy) }
            try files.createDirectory(at: copy, withIntermediateDirectories: true)
            let target = copy.appendingPathComponent(Self.dictionary + ".userdb", isDirectory: true)
            try files.copyItem(at: database, to: target)
            // A lock file copied from the open database would keep the copy closed.
            try? files.removeItem(at: target.appendingPathComponent("LOCK"))
            let text = copy.appendingPathComponent("export.txt")
            guard vime_rime_userdb_export(target.path, Self.dictionary, text.path) >= 0 else { throw Failure.unreadable }
            for word in Self.parse(try String(contentsOf: text, encoding: .utf8)) { words[word.id] = word }
        }
        for file in pendingFiles() {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for word in Self.parse(text, allowingDeletions: true) {
                if word.commits < 0 { words[word.id] = nil }
                else { words[word.id] = ChineseLearnedWord(text: word.text, pinyin: word.pinyin,
                                                          commits: max(word.commits, words[word.id]?.commits ?? 0)) }
            }
        }
        return words.values.filter { $0.commits > 0 }
            .sorted { $0.commits != $1.commits ? $0.commits > $1.commits : $0.pinyin < $1.pinyin }
    }

    public func delete(_ words: [ChineseLearnedWord]) throws {
        guard !words.isEmpty else { return }
        try leave(words.map { $0.text + "\t" + $0.pinyin + "\t-1\n" }.joined())
    }

    /// Rime's text export: phrase, pinyin and how often it was chosen. Lines
    /// Vime cannot use, and text it never learns, are skipped.
    public func importFile(_ data: Data) throws -> (added: Int, skipped: Int) {
        guard data.count <= Self.maximumImportBytes else { throw Failure.tooLarge }
        // Windows tools often start UTF-8 with a byte order mark, which would
        // make the first line unreadable (a header no longer reads as one).
        let data = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else { throw Failure.invalidFile }
        return try importText(text)
    }

    /// A .scel cell dictionary's words, each as chosen once: they come up
    /// among the candidates, and what the user picks still ranks first.
    public func importCellDictionary(_ data: Data) throws -> (name: String, added: Int, skipped: Int) {
        guard data.count <= Self.maximumCellDictionaryBytes else { throw Failure.cellDictionaryTooLarge }
        guard let contents = try? ScelDictionary.read(data, limit: Self.maximumCellDictionaryWords), !contents.words.isEmpty
        else { throw Failure.invalidCellDictionary }
        let result = try importText(contents.words.map { $0.text + "\t" + $0.pinyin + "\t1\n" }.joined())
        return (contents.name, result.added, result.skipped)
    }

    private func importText(_ text: String) throws -> (added: Int, skipped: Int) {
        var lines = "", added = 0, skipped = 0
        let active = LearningExclusionPolicy.isActive()
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard let word = Self.word(line, checkingPinyin: true), word.commits > 0, word.text.count <= 64,
                  LearningExclusionPolicy.allowsLearning(word.text, active: active)
            else { skipped += 1; continue }
            lines += word.text + "\t" + word.pinyin + "\t" + String(min(word.commits, 1000)) + "\n"
            added += 1
        }
        guard added > 0 || skipped == 0, added + skipped > 0 else { throw Failure.invalidFile }
        if added > 0 { try leave(lines) }
        return (added, skipped)
    }

    func exportText() throws -> Data { Self.exportText(try words()) }

    /// Words already read (the app's list), so exporting does not copy and
    /// read the database again on the main thread.
    public static func exportText(_ words: [ChineseLearnedWord]) -> Data {
        Data(("# Rime user dictionary export\n" + words.map { "\($0.text)\t\($0.pinyin)\t\($0.commits)\n" }.joined()).utf8)
    }

    /// Changes waiting are dropped with the dictionary they were meant for.
    public func discardPending() {
        for file in pendingFiles() { try? FileManager.default.removeItem(at: file) }
        defaults.set(UUID().uuidString, forKey: Self.revisionKey)
    }

    /// Lines in one waiting file. The keyboard merges a file in one go
    /// (2,000 words take about 40 ms in the simulator) and can stop between
    /// files when a key comes, so a large import never holds up typing.
    static let pendingFileLines = 2_000

    private func leave(_ lines: String) throws {
        try FileManager.default.createDirectory(at: pendingDirectory, withIntermediateDirectories: true)
        let name = String(format: "%.6f", Date().timeIntervalSince1970) + "-" + UUID().uuidString
        let all = lines.split(separator: "\n", omittingEmptySubsequences: true)
        for (index, start) in stride(from: 0, to: all.count, by: Self.pendingFileLines).enumerated() {
            let part = all[start..<min(start + Self.pendingFileLines, all.count)].joined(separator: "\n") + "\n"
            // The index keeps the parts in order among the sorted names.
            let file = pendingDirectory.appendingPathComponent(name + String(format: "-%05d.txt", index))
            try Data(part.utf8).write(to: file, options: .atomic)
        }
        defaults.set(UUID().uuidString, forKey: Self.revisionKey)
    }

    /// Whether anything learned may be stored, without reading the database.
    public var hasStoredRecords: Bool { FileManager.default.fileExists(atPath: database.path) || !pendingFiles().isEmpty }

    private func pendingFiles() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: pendingDirectory.path)) ?? []
        return names.filter { $0.hasSuffix(".txt") }.sorted().map { pendingDirectory.appendingPathComponent($0) }
    }

    // MARK: Keyboard

    /// Merges the waiting changes into the dictionary, in order, until
    /// `shouldStop` says a key is waiting. Rime must not be running on it.
    /// A change that fails stays for a later try. Returns whether every
    /// change was tried; the rest wait for the next start.
    @discardableResult
    func applyPending(shouldStop: () -> Bool = { false }) -> Bool {
        try? FileManager.default.createDirectory(at: userDirectory, withIntermediateDirectories: true)
        for file in pendingFiles() {
            if shouldStop() { return false }
            if vime_rime_userdb_import(database.path, Self.dictionary, file.path) >= 0 {
                try? FileManager.default.removeItem(at: file)
            }
        }
        return true
    }

    // MARK: Text

    static func parse(_ text: String, allowingDeletions: Bool = false) -> [ChineseLearnedWord] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            guard !line.hasPrefix("#"), let word = word(line), allowingDeletions || word.commits > 0 else { return nil }
            return word
        }
    }

    /// Rime's own lines keep the code as it is; imported ones must spell syllables.
    private static func word(_ line: Substring, checkingPinyin: Bool = false) -> ChineseLearnedWord? {
        let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard columns.count >= 2 else { return nil }
        let text = columns[0].trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let syllables = checkingPinyin ? ChineseUserDictionaryStore.syllables(String(columns[1]))
                : columns[1].split(separator: " ").map(String.init),
              !syllables.isEmpty else { return nil }
        let commits = columns.count >= 3 ? Int(columns[2].trimmingCharacters(in: .whitespaces)) ?? 1 : 1
        return ChineseLearnedWord(text: text, pinyin: syllables.joined(separator: " "), commits: commits)
    }
}
