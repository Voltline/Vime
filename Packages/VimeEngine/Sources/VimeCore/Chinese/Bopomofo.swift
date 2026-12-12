import Foundation

/// 注音 on the standard 大千 keyboard. Each 注音 key types the 大千 key code
/// of its symbol into vime_bopomofo, which spells every pinyin syllable of
/// vime_pinyin by those codes (Scripts/generate_pinyin_algebra.py, from the
/// same rules as below). Vime's words carry no tones, so a tone key only
/// ends its syllable; the first tone has no key, as on the system keyboard.
public nonisolated struct Bopomofo: ChineseKeyedLayout, Equatable {
    static let shared = Bopomofo()
    var schema: String { "vime_bopomofo" }

    static let symbols = Array("ㄅㄆㄇㄈㄉㄊㄋㄌㄍㄎㄏㄐㄑㄒㄓㄔㄕㄖㄗㄘㄙㄧㄨㄩㄚㄛㄜㄝㄞㄟㄠㄡㄢㄣㄤㄥㄦ")
    /// The 大千 key of each symbol.
    static let codes = Array("1qaz2wsxedcrfv5tgbyhnujm8ik,9ol.0p;/-")
    /// ˊ ˇ ˋ ˙, on 6 3 4 7.
    static let tones = Array("ˊˇˋ˙")
    static let toneCodes = Array("6347")
    /// The keyboard's four rows, as the 大千 keys sit.
    public static let rows: [[Character]] = [
        Array("ㄅㄉˇˋㄓˊ˙ㄚㄞㄢㄦ"),
        Array("ㄆㄊㄍㄐㄔㄗㄧㄛㄟㄣ"),
        Array("ㄇㄋㄎㄑㄕㄘㄨㄜㄠㄤ"),
        Array("ㄈㄌㄏㄒㄖㄙㄩㄝㄡㄥ"),
    ]

    private static let codeOfCharacter: [Character: Character] = {
        var table = Dictionary(uniqueKeysWithValues: zip(symbols, codes))
        for (tone, code) in zip(tones, toneCodes) { table[tone] = code }
        return table
    }()
    private static let characterOfCode: [Character: Character] = {
        var table = Dictionary(uniqueKeysWithValues: zip(codes, symbols))
        for (tone, code) in zip(tones, toneCodes) { table[code] = tone }
        return table
    }()

    func rimeKeys(for text: String) -> String? {
        var keys = ""
        for character in text {
            guard let code = Self.codeOfCharacter[character] else { return nil }
            keys.append(code)
        }
        return keys.isEmpty ? nil : keys
    }

    /// Key codes shown as the symbols and tones they type.
    static func display(_ codes: some StringProtocol) -> String {
        String(codes.map { characterOfCode[$0] ?? $0 })
    }

    func readings(ofPreedit preedit: String) -> [String] {
        // A tone key ends its syllable; it stays with the syllable it ends.
        var pieces: [String] = []
        var current = ""
        for character in preedit {
            if character == " " || character == "'" {
                if !current.isEmpty { pieces.append(current); current = "" }
                continue
            }
            current.append(Self.characterOfCode[character] ?? character)
            if Self.toneCodes.contains(character) { pieces.append(current); current = "" }
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    func pinyin(ofKeys keys: String) -> String? { pinyin(ofKeys: keys, endingInitial: false) }

    /// The pinyin of `keys`; with `endingInitial`, a last key that is an
    /// initial alone (ㄅ … ㄒ) reads as that initial after a break, as a
    /// pause in full pinyin ends on one (nihao'b). For sentence generation.
    func pinyin(ofKeys keys: String, endingInitial: Bool) -> String? {
        if let syllables = syllables(ofKeys: keys) { return syllables.joined() }
        guard endingInitial, let last = keys.last, let initial = Self.initialOfCode[last],
              let before = syllables(ofKeys: String(keys.dropLast())) else { return nil }
        return before.joined() + "'" + initial
    }

    /// The toneless syllables `keys` spell, in order; nil when some keys
    /// spell none.
    func syllables(ofKeys keys: String) -> [String]? { spelled(keys)?.map(\.syllable) }

    /// The keys each syllable of `keys` takes, a tone after it included.
    func syllableSpans(ofKeys keys: String) -> [Range<Int>]? { spelled(keys)?.map(\.keys) }

    /// Where reading `keys` as syllables first fails; nil when it does not.
    func firstUnspelledKey(ofKeys keys: String) -> Int? {
        var failed: Int?
        _ = spelled(keys, failedAt: &failed)
        return failed
    }

    private func spelled(_ keys: String) -> [(syllable: String, keys: Range<Int>)]? {
        var failed: Int?
        return spelled(keys, failedAt: &failed)
    }

    private func spelled(_ keys: String, failedAt failed: inout Int?) -> [(syllable: String, keys: Range<Int>)]? {
        var result: [(syllable: String, keys: Range<Int>)] = []
        let typed = Array(keys)
        var at = 0
        while at < typed.count {
            if typed[at] == "'" { at += 1; continue }
            if Self.toneCodes.contains(typed[at]) {
                // A tone ends the syllable before it; one with none before it is skipped.
                if let last = result.popLast() { result.append((last.syllable, last.keys.lowerBound..<at + 1)) }
                at += 1
                continue
            }
            var end = at
            while end < typed.count, end - at < 3, typed[end] != "'", !Self.toneCodes.contains(typed[end]) { end += 1 }
            // The longest code first; no syllable takes more than three symbols.
            guard let length = (1...(end - at)).reversed().first(where: { Self.syllableOfCode[String(typed[at..<at + $0])] != nil })
            else { failed = at; return nil }
            result.append((Self.syllableOfCode[String(typed[at..<at + length])]!, at..<at + length))
            at += length
        }
        return result.isEmpty ? nil : result
    }

    /// The keys beside `code` on the 注音 keyboard's grid: one apart in its
    /// row, and the same place in the rows above and below.
    static func neighbours(of code: Character) -> [Character] { neighbourTable[code] ?? [] }

    private static let neighbourTable: [Character: [Character]] = {
        let grid = rows.map { $0.map { codeOfCharacter[$0]! } }
        var table: [Character: [Character]] = [:]
        for (row, keys) in grid.enumerated() {
            for (column, key) in keys.enumerated() {
                var near: [Character] = []
                if column > 0 { near.append(keys[column - 1]) }
                if column + 1 < keys.count { near.append(keys[column + 1]) }
                for other in [row - 1, row + 1] where grid.indices.contains(other) && grid[other].indices.contains(column) {
                    near.append(grid[other][column])
                }
                table[key] = near
            }
        }
        return table
    }()

    /// The 大千 keys of the initials that are no syllable alone.
    private static let initialOfCode: [Character: String] = [
        "1": "b", "q": "p", "a": "m", "z": "f", "2": "d", "w": "t", "s": "n",
        "x": "l", "e": "g", "d": "k", "c": "h", "r": "j", "f": "q", "v": "x",
    ]

    // MARK: Pinyin to 注音

    /// rime-bopomofo's pinyin_to_zhuyin (zhuyin.yaml, LGPL-3.0) without
    /// tones, into one letter a symbol (`letters`), applied in order.
    private static let rules: [(String, String)] = [
        ("iu", "iou"), ("ui", "uei"), ("ong", "ung"), ("^yi?", "i"), ("^wu?", "u"),
        ("iu", "v"), ("^([jqx])u", "$1v"), ("([iuv])n", "$1en"),
        ("^zhi?", "Z"), ("^chi?", "C"), ("^shi?", "S"), ("^([zcsr])i", "$1"),
        ("ai", "A"), ("ei", "I"), ("ao", "O"), ("ou", "U"), ("ang", "K"), ("eng", "G"),
        ("an", "M"), ("en", "N"), ("er", "R"), ("eh", "E"), ("([iv])e", "$1E"),
    ]
    /// Compiled once: the table below runs every rule for some 400 syllables
    /// on the first 注音 key, and compiling per call took 5× as long.
    private static let compiledRules: [(NSRegularExpression, String)] = rules.map {
        // The patterns are constants above, so compiling cannot fail.
        (try! NSRegularExpression(pattern: $0.0), $0.1)
    }
    private static let letters = Array("bpmfdtnlgkhjqxZCSrzcsiuvaoeEAIOUMNKGR")

    /// The 注音 symbols of a toneless pinyin syllable, nil for one with no vowel.
    static func zhuyin(of syllable: String) -> String? {
        guard syllable.contains(where: { "aeiouv".contains($0) }) else { return nil }
        var spelled = syllable
        for (pattern, template) in compiledRules {
            spelled = pattern.stringByReplacingMatches(in: spelled, range: NSRange(spelled.startIndex..., in: spelled),
                                                       withTemplate: template)
        }
        var result = ""
        for letter in spelled {
            guard let index = letters.firstIndex(of: letter) else { return nil }
            result.append(symbols[index])
        }
        return result
    }

    /// The 大千 keys that type a toneless pinyin syllable.
    static func code(of syllable: String) -> String? {
        zhuyin(of: syllable).map { String($0.map { codes[symbols.firstIndex(of: $0)!] }) }
    }

    private static let syllableOfCode: [String: String] = {
        var table: [String: String] = [:]
        for syllable in PinyinSpellingCorrection.syllables.sorted() {
            if let code = code(of: syllable) { table[code] = syllable }
        }
        return table
    }()
}
