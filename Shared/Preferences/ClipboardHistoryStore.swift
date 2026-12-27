import VimeCore
import Foundation
import CryptoKit
import SQLite3

/// SQLite work is isolated from the main thread. Transactions also serialize
/// different host apps' keyboard processes sharing the same App Group file.
actor ClipboardHistoryStore {
    struct Entry: Identifiable, Equatable, Sendable {
        let id: Int64
        let text: String
        let capturedAt: Date
        var isPinned = false
    }
    /// Pinning would exceed `maximumPinnedEntries` or `maximumPinnedBytes`.
    struct PinLimitReached: Error {}
    static let lifetime: TimeInterval = 24 * 60 * 60
    static let maximumEntries = 100
    static let maximumTotalBytes = 1024 * 1024
    static let maximumTextBytes = 64 * 1024
    /// Pinned entries never expire and are kept apart from the limits above.
    /// Both budgets together stay below the 1,024-page database cap.
    static let maximumPinnedEntries = 50
    static let maximumPinnedBytes = 1024 * 1024
    private let directory: URL?
    private var database: OpaquePointer?
    private enum Failure: Error { case database, invalidText }
    private enum Value { case text(String), integer(Int64), real(Double) }

    init(directory: URL? = nil, inMemory: Bool = false) {
        let root = directory ?? (FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
            .appendingPathComponent("Vime/Clipboard", isDirectory: true)
        self.directory = inMemory ? nil : root
    }

    /// Persist an attempt before asking iOS for text, including denied/empty
    /// reads. changeCount is scoped to a device boot, not to this process.
    func beginRead(version: Int, boot: String, at date: Date) throws -> Bool {
        try open()
        return try transaction {
            try prune(at: date)
            let query = try statement("SELECT attempt_version, boot FROM state WHERE id = 1")
            defer { sqlite3_finalize(query) }
            let status = sqlite3_step(query)
            guard status == SQLITE_ROW || status == SQLITE_DONE else { throw Failure.database }
            if status == SQLITE_ROW,
               sqlite3_column_int64(query, 0) == Int64(version), string(query, 1) == boot { return false }
            try execute("INSERT INTO state(id, attempt_version, boot, pending) VALUES(1, ?, ?, 1) ON CONFLICT(id) DO UPDATE SET attempt_version=excluded.attempt_version, boot=excluded.boot, pending=1",
                        [.integer(Int64(version)), .text(boot)])
            return true
        }
    }

    /// Only the immediately preceding text decides whether to offer a button.
    /// A -> B -> A offers A again, while history contains one recent A entry.
    func record(_ text: String?, version: Int, boot: String, at date: Date) throws -> Bool {
        if let text, !Self.accepts(text) { throw Failure.invalidText }
        try open()
        return try transaction {
            let query = try statement("SELECT fingerprint FROM state WHERE id=1 AND attempt_version=? AND boot=? AND pending=1",
                                      [.integer(Int64(version)), .text(boot)])
            let status = sqlite3_step(query)
            let previous = status == SQLITE_ROW ? string(query, 0) : nil
            sqlite3_finalize(query)
            guard status == SQLITE_ROW || status == SQLITE_DONE else { throw Failure.database }
            guard status == SQLITE_ROW else { return false }
            guard let text else {
                try execute("UPDATE state SET pending=0, fingerprint=NULL WHERE id=1")
                return false
            }
            let fingerprint = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
            try execute("UPDATE state SET pending=0, fingerprint=? WHERE id=1", [.text(fingerprint)])
            try execute("INSERT INTO history(fingerprint, text, bytes, captured) VALUES(?, ?, ?, ?) ON CONFLICT(fingerprint) DO UPDATE SET captured=excluded.captured",
                        [.text(fingerprint), .text(text), .integer(Int64(text.utf8.count)), .real(date.timeIntervalSince1970)])
            try prune(at: date)
            return previous != fingerprint
        }
    }

    /// Pinned entries first, in the user's order, then the recent ones.
    func entries(at date: Date = Date()) throws -> [Entry] {
        try open()
        let cutoff = date.timeIntervalSince1970 - Self.lifetime
        let query = try statement("""
            SELECT id, text, captured, pin_order IS NOT NULL FROM history WHERE pin_order IS NOT NULL OR captured>?
            ORDER BY pin_order IS NULL, pin_order, captured DESC, id DESC
            """, [.real(cutoff)])
        defer { sqlite3_finalize(query) }
        var values: [Entry] = []
        var status = sqlite3_step(query)
        while status == SQLITE_ROW {
            if let text = string(query, 1) {
                values.append(.init(id: sqlite3_column_int64(query, 0), text: text,
                                    capturedAt: Date(timeIntervalSince1970: sqlite3_column_double(query, 2)),
                                    isPinned: sqlite3_column_int(query, 3) != 0))
            }
            status = sqlite3_step(query)
        }
        guard status == SQLITE_DONE else { throw Failure.database }
        return values
    }

    func text(for id: Int64, at date: Date = Date()) throws -> String? {
        try open()
        let cutoff = date.timeIntervalSince1970 - Self.lifetime
        let query = try statement("SELECT text FROM history WHERE id=? AND (pin_order IS NOT NULL OR captured>?)",
                                  [.integer(id), .real(cutoff)])
        defer { sqlite3_finalize(query) }
        let status = sqlite3_step(query)
        guard status == SQLITE_ROW || status == SQLITE_DONE else { throw Failure.database }
        return status == SQLITE_ROW ? string(query, 0) : nil
    }

    func removeExpired(at date: Date = Date()) throws {
        try open()
        try transaction { try prune(at: date) }
    }

    /// New pins go to the top of the pinned group. Unpinning restarts the
    /// 24-hour lifetime, so the entry does not vanish the moment it is let go.
    func setPinned(_ pinned: Bool, id: Int64, at date: Date = Date()) throws {
        try open()
        try transaction {
            if pinned {
                // An old panel can still show a row that has expired since it opened.
                let cutoff = date.timeIntervalSince1970 - Self.lifetime
                let query = try statement("SELECT pin_order IS NOT NULL, bytes FROM history WHERE id=? AND captured>?",
                                          [.integer(id), .real(cutoff)])
                let status = sqlite3_step(query)
                guard status == SQLITE_ROW else {
                    sqlite3_finalize(query)
                    guard status == SQLITE_DONE else { throw Failure.database }
                    return
                }
                let already = sqlite3_column_int(query, 0) != 0, bytes = sqlite3_column_int64(query, 1)
                sqlite3_finalize(query)
                guard !already else { return }
                let totals = try statement("SELECT COUNT(*), COALESCE(SUM(bytes), 0), COALESCE(MIN(pin_order), 0) FROM history WHERE pin_order IS NOT NULL")
                let totalsStatus = sqlite3_step(totals)
                let count = sqlite3_column_int64(totals, 0), total = sqlite3_column_int64(totals, 1)
                let first = sqlite3_column_int64(totals, 2)
                sqlite3_finalize(totals)
                guard totalsStatus == SQLITE_ROW else { throw Failure.database }
                guard count < Self.maximumPinnedEntries, total + bytes <= Self.maximumPinnedBytes else { throw PinLimitReached() }
                try execute("UPDATE history SET pin_order=? WHERE id=?", [.integer(first - 1), .integer(id)])
            } else {
                try execute("UPDATE history SET pin_order=NULL, captured=? WHERE id=? AND pin_order IS NOT NULL",
                            [.real(date.timeIntervalSince1970), .integer(id)])
                try prune(at: date)
            }
        }
    }

    /// Stores the pinned group in this order. Unknown or unpinned ids are
    /// ignored; pinned ids left out keep their relative order after these.
    func reorderPinned(_ ids: [Int64]) throws {
        try open()
        try transaction {
            // A pin made elsewhere since the list was read (the keyboard) is
            // renumbered after the listed ones rather than left before them.
            let query = try statement("SELECT id FROM history WHERE pin_order IS NOT NULL ORDER BY pin_order, id")
            var pinned: [Int64] = []
            var status = sqlite3_step(query)
            while status == SQLITE_ROW { pinned.append(sqlite3_column_int64(query, 0)); status = sqlite3_step(query) }
            sqlite3_finalize(query)
            guard status == SQLITE_DONE else { throw Failure.database }
            var remaining = Set(pinned)
            let listed = ids.filter { remaining.remove($0) != nil }
            let order = listed + pinned.filter { remaining.contains($0) }
            for (offset, id) in order.enumerated() {
                try execute("UPDATE history SET pin_order=? WHERE id=? AND pin_order IS NOT NULL",
                            [.integer(Int64(offset - order.count)), .integer(id)])
            }
        }
    }

    /// The keyboard may have unpinned a row since the app displayed it.
    func removePinned(_ ids: [Int64]) throws {
        try open()
        try transaction {
            for id in ids {
                try execute("DELETE FROM history WHERE id=? AND pin_order IS NOT NULL", [.integer(id)])
            }
        }
    }

    func remove(id: Int64) throws {
        try open()
        try transaction { try execute("DELETE FROM history WHERE id=?", [.integer(id)]) }
    }

    /// Clearing history must not make the unchanged system clipboard pop up,
    /// and keeps what the user pinned. Opting out erases everything, pins and
    /// the last-read metadata included.
    func clear(includingReadState: Bool = false, includingPinned: Bool = false) throws {
        try open()
        try transaction {
            if includingReadState || includingPinned { try execute("DELETE FROM history") }
            else { try execute("DELETE FROM history WHERE pin_order IS NULL") }
            if includingReadState { try execute("DELETE FROM state") }
            else { try execute("UPDATE state SET pending=0 WHERE id=1") }
        }
    }

    /// Removes the pinned entries only; recent history stays.
    func clearPinned() throws {
        try open()
        try transaction { try execute("DELETE FROM history WHERE pin_order IS NOT NULL") }
    }

    nonisolated static func accepts(_ text: String) -> Bool {
        text.utf8.prefix(maximumTextBytes + 1).count <= maximumTextBytes
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func open() throws {
        guard database == nil else { return }
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o700])
            var url = directory
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        }
        let path = directory?.appendingPathComponent("history.sqlite").path ?? ":memory:"
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            if let handle { sqlite3_close(handle) }
            throw Failure.database
        }
        database = handle
        do {
            sqlite3_busy_timeout(handle, 250)
            guard try userVersion() <= Self.schemaVersion else { throw Failure.database }
            try execute("PRAGMA journal_mode=DELETE")
            try execute("PRAGMA secure_delete=ON")
            try execute("PRAGMA cache_size=-256")
            try execute("PRAGMA mmap_size=0")
            try execute("PRAGMA max_page_count=1024")
            try execute("CREATE TABLE IF NOT EXISTS state(id INTEGER PRIMARY KEY CHECK(id=1), attempt_version INTEGER, boot TEXT, fingerprint TEXT)")
            try execute("CREATE TABLE IF NOT EXISTS history(id INTEGER PRIMARY KEY AUTOINCREMENT, fingerprint TEXT NOT NULL UNIQUE, text TEXT NOT NULL, bytes INTEGER NOT NULL, captured REAL NOT NULL)")
            try execute("CREATE INDEX IF NOT EXISTS history_date ON history(captured, id)")
            try migrate()
        } catch {
            sqlite3_close(handle); database = nil
            throw error
        }
    }

    private static let schemaVersion: Int64 = 2

    /// V1 adds pins. V2 separates an outstanding read from a completed attempt.
    /// Old attempts stay consumed. Check again under the lock for other processes.
    private func migrate() throws {
        guard try userVersion() < Self.schemaVersion else { return }
        try transaction {
            let version = try userVersion()
            guard version <= Self.schemaVersion else { throw Failure.database }
            if version < 1 {
                let columns = try statement("SELECT 1 FROM pragma_table_info('history') WHERE name='pin_order'")
                let status = sqlite3_step(columns)
                sqlite3_finalize(columns)
                guard status == SQLITE_ROW || status == SQLITE_DONE else { throw Failure.database }
                if status == SQLITE_DONE { try execute("ALTER TABLE history ADD COLUMN pin_order INTEGER") }
            }
            if version < 2 {
                try execute("ALTER TABLE state ADD COLUMN pending INTEGER NOT NULL DEFAULT 0")
                try execute("PRAGMA user_version=2")
            }
        }
    }

    private func userVersion() throws -> Int64 {
        let query = try statement("PRAGMA user_version")
        defer { sqlite3_finalize(query) }
        guard sqlite3_step(query) == SQLITE_ROW else { throw Failure.database }
        return sqlite3_column_int64(query, 0)
    }

    /// Expiry and the size limits apply to unpinned entries only.
    private func prune(at date: Date) throws {
        let cutoff = date.timeIntervalSince1970 - Self.lifetime
        try execute("DELETE FROM history WHERE captured<=? AND pin_order IS NULL", [.real(cutoff)])
        try execute("""
            DELETE FROM history WHERE pin_order IS NULL AND id NOT IN
            (SELECT id FROM history WHERE pin_order IS NULL ORDER BY captured DESC, id DESC LIMIT ?)
            """, [.integer(Int64(Self.maximumEntries))])
        while true {
            let query = try statement("SELECT COALESCE(SUM(bytes), 0) FROM history WHERE pin_order IS NULL")
            let status = sqlite3_step(query)
            let total = sqlite3_column_int64(query, 0)
            sqlite3_finalize(query)
            guard status == SQLITE_ROW else { throw Failure.database }
            if total <= Self.maximumTotalBytes { break }
            try execute("DELETE FROM history WHERE id=(SELECT id FROM history WHERE pin_order IS NULL ORDER BY captured, id LIMIT 1)")
        }
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func statement(_ sql: String, _ values: [Value] = []) throws -> OpaquePointer {
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &query, nil) == SQLITE_OK, let query else { throw Failure.database }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case .text(let value):
                result = value.withCString { sqlite3_bind_text(query, index, $0, Int32(value.utf8.count), transient) }
            case .integer(let value): result = sqlite3_bind_int64(query, index, value)
            case .real(let value): result = sqlite3_bind_double(query, index, value)
            }
            if result != SQLITE_OK { sqlite3_finalize(query); throw Failure.database }
        }
        return query
    }

    private func execute(_ sql: String, _ values: [Value] = []) throws {
        let query = try statement(sql, values)
        defer { sqlite3_finalize(query) }
        var status = sqlite3_step(query)
        while status == SQLITE_ROW { status = sqlite3_step(query) }
        guard status == SQLITE_DONE else { throw Failure.database }
    }

    private func string(_ query: OpaquePointer, _ column: Int32) -> String? {
        guard let bytes = sqlite3_column_text(query, column) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(query, column))), as: UTF8.self)
    }

    deinit { if let database { sqlite3_close(database) } }
}
