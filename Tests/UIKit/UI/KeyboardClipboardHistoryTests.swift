import XCTest
import UIKit
import UniformTypeIdentifiers
import SQLite3

@MainActor
final class KeyboardClipboardHistoryTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_790_000_000)

    private func record(_ value: String?, version: Int, in store: ClipboardHistoryStore,
                        at date: Date) async throws -> Bool {
        let reads = try await store.beginRead(version: version, boot: "test-boot", at: date)
        guard reads else { return false }
        return try await store.record(value, version: version, boot: "test-boot", at: date)
    }

    func testPasswordManagerCopiesAreRecognisedAsPrivate() {
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }
        pasteboard.setItems([[UTType.utf8PlainText.identifier: "hunter2", "org.nspasteboard.ConcealedType": Data()]])
        XCTAssertTrue(KeyboardClipboard.isPrivate(types: pasteboard.types))
        pasteboard.setItems([[UTType.utf8PlainText.identifier: "one-time", "org.nspasteboard.TransientType": Data()]])
        XCTAssertTrue(KeyboardClipboard.isPrivate(types: pasteboard.types))
        pasteboard.string = "hello"
        XCTAssertFalse(KeyboardClipboard.isPrivate(types: pasteboard.types))
    }

    func testOnlyAdjacentEqualTextIsSuppressedAndHistoryMergesRepeatedText() async throws {
        let store = ClipboardHistoryStore(inMemory: true)
        var offers: [Bool] = []
        for (index, text) in ["A", "A", "B", "A"].enumerated() {
            offers.append(try await record(text, version: index, in: store, at: date.addingTimeInterval(Double(index))))
        }
        XCTAssertEqual(offers, [true, false, true, true])
        let entries = try await store.entries(at: date.addingTimeInterval(4))
        XCTAssertEqual(entries.map(\.text), ["A", "B"])
        XCTAssertEqual(entries.first?.capturedAt, date.addingTimeInterval(3))
    }

    func testReadAttemptsAndLastTextPersistAcrossSeparateDatabaseConnections() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = ClipboardHistoryStore(directory: directory)
        let value = " hello 👩🏽‍💻\n二行目\t \0end"
        let offered = try await record(value, version: 12, in: first, at: date)
        XCTAssertTrue(offered)
        let second = ClipboardHistoryStore(directory: directory)
        let repeatsVersion = try await second.beginRead(version: 12, boot: "test-boot", at: date)
        XCTAssertFalse(repeatsVersion)
        let repeatsText = try await record(value, version: 13, in: second, at: date)
        XCTAssertFalse(repeatsText)
        let entries = try await second.entries(at: date)
        XCTAssertEqual(entries.map(\.text), [value])
        let backup = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(backup.isExcludedFromBackup, true)
        let rebootRead = try await second.beginRead(version: 13, boot: "another-boot", at: date)
        XCTAssertTrue(rebootRead, "A reboot may reuse the pasteboard counter")
    }

    func testDeniedReadIsNotRetriedAcrossInstancesAndConcurrentClaimsReadOnce() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = ClipboardHistoryStore(directory: directory), second = ClipboardHistoryStore(directory: directory)
        async let a = first.beginRead(version: 2, boot: "test-boot", at: date)
        async let b = second.beginRead(version: 2, boot: "test-boot", at: date)
        let claims = try await [a, b]
        XCTAssertEqual(claims.filter { $0 }.count, 1)
        let empty = try await first.record(nil, version: 2, boot: "test-boot", at: date)
        XCTAssertFalse(empty)
        let third = ClipboardHistoryStore(directory: directory)
        let repeated = try await third.beginRead(version: 2, boot: "test-boot", at: date)
        XCTAssertFalse(repeated)
    }

    func testExpiryDeletesTextAndStaleSelectionWhileClearPreservesReadMarker() async throws {
        let store = ClipboardHistoryStore(inMemory: true)
        _ = try await record("expired", version: 1, in: store, at: date)
        let old = try await store.entries(at: date)
        let later = date.addingTimeInterval(ClipboardHistoryStore.lifetime)
        let entries = try await store.entries(at: later)
        XCTAssertTrue(entries.isEmpty)
        let selected = try await store.text(for: try XCTUnwrap(old.first).id, at: later)
        XCTAssertNil(selected)
        let sameAfterExpiry = try await record("expired", version: 99, in: store, at: later)
        XCTAssertFalse(sameAfterExpiry, "Expiring history must not change the adjacent-text rule")
        _ = try await record("current", version: 2, in: store, at: later)
        try await store.clear()
        let cleared = try await store.entries(at: later)
        XCTAssertTrue(cleared.isEmpty)
        let readsAgain = try await store.beginRead(version: 2, boot: "test-boot", at: later)
        XCTAssertFalse(readsAgain)
        let sameAfterClear = try await record("current", version: 3, in: store, at: later)
        XCTAssertFalse(sameAfterClear)
        try await store.clear(includingReadState: true)
        let freshOptIn = try await record("current", version: 3, in: store, at: later)
        XCTAssertTrue(freshOptIn)
    }

    func testHistoryIsBoundedByCountAndUTF8BytesAndKeepsNewestEntries() async throws {
        let store = ClipboardHistoryStore(inMemory: true)
        for index in 0..<110 {
            _ = try await record("item \(index)", version: index, in: store, at: date.addingTimeInterval(Double(index)))
        }
        var entries = try await store.entries(at: date.addingTimeInterval(120))
        XCTAssertEqual(entries.count, 100)
        XCTAssertEqual(entries.first?.text, "item 109")
        XCTAssertEqual(entries.last?.text, "item 10")
        for index in 0..<20 {
            let value = "\(index) " + String(repeating: "あ", count: 21_800)
            _ = try await record(value, version: 200 + index, in: store, at: date.addingTimeInterval(Double(200 + index)))
        }
        entries = try await store.entries(at: date.addingTimeInterval(230))
        XCTAssertLessThanOrEqual(entries.reduce(0) { $0 + $1.text.utf8.count }, ClipboardHistoryStore.maximumTotalBytes)
        XCTAssertLessThanOrEqual(entries.count, 100)
        XCTAssertTrue(entries.first?.text.hasPrefix("19 ") == true)
        XCTAssertTrue(entries.allSatisfy { $0.text.hasPrefix("item") == false })
        XCTAssertFalse(ClipboardHistoryStore.accepts(String(repeating: "あ", count: 30_000)))
        XCTAssertFalse(ClipboardHistoryStore.accepts(" \n\t "))
    }

    func testVersionZeroDatabaseMigratesWithoutLosingHistoryOrReadState() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(directory.appendingPathComponent("history.sqlite").path, &handle), SQLITE_OK)
        let stamp = date.timeIntervalSince1970
        let legacy = """
            CREATE TABLE state(id INTEGER PRIMARY KEY CHECK(id=1), attempt_version INTEGER, boot TEXT, fingerprint TEXT);
            CREATE TABLE history(id INTEGER PRIMARY KEY AUTOINCREMENT, fingerprint TEXT NOT NULL UNIQUE, text TEXT NOT NULL, bytes INTEGER NOT NULL, captured REAL NOT NULL);
            CREATE INDEX history_date ON history(captured, id);
            INSERT INTO state VALUES(1, 7, 'test-boot', 'f-old');
            INSERT INTO history(fingerprint, text, bytes, captured) VALUES('f-old', 'old', 3, \(stamp - 10)), ('f-new', 'new', 3, \(stamp));
            """
        XCTAssertEqual(sqlite3_exec(handle, legacy, nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
        let first = ClipboardHistoryStore(directory: directory), second = ClipboardHistoryStore(directory: directory)
        async let a = first.entries(at: date)
        async let b = second.entries(at: date)
        let (entries, again) = try await (a, b)
        XCTAssertEqual(entries.map(\.text), ["new", "old"])
        XCTAssertEqual(again.map(\.text), ["new", "old"])
        XCTAssertTrue(entries.allSatisfy { !$0.isPinned })
        let repeated = try await first.beginRead(version: 7, boot: "test-boot", at: date)
        XCTAssertFalse(repeated, "The read marker survives the migration")
        try await first.setPinned(true, id: try XCTUnwrap(entries.last).id, at: date)
        let reopened = try await ClipboardHistoryStore(directory: directory).entries(at: date)
        XCTAssertEqual(reopened.map(\.text), ["old", "new"])
        XCTAssertEqual(reopened.map(\.isPinned), [true, false])
    }

    func testPinnedEntriesOutliveExpiryAndLimitsAndUnpinningRestartsLifetime() async throws {
        let store = ClipboardHistoryStore(inMemory: true)
        _ = try await record("keep", version: 0, in: store, at: date)
        let first = try await store.entries(at: date)
        let keep = try XCTUnwrap(first.first)
        try await store.setPinned(true, id: keep.id, at: date)
        for index in 1...110 {
            _ = try await record("item \(index)", version: index, in: store, at: date.addingTimeInterval(Double(index)))
        }
        var entries = try await store.entries(at: date.addingTimeInterval(120))
        XCTAssertEqual(entries.count, 101)
        XCTAssertEqual(entries.first?.text, "keep")
        XCTAssertEqual(entries.filter { !$0.isPinned }.count, ClipboardHistoryStore.maximumEntries)
        let muchLater = date.addingTimeInterval(ClipboardHistoryStore.lifetime * 30)
        try await store.removeExpired(at: muchLater)
        entries = try await store.entries(at: muchLater)
        XCTAssertEqual(entries.map(\.text), ["keep"])
        let selected = try await store.text(for: keep.id, at: muchLater)
        XCTAssertEqual(selected, "keep")
        // Copying pinned text again keeps the pin.
        _ = try await record("keep", version: 500, in: store, at: muchLater)
        entries = try await store.entries(at: muchLater)
        XCTAssertEqual(entries.map(\.isPinned), [true])
        try await store.setPinned(false, id: keep.id, at: muchLater)
        entries = try await store.entries(at: muchLater.addingTimeInterval(60))
        XCTAssertEqual(entries.map(\.text), ["keep"])
        XCTAssertEqual(entries.map(\.isPinned), [false])
        entries = try await store.entries(at: muchLater.addingTimeInterval(ClipboardHistoryStore.lifetime))
        XCTAssertTrue(entries.isEmpty)
    }

    func testPinnedCountAndBytesAreCapped() async throws {
        let store = ClipboardHistoryStore(inMemory: true)
        for index in 0..<ClipboardHistoryStore.maximumPinnedEntries + 1 {
            _ = try await record("pin \(index)", version: index, in: store, at: date.addingTimeInterval(Double(index)))
        }
        let entries = try await store.entries(at: date.addingTimeInterval(100))
        for entry in entries.dropLast() { try await store.setPinned(true, id: entry.id, at: date) }
        do {
            try await store.setPinned(true, id: try XCTUnwrap(entries.last).id, at: date)
            XCTFail("The 51st pin must be refused")
        } catch is ClipboardHistoryStore.PinLimitReached {}
        var pinned = try await store.entries(at: date).filter(\.isPinned)
        XCTAssertEqual(pinned.count, ClipboardHistoryStore.maximumPinnedEntries)
        try await store.clearPinned()
        pinned = try await store.entries(at: date).filter(\.isPinned)
        XCTAssertTrue(pinned.isEmpty)

        let large = ClipboardHistoryStore(inMemory: true)
        for index in 0..<17 {
            let value = "\(index) " + String(repeating: "あ", count: 21_800)
            _ = try await record(value, version: index, in: large, at: date.addingTimeInterval(Double(index)))
            let current = try await large.entries(at: date.addingTimeInterval(Double(index)))
            let id = try XCTUnwrap(current.first { $0.text == value }).id
            do { try await large.setPinned(true, id: id, at: date) }
            catch is ClipboardHistoryStore.PinLimitReached {
                let total = try await large.entries(at: date).filter(\.isPinned).reduce(0) { $0 + $1.text.utf8.count }
                XCTAssertLessThanOrEqual(total, ClipboardHistoryStore.maximumPinnedBytes)
                XCTAssertGreaterThan(total + value.utf8.count, ClipboardHistoryStore.maximumPinnedBytes)
                return
            }
        }
        XCTFail("Pinned bytes must be capped")
    }

    func testClearKeepsPinsWhileOptOutErasesThemAndPinsCanBeReorderedAndRemoved() async throws {
        let store = ClipboardHistoryStore(inMemory: true)
        for (index, text) in ["a", "b", "c", "recent"].enumerated() {
            _ = try await record(text, version: index, in: store, at: date.addingTimeInterval(Double(index)))
        }
        var entries = try await store.entries(at: date.addingTimeInterval(10))
        let ids = Dictionary(uniqueKeysWithValues: entries.map { ($0.text, $0.id) })
        for text in ["a", "b", "c"] { try await store.setPinned(true, id: try XCTUnwrap(ids[text]), at: date) }
        entries = try await store.entries(at: date.addingTimeInterval(10))
        XCTAssertEqual(entries.map(\.text), ["c", "b", "a", "recent"], "New pins go first")
        try await store.reorderPinned([ids["a"]!, ids["c"]!, ids["b"]!])
        entries = try await store.entries(at: date.addingTimeInterval(10))
        XCTAssertEqual(entries.map(\.text), ["a", "c", "b", "recent"])
        // A pin made since the list was read (by the keyboard) follows the listed ones.
        try await store.setPinned(true, id: ids["recent"]!, at: date)
        try await store.reorderPinned([ids["c"]!, ids["a"]!, ids["b"]!])
        entries = try await store.entries(at: date.addingTimeInterval(10))
        XCTAssertEqual(entries.map(\.text), ["c", "a", "b", "recent"])
        try await store.setPinned(false, id: ids["recent"]!, at: date.addingTimeInterval(10))
        try await store.reorderPinned([ids["a"]!, ids["c"]!, ids["b"]!])
        try await store.clear()
        entries = try await store.entries(at: date.addingTimeInterval(10))
        XCTAssertEqual(entries.map(\.text), ["a", "c", "b"])
        try await store.remove(id: ids["c"]!)
        entries = try await store.entries(at: date.addingTimeInterval(10))
        XCTAssertEqual(entries.map(\.text), ["a", "b"])
        try await store.clear(includingReadState: true)
        entries = try await store.entries(at: date.addingTimeInterval(10))
        XCTAssertTrue(entries.isEmpty, "Turning the feature off erases pins too")
    }

    func testMonitorDoesNotReofferAfterHideOrRecreationButAllowsAThenBThenA() async throws {
        let history = ClipboardHistoryStore(inMemory: true)
        var version = 1, value = "A", reads = 0
        func monitor() -> KeyboardClipboard {
            KeyboardClipboard(changeCount: { version }, readText: { reads += 1; return value }, history: history)
        }
        let first = monitor()
        first.checkForChanges(enabled: true, hasFullAccess: true)
        await settle(first)
        XCTAssertEqual(first.text, "A")
        first.clear()
        first.checkForChanges(enabled: true, hasFullAccess: true)
        await settle(first)
        XCTAssertNil(first.text); XCTAssertEqual(reads, 1)
        let next = monitor()
        next.checkForChanges(enabled: true, hasFullAccess: true)
        await settle(next)
        XCTAssertNil(next.text); XCTAssertEqual(reads, 1)
        version += 1
        next.checkForChanges(enabled: true, hasFullAccess: true)
        await settle(next)
        XCTAssertNil(next.text); XCTAssertEqual(reads, 2)
        for text in ["B", "A"] {
            version += 1; value = text
            next.checkForChanges(enabled: true, hasFullAccess: true)
            await settle(next)
            XCTAssertEqual(next.text, text)
        }
        let entries = try await history.entries()
        XCTAssertEqual(entries.map(\.text), ["A", "B"])
    }

    func testDisablingErasesHistoryAndCancelledTextCannotReturnAfterOptOut() async throws {
        let history = ClipboardHistoryStore(inMemory: true)
        var version = 1
        let first = KeyboardClipboard(changeCount: { version }, readText: { "saved" }, history: history)
        first.checkForChanges(enabled: true, hasFullAccess: true)
        await settle(first)
        let before = try await history.entries()
        XCTAssertEqual(before.map(\.text), ["saved"])
        var completions: [(String?) -> Void] = []
        version += 1
        let pending = KeyboardClipboard(changeCount: { version }, loadText: { completions.append($0); return Progress(totalUnitCount: 1) }, history: history)
        pending.checkForChanges(enabled: true, hasFullAccess: true)
        var deadline = Date().addingTimeInterval(3)
        while completions.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(completions.count, 1)
        guard completions.count == 1 else { return }
        pending.disable()
        completions[0]("late sensitive text")
        await settle(pending)
        XCTAssertNil(pending.text)
        // Re-enabling the same instance waits for the asynchronous erasure.
        pending.checkForChanges(enabled: true, hasFullAccess: true)
        deadline = Date().addingTimeInterval(3)
        while completions.count < 2, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(completions.count, 2)
        guard completions.count == 2 else { return }
        completions[1]("new opt-in")
        await settle(pending)
        XCTAssertEqual(pending.text, "new opt-in")
        let after = try await history.entries()
        XCTAssertEqual(after.map(\.text), ["new opt-in"])
    }

    func testChangeDuringSlowLoadReadsNewestWithoutAnotherEvent() async throws {
        var version = 1
        var completions: [(String?) -> Void] = []
        let history = ClipboardHistoryStore(inMemory: true)
        let clipboard = KeyboardClipboard(changeCount: { version }, loadText: {
            completions.append($0); return Progress(totalUnitCount: 1)
        }, history: history)
        clipboard.checkForChanges(enabled: true, hasFullAccess: true)
        var deadline = Date().addingTimeInterval(3)
        while completions.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(completions.count, 1)
        guard completions.count == 1 else { return }
        version = 2
        clipboard.checkForChanges(enabled: true, hasFullAccess: true)
        version = 3
        clipboard.checkForChanges(enabled: true, hasFullAccess: true)
        completions[0]("obsolete")
        deadline = Date().addingTimeInterval(3)
        while completions.count < 2, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(completions.count, 2)
        guard completions.count == 2 else { return }
        completions[1]("latest")
        await settle(clipboard)
        XCTAssertEqual(clipboard.text, "latest")
        let entries = try await history.entries()
        XCTAssertEqual(entries.map(\.text), ["latest"])
    }

    func testHidingDropsQueuedChangeDuringSlowLoad() async throws {
        var version = 1
        var completions: [(String?) -> Void] = []
        let clipboard = KeyboardClipboard(changeCount: { version }, loadText: {
            completions.append($0); return Progress(totalUnitCount: 1)
        }, history: ClipboardHistoryStore(inMemory: true))
        clipboard.checkForChanges(enabled: true, hasFullAccess: true)
        let deadline = Date().addingTimeInterval(3)
        while completions.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        guard completions.count == 1 else { XCTFail("Read did not start"); return }
        version = 2
        clipboard.checkForChanges(enabled: true, hasFullAccess: true)
        clipboard.clear()
        completions[0]("late")
        await settle(clipboard)
        XCTAssertEqual(completions.count, 1)
        XCTAssertNil(clipboard.text)
    }

    func testPreviewExpiresWithoutAnotherCheckAndRetainsHistory() async throws {
        let history = ClipboardHistoryStore(inMemory: true)
        var reads = 0
        let clipboard = KeyboardClipboard(changeCount: { 1 }, loadText: { complete in
            reads += 1; complete("keep in history"); return nil
        }, history: history, previewLifetime: 0.15)
        clipboard.checkForChanges(enabled: true, hasFullAccess: true)
        await settle(clipboard)
        XCTAssertEqual(clipboard.text, "keep in history")
        let deadline = Date().addingTimeInterval(3)
        while clipboard.text != nil, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(clipboard.text)
        clipboard.checkForChanges(enabled: true, hasFullAccess: true)
        await settle(clipboard)
        XCTAssertNil(clipboard.text)
        XCTAssertEqual(reads, 1, "A timed-out suggestion must not be rearmed by the unchanged clipboard")
        let entries = try await history.entries()
        XCTAssertEqual(entries.map(\.text), ["keep in history"])
    }

    func testRepeatedChecksDoNotExtendDeadlineAndNewValueGetsTenSeconds() async throws {
        var time = date, version = 1, value = "first"
        let clipboard = KeyboardClipboard(changeCount: { version }, loadText: { complete in complete(value); return nil },
            history: ClipboardHistoryStore(inMemory: true), now: { time })
        clipboard.checkForChanges(enabled: true, hasFullAccess: true)
        await settle(clipboard)
        time = date.addingTimeInterval(9)
        clipboard.checkForChanges(enabled: true, hasFullAccess: true)
        XCTAssertEqual(clipboard.text, "first")
        time = date.addingTimeInterval(10)
        clipboard.checkForChanges(enabled: true, hasFullAccess: true)
        XCTAssertNil(clipboard.text, "Also enforce the deadline after suspension, before the expiry task can run")
        version = 2; value = "second"
        clipboard.checkForChanges(enabled: true, hasFullAccess: true)
        await settle(clipboard)
        time = date.addingTimeInterval(19)
        clipboard.checkForChanges(enabled: true, hasFullAccess: true)
        XCTAssertEqual(clipboard.text, "second")
        time = date.addingTimeInterval(20)
        clipboard.checkForChanges(enabled: true, hasFullAccess: true)
        XCTAssertNil(clipboard.text)
    }

    private func settle(_ clipboard: KeyboardClipboard) async {
        let deadline = Date().addingTimeInterval(3)
        while clipboard.isLoading, Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(clipboard.isLoading)
    }
}

extension KeyboardClipboardHistoryTests {
    func testExpiredItemCannotBePinnedFromAnOldPanel() async throws {
        let store = ClipboardHistoryStore(inMemory: true)
        _ = try await record("茶", version: 1, in: store, at: date)
        let initial = try await store.entries(at: date)
        let expired = date.addingTimeInterval(ClipboardHistoryStore.lifetime)
        try await store.setPinned(true, id: try XCTUnwrap(initial.first).id, at: expired)
        let remaining = try await store.entries(at: expired)
        XCTAssertTrue(remaining.isEmpty)
    }

    func testClearRejectsLateReadFromAnotherConnection() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keyboard = ClipboardHistoryStore(directory: directory)
        let app = ClipboardHistoryStore(directory: directory)
        _ = try await keyboard.beginRead(version: 1, boot: "test-boot", at: date)
        try await app.clear()
        let offered = try await keyboard.record("茶", version: 1, boot: "test-boot", at: date)
        let remaining = try await app.entries(at: date)
        let claimed = try await keyboard.beginRead(version: 1, boot: "test-boot", at: date)
        XCTAssertFalse(offered)
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertFalse(claimed)
    }

    func testOneClaimCannotRecordTwoDifferentResults() async throws {
        let store = ClipboardHistoryStore(inMemory: true)
        _ = try await record("茶", version: 1, in: store, at: date)
        let second = try await store.record("水", version: 1, boot: "test-boot", at: date)
        let entries = try await store.entries(at: date)
        XCTAssertFalse(second)
        XCTAssertEqual(entries.map(\.text), ["茶"])
    }

    func testUnrecognizedSchemaIsLeftAlone() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("history.sqlite")
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &handle), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(handle, "PRAGMA user_version=99", nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
        let data = try Data(contentsOf: file)
        do {
            _ = try await ClipboardHistoryStore(directory: directory).entries(at: date)
            XCTFail("Unknown schema")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: file), data)
    }

    func testDeletePinsDoesNotDeleteRowsAlreadyUnpinnedElsewhere() async throws {
        let store = ClipboardHistoryStore(inMemory: true)
        _ = try await record("茶", version: 1, in: store, at: date)
        _ = try await record("水", version: 2, in: store, at: date)
        let initial = try await store.entries(at: date)
        let ids = initial.map(\.id)
        for id in ids { try await store.setPinned(true, id: id, at: date) }
        try await store.setPinned(false, id: try XCTUnwrap(ids.first), at: date)
        try await store.removePinned(ids)
        let remaining = try await store.entries(at: date)
        XCTAssertEqual(remaining.map(\.id), Array(ids.prefix(1)))
    }

    func testLegacyPinsSurviveWithoutReopeningCompletedReads() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(directory.appendingPathComponent("history.sqlite").path, &handle), SQLITE_OK)
        let legacy = """
            CREATE TABLE state(id INTEGER PRIMARY KEY, attempt_version INTEGER, boot TEXT, fingerprint TEXT);
            CREATE TABLE history(id INTEGER PRIMARY KEY, fingerprint TEXT UNIQUE, text TEXT, bytes INTEGER, captured REAL, pin_order INTEGER);
            INSERT INTO state VALUES(1, 7, 'test-boot', 'old');
            INSERT INTO history VALUES(1, 'old', 'tea', 3, 0, -1);
            PRAGMA user_version=1;
            """
        XCTAssertEqual(sqlite3_exec(handle, legacy, nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
        let store = ClipboardHistoryStore(directory: directory)
        let late = try await store.record("水", version: 7, boot: "test-boot", at: date)
        XCTAssertFalse(late)
        let items = try await store.entries(at: date)
        XCTAssertEqual(items.map(\.text), ["tea"])
        XCTAssertTrue(try XCTUnwrap(items.first).isPinned)
        let fresh = try await record("水", version: 8, in: store, at: date)
        XCTAssertTrue(fresh)
    }

    func testReorderUsesFirstOccurrenceAndSkipsMissingPins() async throws {
        let store = ClipboardHistoryStore(inMemory: true)
        for version in 1...3 { _ = try await record(String(version), version: version, in: store, at: date) }
        let rows = try await store.entries(at: date)
        XCTAssertEqual(rows.count, 3)
        guard rows.count == 3 else { return }
        for row in rows { try await store.setPinned(true, id: row.id, at: date) }
        try await store.reorderPinned([rows[0].id, -1, rows[1].id, rows[0].id])
        let result = try await store.entries(at: date)
        XCTAssertEqual(result.map(\.id), rows.map(\.id))
    }
}

extension KeyboardClipboardHistoryTests {
    func testFailedClaimDoesNotReadAndRetriesAfterStorageRecovers() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        let history = ClipboardHistoryStore(directory: path)
        var reads = 0
        let monitor = KeyboardClipboard(changeCount: { 1 }, readText: { reads += 1; return "茶" }, history: history)
        monitor.checkForChanges(enabled: true, hasFullAccess: true)
        await settle(monitor)
        XCTAssertEqual(reads, 0)
        XCTAssertNil(monitor.text)
        try FileManager.default.removeItem(at: path)
        monitor.checkForChanges(enabled: true, hasFullAccess: true)
        await settle(monitor)
        XCTAssertEqual(reads, 1)
        let entries = try await history.entries()
        XCTAssertEqual(entries.map(\.text), ["茶"])
    }

    func testCleanupUsesTheSameClockAsRecording() async throws {
        let history = ClipboardHistoryStore(inMemory: true)
        let past = Date(timeIntervalSince1970: 1000)
        _ = try await record("茶", version: 1, in: history, at: past)
        let monitor = KeyboardClipboard(changeCount: { 2 }, loadText: { complete in complete("水"); return nil },
                                        history: history, boot: "test-boot", now: { past })
        monitor.checkForChanges(enabled: true, hasFullAccess: true)
        await settle(monitor)
        let entries = try await history.entries(at: past)
        XCTAssertEqual(entries.map(\.text), ["水", "茶"])
    }

    func testProviderMarkedPrivateIsNotLoaded() async {
        let provider = NSItemProvider(object: "茶" as NSString)
        provider.registerDataRepresentation(forTypeIdentifier: "org.nspasteboard.ConcealedType", visibility: .all) { reply in
            reply(Data(), nil)
            return nil
        }
        let done = expectation(description: "Provider declined")
        let progress = KeyboardClipboard.loadText(from: provider) { value in
            XCTAssertNil(value)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 3)
        withExtendedLifetime(progress) {}
    }
}
