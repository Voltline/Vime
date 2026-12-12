import Foundation

/// The user's arrangement of the phone's full keyboard: the symbol each letter
/// key types on a swipe up, and the keys of the bottom row between 123 and
/// return. Stored as versioned JSON; anything missing or invalid falls back to
/// the default, so later versions can add whole custom keys alongside.
public struct KeyboardKeyLayout: Codable, Equatable {
    static let currentVersion = 1
    static let letters = Array("qwertyuiopasdfghjklzxcvbnm").map(String.init)
    public static let defaultSwipeSymbols: [String: String] = Dictionary(uniqueKeysWithValues: zip(letters,
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "-", "/", ":", ";", "(", ")", "~", "“", "”", "@", "·", "#", "`", "?", "!", "…"]))
    static let maximumSymbolLength = 4
    public static let maximumSymbolKeys = 2

    /// A key of the bottom row. 123 always leads and return always ends it,
    /// so neither is listed; space and the language key cannot be removed.
    public enum BottomKey: Hashable, Codable {
        case emoji, punctuation, space, language
        /// Types its text, like a key of the symbol page.
        case symbol(String)

        public var isRequired: Bool { self == .space || self == .language }

        public init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer().decode(String.self)
            switch value {
            case "emoji": self = .emoji
            case "punctuation": self = .punctuation
            case "space": self = .space
            case "language": self = .language
            default:
                guard value.hasPrefix("symbol:") else {
                    throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: value))
                }
                self = .symbol(String(value.dropFirst("symbol:".count)))
            }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .emoji: try container.encode("emoji")
            case .punctuation: try container.encode("punctuation")
            case .space: try container.encode("space")
            case .language: try container.encode("language")
            case .symbol(let text): try container.encode("symbol:" + text)
            }
        }
    }
    public static let defaultBottomRow: [BottomKey] = [.emoji, .punctuation, .space, .language]

    var version = currentVersion
    /// Only the letters changed from the default; "" means no swipe symbol.
    public var swipeSymbols: [String: String] = [:]
    public var bottomRow: [BottomKey] = defaultBottomRow

    public var isDefault: Bool { normalized == KeyboardKeyLayout() }

    public func swipeSymbol(for letter: String) -> String? {
        let value = swipeSymbols[letter] ?? Self.defaultSwipeSymbols[letter]
        return value?.isEmpty == false ? value : nil
    }

    /// Every value the keyboard can use as it is: known letters, short
    /// printable symbols, overrides that differ from the default, a bottom row
    /// that keeps space and the language key once each, and at most two symbol keys.
    public var normalized: KeyboardKeyLayout {
        var result = KeyboardKeyLayout()
        for (letter, value) in swipeSymbols where Self.defaultSwipeSymbols[letter] != nil {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.isEmpty || Self.isValidSymbol(text), text != Self.defaultSwipeSymbols[letter] else { continue }
            result.swipeSymbols[letter] = text
        }
        var seen = Set<BottomKey>()
        var row: [BottomKey] = []
        var symbols = 0
        for key in bottomRow {
            guard !seen.contains(key) else { continue }
            if case .symbol(let text) = key {
                guard Self.isValidSymbol(text), symbols < Self.maximumSymbolKeys else { continue }
                symbols += 1
            }
            seen.insert(key); row.append(key)
        }
        for key in Self.defaultBottomRow where key.isRequired && !seen.contains(key) { row.append(key) }
        result.bottomRow = row
        return result
    }

    public static func isValidSymbol(_ text: String) -> Bool {
        !text.isEmpty && text.count <= maximumSymbolLength && text == text.trimmingCharacters(in: .whitespacesAndNewlines)
            && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// A layout written by a newer version keeps what this version understands.
    static func decode(_ data: Data?) -> KeyboardKeyLayout {
        guard let data, let layout = try? JSONDecoder().decode(Lenient.self, from: data) else { return KeyboardKeyLayout() }
        var result = KeyboardKeyLayout()
        result.swipeSymbols = layout.swipeSymbols ?? [:]
        result.bottomRow = layout.bottomRow?.compactMap(\.key) ?? defaultBottomRow
        return result.normalized
    }

    func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(normalized)
    }

    private struct Lenient: Decodable {
        struct Key: Decodable {
            let key: BottomKey?
            init(from decoder: Decoder) throws { key = try? BottomKey(from: decoder) }
        }
        let swipeSymbols: [String: String]?
        let bottomRow: [Key]?
    }

    public init() {}
}
