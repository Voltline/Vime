import CRime
import Foundation

/// The readings of every single character in Vime's pinyin dictionary, read
/// from Rime's compiled table (`vime_pinyin.table.bin`), so generation spells
/// characters exactly as Rime's dictionary does.
///
/// A character can be typed as one of its syllables, as the first letter of
/// one, or as zh, ch or sh when the syllable begins with them.
nonisolated final class ChinesePinyinLexicon: @unchecked Sendable {
    /// Toneless syllables (lowercase a–z, ü written v) of each character.
    let readings: [Unicode.Scalar: Set<String>]
    /// What each character may be typed as, as ASCII bytes.
    private let spellings: [Unicode.Scalar: [[UInt8]]]
    /// The characters each spelling types.
    private let characters: [[UInt8]: [Unicode.Scalar]]
    /// Every distinct spelling, longest first.
    let inventory: [[UInt8]]
    /// The whole syllables among the spellings (not initials).
    let syllables: Set<[UInt8]>
    /// Each reading's log share of its character's weight in the dictionary
    /// (行: xíng far above háng), for characters with more than one reading,
    /// all weighed; a sole reading's share is log 1 = 0, as a missing one reads.
    private let shares: [Unicode.Scalar: [[UInt8]: Double]]

    /// `weights`: each reading's weight as the compiled table keeps it (a log).
    init(readings: [Unicode.Scalar: Set<String>], weights: [Unicode.Scalar: [String: Double]] = [:]) {
        self.readings = readings
        var shares: [Unicode.Scalar: [[UInt8]: Double]] = [:]
        for (character, syllables) in readings {
            // About 3,000 of the 25,000 characters: the rest would cost megabytes for zeros.
            guard syllables.count > 1, let known = weights[character], syllables.allSatisfy({ known[$0] != nil })
            else { continue }
            let top = syllables.compactMap { known[$0] }.max() ?? 0
            let total = top + log(syllables.reduce(0) { $0 + exp(known[$1]! - top) })
            shares[character] = Dictionary(uniqueKeysWithValues: syllables.map { (Array($0.utf8), known[$0]! - total) })
        }
        self.shares = shares
        var spellings: [Unicode.Scalar: [[UInt8]]] = [:]
        var characters: [[UInt8]: [Unicode.Scalar]] = [:]
        var whole = Set<[UInt8]>()
        for (character, syllables) in readings {
            var own = Set<[UInt8]>()
            for syllable in syllables {
                let bytes = Array(syllable.utf8)
                guard !bytes.isEmpty, bytes.allSatisfy({ (97...122).contains($0) }) else { continue }
                own.insert(bytes)
                whole.insert(bytes)
                own.insert([bytes[0]])
                if bytes.count > 2, [[122, 104], [99, 104], [115, 104]].contains(Array(bytes.prefix(2))) {
                    own.insert(Array(bytes.prefix(2)))
                }
            }
            let sorted = own.sorted { $0.count != $1.count ? $0.count > $1.count : $0.lexicographicallyPrecedes($1) }
            spellings[character] = sorted
            for spelling in sorted { characters[spelling, default: []].append(character) }
        }
        self.spellings = spellings
        self.characters = characters
        self.syllables = whole
        inventory = characters.keys.sorted { $0.count != $1.count ? $0.count > $1.count : $0.lexicographicallyPrecedes($1) }
    }

    /// Lines of "character<TAB>syllable", one per reading, optionally with
    /// "<TAB>weight" (a log, as the compiled table keeps it).
    convenience init?(lines: String) {
        var readings: [Unicode.Scalar: Set<String>] = [:]
        var weights: [Unicode.Scalar: [String: Double]] = [:]
        for line in lines.split(separator: "\n") {
            let parts = line.split(separator: "\t")
            guard (2...3).contains(parts.count), parts[0].unicodeScalars.count == 1,
                  let scalar = parts[0].unicodeScalars.first else { continue }
            let syllable = String(parts[1])
            readings[scalar, default: []].insert(syllable)
            // A reading listed twice keeps its heavier entry.
            if parts.count == 3, let weight = Double(parts[2]), weight.isFinite {
                weights[scalar, default: [:]][syllable] = max(weight, weights[scalar]?[syllable] ?? -.infinity)
            }
        }
        guard !readings.isEmpty else { return nil }
        self.init(readings: readings, weights: weights)
    }

    /// Reads a compiled Rime table; nil when it cannot be read.
    convenience init?(table: URL) {
        guard let raw = vime_rime_character_readings(table.path) else { return nil }
        defer { vime_rime_string_free(raw) }
        self.init(lines: String(cString: raw))
    }

    /// The bundled pinyin dictionary, read once.
    static let bundled: ChinesePinyinLexicon? = RimeEngine.bundledData.flatMap {
        ChinesePinyinLexicon(table: $0.appendingPathComponent("vime_pinyin.table.bin"))
    }

    /// How likely `text` is to be read as `keys`: the best sum over its
    /// characters of their readings' log shares, each reading a whole
    /// syllable typed at its place. A character without weights counts 0.
    /// nil when no reading types the keys.
    func readingPrior(_ text: String, keys: ChinesePinyinKeys) -> Double? {
        var best: [Int: Double] = [0: 0]
        for character in text.unicodeScalars {
            var next: [Int: Double] = [:]
            for (start, score) in best {
                for spelling in spellings(of: character) where syllables.contains(spelling) && keys.matches(spelling, at: start) {
                    let value = score + (shares[character]?[spelling] ?? 0)
                    if value > next[start + spelling.count] ?? -.infinity { next[start + spelling.count] = value }
                }
            }
            guard !next.isEmpty else { return nil }
            best = next
        }
        return best[keys.count]
    }

    func contains(_ character: Unicode.Scalar) -> Bool { spellings[character] != nil }
    func spellings(of character: Unicode.Scalar) -> [[UInt8]] { spellings[character] ?? [] }
    func characters(spelled spelling: [UInt8]) -> [Unicode.Scalar] { characters[spelling] ?? [] }
    /// Whether `spelling` types from key `start` of `keys`: on nine-key only
    /// whole syllables do.
    func types(_ spelling: [UInt8], in keys: ChinesePinyinKeys, at start: Int) -> Bool {
        guard keys.matches(spelling, at: start) else { return false }
        if keys.wholeSyllables { return syllables.contains(spelling) }
        // Keyed pieces: one character each, spelled whole; only a last piece
        // that is no syllable (a lone initial) may be begun.
        guard keys.wholePieces else { return true }
        guard let end = keys.pieceEnd(after: start), start + spelling.count == end else { return false }
        return syllables.contains(spelling) || end == keys.count && !syllables.contains(Array(keys.letters[start..<end]))
    }
}

/// The keys typed, as generation reads them: lowercase letters, with
/// apostrophes as syllable breaks no character may span; or the digits of
/// the nine-key pad, where each digit stands for any of its letters and
/// only whole syllables spell (an initial alone is too ambiguous there).
/// On nine-key, syllables picked from the bar stand before the digits as
/// letters.
nonisolated struct ChinesePinyinKeys: Equatable, Sendable {
    /// The letters (or for nine-key, the digits and picked letters), without apostrophes.
    let letters: [UInt8]
    /// `breaks[i]`: an apostrophe stood right before letter `i`.
    let breaks: [Bool]
    /// The keys are from the nine-key pad: digits 2–9, after any picked syllables.
    let nineKey: Bool
    /// Only whole syllables spell: always on nine-key; on letters when the
    /// caller knows they read as full syllables.
    let wholeSyllables: Bool
    /// Every piece between breaks is one syllable (Shuangpin keys read as
    /// pinyin, a break after each): it spells one character whole, and only
    /// a last piece that is no syllable (a lone initial) may be begun.
    /// Without it, nothing typed would stop wo'men'g reading as wo meng.
    let wholePieces: Bool

    /// Nine-key input: digits 2–9, after any syllables picked from the bar
    /// (xiong'486). Picked letters and digits are kept apart by a break.
    /// Nil for anything else, or nothing typed.
    init?(nineKeyDigits input: String) {
        var letters: [UInt8] = [], breaks: [Bool] = []
        var pending = false
        for byte in input.utf8 {
            switch byte {
            case 39, 32: pending = true
            case 50...57, 97...122:
                let digit = byte <= 57
                let switched = letters.last.map { ($0 <= 57) != digit } ?? false
                letters.append(byte); breaks.append(!letters.dropLast().isEmpty && (pending || switched)); pending = false
            default: return nil
            }
        }
        guard !letters.isEmpty else { return nil }
        self.letters = letters
        self.breaks = breaks
        nineKey = true
        wholeSyllables = true
        wholePieces = false
    }

    /// Nil for anything but ASCII letters and apostrophes, or no letters.
    /// `wholeSyllables`: no character may be spelled by its initial alone.
    /// `wholePieces`: see `wholePieces`.
    init?(_ keys: String, wholeSyllables: Bool = false, wholePieces: Bool = false) {
        var letters: [UInt8] = [], breaks: [Bool] = []
        var pending = false
        for byte in keys.utf8 {
            switch byte {
            case 39: pending = true
            case 65...90, 97...122:
                letters.append(byte | 0x20); breaks.append(pending); pending = false
            default: return nil
            }
        }
        guard !letters.isEmpty else { return nil }
        self.letters = letters
        self.breaks = breaks
        nineKey = false
        self.wholeSyllables = wholeSyllables
        self.wholePieces = wholePieces
    }

    var count: Int { letters.count }

    /// The end of the piece `start` begins, when it begins one: the next
    /// break, or the end. Nil inside a piece.
    func pieceEnd(after start: Int) -> Int? {
        guard start < letters.count, start == 0 || breaks[start] else { return nil }
        var end = start + 1
        while end < letters.count, !breaks[end] { end += 1 }
        return end
    }

    /// Whether `spelling` can be typed from letter `start`. For nine-key,
    /// whether its letters' digits are the keys there, or its letters a
    /// picked syllable's (the caller keeps to whole syllables).
    func matches(_ spelling: [UInt8], at start: Int) -> Bool {
        guard start + spelling.count <= letters.count else { return false }
        for offset in spelling.indices {
            let key = letters[start + offset]
            let wanted = nineKey && key <= 57 ? Self.digit(of: spelling[offset]) : spelling[offset]
            if key != wanted { return false }
            if offset > 0, breaks[start + offset] { return false }
        }
        return true
    }

    /// The nine-key digit (ASCII) of a lowercase letter; 0 for anything else.
    static func digit(of letter: UInt8) -> UInt8 {
        switch letter {
        case 97...99: 50
        case 100...102: 51
        case 103...105: 52
        case 106...108: 53
        case 109...111: 54
        case 112...115: 55
        case 116...118: 56
        case 119...122: 57
        default: 0
        }
    }
}
