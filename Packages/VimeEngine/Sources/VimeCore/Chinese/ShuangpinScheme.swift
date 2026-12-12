/// 双拼: each syllable typed as two keys, its initial (zh, ch, sh on the
/// scheme's keys) and the key of its final in the scheme. A syllable without
/// an initial follows the scheme: 小鹤 and 自然码 type its first letter, then
/// its last letter (ai, ou) or its final's key (ang -> ah), and a single vowel
/// doubled (a -> aa); the others type o, then the final's key or the lone
/// vowel (ang -> oh, a -> oa); 拼音加加 also doubles a and e (an -> af).
/// 微软 and 搜狗 type ing on the semicolon key.
/// One key reads as the initial alone. Scripts/generate_pinyin_algebra.py
/// builds the Rime schemas (vime_shuangpin_<scheme>) from the same tables.
public nonisolated enum ShuangpinScheme: String, CaseIterable, Sendable {
    /// 小鹤双拼
    case flypy
    /// 自然码
    case ziranma
    /// 微软双拼
    case mspy
    /// 搜狗双拼
    case sogou
    /// 智能 ABC
    case abc
    /// 拼音加加
    case pyjj

    var schema: String { "vime_shuangpin_" + rawValue }

    /// The key of each final.
    var finals: [String: Character] {
        switch self {
        case .flypy: Self.flypyFinals
        case .ziranma: Self.ziranmaFinals
        case .mspy, .sogou: Self.mspyFinals
        case .abc: Self.abcFinals
        case .pyjj: Self.pyjjFinals
        }
    }

    private static let flypyFinals: [String: Character] = [
        "iu": "q", "ei": "w", "uan": "r", "van": "r", "ue": "t", "ve": "t", "un": "y", "vn": "y",
        "uo": "o", "ie": "p", "ong": "s", "iong": "s", "ai": "d", "en": "f", "eng": "g", "ang": "h",
        "an": "j", "ing": "k", "uai": "k", "iang": "l", "uang": "l", "ou": "z", "ia": "x", "ua": "x",
        "ao": "c", "ui": "v", "v": "v", "in": "b", "iao": "n", "ian": "m",
    ]

    private static let ziranmaFinals: [String: Character] = [
        "iu": "q", "ia": "w", "ua": "w", "uan": "r", "van": "r", "ue": "t", "ve": "t", "ing": "y",
        "uai": "y", "uo": "o", "un": "p", "vn": "p", "ong": "s", "iong": "s", "iang": "d", "uang": "d",
        "en": "f", "eng": "g", "ang": "h", "an": "j", "ao": "k", "ai": "l", "ei": "z", "ie": "x",
        "iao": "c", "ui": "v", "v": "v", "ou": "b", "in": "n", "ian": "m",
    ]

    private static let mspyFinals: [String: Character] = [
        "iu": "q", "ia": "w", "ua": "w", "er": "r", "uan": "r", "van": "r", "ue": "t", "ve": "t",
        "v": "y", "uai": "y", "uo": "o", "un": "p", "vn": "p", "ong": "s", "iong": "s", "iang": "d",
        "uang": "d", "en": "f", "eng": "g", "ang": "h", "ian": "m", "an": "j", "iao": "c", "ao": "k",
        "ai": "l", "ei": "z", "ie": "x", "ui": "v", "ou": "b", "in": "n", "ing": ";",
    ]

    private static let abcFinals: [String: Character] = [
        "ei": "q", "ian": "w", "er": "r", "iu": "r", "iang": "t", "uang": "t", "ing": "y", "uo": "o",
        "uan": "p", "van": "p", "ong": "s", "iong": "s", "ia": "d", "ua": "d", "en": "f", "eng": "g",
        "ang": "h", "an": "j", "iao": "z", "ao": "k", "in": "c", "uai": "c", "ai": "l", "ie": "x",
        "ou": "b", "un": "n", "vn": "n", "ue": "m", "ve": "m", "ui": "m", "v": "v",
    ]

    private static let pyjjFinals: [String: Character] = [
        "iu": "n", "ia": "b", "ua": "b", "er": "q", "ing": "q", "uan": "c", "van": "c", "ue": "x",
        "ve": "x", "uai": "x", "uo": "o", "un": "z", "vn": "z", "ong": "y", "iong": "y", "iang": "h",
        "uang": "h", "en": "r", "eng": "t", "ang": "g", "ian": "j", "an": "f", "iao": "k", "ao": "d",
        "ai": "s", "ei": "w", "ie": "m", "ui": "v", "ou": "p", "in": "l", "v": "v",
    ]

    /// The keys of zh, ch and sh.
    var initialKeys: [String: Character] {
        switch self {
        case .abc: ["zh": "a", "ch": "e", "sh": "v"]
        case .pyjj: ["zh": "v", "ch": "u", "sh": "i"]
        case .flypy, .ziranma, .mspy, .sogou: ["zh": "v", "ch": "i", "sh": "u"]
        }
    }

    /// Whether a syllable without an initial starts with o (微软, 搜狗,
    /// 智能 ABC, 拼音加加) rather than its own vowel.
    var zeroInitialO: Bool {
        switch self {
        case .flypy, .ziranma: false
        case .mspy, .sogou, .abc, .pyjj: true
        }
    }

    /// Other finals' keys the scheme takes too: 微软 types üe on v as well as t.
    private var alternateFinals: [String: Character] {
        self == .mspy ? ["ve": "v"] : [:]
    }

    /// Whether a final is on the semicolon key (ing in 微软 and 搜狗).
    public var usesSemicolon: Bool { finals.values.contains(";") }

    /// The two keys that type `syllable`, or nil for one the scheme lacks.
    func code(for syllable: String) -> String? { code(for: syllable, finals: finals) }

    private func code(for syllable: String, finals: [String: Character]) -> String? {
        guard let first = syllable.first else { return nil }
        let initial = ["zh", "ch", "sh"].first { syllable.hasPrefix($0) } ?? ("aoe".contains(first) ? nil : String(first))
        guard let initial else {
            if zeroInitialO {
                if syllable.count == 1 { return "o" + syllable }
                return finals[syllable].map { "o" + String($0) }
            }
            switch syllable.count {
            case 1: return syllable + syllable
            case 2: return syllable
            default:
                let final = String(syllable.dropFirst())
                guard let key = finals[final] ?? finals[syllable] else { return nil }
                return String(first) + String(key)
            }
        }
        let final = String(syllable.dropFirst(initial.count))
        let initialKey = initialKeys[initial] ?? Character(initial)
        // A lone vowel is its own key, except ü where the scheme moves it (微软 lv -> ly).
        if final.count == 1 { return String(initialKey) + String(finals[final] ?? Character(final)) }
        guard let key = finals[final] else { return nil }
        return String(initialKey) + String(key)
    }

    /// The syllable two keys type; luo for the code lo and luo share.
    func syllable(for code: String) -> String? { syllables[code] }

    private var syllables: [String: String] {
        switch self {
        case .flypy: Self.flypySyllables
        case .ziranma: Self.ziranmaSyllables
        case .mspy: Self.mspySyllables
        case .sogou: Self.sogouSyllables
        case .abc: Self.abcSyllables
        case .pyjj: Self.pyjjSyllables
        }
    }

    private static let flypySyllables = table(.flypy)
    private static let ziranmaSyllables = table(.ziranma)
    private static let mspySyllables = table(.mspy)
    private static let sogouSyllables = table(.sogou)
    private static let abcSyllables = table(.abc)
    private static let pyjjSyllables = table(.pyjj)

    private static func table(_ scheme: ShuangpinScheme) -> [String: String] {
        var table: [String: String] = [:]
        for syllable in PinyinSpellingCorrection.syllables.sorted()
        where syllable.contains(where: { "aeiouv".contains($0) }) {
            guard let code = scheme.code(for: syllable), table[code] == nil || syllable == "luo" else { continue }
            table[code] = syllable
        }
        // 拼音加加 also types a and e syllables with the vowel doubled (an -> af, e -> ee).
        if scheme == .pyjj {
            for syllable in PinyinSpellingCorrection.syllables.sorted() where syllable.first == "a" || syllable.first == "e" {
                let code = syllable.count == 1 ? syllable + syllable : scheme.finals[syllable].map { String(syllable.first!) + String($0) }
                guard let code, table[code] == nil else { continue }
                table[code] = syllable
            }
        }
        // ju, qu, xu and yu are ü under the hood: they also go on the ü key
        // (小鹤 jv, 微软 jy), as in Rime's double_pinyin schemas.
        if let key = scheme.finals["v"] {
            for initial in "jqxy" where table["\(initial)\(key)"] == nil {
                table["\(initial)\(key)"] = "\(initial)u"
            }
        }
        if !scheme.alternateFinals.isEmpty {
            let alternates = scheme.finals.merging(scheme.alternateFinals) { $1 }
            for syllable in PinyinSpellingCorrection.syllables.sorted() where scheme.alternateFinals.keys.contains(where: syllable.hasSuffix) {
                guard let code = scheme.code(for: syllable, finals: alternates), table[code] == nil else { continue }
                table[code] = syllable
            }
        }
        return table
    }

    /// The pinyin a key or two of Rime's preedit stand for: a syllable for
    /// two keys, the initial for one, and keys it cannot read as typed.
    func reading(of keys: String) -> String {
        switch keys.count {
        case 2: return syllable(for: keys) ?? keys
        case 1: return initialKeys.first { String($0.value) == keys }?.key ?? keys
        default: return keys
        }
    }

    /// Rime's preedit (keys, a space after each syllable) read as pinyin.
    func readings(ofPreedit preedit: String) -> [String] {
        preedit.split(whereSeparator: { $0 == " " || $0 == "'" }).map { reading(of: String($0)) }
    }

    /// The pinyin letters of typed keys, two a syllable and a last lone key
    /// as its initial; nil when a pair is no syllable.
    func pinyin(ofKeys keys: String) -> String? {
        var result = ""
        for piece in keys.split(separator: "'") {
            var rest = Substring(piece)
            while !rest.isEmpty {
                let pair = String(rest.prefix(2))
                if pair.count == 1 { result += reading(of: pair); break }
                guard let syllable = syllable(for: pair) else { return nil }
                result += syllable
                rest = rest.dropFirst(2)
            }
        }
        return result
    }

    /// `pinyin(ofKeys:)` with a break after every syllable (ni'hao'sh), so
    /// a search reads each two keys as one syllable, never across them.
    func separatedPinyin(ofKeys keys: String) -> String? {
        var pieces: [String] = []
        for piece in keys.split(separator: "'") {
            guard let syllables = syllables(ofKeys: String(piece)) else { return nil }
            pieces += syllables
        }
        return pieces.isEmpty ? nil : pieces.joined(separator: "'")
    }

    /// The syllables of typed keys, two keys each and a last lone key as
    /// its initial; nil when a pair is no syllable. No apostrophes.
    func syllables(ofKeys keys: String) -> [String]? {
        var result: [String] = []
        var rest = Substring(keys)
        while !rest.isEmpty {
            let pair = String(rest.prefix(2))
            if pair.count == 1 { result.append(reading(of: pair)); break }
            guard let syllable = syllable(for: pair) else { return nil }
            result.append(syllable)
            rest = rest.dropFirst(2)
        }
        return result
    }

    /// The full pinyin letters of complete two-key syllables only; nil when any
    /// piece has a trailing half-syllable (odd key count) or an invalid pair.
    func completePinyin(ofKeys keys: String) -> String? {
        var result = ""
        for piece in keys.split(separator: "'") {
            guard !piece.isEmpty, piece.count.isMultiple(of: 2) else { return nil }
            var rest = Substring(piece)
            while !rest.isEmpty {
                let pair = String(rest.prefix(2))
                guard let syllable = syllable(for: pair) else { return nil }
                result += syllable
                rest = rest.dropFirst(2)
            }
        }
        return result.isEmpty ? nil : result
    }

    /// What each letter key shows under its letter: the initial it types,
    /// then its finals.
    public var keyHints: [Character: String] {
        var hints: [Character: [String]] = [:]
        for (initial, key) in initialKeys { hints[key, default: []].append(initial) }
        // ü's own finals share their keys with u's, so they need no label.
        for (final, key) in finals.sorted(by: { ($0.key.count, $0.key) < ($1.key.count, $1.key) }) where !final.hasPrefix("v") {
            hints[key, default: []].append(final)
        }
        return hints.mapValues { $0.joined(separator: " ") }
    }
}
