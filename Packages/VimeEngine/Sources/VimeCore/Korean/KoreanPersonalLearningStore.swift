import Foundation

/// On-device personal frequency & next-word learning store for Korean input.
///
/// Design invariants:
/// - Lazy-loaded only when Korean input is active; unloaded on `release()`.
/// - Respects `LearningExclusionPolicy`, `LearningExclusionList`, and `PredictionBlocklist.korean`.
/// - Honors global `KeyboardLearningResetRequests` resets.
/// - Bounded size with debounced background JSON persistence in App Group `Vime/`.
public nonisolated final class KoreanPersonalLearningStore: @unchecked Sendable {
    public struct WordRecord: Codable, Equatable, Sendable, Identifiable {
        public var id: String { surface }
        public var surface: String
        var jamo: String
        public var count: Int
        var updatedAt: TimeInterval
    }

    struct BigramRecord: Codable, Equatable, Sendable {
        var prevHash: UInt64
        var next: String
        var count: Int
        var updatedAt: TimeInterval
    }

    private struct Archive: Codable {
        var version = 1
        var resetID: String?
        var words: [WordRecord]
        var bigrams: [BigramRecord]
    }

    static let maxWords = 1024
    static let maxBigrams = 512
    static let writeCoalesceDelay: TimeInterval = 1.5

    public static let shared = KoreanPersonalLearningStore(directory: defaultDirectory())

    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.Voltline.Vime.KoreanPersonalLearningStore.io", qos: .utility)
    private let fileURL: URL?

    private var loaded = false
    private var words: [String: WordRecord] = [:]
    private var bigrams: [String: BigramRecord] = [:]
    private var lastResetID: String?
    private var pendingResetID: String?
    private var lastLoadedMtime: Date?
    private var lastLoadedExisted = false
    private var dirty = false
    private var pendingFlushWork: DispatchWorkItem?
    /// Writes queued on `ioQueue` whose new mtime is not recorded yet: the
    /// file changing under them is the store's own write, not another process's.
    private var writesInFlight = 0

    var isLoaded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return loaded
    }

    init(directory: URL?) {
        self.fileURL = directory?.appendingPathComponent("KoreanPersonalLearning.json")
    }

    static func defaultDirectory() -> URL? {
        let fm = FileManager.default
        let root = fm.containerURL(forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup)
            ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        return root?.appendingPathComponent("Vime", isDirectory: true)
    }

    /// Unloads in-memory tables after flushing pending writes.
    func release() {
        flushIfNeeded()
        lock.lock()
        loaded = false
        words.removeAll(keepingCapacity: false)
        bigrams.removeAll(keepingCapacity: false)
        lock.unlock()
    }

    /// Records a reset request ID without reading disk while Korean is unloaded.
    /// If Korean is already loaded, clears immediately; otherwise defers until first load.
    public func applyResetIfNeeded(resetID: String?) {
        guard let resetID, !resetID.isEmpty else { return }
        lock.lock()
        pendingResetID = resetID
        guard loaded else {
            lock.unlock()
            return
        }
        applyPendingResetLocked()
        lock.unlock()
    }

    private func applyPendingResetLocked() {
        guard let resetID = pendingResetID, !resetID.isEmpty, lastResetID != resetID else { return }
        lastResetID = resetID
        words.removeAll(keepingCapacity: false)
        bigrams.removeAll(keepingCapacity: false)
        dirty = true
        scheduleFlushLocked()
    }

    public func reset() {
        lock.lock()
        loaded = true
        words.removeAll(keepingCapacity: false)
        bigrams.removeAll(keepingCapacity: false)
        dirty = false
        pendingFlushWork?.cancel()
        pendingFlushWork = nil
        let url = fileURL
        lock.unlock()
        if let url {
            ioQueue.async { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Synchronously clears all learned words and removes the backing file so the
    /// keyboard extension observes the deletion on its next `reloadIfModified()`.
    public func clearAllAndPersist() {
        lock.lock()
        loaded = true
        words.removeAll(keepingCapacity: false)
        bigrams.removeAll(keepingCapacity: false)
        dirty = false
        pendingFlushWork?.cancel()
        pendingFlushWork = nil
        let url = fileURL
        lastLoadedMtime = nil
        lastLoadedExisted = false
        lock.unlock()
        if let url {
            ioQueue.sync { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Returns all learned words sorted by usage count descending, reloading from disk
    /// if another process modified the backing file.
    public func allWords() -> [WordRecord] {
        reloadIfModified()
        lock.lock()
        ensureLoadedLocked()
        let result = words.values.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.surface < rhs.surface
        }
        lock.unlock()
        return result
    }

    /// Whether the backing JSON file currently holds at least one learned word.
    public var hasStoredRecords: Bool {
        guard let url = fileURL, FileManager.default.fileExists(atPath: url.path) else { return false }
        return !allWords().isEmpty
    }

    /// Exports learned words as UTF-8 text: each line is `word\tcount`.
    public func exportText() -> Data {
        let lines = allWords().map { "\($0.surface)\t\($0.count)" }
        let body = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        return Data(body.utf8)
    }

    /// Deletes a word and synchronously persists the updated JSON file so another
    /// process (keyboard extension) sees the new modification timestamp and never
    /// resurrects the deleted entry from stale in-memory state.
    public func forgetAndPersist(word: String) {
        reloadIfModified()
        lock.lock()
        ensureLoadedLocked()
        let removedWord = words.removeValue(forKey: word) != nil
        let before = bigrams.count
        // Both directions: what followed the word, and what the word was learned to follow.
        let wordHash = KoreanLexicon.hash(word)
        bigrams = bigrams.filter { $0.value.next != word && $0.value.prevHash != wordHash }
        guard removedWord || bigrams.count != before else {
            lock.unlock()
            return
        }
        pendingFlushWork?.cancel()
        pendingFlushWork = nil
        dirty = false
        let archive = Archive(resetID: lastResetID, words: Array(words.values), bigrams: Array(bigrams.values))
        let url = fileURL
        lock.unlock()
        if let url {
            ioQueue.sync { Self.write(archive, to: url) }
            lock.lock()
            let (exists, mtime) = Self.diskState(at: url)
            lastLoadedExisted = exists
            lastLoadedMtime = mtime
            lock.unlock()
        }
    }

    /// Checks whether the backing file was modified or deleted by another process
    /// (e.g. the containing app deleting a word or clearing all records) and reloads
    /// from disk when needed. Does nothing if the store has not been loaded yet.
    func reloadIfModified() {
        lock.lock()
        guard loaded, writesInFlight == 0, let url = fileURL else {
            lock.unlock()
            return
        }
        let (exists, mtime) = Self.diskState(at: url)
        let changed = (exists != lastLoadedExisted) || (exists && mtime != lastLoadedMtime)
        guard changed else {
            lock.unlock()
            return
        }
        pendingFlushWork?.cancel()
        pendingFlushWork = nil
        dirty = false
        words.removeAll(keepingCapacity: false)
        bigrams.removeAll(keepingCapacity: false)
        loadFromDiskLocked(url: url, exists: exists, mtime: mtime)
        lock.unlock()
    }

    @discardableResult
    func record(
        word: String,
        previousWord: String? = nil,
        now: Date = Date(),
        exclusionsActive: Bool = LearningExclusionPolicy.isActive(),
        exclusionList: LearningExclusionList = .shared,
        blocklist: LearningExclusionList = PredictionBlocklist.korean
    ) -> Bool {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 20, HangulComposer.isHangul(trimmed) else { return false }
        guard !blocklist.matches(trimmed),
              LearningExclusionPolicy.allowsLearning(trimmed, active: exclusionsActive, list: exclusionList) else {
            return false
        }
        let jamo = String(HangulComposer.decomposeToJamo(trimmed))
        let ts = now.timeIntervalSince1970

        lock.lock()
        ensureLoadedLocked()
        if var existing = words[trimmed] {
            existing.count += 1
            existing.updatedAt = ts
            words[trimmed] = existing
        } else {
            words[trimmed] = WordRecord(surface: trimmed, jamo: jamo, count: 1, updatedAt: ts)
            if words.count > Self.maxWords { trimWordsLocked(now: ts, keeping: trimmed) }
        }

        if let prev = previousWord?.trimmingCharacters(in: .whitespacesAndNewlines),
           !prev.isEmpty, prev.count <= 20, HangulComposer.isHangul(prev),
           !blocklist.matches(prev),
           LearningExclusionPolicy.allowsLearning(prev, active: exclusionsActive, list: exclusionList) {
            let prevHash = KoreanLexicon.hash(prev)
            let key = "\(prevHash)|\(trimmed)"
            if var existing = bigrams[key] {
                existing.count += 1
                existing.updatedAt = ts
                bigrams[key] = existing
            } else {
                bigrams[key] = BigramRecord(prevHash: prevHash, next: trimmed, count: 1, updatedAt: ts)
                if bigrams.count > Self.maxBigrams { trimBigramsLocked(now: ts, keeping: key) }
            }
        }
        dirty = true
        scheduleFlushLocked()
        lock.unlock()
        return true
    }

    /// Reverts a single recorded occurrence of `word` (and optional bigram from `previousWord`),
    /// removing the entry entirely when its count drops to 0.
    func unrecord(word: String, previousWord: String? = nil) {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock()
        ensureLoadedLocked()
        var mutated = false
        if var existing = words[trimmed] {
            existing.count -= 1
            if existing.count <= 0 {
                words.removeValue(forKey: trimmed)
            } else {
                words[trimmed] = existing
            }
            mutated = true
        }
        if let prev = previousWord?.trimmingCharacters(in: .whitespacesAndNewlines), !prev.isEmpty {
            let prevHash = KoreanLexicon.hash(prev)
            let key = "\(prevHash)|\(trimmed)"
            if var existing = bigrams[key] {
                existing.count -= 1
                if existing.count <= 0 {
                    bigrams.removeValue(forKey: key)
                } else {
                    bigrams[key] = existing
                }
                mutated = true
            }
        }
        if mutated {
            dirty = true
            scheduleFlushLocked()
        }
        lock.unlock()
    }

    func frequency(of word: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        ensureLoadedLocked()
        return words[word]?.count ?? 0
    }

    func isLearned(_ word: String) -> Bool {
        frequency(of: word) > 0
    }

    func forget(word: String) {
        lock.lock()
        ensureLoadedLocked()
        let removedWord = words.removeValue(forKey: word) != nil
        let before = bigrams.count
        // Both directions: what followed the word, and what the word was learned to follow.
        let wordHash = KoreanLexicon.hash(word)
        bigrams = bigrams.filter { $0.value.next != word && $0.value.prevHash != wordHash }
        if removedWord || bigrams.count != before {
            dirty = true
            scheduleFlushLocked()
        }
        lock.unlock()
    }

    func matchingCompletions(
        jamoPrefix: String,
        limit: Int = 6,
        blocklist: LearningExclusionList = PredictionBlocklist.korean
    ) -> [WordRecord] {
        guard !jamoPrefix.isEmpty, limit > 0 else { return [] }
        lock.lock()
        ensureLoadedLocked()
        let matches = words.values.filter {
            $0.jamo.hasPrefix(jamoPrefix) && !blocklist.matches($0.surface)
        }
        lock.unlock()
        return matches.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.updatedAt > rhs.updatedAt
        }.prefix(limit).map { $0 }
    }

    func nextWords(
        after previousWord: String,
        limit: Int = 6,
        blocklist: LearningExclusionList = PredictionBlocklist.korean
    ) -> [BigramRecord] {
        guard !previousWord.isEmpty, limit > 0 else { return [] }
        let prevHash = KoreanLexicon.hash(previousWord)
        lock.lock()
        ensureLoadedLocked()
        let matches = bigrams.values.filter {
            $0.prevHash == prevHash && !blocklist.matches($0.next)
        }
        lock.unlock()
        return matches.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.updatedAt > rhs.updatedAt
        }.prefix(limit).map { $0 }
    }

    func flushSync() {
        lock.lock()
        pendingFlushWork?.cancel()
        pendingFlushWork = nil
        guard dirty, let url = fileURL else {
            lock.unlock()
            return
        }
        let archive = Archive(resetID: lastResetID, words: Array(words.values), bigrams: Array(bigrams.values))
        dirty = false
        lock.unlock()
        ioQueue.sync { Self.write(archive, to: url) }
        lock.lock()
        let (exists, mtime) = Self.diskState(at: url)
        lastLoadedExisted = exists
        lastLoadedMtime = mtime
        lock.unlock()
    }

    private func flushIfNeeded() {
        lock.lock()
        pendingFlushWork?.cancel()
        pendingFlushWork = nil
        guard dirty, let url = fileURL else {
            lock.unlock()
            return
        }
        // Guard against overwriting an external edit/delete from the containing app.
        let (exists, mtime) = Self.diskState(at: url)
        if (exists != lastLoadedExisted) || (exists && mtime != lastLoadedMtime) {
            dirty = false
            words.removeAll(keepingCapacity: false)
            bigrams.removeAll(keepingCapacity: false)
            loadFromDiskLocked(url: url, exists: exists, mtime: mtime)
            lock.unlock()
            return
        }
        let archive = Archive(resetID: lastResetID, words: Array(words.values), bigrams: Array(bigrams.values))
        dirty = false
        writesInFlight += 1
        lock.unlock()
        ioQueue.async { [self] in
            Self.write(archive, to: url)
            let (newExists, newMtime) = Self.diskState(at: url)
            lock.lock()
            lastLoadedExisted = newExists
            lastLoadedMtime = newMtime
            writesInFlight -= 1
            lock.unlock()
        }
    }

    private func scheduleFlushLocked() {
        guard fileURL != nil else { return }
        pendingFlushWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flushIfNeeded() }
        pendingFlushWork = work
        ioQueue.asyncAfter(deadline: .now() + Self.writeCoalesceDelay, execute: work)
    }

    private func ensureLoadedLocked() {
        guard !loaded else { return }
        loaded = true
        if let url = fileURL {
            let (exists, mtime) = Self.diskState(at: url)
            loadFromDiskLocked(url: url, exists: exists, mtime: mtime)
        }
        applyPendingResetLocked()
    }

    private func loadFromDiskLocked(url: URL, exists: Bool, mtime: Date?) {
        lastLoadedExisted = exists
        lastLoadedMtime = mtime
        guard exists,
              let data = try? Data(contentsOf: url),
              let archive = try? JSONDecoder().decode(Archive.self, from: data) else {
            return
        }
        lastResetID = archive.resetID
        // The file is read back as data: a repeated key (two spellings of one
        // canonically equal word, say) keeps its higher count instead of crashing.
        words = Dictionary(archive.words.map { ($0.surface, $0) }) { $0.count >= $1.count ? $0 : $1 }
        bigrams = Dictionary(archive.bigrams.map { ("\($0.prevHash)|\($0.next)", $0) }) { $0.count >= $1.count ? $0 : $1 }
    }

    private static func diskState(at url: URL) -> (exists: Bool, mtime: Date?) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return (false, nil)
        }
        return (true, attrs[.modificationDate] as? Date)
    }

    /// How long a use keeps half its weight when the store is full: a word
    /// typed often long ago gives way to one learned today.
    static let trimHalfLife: TimeInterval = 30 * 86_400

    /// The weight a record keeps when the store is trimmed: its count, halved
    /// for every `trimHalfLife` since it was last used. A plain count let a
    /// full store of words used twice drop every new word as it was learned.
    static func retention(count: Int, updatedAt: TimeInterval, now: TimeInterval) -> Double {
        Double(count) * pow(0.5, max(0, now - updatedAt) / trimHalfLife)
    }

    /// Keeps the best `maxWords - 64` by retention, and always `newest`, the
    /// word just learned: it gets the room the trim frees to be used again.
    private func trimWordsLocked(now: TimeInterval, keeping newest: String) {
        let newcomer = words.removeValue(forKey: newest)
        let keep = words.values.map { ($0, Self.retention(count: $0.count, updatedAt: $0.updatedAt, now: now)) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.surface < $1.0.surface }
            .prefix(Self.maxWords - 64 - (newcomer == nil ? 0 : 1))
        words = Dictionary(uniqueKeysWithValues: keep.map { ($0.0.surface, $0.0) })
        if let newcomer { words[newest] = newcomer }
    }

    private func trimBigramsLocked(now: TimeInterval, keeping newest: String) {
        let newcomer = bigrams.removeValue(forKey: newest)
        let keep = bigrams.map { ($0.key, $0.value, Self.retention(count: $0.value.count, updatedAt: $0.value.updatedAt, now: now)) }
            .sorted { $0.2 != $1.2 ? $0.2 > $1.2 : $0.0 < $1.0 }
            .prefix(Self.maxBigrams - 32 - (newcomer == nil ? 0 : 1))
        bigrams = Dictionary(uniqueKeysWithValues: keep.map { ($0.0, $0.1) })
        if let newcomer { bigrams[newest] = newcomer }
    }

    private static func write(_ archive: Archive, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(archive) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
