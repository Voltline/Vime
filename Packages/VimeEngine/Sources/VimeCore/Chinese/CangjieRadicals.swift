/// Cangjie 5 (倉頡五代) / Quick 5 (速成) radical mapping for QWERTY letter keys.
///
/// Maps the 26 ASCII letters `a`–`z` to their standard Hong Kong / Traditional
/// Cangjie radicals, converts raw ASCII key sequences into radical strings for
/// preedit and candidate annotations, and formats VoiceOver labels (`"日，A"`).
public nonisolated enum CangjieRadicals {
    /// Standard Cangjie 5 mapping from lowercase ASCII letter to radical glyph.
    public static let mapping: [Character: String] = [
        "a": "日", "b": "月", "c": "金", "d": "木", "e": "水", "f": "火", "g": "土",
        "h": "竹", "i": "戈", "j": "十", "k": "大", "l": "中", "m": "一", "n": "弓",
        "o": "人", "p": "心", "q": "手", "r": "口", "s": "尸", "t": "廿", "u": "山",
        "v": "女", "w": "田", "x": "難", "y": "卜", "z": "重",
    ]

    /// Returns the Cangjie radical for an ASCII letter (case-insensitive), or `nil`.
    public static func radical(for letter: Character) -> String? {
        guard let lower = normalizedLetter(letter) else { return nil }
        return mapping[lower]
    }

    /// Converts an ASCII code string (e.g. `"etcu"`, `"hda etcu"`) into its
    /// corresponding Cangjie radical string (`"水廿金山"`, `"竹木日 水廿金山"`).
    /// Non-ASCII-letter characters (spaces, delimiters, `~`, punctuation) are preserved.
    static func radicals(forCode code: String) -> String {
        var result = ""
        result.reserveCapacity(code.count)
        for character in code {
            if let radical = radical(for: character) {
                result += radical
            } else {
                result.append(character)
            }
        }
        return result
    }

    /// VoiceOver label combining the radical name and uppercase Latin letter,
    /// e.g. `"日，A"`, `"難，X"`.
    static func voiceOverLabel(for letter: Character) -> String? {
        guard let lower = normalizedLetter(letter), let radical = mapping[lower] else { return nil }
        return "\(radical)，\(String(lower).uppercased())"
    }

    private static func normalizedLetter(_ character: Character) -> Character? {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else { return nil }
        switch scalar.value {
        case 0x61...0x7A: // a-z
            return character
        case 0x41...0x5A: // A-Z
            return UnicodeScalar(scalar.value + 32).map(Character.init)
        default:
            return nil
        }
    }
}
