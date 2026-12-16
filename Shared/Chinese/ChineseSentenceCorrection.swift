import Foundation

/// One typing slip anywhere in a sentence, found by the model.
///
/// Rime's speller fixes slips inside a syllable it can still read; one that
/// crosses syllables, drops or adds a letter, or swaps two keys leaves Rime a
/// sentence of the wrong words. After a pause, the model scores the shown
/// first sentence token by token; the letters under its two weakest tokens
/// are where a slip most likely is. Spellings one edit away there, converted
/// by Rime, compete with that sentence: each kind of edit pays its penalty,
/// and a correction shows second when it wins, first only when it wins by
/// `leadMargin`, so clean typing keeps its sentence.
///
/// Parameters come from a private benchmark of typed WeChat messages, tuned
/// on a third of its sentences and checked once on the rest.
nonisolated enum ChineseSentenceCorrection {
    typealias Edit = PinyinSpellingCorrection.Edit

    /// Development switch (App Group defaults); on unless set to false.
    static let developmentSwitchKey = "vime.development.chineseSentenceCorrection"
    static var isEnabled: Bool {
        UserDefaults(suiteName: KeyboardPreferences.appGroup)?.object(forKey: developmentSwitchKey) as? Bool ?? true
    }

    /// Inputs this long, in letters, are searched.
    static let letters = 4...48
    /// The search's costs and limits; the eval client overrides them.
    struct Tuning: Sendable, Codable {
        /// What each kind of slip costs, in log probability. Dropping a typed
        /// letter costs most: it throws away what the user did type; a swap
        /// of two neighbours least.
        var penalties: [Edit: Double] = [.swap: 0.5, .neighbour: 1.0, .drop: 2.0, .insert: 0.5]
        /// Full syllables as typed are usually clean typing: a correction
        /// needs this much to lead there.
        var leadMargin = 5.5
        /// Keys that are not full syllables hold a slip or an abbreviation:
        /// less is needed. Offline (12-06): typo +26/−0, abbreviations −1.
        var partialLeadMargin = 4.0
        var showMargin = 2.5
        var slack = 2
        var perSpelling = 3
        var spellingLimit = 128
    }
    nonisolated(unsafe) static var tuning = Tuning()

    /// What each kind of slip costs, in log probability.
    static var penalties: [Edit: Double] { tuning.penalties }
    /// A correction goes first only when it beats the sentence by this much
    /// (`partial`: the keys typed are not full syllables).
    static func leadMargin(partial: Bool) -> Double { partial ? tuning.partialLeadMargin : tuning.leadMargin }
    /// It shows second when it beats the sentence by more than this.
    static var showMargin: Double { tuning.showMargin }
    /// Each place down Rime's list for a corrected spelling costs this much.
    static let placePenalty = 0.1
    /// The sentence's weakest tokens whose letters are searched.
    static let weakestTokens = 2
    /// Letters searched on each side of a weak token's.
    static var slack: Int { tuning.slack }
    /// Rime's first conversions weighed for each corrected spelling.
    static var perSpelling: Int { tuning.perSpelling }
    /// Rime candidates looked at for each spelling, before `perSpelling` usable ones.
    static let lookupLimit = 8
    static var spellingLimit: Int { tuning.spellingLimit }

    /// Whether `input` is searched at all: plain letters of a searched length,
    /// and the semicolon where a Shuangpin scheme types ing on it (微软, 搜狗).
    static func wants(_ input: String, semicolon: Bool = false) -> Bool {
        letters.contains(input.count) && input.allSatisfy { ("a"..."z").contains($0) || (semicolon && $0 == ";") }
    }

    /// The letters of `input` worth searching: around the `weakestTokens`
    /// tokens of `text` (with their log probabilities, in order), by the
    /// letters each character spells. Nil when `text` does not line up with
    /// the letters, so everything is searched.
    static func windows(tokens: [(text: String, logProbability: Double)], text: String, input: String,
                        lexicon: ChinesePinyinLexicon) -> [ClosedRange<Int>]? {
        guard let spans = PinyinSpellingCorrection.letterSpans(of: text, in: input, lexicon: lexicon) else { return nil }
        return windows(tokens: tokens, spans: spans)
    }

    /// Shuangpin: each character is two keys (a last lone key one), so the
    /// windows follow from the token lengths alone.
    static func shuangpinWindows(tokens: [(text: String, logProbability: Double)], input: String) -> [ClosedRange<Int>]? {
        let count = input.count
        let spans = stride(from: 0, to: count, by: 2).map { $0..<min($0 + 2, count) }
        return windows(tokens: tokens, spans: spans)
    }

    /// 注音 keys that spell no syllable: around where reading them fails,
    /// the syllable before included (a greedy reading may end there).
    static func bopomofoUnspelledWindows(input: String) -> [ClosedRange<Int>]? {
        Bopomofo.shared.firstUnspelledKey(ofKeys: input).map { [($0 - 3)...($0 + 1)] }
    }

    /// Nine-key: each character covers its syllable's digits, as the lead's
    /// reading (`NineKeyPinyin.reading`) splits them.
    static func nineKeyWindows(tokens: [(text: String, logProbability: Double)], input: String,
                               reading: [String]) -> [ClosedRange<Int>]? {
        guard reading.reduce(0, { $0 + $1.count }) == input.count else { return nil }
        var start = 0
        let spans = reading.map { syllable -> Range<Int> in
            defer { start += syllable.count }
            return start..<start + syllable.count
        }
        return windows(tokens: tokens, spans: spans)
    }

    /// 注音: each character is the keys of its syllable, a tone included.
    static func bopomofoWindows(tokens: [(text: String, logProbability: Double)], input: String) -> [ClosedRange<Int>]? {
        guard let spans = Bopomofo.shared.syllableSpans(ofKeys: input) else { return nil }
        return windows(tokens: tokens, spans: spans)
    }

    private static func windows(tokens: [(text: String, logProbability: Double)], spans: [Range<Int>]) -> [ClosedRange<Int>]? {
        guard tokens.reduce(0, { $0 + $1.text.unicodeScalars.count }) == spans.count else { return nil }
        var character = 0
        let placed = tokens.compactMap { token -> (range: ClosedRange<Int>, logProbability: Double)? in
            let count = token.text.unicodeScalars.count
            defer { character += count }
            guard count > 0 else { return nil }
            let covered = spans[character..<character + count]
            return (covered.first!.lowerBound...covered.last!.upperBound, token.logProbability)
        }
        guard !placed.isEmpty else { return nil }
        return placed.enumerated().sorted {
            $0.element.logProbability != $1.element.logProbability
                ? $0.element.logProbability < $1.element.logProbability : $0.offset < $1.offset
        }.prefix(weakestTokens).map { ($0.element.range.lowerBound - slack)...($0.element.range.upperBound + slack) }
    }

    /// Spellings one edit from `input` whose edit falls in `windows` (all
    /// of them when nil): where the spelling first differs from the input.
    static func spellings(for input: String, windows: [ClosedRange<Int>]?) -> [(spelling: String, edit: Edit)] {
        let typed = Array(input)
        return PinyinSpellingCorrection.sentenceSpellings(for: input).filter { item in
            guard let windows else { return true }
            let letters = Array(item.spelling)
            var at = 0
            while at < min(typed.count, letters.count), typed[at] == letters[at] { at += 1 }
            return windows.contains { $0.contains(at) }
        }.prefix(spellingLimit).map { $0 }
    }

    /// Shuangpin spellings weighed at most: a syllable is two keys, so few
    /// slips leave every pair a syllable.
    static let shuangpinSpellingLimit = 24

    /// Shuangpin: `input` with two neighbouring keys swapped, then with one
    /// key replaced by a neighbouring one, where every pair of keys still
    /// spells a syllable (a last lone key stays an initial) and the slip
    /// falls in `windows` (anywhere when nil). Rime's pinyin speller cannot
    /// do this: it sees the syllables the keys stand for, not the keys.
    static func shuangpinSpellings(for input: String, scheme: ShuangpinScheme,
                                   windows: [ClosedRange<Int>]?) -> [(spelling: String, edit: Edit)] {
        // 微软 and 搜狗 type ing on the semicolon, beside l and p.
        let semicolon = scheme.usesSemicolon
        return keyedSpellings(for: input, windows: windows,
                              neighbours: { PinyinSpellingCorrection.neighbours(of: $0, semicolon: semicolon) }) {
            scheme.syllables(ofKeys: $0) != nil
        }
    }

    /// 注音: the same over the 大千 keys, where every run of keys between
    /// tones still spells syllables.
    static func bopomofoSpellings(for input: String, windows: [ClosedRange<Int>]?) -> [(spelling: String, edit: Edit)] {
        keyedSpellings(for: input, windows: windows, neighbours: Bopomofo.neighbours(of:)) {
            Bopomofo.shared.syllables(ofKeys: $0) != nil
        }
    }

    /// Whether nine-key `input` is worth correcting: digits only, as many as
    /// pinyin letters would be (syllables picked from the bar end the search).
    static func wantsNineKey(_ input: String) -> Bool {
        letters.contains(input.count) && input.allSatisfy(NineKeyPinyin.isDigit)
    }

    /// Nine-key spellings: two different neighbouring digits swapped (64 for
    /// 46), where the swap falls in `windows` (all when nil). A neighbouring
    /// key on the pad is not tried: offline it cost clean typing, while
    /// swaps cost none (offline 12-08, 724 clean sentences).
    static func nineKeySpellings(for input: String, windows: [ClosedRange<Int>]?) -> [(spelling: String, edit: Edit)] {
        let typed = Array(input)
        var found: [(spelling: String, edit: Edit)] = []
        for index in typed.indices.dropLast() where typed[index] != typed[index + 1] && found.count < nineKeySpellingLimit {
            guard windows?.contains(where: { $0.contains(index) }) ?? true else { continue }
            var swapped = typed
            swapped.swapAt(index, index + 1)
            found.append((String(swapped), .swap))
        }
        return found
    }

    /// Nine-key spellings looked up at most, each a Rime query.
    static let nineKeySpellingLimit = 24

    /// Whether 注音 `input` is worth correcting: 大千 keys and tones only,
    /// as many as pinyin letters would be.
    static func wantsBopomofo(_ input: String) -> Bool {
        letters.contains(input.count) && input.allSatisfy { Bopomofo.codes.contains($0) || Bopomofo.toneCodes.contains($0) }
    }

    private static func keyedSpellings(for input: String, windows: [ClosedRange<Int>]?,
                                       neighbours: (Character) -> [Character],
                                       spells: (String) -> Bool) -> [(spelling: String, edit: Edit)] {
        let typed = Array(input)
        var seen: Set<String> = [input]
        var found: [(spelling: String, edit: Edit)] = []
        func add(_ letters: [Character], _ edit: Edit, at index: Int) {
            guard found.count < shuangpinSpellingLimit, windows?.contains(where: { $0.contains(index) }) ?? true else { return }
            let spelling = String(letters)
            guard seen.insert(spelling).inserted, spells(spelling) else { return }
            found.append((spelling, edit))
        }
        for index in typed.indices.dropLast() where typed[index] != typed[index + 1] {
            var swapped = typed
            swapped.swapAt(index, index + 1)
            add(swapped, .swap, at: index)
        }
        for index in typed.indices {
            for neighbour in neighbours(typed[index]) {
                var replaced = typed
                replaced[index] = neighbour
                add(replaced, .neighbour, at: index)
            }
        }
        return found
    }

    struct Option: Sendable, Equatable {
        let spelling: String
        let edit: Edit
        /// Place among the spelling's usable conversions.
        let rank: Int
        let candidate: RimeCandidate
        var penalty: Double { (penalties[edit] ?? 0) + placePenalty * Double(rank) }
    }

    /// What Rime made of each spelling, as options against `literal`: the
    /// first `perSpelling` whole conversions with Chinese characters, once
    /// each, never `literal` itself, and only what `allows` lets through.
    static func options(_ found: [(spelling: String, candidates: [RimeCandidate])],
                        edits: [String: Edit], literal: String, allows: (String) -> Bool) -> [Option] {
        var seen: Set<String> = [literal]
        var options: [Option] = []
        for (spelling, candidates) in found {
            guard let edit = edits[spelling] else { continue }
            let usable = candidates.filter {
                $0.coversInput && $0.genuine.unicodeScalars.contains { $0.properties.isIdeographic }
            }.prefix(perSpelling)
            for (rank, candidate) in usable.enumerated()
            where seen.insert(candidate.genuine).inserted && allows(candidate.genuine) && allows(candidate.text) {
                options.append(Option(spelling: spelling, edit: edit, rank: rank, candidate: candidate))
            }
        }
        return options
    }

    /// The score below which an option cannot show.
    static func floor(literal: Double, option: Option) -> Double { literal + option.penalty + showMargin }

    struct Decision: Sendable, Equatable {
        let option: Option
        /// Shown first, ahead of the sentence as typed.
        let leads: Bool
        /// The option's model score less its penalty.
        var total = -Double.infinity
    }

    /// A generated sentence already leads when the correction lands (the
    /// search runs in one go on the model queue; the correction goes back
    /// to Rime first, so it comes second). A correction may still take
    /// rank 1 when its spelling is full syllables (a slip mended, not an
    /// abbreviation: no one edit turns nhsj into syllables) and it beats the
    /// generated sentence by this much under the same context. Offline
    /// (Gemini 12-06, typo sets): +126/−7.
    static let overGeneratedMargin = 1.5
    /// The same when the keys typed are full syllables too: a slip that
    /// spells other syllables (shenem → shen'e'm) was generated from as
    /// typed, so the correction needs more. Offline (12-06): typo +32/−6.
    static let overGeneratedFullMargin = 4.0

    static func overtakesGenerated(_ decision: Decision, typed: String, generatedScore: Double?) -> Bool {
        guard decision.leads, let generatedScore, generatedScore.isFinite,
              PinyinSpellingCorrection.isFullSyllables(decision.option.spelling) else { return false }
        let margin = PinyinSpellingCorrection.isFullSyllables(typed) ? overGeneratedFullMargin : overGeneratedMargin
        return decision.total - generatedScore >= margin
    }

    /// Whether `correction` keeps all of `sentence` but its last character.
    static func changesOnlyTheEnd(_ correction: String, of sentence: String) -> Bool {
        zip(correction, sentence).prefix { $0 == $1 }.count >= sentence.count - 1
    }

    /// The best option against the sentence as typed (`text`, scoring
    /// `literal`), when it beats it after its penalty; nil otherwise.
    /// Without a sentence as typed (`literal` nil: Shuangpin keys that are
    /// no syllable), the best option leads. A protected sentence (a
    /// dictionary word) keeps rank 1. `typed` are the keys, when known.
    static func decide(literal: Double?, text: String, options: [Option], scores: [Double],
                       protected: Bool = false, typed: String? = nil) -> Decision? {
        guard literal?.isFinite ?? true, options.count == scores.count else { return nil }
        let best = zip(options, scores).filter { $0.1.isFinite }
            .map { (option: $0.0, gain: $0.1 - $0.0.penalty - (literal ?? 0)) }
            .enumerated().max { $0.element.gain != $1.element.gain ? $0.element.gain < $1.element.gain : $0.offset > $1.offset }?
            .element
        guard let best else { return nil }
        let total = best.gain + (literal ?? 0)
        guard literal != nil else { return Decision(option: best.option, leads: true, total: total) }
        guard best.gain > showMargin else { return nil }
        return Decision(option: best.option,
                        leads: !protected && best.gain > leadMargin(partial: typed.map { !PinyinSpellingCorrection.isFullSyllables($0) } ?? false)
                            && !changesOnlyTheEnd(best.option.candidate.genuine, of: text),
                        total: total)
    }
}
