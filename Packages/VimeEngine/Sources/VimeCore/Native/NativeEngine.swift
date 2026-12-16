#if canImport(VimeNative)
import Foundation
import VimeNative
import KanaKanjiConverterModule

/// The native engine one keyboard process shares: a single host with the
/// mapped dictionary, the personal store, and the language it is set to.
/// Each input language gets its own `NativeInputSession`; they take turns on
/// this host, and the one the keyboard switches to sets the mode again.
@MainActor
public final class NativeEngine {
    let host: NativeSession
    /// The session whose language and layout the host is set to.
    weak var owner: NativeInputSession?
    /// Learning is written only for fields that allow it and only when the
    /// host was given a personal store.
    let learns: Bool
    private let eventIDs: () -> UInt64
    /// The revisions of the system lexicon the host was last given.
    private var systemLexiconRevision: [Int]?
    /// The emoji skin tones the host was last given.
    private var emojiTones: [String: String] = [:]
    /// Sync App Group learning resets and user dictionaries only for the
    /// bundled singleton, leaving test engines isolated.
    var syncsSharedUserStores = false
    private var appliedJapaneseForgets: [[String]] = []
    private var chineseUserDictRevision: String?
    private var japaneseUserDictRevision: String?
    private var cachedPinyinLexicon: ChinesePinyinLexicon?
    private var loadedPinyinLexicon = false

    /// - Parameters:
    ///   - dictionary: `native.vdict`, with the host's tables beside it.
    ///   - privateCache: where the dictionary's validation record is kept.
    ///   - personalStore: the learning and registered-word file; nil keeps
    ///     learning in memory for this process only.
    ///   - eventIDs: persistent, unique, non-zero ids for confirmed choices.
    public init(dictionary: URL, privateCache: URL? = nil, personalStore: URL? = nil,
                eventIDs: (() -> UInt64)? = nil) throws {
        host = try NativeSession(dictionary: dictionary, privateCache: privateCache, personalStore: personalStore)
        learns = personalStore != nil
        self.eventIDs = eventIDs ?? NativeEngine.defaultEventIDs()
    }

    func nextEventID() -> UInt64 { eventIDs() }

    func chinesePinyinLexicon() -> ChinesePinyinLexicon? {
        if let bundled = ChinesePinyinLexicon.bundled { return bundled }
        if loadedPinyinLexicon { return cachedPinyinLexicon }
        loadedPinyinLexicon = true
        if let lines = (try? host.send("chineseCharacterReadings"))?.reading, !lines.isEmpty {
            cachedPinyinLexicon = ChinesePinyinLexicon(lines: lines)
        }
        return cachedPinyinLexicon
    }

    /// Gives the host the skin tone last chosen for each emoji, when changed.
    func syncEmojiTones(_ tones: [String: String]) {
        guard tones != emojiTones else { return }
        emojiTones = tones
        let lines = tones.sorted { $0.key < $1.key }.map { "\($0.key)\t\($0.value)\n" }.joined()
        _ = try? host.send("emojiTones", text: lines)
    }

    /// Gives the host the system's text replacements and contact names, as
    /// the keyboard last supplied them to the old engines' stores, when
    /// they changed. The host keeps them in memory only.
    func syncSystemLexicon() {
        let ownerComposing = owner?.isComposing == true
        let ownerPendingLearning = owner?.hasPendingLearning == true
        if syncsSharedUserStores && learns && !ownerComposing && !ownerPendingLearning { syncUserStores() }
        let current = [ChineseSystemLexicon.revision, JapaneseSystemShortcuts.revision]
        guard current != systemLexiconRevision else { return }
        systemLexiconRevision = current
        var lines = ""
        let chinese = ChineseSystemLexicon.snapshot
        for (code, phrases) in chinese.replacements.sorted(by: { $0.key < $1.key }) {
            for phrase in phrases { lines += "r\t\(code)\t\(phrase)\n" }
        }
        for (code, names) in chinese.contacts.sorted(by: { $0.key < $1.key }) {
            for name in names { lines += "c\t\(code)\t\(name)\n" }
        }
        for entry in JapaneseSystemShortcuts.entries { lines += "j\t\(entry.ruby)\t\(entry.word)\n" }
        _ = try? host.send("systemLexicon", text: lines)
    }

    private func syncUserStores() {
        let shared = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup) != nil
            ? UserDefaults(suiteName: KeyboardPreferences.appGroup) : nil
        let defaults = shared ?? .standard
        let requests = KeyboardLearningResetRequests(defaults: defaults)
        var resetLearning = false
        let forgets = requests.japaneseForgets
        if forgets != appliedJapaneseForgets {
            var succeededForgets: [[String]] = []
            for pair in forgets where !appliedJapaneseForgets.contains(pair) {
                if (try? host.send("clearLearning", text: "forget\tja\t\(pair[0])\t\(pair[1])")) != nil {
                    succeededForgets.append(pair)
                    resetLearning = true
                }
            }
            if !succeededForgets.isEmpty {
                requests.removeJapaneseForgets(succeededForgets)
            }
            appliedJapaneseForgets = requests.japaneseForgets
        }
        if let id = requests.pendingID(for: "native") {
            if !requests.isPending {
                requests.complete(id, for: "native")
            } else if (try? host.send("clearLearning", text: "all")) != nil {
                requests.complete(id, for: "native")
                requests.complete(id)
                resetLearning = true
            }
        }
        if let id = requests.chinese.pendingID(for: "native") {
            if !requests.chinese.isPending {
                requests.chinese.complete(id, for: "native")
            } else if (try? host.send("clearLearning", text: "zh")) != nil {
                requests.chinese.complete(id, for: "native")
                resetLearning = true
            }
        }
        if let id = requests.japanese.pendingID(for: "native") {
            if !requests.japanese.isPending {
                requests.japanese.complete(id, for: "native")
            } else if (try? host.send("clearLearning", text: "ja")) != nil {
                requests.japanese.complete(id, for: "native")
                resetLearning = true
            }
        }
        if resetLearning {
            owner?.didResetUserLearning()
        }
        let zhRev = defaults.string(forKey: ChineseUserDictionaryStore.revisionKey) ?? ""
        if chineseUserDictRevision != zhRev {
            chineseUserDictRevision = zhRev
            let entries = (try? ChineseUserDictionaryStore().entries()) ?? []
            if !entries.isEmpty || !zhRev.isEmpty {
                let lines = entries.map { "\($0.pinyin)\t\($0.text)\t\($0.id.uuidString)\n" }.joined()
                _ = try? host.send("syncUserDictionary", value: 0, text: lines)
            }
        }
        let jaRev = defaults.string(forKey: JapaneseUserDictionaryStore.revisionKey) ?? ""
        if japaneseUserDictRevision != jaRev {
            japaneseUserDictRevision = jaRev
            let entries = (try? JapaneseUserDictionaryStore().entries()) ?? []
            if !entries.isEmpty || !jaRev.isEmpty {
                let lines = entries.map { "\($0.reading)\t\($0.surface)\t\($0.kind.rawValue)\t\($0.id.uuidString)\n" }.joined()
                _ = try? host.send("syncUserDictionary", value: 1, text: lines)
            }
        }
    }

    /// A counter in the shared defaults; host events use the low 63 bits.
    private static func defaultEventIDs() -> () -> UInt64 {
        let defaults = UserDefaults(suiteName: KeyboardPreferences.appGroup) ?? .standard
        let key = "vime.native.learningEventID"
        return {
            let next = (UInt64(bitPattern: Int64(defaults.integer(forKey: key))) &+ 1) & 0x7FFF_FFFF_FFFF_FFFF
            let id = next == 0 ? 1 : next
            defaults.set(Int(Int64(bitPattern: id)), forKey: key)
            return id
        }
    }
}
#endif
