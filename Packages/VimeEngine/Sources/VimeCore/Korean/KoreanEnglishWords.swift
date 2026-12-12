import Foundation

/// English words for Korean–English mixed typing: on the 2-beolsik keys every
/// jamo is one QWERTY letter, so the jamo typed for a word also spell the
/// English word those keys carry (ㅗㄷㅣㅣㅐ → hello).
///
/// Built from `EnglishGlideLexicon.txt`, the 40,000 most frequent English
/// words that glide typing uses, keyed by their letters in lower case and
/// sorted for binary search. Loaded off the main thread when the Korean
/// keyboard starts; until then no English is offered.
nonisolated final class KoreanEnglishWords: @unchecked Sendable {
    struct Entry: Sendable {
        /// Lower-case letters only: what the keys spell.
        let key: String
        /// The spelling to insert, with the list's case and apostrophes (I, don't).
        let text: String
        /// Natural log of the word's frequency per word.
        let logFrequency: Float
    }

    static let shared = KoreanEnglishWords(bundle: ([Bundle.main] + Bundle.allBundles).first {
        $0.url(forResource: "EnglishGlideLexicon", withExtension: "txt") != nil
    } ?? .main)

    private let lock = NSLock()
    private let bundle: Bundle?
    private var source: String?
    private var loaded: [Entry]?
    private var loading = false

    init(bundle: Bundle) {
        self.bundle = bundle
    }

    /// A list given directly, for tests: the same format as the resource.
    init(text: String) {
        self.bundle = nil
        self.source = text
    }

    var isLoaded: Bool {
        lock.lock(); defer { lock.unlock() }
        return loaded != nil
    }

    /// Loads the words on a background queue, once.
    func prewarm(onLoad: (@Sendable () -> Void)? = nil) {
        lock.lock()
        guard loaded == nil, !loading else { lock.unlock(); return }
        loading = true
        lock.unlock()
        DispatchQueue.global(qos: .utility).async {
            _ = self.entries()
            onLoad?()
        }
    }

    /// Frees the words; the next prewarm loads them again.
    func release() {
        lock.lock(); defer { lock.unlock() }
        if bundle != nil { loaded = nil; loading = false }
    }

    /// The words the keys spell exactly, most frequent first. Empty until loaded.
    func exact(_ key: String) -> [Entry] {
        guard let all = loadedEntries() else { return [] }
        var i = lowerBound(all, key)
        var out: [Entry] = []
        while i < all.count, all[i].key == key { out.append(all[i]); i += 1 }
        return out
    }

    /// The most frequent longer words starting with the keys. Empty until loaded.
    func completions(_ prefix: String, limit: Int) -> [Entry] {
        guard limit > 0, let all = loadedEntries() else { return [] }
        var i = lowerBound(all, prefix)
        var found: [Entry] = []
        // Words sharing a short prefix can be many; a bounded scan keeps a key fast.
        var scanned = 0
        while i < all.count, all[i].key.hasPrefix(prefix), scanned < 4000 {
            if all[i].key != prefix { found.append(all[i]) }
            i += 1; scanned += 1
        }
        return Array(found.sorted { $0.logFrequency > $1.logFrequency }.prefix(limit))
    }

    /// The lower-case letters the 2-beolsik keys of `jamos` carry, or nil when
    /// one of them is not a 2-beolsik key.
    static func letters(of jamos: [Character]) -> String? {
        var out = ""
        out.reserveCapacity(jamos.count)
        for jamo in jamos {
            if let letter = letterByJamo[jamo] {
                out.append(letter)
            } else if let pair = splitVowels[jamo] {
                // A compound vowel standing alone: the two keys that make it.
                guard let a = letterByJamo[pair.0], let b = letterByJamo[pair.1] else { return nil }
                out.append(a); out.append(b)
            } else {
                return nil
            }
        }
        return out
    }

    /// Each jamo's key, shifted ones (ㄲ ㅒ …) included.
    static let letterByJamo: [Character: Character] = {
        var map: [Character: Character] = [:]
        for row in KoreanLayout.rows {
            for entry in row {
                map[entry.normal] = entry.key
                if map[entry.shifted] == nil { map[entry.shifted] = entry.key }
            }
        }
        return map
    }()

    private static let splitVowels: [Character: (Character, Character)] = [
        "ㅘ": ("ㅗ", "ㅏ"), "ㅙ": ("ㅗ", "ㅐ"), "ㅚ": ("ㅗ", "ㅣ"), "ㅝ": ("ㅜ", "ㅓ"),
        "ㅞ": ("ㅜ", "ㅔ"), "ㅟ": ("ㅜ", "ㅣ"), "ㅢ": ("ㅡ", "ㅣ"),
    ]

    private func lowerBound(_ all: [Entry], _ key: String) -> Int {
        var lo = 0, hi = all.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if all[mid].key < key { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func loadedEntries() -> [Entry]? {
        lock.lock(); defer { lock.unlock() }
        if loaded == nil, bundle == nil, source != nil {
            // Test lists load on first use.
            lock.unlock(); _ = entries(); lock.lock()
        }
        return loaded
    }

    private func entries() -> [Entry] {
        lock.lock()
        if let loaded { lock.unlock(); return loaded }
        lock.unlock()
        let text = source ?? bundle?.url(forResource: "EnglishGlideLexicon", withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        let centibel = Float(log(10.0) / 100)
        var result: [Entry] = []
        result.reserveCapacity(40_000)
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let tab = line.firstIndex(of: "\t"), let value = Float(line[line.index(after: tab)...]) else { continue }
            let word = line[..<tab]
            guard word.allSatisfy({ ($0.isASCII && $0.isLetter) || $0 == "'" }) else { continue }
            let key = String(word.lowercased().filter(\.isLetter))
            // One letter is always a lone jamo; no word is offered for it.
            guard key.count >= 2 else { continue }
            result.append(Entry(key: key, text: String(word), logFrequency: -value * centibel))
        }
        result.sort { $0.key != $1.key ? $0.key < $1.key : $0.logFrequency > $1.logFrequency }
        lock.lock(); defer { lock.unlock() }
        loaded = result
        loading = false
        return result
    }
}
