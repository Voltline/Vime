import Foundation

/// The app requests deletion; the converter queue performs it before its next
/// use. Keeping request and completion separate also survives process termination.
/// The default requests reset every language; `chinese` and `japanese` reset one language.
public nonisolated struct KeyboardLearningResetRequests: @unchecked Sendable {
    private let defaults: UserDefaults
    private let prefix: String
    init(defaults: UserDefaults? = nil) {
        self.init(defaults: defaults ?? (FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup) != nil
            ? UserDefaults(suiteName: KeyboardPreferences.appGroup) : nil) ?? .standard, prefix: "vime.learningReset")
    }
    private init(defaults: UserDefaults, prefix: String) {
        self.defaults = defaults
        self.prefix = prefix
    }
    /// Requests that clear only what pinyin input learned.
    public var chinese: KeyboardLearningResetRequests { KeyboardLearningResetRequests(defaults: defaults, prefix: "vime.chineseLearningReset") }
    /// Requests that clear only what Japanese input learned.
    public var japanese: KeyboardLearningResetRequests { KeyboardLearningResetRequests(defaults: defaults, prefix: "vime.japaneseLearningReset") }
    var requestKey: String { prefix + ".request" }
    var completedKey: String { prefix + ".completed" }
    var requestID: String? { defaults.string(forKey: requestKey) }
    var completedID: String? { defaults.string(forKey: completedKey) }
    public var isPending: Bool { requestID != completedID }
    public func request() { defaults.set(UUID().uuidString, forKey: requestKey) }
    func complete(_ id: String) { defaults.set(id, forKey: completedKey) }

    /// Japanese words removed in the app, as [reading, surface]. The app drops
    /// them from Vime's preferences at once; azooKey's own memory lives in the
    /// keyboard, which forgets them there the next time it converts.
    static let japaneseForgetsKey = "vime.japaneseLearning.forgets"
    static let maximumQueuedForgets = 512
    var japaneseForgets: [[String]] {
        (defaults.array(forKey: Self.japaneseForgetsKey) as? [[String]] ?? []).filter { $0.count == 2 }
    }
    public func queueJapaneseForgets(_ pairs: [(reading: String, surface: String)]) {
        var queued = japaneseForgets
        for pair in pairs where !queued.contains([pair.reading, pair.surface]) { queued.append([pair.reading, pair.surface]) }
        defaults.set(Array(queued.suffix(Self.maximumQueuedForgets)), forKey: Self.japaneseForgetsKey)
    }
    /// Removes only what was carried out, so a word queued meanwhile stays.
    func removeJapaneseForgets(_ applied: [[String]]) {
        let remaining = japaneseForgets.filter { !applied.contains($0) }
        if remaining.isEmpty { defaults.removeObject(forKey: Self.japaneseForgetsKey) }
        else { defaults.set(remaining, forKey: Self.japaneseForgetsKey) }
    }

    /// Another store of learning, such as one process's pinyin dictionary,
    /// keeps its own completion: the request it has not yet carried out.
    func pendingID(for store: String) -> String? {
        guard let id = requestID, id != defaults.string(forKey: completedKey + "." + store) else { return nil }
        return id
    }
    func complete(_ id: String, for store: String) {
        defaults.set(id, forKey: completedKey + "." + store)
        // The app shows the Chinese reset as done once a keyboard carried it out.
        if prefix != "vime.learningReset" { complete(id) }
    }
}
