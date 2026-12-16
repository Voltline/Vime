import Foundation
import KanaKanjiConverterModule

/// Places the katakana of an English word typed whole (taxi → タクシー,
/// computer → コンピューター) among the Japanese engine's candidates.
///
/// Letters the romaji converter left unconverted before the end of the kana
/// (computer → こmぷてr, taxi → たxい) are not Japanese, so the katakana leads
/// the list. Letters that read as kana, perhaps with a last consonant still
/// waiting for its vowel (game → げめ, mail → まいl, set → せt on the way to
/// setto), may well be Japanese, so the katakana
/// goes after the first `lowInsertionIndex` engine candidates, and only for
/// words of at least `minimumRomajiLetters` letters. Only the most common
/// spelling is offered (KatakanaEnglish ranks them), and none the engine
/// already shows.
nonisolated enum EnglishKatakanaCandidates {
    static let lowInsertionIndex = 3
    static let minimumRomajiLetters = 4

    static func merge(_ engine: [CandidateSnapshot], composing: ComposingText, revision: Int,
                      table: KatakanaEnglish) -> [CandidateSnapshot] {
        let letters = composing.input.compactMap { element -> Character? in
            if case .character(let c) = element.piece, c.isASCII, c.isLetter { return c }
            return nil
        }
        guard letters.count == composing.input.count, letters.count >= 2,
              let katakana = table.katakana(forLetters: String(letters)).first,
              !engine.contains(where: { $0.text == katakana }) else { return engine }
        let romaji = !composing.convertTarget.reversed().drop { $0.isASCII && $0.isLetter }.contains { $0.isASCII && $0.isLetter }
        if romaji && letters.count < minimumRomajiLetters { return engine }
        let snapshot = snapshot(surface: katakana, composing: composing, revision: revision)
        guard romaji else { return [snapshot] + engine }
        let split = min(lowInsertionIndex, engine.count)
        return Array(engine[..<split]) + [snapshot] + engine[split...]
    }

    /// Selecting it commits the katakana and ends the composition. Like a
    /// pinyin lookup word it carries no dictionary data and is no learning
    /// target: its reading is not the typed kana.
    static func snapshot(surface: String, composing: ComposingText, revision: Int) -> CandidateSnapshot {
        let consumed = composing.input.count
        let candidate = Candidate(text: surface, value: .zero, composingCount: .inputCount(consumed),
            lastMid: MIDData.EOS.mid, data: [], isLearningTarget: false)
        return CandidateSnapshot(candidate: candidate, revision: revision, source: .englishKatakana,
            remainingComposition: ComposingText(), originalInputCount: consumed,
            consumedInputCount: consumed, queryReading: RomajiConverter.katakana(composing.convertTarget),
            engineRank: 1000, readingOverride: surface, predictionStatus: false)
    }
}
