import Foundation

/// Accented letters a held English letter key offers, as the system English
/// keyboard does: names, loanwords (café, naïve, jalapeño) and European
/// words typed among English.
public nonisolated enum LatinAccents {
    private static let lowercase: [Character: [String]] = [
        "a": ["à", "á", "â", "ä", "æ", "ã", "å", "ā"],
        "c": ["ç", "ć", "č"],
        "e": ["è", "é", "ê", "ë", "ē", "ė", "ę"],
        "i": ["î", "ï", "í", "ī", "į", "ì"],
        "l": ["ł"],
        "n": ["ñ", "ń"],
        "o": ["ô", "ö", "ò", "ó", "œ", "ø", "ō", "õ"],
        "s": ["ß", "ś", "š"],
        "u": ["û", "ü", "ù", "ú", "ū"],
        "y": ["ÿ"],
        "z": ["ž", "ź", "ż"],
    ]

    /// The forms of `letter` with marks, upper case under Shift; none for a
    /// letter without any. ß has no single capital in common use: Shift
    /// leaves it out.
    public static func options(for letter: Character, uppercase: Bool) -> [String] {
        guard let forms = lowercase[Character(letter.lowercased())] else { return [] }
        guard uppercase else { return forms }
        return forms.filter { $0 != "ß" }.map { $0.uppercased() }
    }
}

/// Toned vowels a held key offers in Chinese pinyin layouts (a → ā á ǎ à),
/// for writing pinyin itself. v stands for ü, as in pinyin input.
public nonisolated enum PinyinTones {
    private static let table: [Character: [String]] = [
        "a": ["ā", "á", "ǎ", "à"], "e": ["ē", "é", "ě", "è"], "i": ["ī", "í", "ǐ", "ì"],
        "o": ["ō", "ó", "ǒ", "ò"], "u": ["ū", "ú", "ǔ", "ù"], "v": ["ü", "ǖ", "ǘ", "ǚ", "ǜ"],
    ]

    public static func options(for letter: Character, uppercase: Bool) -> [String] {
        guard let forms = table[Character(letter.lowercased())] else { return [] }
        return uppercase ? forms.map { $0.uppercased() } : forms
    }
}
