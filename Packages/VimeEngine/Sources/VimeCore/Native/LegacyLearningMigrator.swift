#if canImport(VimeNative)
import CryptoKit
import Foundation
import VimeNative

/// Converts legacy iOS learning stores (Rime Chinese learned words, azooKey
/// `CandidatePreferenceMemory`, and `KoreanPersonalLearningStore`) into the
/// exact deterministic `VIME-EVENTS` stream that `Native/tools/migrate.py`
/// produces, and runs a one-time background import when the keyboard first
/// switches to the native engine.
public enum LegacyLearningMigrator {
    public static let currentVersion = 1
    public static let importedKey = "vime.native.legacyLearningImported"
    public static let importVersionKey = "vime.native.legacyLearningImportVersion"

    static let chineseLanguage = 1
    static let japaneseLanguage = 2
    static let koreanLanguage = 21
    static let learnedKind = 2048
    static let maxEvents = 100_000

    public struct EventRow: Equatable, Sendable {
        public let language: Int
        public let kind: Int
        public let count: Int
        public let keys: String
        public let reading: String
        public let text: String

        var payload: String {
            "\(language)\t\(kind)\t\(count)\t\(keys)\t\(reading)\t\(text)"
        }
    }

    public struct ImportResult: Equatable, Sendable {
        public let events: Int
        public let imported: Int
        public let skipped: Int
    }

    public enum MigrationError: Error, Equatable {
        case invalidFormat
        case invalidField
        case tooManyEvents
    }

    // MARK: - Conversion matching Native/tools/migrate.py

    /// Mirrors `migrate.py:pinyin_keys`.
    public static func pinyinKeys(_ pinyin: String) throws -> String {
        let normalized = pinyin.lowercased()
            .replacingOccurrences(of: "ü", with: "v")
            .replacingOccurrences(of: "u:", with: "v")
            .replacingOccurrences(of: "'", with: " ")
            .replacingOccurrences(of: "’", with: " ")
        let syllables = normalized.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !syllables.isEmpty,
              syllables.allSatisfy({ $0.unicodeScalars.allSatisfy { $0.value >= 0x61 && $0.value <= 0x7A } }) else {
            throw MigrationError.invalidFormat
        }
        return syllables.joined(separator: " ")
    }

    /// Mirrors `migrate.py` katakana-to-hiragana normalization (`NFKC`, `ァ..ヶ` -> `ぁ..ゖ`).
    public static func japaneseKey(_ reading: String) -> String {
        let nfkc = reading.precomposedStringWithCompatibilityMapping
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(nfkc.unicodeScalars.count)
        for scalar in nfkc.unicodeScalars {
            if scalar.value >= 0x30A1 && scalar.value <= 0x30F6,
               let hiragana = UnicodeScalar(scalar.value - 0x60) {
                scalars.append(hiragana)
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// Parses Rime learned-word export text (`surface\tpinyin[\tcount]`), matching `migrate.py` kind `learned`.
    public static func chineseRows(fromExport text: String) throws -> [EventRow] {
        let stripped = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        var rows: [EventRow] = []
        for rawLine in stripped.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let columns = rawLine.split(separator: "\t", omittingEmptySubsequences: false)
            guard columns.count >= 2 else { throw MigrationError.invalidFormat }
            let col0 = columns[0].trimmingCharacters(in: .whitespaces)
            let col1 = columns[1].trimmingCharacters(in: .whitespaces)
            let weight: Int
            if columns.count >= 3 {
                var countField = columns[2].trimmingCharacters(in: .whitespaces)
                if countField.hasPrefix("c=") {
                    countField = String(countField.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                }
                if countField.isEmpty {
                    weight = 1
                } else {
                    guard let parsed = Int(countField) else {
                        throw MigrationError.invalidFormat
                    }
                    if parsed == 0 { continue }
                    weight = parsed
                }
            } else {
                weight = 1
            }
            let surface: String
            let reading: String
            if let direct = try? pinyinKeys(col1) {
                surface = col0
                reading = direct
            } else {
                reading = try pinyinKeys(col0)
                surface = col1
            }
            guard !surface.isEmpty else { throw MigrationError.invalidFormat }
            rows.append(EventRow(
                language: chineseLanguage,
                kind: learnedKind,
                count: weight,
                keys: reading.replacingOccurrences(of: " ", with: ""),
                reading: reading,
                text: surface
            ))
        }
        return rows
    }

    /// Parses `CandidatePreferenceMemory` JSON (`VimeSelectionFrequency.json`, v2 or v1), matching `migrate.py` kind `ja_learned`.
    public static func japaneseRows(fromMemoryData data: Data) throws -> [EventRow] {
        let clean = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
        guard let object = try JSONSerialization.jsonObject(with: clean) as? [String: Any],
              let version = object["version"] as? Int, (version == 1 || version == 2),
              let entries = object["entries"] as? [String: Any] else {
            throw MigrationError.invalidFormat
        }
        struct Pair: Hashable { let key: String; let surface: String }
        var best: [Pair: Int] = [:]
        let allowedScopes: Set<String> = version == 2 ? ["conversion", "choice", "wordChoice"] : ["conversion"]
        for value in entries.values {
            guard let item = value as? [String: Any] else { throw MigrationError.invalidFormat }
            guard let scope = item["scope"] as? String, allowedScopes.contains(scope) else { continue }
            guard let rawReading = item[version == 2 ? "reading" : "context"] as? String,
                  let surface = item["surface"] as? String,
                  let number = item[version == 2 ? "confirmations" : "count"] as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID() else {
                throw MigrationError.invalidFormat
            }
            let count = number.intValue
            guard Double(count) == number.doubleValue, count > 0, count <= 1000 else {
                throw MigrationError.invalidFormat
            }
            let key = japaneseKey(rawReading)
            guard !key.isEmpty, !surface.isEmpty else { throw MigrationError.invalidFormat }
            let pair = Pair(key: key, surface: surface)
            if let existing = best[pair] {
                if count > existing { best[pair] = count }
            } else {
                best[pair] = count
            }
        }
        let ordered = best.sorted { lhs, rhs in
            if lhs.key.key != rhs.key.key { return lhs.key.key < rhs.key.key }
            return lhs.key.surface < rhs.key.surface
        }
        return ordered.map { pair, count in
            EventRow(language: japaneseLanguage, kind: learnedKind, count: count,
                     keys: pair.key, reading: pair.key, text: pair.surface)
        }
    }

    /// Parses `KoreanPersonalLearningStore` JSON (`KoreanPersonalLearning.json`, v1), matching `migrate.py` kind `ko`.
    public static func koreanRows(fromArchiveData data: Data) throws -> [EventRow] {
        let clean = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
        guard let object = try JSONSerialization.jsonObject(with: clean) as? [String: Any],
              let version = object["version"] as? Int, version == 1,
              let words = object["words"] as? [[String: Any]] else {
            throw MigrationError.invalidFormat
        }
        var best: [String: (jamo: String, count: Int)] = [:]
        for item in words {
            guard let rawSurface = item["surface"] as? String,
                  let jamo = item["jamo"] as? String,
                  let number = item["count"] as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID() else {
                throw MigrationError.invalidFormat
            }
            let count = number.intValue
            let word = rawSurface.precomposedStringWithCanonicalMapping
            guard Double(count) == number.doubleValue, count > 0,
                  !word.isEmpty,
                  word.unicodeScalars.allSatisfy({ $0.value >= 0xAC00 && $0.value <= 0xD7A3 }) else {
                throw MigrationError.invalidFormat
            }
            if let existing = best[word] {
                if count > existing.count { best[word] = (jamo, count) }
            } else {
                best[word] = (jamo, count)
            }
        }
        return best.sorted { $0.key < $1.key }.map { word, value in
            EventRow(language: koreanLanguage, kind: learnedKind, count: value.count,
                     keys: word, reading: value.jamo, text: word)
        }
    }

    /// Deterministic event ID matching `migrate.py`:
    /// `int.from_bytes(sha256("v1\t{payload}\t{occurrence}")[:8], "big") | (1 << 63)`
    public static func eventID(payload: String, occurrence: Int) -> UInt64 {
        let digest = SHA256.hash(data: Data("v1\t\(payload)\t\(occurrence)".utf8))
        var raw: UInt64 = 0
        for byte in digest.prefix(8) {
            raw = (raw << 8) | UInt64(byte)
        }
        return raw | (1 << 63)
    }

    /// Encodes ordered rows into a `VIME-EVENTS\t1` stream with exact `migrate.py` validation and IDs.
    public static func encodeEventStream(_ rows: [EventRow]) throws -> String {
        guard rows.count <= maxEvents else { throw MigrationError.tooManyEvents }
        var seen: [String: Int] = [:]
        var lines = ["VIME-EVENTS\t1"]
        lines.reserveCapacity(rows.count + 1)
        for row in rows {
            for field in [row.keys, row.reading, row.text] {
                guard !field.isEmpty, field.utf8.count <= 1024,
                      !field.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
                    throw MigrationError.invalidField
                }
            }
            guard row.keys.unicodeScalars.count <= 128,
                  row.count != 0, row.count >= Int(Int32.min), row.count <= 1_000_000 else {
                throw MigrationError.invalidField
            }
            let payload = row.payload
            let occurrence = (seen[payload] ?? 0) + 1
            seen[payload] = occurrence
            let id = eventID(payload: payload, occurrence: occurrence)
            lines.append("\(id)\t\(payload)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Convenience helper combining any present legacy exports in deterministic zh -> ja -> ko order.
    public static func buildEventStream(
        chineseExport: String? = nil,
        japaneseMemoryData: Data? = nil,
        koreanArchiveData: Data? = nil
    ) throws -> (stream: String, eventCount: Int) {
        var rows: [EventRow] = []
        if let chineseExport { rows += try chineseRows(fromExport: chineseExport) }
        if let japaneseMemoryData { rows += try japaneseRows(fromMemoryData: japaneseMemoryData) }
        if let koreanArchiveData { rows += try koreanRows(fromArchiveData: koreanArchiveData) }
        return (try encodeEventStream(rows), rows.count)
    }

    // MARK: - Background auto-import on first switch to Native

    private static let inFlightLock = NSLock()
    nonisolated(unsafe) private static var inFlight = false

    /// Runs at most once per App Group for `currentVersion` in a background task,
    /// without blocking keyboard startup or typing.
    @MainActor
    public static func importIfNeeded(
        into engine: NativeEngine,
        defaults: UserDefaults? = nil,
        allowsLearning: Bool = true
    ) {
        guard allowsLearning, engine.learns else { return }
        let store = defaults ?? KeyboardPreferences.sharedStore() ?? .standard
        guard store.integer(forKey: importVersionKey) < currentVersion else { return }

        let resets = KeyboardLearningResetRequests(defaults: store)
        // Only skip or prune migration while a reset request is still pending.
        if resets.isPending {
            markImported(in: store)
            return
        }
        let includeChinese = !resets.chinese.isPending
        let includeJapanese = !resets.japanese.isPending
        let exclusionsActive = LearningExclusionPolicy.isActive(defaults: store)

        inFlightLock.lock()
        if inFlight {
            inFlightLock.unlock()
            return
        }
        inFlight = true
        inFlightLock.unlock()

        let started = ProcessInfo.processInfo.systemUptime
        Task.detached(priority: .utility) {
            let built = collectSharedLegacyEvents(
                includeChinese: includeChinese,
                includeJapanese: includeJapanese,
                includeKorean: true
            )
            await MainActor.run {
                defer {
                    inFlightLock.lock()
                    inFlight = false
                    inFlightLock.unlock()
                }
                guard engine.learns, engine.owner?.allowsLearning != false,
                      engine.owner?.isComposing != true else { return }
                guard store.integer(forKey: importVersionKey) < currentVersion else { return }
                let elapsedMs = (ProcessInfo.processInfo.systemUptime - started) * 1000
                guard built.eventCount > 0 else {
                    markImported(in: store)
                    KeyboardDiagnosticLog.record(.legacyLearningImported, [
                        "events": 0, "imported": 0, "skipped": 0, "ms": elapsedMs
                    ])
                    return
                }
                if let frame = try? engine.host.send("importEvents", value: exclusionsActive ? 1 : 0, text: built.stream) {
                    markImported(in: store)
                    KeyboardDiagnosticLog.record(.legacyLearningImported, [
                        "events": Double(built.eventCount),
                        "imported": Double(frame.imported ?? 0),
                        "skipped": Double(frame.skipped ?? 0),
                        "ms": (ProcessInfo.processInfo.systemUptime - started) * 1000
                    ])
                }
            }
        }
    }

    private static func markImported(in defaults: UserDefaults) {
        defaults.set(true, forKey: importedKey)
        defaults.set(currentVersion, forKey: importVersionKey)
    }

    private nonisolated static func collectSharedLegacyEvents(
        includeChinese: Bool,
        includeJapanese: Bool,
        includeKorean: Bool
    ) -> (stream: String, eventCount: Int) {
        var rows: [EventRow] = []

        if includeChinese {
            let learned = ChineseLearnedWords.shared()
            if learned.hasStoredRecords, let words = try? learned.words(), !words.isEmpty {
                for word in words where word.commits > 0 {
                    guard let reading = try? pinyinKeys(word.pinyin) else { continue }
                    let surface = word.text.trimmingCharacters(in: .whitespaces)
                    let row = EventRow(
                        language: chineseLanguage,
                        kind: learnedKind,
                        count: min(word.commits, 1_000_000),
                        keys: reading.replacingOccurrences(of: " ", with: ""),
                        reading: reading,
                        text: surface
                    )
                    if isValidRow(row) { rows.append(row) }
                }
            }
        }

        if includeJapanese,
           let dir = CandidatePreferenceMemory.sharedDirectory {
            let url = dir.appendingPathComponent("VimeSelectionFrequency.json")
            if let data = try? Data(contentsOf: url),
               let jaRows = try? japaneseRows(fromMemoryData: data) {
                rows.append(contentsOf: jaRows.filter(isValidRow))
            }
        }

        if includeKorean,
           let dir = KoreanPersonalLearningStore.defaultDirectory() {
            let url = dir.appendingPathComponent("KoreanPersonalLearning.json")
            if let data = try? Data(contentsOf: url),
               let koRows = try? koreanRows(fromArchiveData: data) {
                rows.append(contentsOf: koRows.filter(isValidRow))
            }
        }

        if rows.count > maxEvents {
            rows = Array(rows.prefix(maxEvents))
        }
        guard !rows.isEmpty, let stream = try? encodeEventStream(rows) else {
            return ("", 0)
        }
        return (stream, rows.count)
    }

    private nonisolated static func isValidRow(_ row: EventRow) -> Bool {
        for field in [row.keys, row.reading, row.text] {
            if field.isEmpty || field.utf8.count > 1024 ||
                field.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) {
                return false
            }
        }
        return row.keys.unicodeScalars.count <= 128 && row.count != 0 &&
            row.count >= Int(Int32.min) && row.count <= 1_000_000
    }
}
#endif
