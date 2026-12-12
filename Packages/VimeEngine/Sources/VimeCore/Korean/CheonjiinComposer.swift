import Foundation

/// The 천지인 (Cheonjiin) ten-key pad: vowels built from three strokes, ㅣ
/// (person), ㆍ (heaven) and ㅡ (earth), and consonants that cycle on one key
/// (ㄱ → ㅋ → ㄲ). The strokes of the word being typed are kept, and the
/// syllables are worked out again from all of them with `HangulComposer`, so
/// a stroke can still change the vowel before it (ㅏ + ㆍ = ㅑ) and backspace
/// takes back one stroke.
public nonisolated struct CheonjiinComposer: Equatable, Sendable {
    enum Stroke: Equatable, Sendable {
        /// A consonant key, by its index in `consonantKeys`, tapped `taps` times in a row.
        case consonant(key: Int, taps: Int)
        case vowel(Character)
    }

    static let person: Character = "ㅣ"
    static let heaven: Character = "ㆍ"
    static let earth: Character = "ㅡ"
    public static let vowelStrokes: [Character] = [person, heaven, earth]

    /// Each consonant key and what repeated taps cycle through.
    public static let consonantKeys: [[Character]] = [
        ["ㄱ", "ㅋ", "ㄲ"], ["ㄴ", "ㄹ"], ["ㄷ", "ㅌ", "ㄸ"],
        ["ㅂ", "ㅍ", "ㅃ"], ["ㅅ", "ㅎ", "ㅆ"], ["ㅈ", "ㅊ", "ㅉ"], ["ㅇ", "ㅁ"]
    ]

    /// How long a consonant key keeps cycling: a later tap starts a new
    /// consonant, as the next-character key does at once.
    static let cycleInterval: TimeInterval = 1.0

    /// What repeated taps on the punctuation key cycle through.
    static let punctuationCycle = [".", ",", "?", "!"]

    /// Vowels by their strokes.
    static let vowels: [String: Character] = [
        "ㅣ": "ㅣ", "ㅣㆍ": "ㅏ", "ㅣㆍㆍ": "ㅑ", "ㅣㆍㅣ": "ㅐ", "ㅣㆍㆍㅣ": "ㅒ",
        "ㆍㅣ": "ㅓ", "ㆍㆍㅣ": "ㅕ", "ㆍㅣㅣ": "ㅔ", "ㆍㆍㅣㅣ": "ㅖ",
        "ㆍㅡ": "ㅗ", "ㆍㆍㅡ": "ㅛ", "ㆍㅡㅣ": "ㅚ", "ㆍㅡㅣㆍ": "ㅘ", "ㆍㅡㅣㆍㅣ": "ㅙ",
        "ㅡ": "ㅡ", "ㅡㆍ": "ㅜ", "ㅡㆍㆍ": "ㅠ", "ㅡㅣ": "ㅢ", "ㅡㆍㅣ": "ㅟ",
        "ㅡㆍㆍㅣ": "ㅝ", "ㅡㆍㆍㅣㅣ": "ㅞ"
    ]
    private static let longestVowel = vowels.keys.map(\.count).max() ?? 1

    private(set) var strokes: [Stroke] = []
    private var lastConsonantAt: TimeInterval?

    var isEmpty: Bool { strokes.isEmpty }

    /// The syllables the strokes spell.
    var composer: HangulComposer { spelled.composer }
    /// Heaven strokes still waiting for a vowel: shown after the syllables.
    var pendingStrokes: String { spelled.pending }
    var text: String { composer.text + pendingStrokes }

    static func consonantKey(for jamo: Character) -> Int? {
        consonantKeys.firstIndex { $0.first == jamo }
    }

    /// One tap: a vowel stroke, or a consonant key named by its first consonant.
    /// Returns false for anything else.
    @discardableResult
    mutating func input(_ key: Character, at time: TimeInterval) -> Bool {
        if Self.vowelStrokes.contains(key) {
            strokes.append(.vowel(key))
            lastConsonantAt = nil
            return true
        }
        guard let index = Self.consonantKey(for: key) else { return false }
        if case .consonant(index, let taps)? = strokes.last, let last = lastConsonantAt,
           time - last < Self.cycleInterval {
            strokes[strokes.count - 1] = .consonant(key: index, taps: taps + 1)
        } else {
            strokes.append(.consonant(key: index, taps: 1))
        }
        lastConsonantAt = time
        return true
    }

    /// Ends a consonant's cycle so the same key starts a new one. Returns
    /// whether there was a cycle to end.
    @discardableResult
    mutating func endCycle() -> Bool {
        guard lastConsonantAt != nil else { return false }
        lastConsonantAt = nil
        return true
    }

    @discardableResult
    mutating func backspace() -> Bool {
        guard !strokes.isEmpty else { return false }
        strokes.removeLast()
        lastConsonantAt = nil
        return true
    }

    mutating func clear() {
        strokes.removeAll()
        lastConsonantAt = nil
    }

    private var spelled: (composer: HangulComposer, pending: String) {
        var composer = HangulComposer()
        var run: [Character] = []
        var pending = ""
        func flushRun(atEnd: Bool) {
            var start = 0
            while start < run.count {
                // A third ㆍ starts over, as on the system pad: three or more
                // in a row count as their last one or two, so ㆍㆍㆍ then ㅣ
                // is ㅓ, the way ㆍ alone shows them.
                var heavens = 0
                while start + heavens < run.count, run[start + heavens] == Self.heaven { heavens += 1 }
                if heavens >= 3 { start += heavens - (heavens % 2 == 1 ? 1 : 2) }
                let longest = min(Self.longestVowel, run.count - start)
                if let length = (1...longest).reversed().first(where: { Self.vowels[String(run[start..<start + $0])] != nil }) {
                    composer.input(Self.vowels[String(run[start..<start + length])]!)
                    start += length
                } else if atEnd, run[start...].allSatisfy({ $0 == Self.heaven }) {
                    // ㆍ and ㆍㆍ wait for the stroke that makes them a vowel.
                    pending = run.count - start == 1 ? String(Self.heaven) : "ᆢ"
                    start = run.count
                } else {
                    start += 1
                }
            }
            run.removeAll()
        }
        for stroke in strokes {
            switch stroke {
            case .vowel(let character):
                run.append(character)
            case .consonant(let key, let taps):
                flushRun(atEnd: false)
                let cycle = Self.consonantKeys[key]
                composer.input(cycle[(taps - 1) % cycle.count])
            }
        }
        flushRun(atEnd: true)
        return (composer, pending)
    }
}
