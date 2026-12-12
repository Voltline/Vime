import Foundation

/// Skin tones fold into their emoji: the grid keeps one key per emoji, and a
/// long press offers the toned forms, as the system keyboard does. The key
/// shows the tone last chosen for that emoji.
public nonisolated enum KeyboardEmojiTones {
    static let modifiers: ClosedRange<UInt32> = 0x1F3FB...0x1F3FF

    static func hasTone(_ text: String) -> Bool {
        text.unicodeScalars.contains { modifiers.contains($0.value) }
    }

    /// The emoji without its skin tones, also ignoring presentation
    /// selectors (☝️ and ☝🏻 are one emoji).
    static func base(of text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { !modifiers.contains($0.value) && $0.value != 0xFE0F }))
    }

    public struct Folded: Sendable {
        /// One item per emoji, in catalog order.
        public var items: [KeyboardSymbolCatalog.Item]
        /// The forms a key offers, its own first, by the key's text.
        public var variants: [String: [String]]
    }

    /// Folds toned forms into the emoji before them. A toned form whose
    /// plain emoji is missing stands for its group itself.
    public static func fold(_ items: [KeyboardSymbolCatalog.Item]) -> Folded {
        var result: [KeyboardSymbolCatalog.Item] = []
        var variants: [String: [String]] = [:]
        var keyByBase: [String: String] = [:]
        for item in items {
            let base = base(of: item.text)
            if let key = keyByBase[base] {
                variants[key, default: [key]].append(item.text)
            } else {
                keyByBase[base] = item.text
                result.append(item)
            }
        }
        return Folded(items: result, variants: variants)
    }

    /// What a key shows: the chosen tone when it is one of the key's forms.
    public static func shown(_ key: String, chosen: [String: String], variants: [String: [String]]) -> String {
        guard let choice = chosen[key], variants[key]?.contains(choice) == true else { return key }
        return choice
    }
}
