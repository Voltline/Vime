import Foundation

/// English source words of common katakana loanwords, both ways: the word
/// shown next to a katakana candidate (コンピューター → computer), and the
/// katakana offered for English typed in the Japanese keyboard (taxi →
/// タクシー). Words whose Japanese meaning moved away from the English one
/// (スマート, ナプキン) and pure wasei-eigo (サラリーマン) have neither;
/// shortened wasei (パソコン) shows and is typed by the full English.
///
/// The data is KatakanaEnglish.tsv, built by Scripts/build_katakana_english.py
/// from Scripts/katakana_english.tsv (JMdict and UniDic, reviewed).
nonisolated final class KatakanaEnglish: @unchecked Sendable {
    private let hints: [String: String]
    private let katakana: [String: [String]]

    init(text: String) {
        var hints: [String: String] = [:], katakana: [String: [String]] = [:]
        for line in text.split(separator: "\n") {
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard columns.count == 3 else { continue }
            switch columns[0] {
            case "H": hints[String(columns[1])] = String(columns[2])
            case "T": katakana[String(columns[1])] = columns[2].split(separator: "|").map(String.init)
            default: continue
            }
        }
        self.hints = hints
        self.katakana = katakana
    }

    /// The English word to show next to `text`, when it is one of the loanwords.
    func hint(for text: String) -> String? { hints[text] }

    /// Katakana spellings for typed English letters, most common first.
    /// Letters are matched lowercased; spaces, hyphens and apostrophes in
    /// the English word were dropped when the table was built.
    func katakana(forLetters letters: String) -> [String] {
        katakana[letters.lowercased()] ?? []
    }

    private static let loadLock = NSLock()
    nonisolated(unsafe) private static var loaded: KatakanaEnglish??
    /// The bundled table, read on first use. nil when the resource is missing.
    static var shared: KatakanaEnglish? {
        loadLock.lock(); defer { loadLock.unlock() }
        if let loaded { return loaded }
        let value = Bundle.keyboardResources.url(forResource: "KatakanaEnglish", withExtension: "tsv")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            .map(KatakanaEnglish.init(text:))
        loaded = .some(value)
        return value
    }
}
