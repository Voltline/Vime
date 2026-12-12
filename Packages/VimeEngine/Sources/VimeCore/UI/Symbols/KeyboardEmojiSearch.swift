import Foundation
import KanaKanjiConverterModule

/// Emoji search for the toolbar: Japanese readings through azooKey's emoji
/// dictionary, then English Unicode names for typed letters.
public enum KeyboardEmojiSearch {
    static let limit = 40
    private static let replacer = AzooKeyResources.emojiReplacer()
    private static let names = KeyboardSymbolCatalog.emoji.groups.flatMap(\.items).map {
        (text: $0.text, words: $0.name.lowercased().split { !$0.isLetter })
    }

    /// Toned forms are left out; each emoji comes in the tone last chosen
    /// for it in the panel (`tones`).
    public static func results(reading: String, typed: String, tones: [String: String] = [:]) -> [String] {
        var seen = Set<String>(), values: [String] = []
        func add(_ found: String) {
            guard !KeyboardEmojiTones.hasTone(found) else { return }
            let text = tones[found] ?? found
            if values.count < limit, KeyboardEmojiAvailability.supports(text), seen.insert(text).inserted { values.append(text) }
        }
        if !reading.isEmpty {
            for result in replacer.getSearchResult(query: reading, target: [.emoji], ignoreNonBaseEmoji: true) { add(catalogForm(result.text)) }
        }
        let word = typed.lowercased()
        if word.count >= 2, word.allSatisfy({ $0.isASCII && $0.isLetter }) {
            for item in names where values.count < limit && item.words.contains(where: { $0.hasPrefix(word) }) { add(item.text) }
        }
        return values
    }

    /// Emoji named by an English word itself ("cat" → 🐱 🐈), for the
    /// English suggestions: whole names only, so "face" does not bring every
    /// face. Toned forms are left out, as in search.
    public static func english(_ word: String, tones: [String: String] = [:], limit: Int = 2) -> [String] {
        let word = word.lowercased()
        guard word.count >= 2, word.allSatisfy({ $0.isASCII && $0.isLetter }) else { return [] }
        var values: [String] = []
        for emoji in namedBy[word] ?? [] where values.count < limit {
            let text = tones[emoji] ?? emoji
            if KeyboardEmojiAvailability.supports(text), !values.contains(text) { values.append(text) }
        }
        return values
    }

    /// Reads the emoji names ahead of the first English word; any thread.
    public static func warm() { _ = namedBy.count }

    /// Untoned emoji by the one word that names them ("cat" and "cat face"
    /// both under cat), in catalog order. English suggestions ask on every
    /// refresh, so the names are not scanned each time.
    private static let namedBy: [String: [String]] = {
        var index: [String: [String]] = [:]
        for item in names where !KeyboardEmojiTones.hasTone(item.text) {
            guard item.words.count == 1 || (item.words.count == 2 && item.words[1] == "face") else { continue }
            index[String(item.words[0]), default: []].append(item.text)
        }
        return index
    }()

    /// The dictionary appends U+FE0F even to emoji-presentation characters;
    /// use the catalog's spelling so recents and the panel agree.
    private static func catalogForm(_ text: String) -> String {
        guard KeyboardSymbolCatalog.emojiNames[text] == nil, text.unicodeScalars.last == "\u{FE0F}" else { return text }
        var scalars = text.unicodeScalars
        scalars.removeLast()
        let trimmed = String(scalars)
        return KeyboardSymbolCatalog.emojiNames[trimmed] == nil ? text : trimmed
    }
}
