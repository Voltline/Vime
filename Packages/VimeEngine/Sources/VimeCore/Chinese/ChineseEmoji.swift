import Foundation

/// Emoji for a Chinese word, from Unicode CLDR's Chinese emoji keywords:
/// 开心 offers 😄, 赞 offers 👍. Read from ChineseEmojiHans.tsv and
/// ChineseEmojiHant.tsv (Scripts/generate_chinese_emoji.py), best first.
/// ChineseEmojiPinyin.tsv keys the same emoji by toneless pinyin (yan → 🧂).
nonisolated struct ChineseEmoji: Sendable {
    private let table: [String: [String]]

    /// Lines of a word, a tab, and space-separated emoji; # starts a comment.
    init(text: String) {
        var table: [String: [String]] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t", maxSplits: 1)
            guard fields.count == 2 else { continue }
            let emoji = fields[1].split(separator: " ").map(String.init)
            if !emoji.isEmpty { table[String(fields[0])] = emoji }
        }
        self.table = table
    }

    func emoji(for word: String) -> [String] { table[word] ?? [] }
    var count: Int { table.count }

    static let simplified = load("ChineseEmojiHans")
    static let traditional = load("ChineseEmojiHant")
    static let pinyin = load("ChineseEmojiPinyin")

    private static func load(_ name: String) -> ChineseEmoji {
        ChineseEmoji(text: Bundle.keyboardResources.url(forResource: name, withExtension: "tsv")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")
    }
}
