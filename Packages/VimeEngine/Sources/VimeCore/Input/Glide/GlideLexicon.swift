import Foundation

/// The English words glide typing can produce, grouped by their first and
/// last letter. Built from `EnglishGlideLexicon.txt` (see
/// `Scripts/build_glide_lexicon.py`): one word per line, a tab, and its
/// frequency in centibels below one per word, most frequent first.
public nonisolated final class GlideLexicon: @unchecked Sendable {
    struct Word: Sendable {
        /// The spelling to insert, with the word list's case and apostrophes.
        let text: String
        /// Indices 0–25 of the letters a glide passes over, in order.
        let letters: [UInt8]
        /// Natural log of the word's frequency per word.
        let logFrequency: Float
    }

    /// The keyboard extension's list; under tests, the test bundle's, as
    /// their host app does not carry it.
    public static let shared = GlideLexicon(bundle: ([Bundle.main] + Bundle.allBundles).first {
        $0.url(forResource: "EnglishGlideLexicon", withExtension: "txt") != nil
    } ?? .main)

    private let lock = NSLock()
    private let bundle: Bundle?
    private var source: String?
    private var loaded: [[Word]]?

    init(bundle: Bundle) {
        self.bundle = bundle
    }

    /// A list given directly, for tests: the same format as the resource.
    init(text: String) {
        self.bundle = nil
        self.source = text
    }

    public var isLoaded: Bool {
        lock.lock(); defer { lock.unlock() }
        return loaded != nil
    }

    /// Words whose first letter is `first` and last letter is `last` (0–25).
    func words(first: Int, last: Int) -> [Word] {
        buckets()[first * 26 + last]
    }

    public var count: Int { buckets().reduce(0) { $0 + $1.count } }

    /// Frees the words; the next glide loads them again.
    public func release() {
        lock.lock(); defer { lock.unlock() }
        if bundle != nil { loaded = nil }
    }

    private func buckets() -> [[Word]] {
        lock.lock(); defer { lock.unlock() }
        if let loaded { return loaded }
        var result = Array(repeating: [Word](), count: 26 * 26)
        let text = source ?? bundle?.url(forResource: "EnglishGlideLexicon", withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        let centibel = Float(log(10.0) / 100)
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let tab = line.firstIndex(of: "\t"), let value = Float(line[line.index(after: tab)...]) else { continue }
            let word = line[..<tab]
            let letters = Self.letters(of: word)
            guard letters.count >= 2 else { continue }
            let entry = Word(text: String(word), letters: letters, logFrequency: -value * centibel)
            result[Int(letters[0]) * 26 + Int(letters[letters.count - 1])].append(entry)
        }
        loaded = result
        return result
    }

    static func letters(of word: some StringProtocol) -> [UInt8] {
        word.utf8.compactMap { byte -> UInt8? in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"): byte - UInt8(ascii: "a")
            case UInt8(ascii: "A")...UInt8(ascii: "Z"): byte - UInt8(ascii: "A")
            default: nil
            }
        }
    }
}
