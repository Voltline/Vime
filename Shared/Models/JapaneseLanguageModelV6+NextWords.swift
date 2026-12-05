import Foundation

/// Next-word suggestions after a commit, in the model's plain language-model
/// mode (`[BOS] + context`, no reading markers), as `lmScoreInputs` scores.
/// Replaces the retired V4.2 path: the model offers its likeliest next tokens
/// that read as words, scores remembered continuations, and reorders the
/// merged list by how likely each continuation is after the committed text.
/// Confined to `JapaneseCandidateWorker.modelQueue`.
extension JapaneseLanguageModelV6 {
    enum NextWords {
        /// Model words offered at most, and tokens looked at to find them.
        static let count = 5
        static let topTokens = 40
        /// A one-character word (not a particle) must be at least this likely.
        static let singleCharacterFloor = log(0.08)
        /// Remembered continuations scored at most.
        static let historyLimit = 8
        /// Reranking gives up after this long and keeps the merged order.
        static let rerankBudget: TimeInterval = 0.25
        static let particles: Set<String> = ["は", "が", "を", "に", "で", "と", "も", "の", "へ", "や", "か", "ね", "よ", "な"]
        static let boundaries = Set("。！？!?、，,「」『』（）()…・\n ")
    }

    /// The committed text the model sees: its last `contextCharLimit` characters.
    static func nextWordContext(_ prompt: String) -> String { String(prompt.suffix(contextCharLimit)) }

    /// The model's likeliest next words after `prompt`, and the remembered
    /// continuations it can score, each with its log probability.
    func scoredNextWords(prompt: String, history: [String], cancelled: () -> Bool = { false }) throws
        -> (generated: [ScoredNextWord], history: [ScoredNextWord]) {
        let context = Self.nextWordContext(prompt)
        guard !context.isEmpty else { return ([], []) }
        let started = KeyboardPerformance.start()
        defer { KeyboardPerformance.record(.lmNextWords, since: started) }
        let ids = [Self.bos] + (try tokenizer.encode(context))
        guard ids.count < Self.contextLength else { throw VimeLanguageModel.Failure.ineligible }
        if cancelled() { throw VimeLanguageModel.Failure.cancelled }
        let logits = try batch.logits(ids)
        if cancelled() { throw VimeLanguageModel.Failure.cancelled }
        let generated = Self.nextWords(logits: logits) { try? tokenizer.decode([$0]) }
        let words = Set(generated.map(\.text))
        var remembered: [String] = []
        for text in history where remembered.count < NextWords.historyLimit {
            guard !text.isEmpty, text.count <= 64, !words.contains(text), !remembered.contains(text) else { continue }
            remembered.append(text)
        }
        var scoredHistory: [ScoredNextWord] = []
        if !remembered.isEmpty {
            let scores = try scoreLM(context: context, candidates: remembered, cancelled: cancelled)
            for (text, score) in zip(remembered, scores) {
                guard let score else { continue }
                scoredHistory.append(ScoredNextWord(text: text, logProbabilitySum: score,
                                                    tokenCount: max(1, (try? tokenizer.encode(text).count) ?? 1)))
            }
        }
        return (generated, scoredHistory)
    }

    /// Whole tokens that read as a word: kana, kanji or letters, no
    /// punctuation, at most six characters; a lone non-particle character
    /// only when quite likely.
    static func nextWords(logits: [Float], decode: (Int32) -> String?) -> [ScoredNextWord] {
        guard let peak = logits.max().map(Double.init) else { return [] }
        let total = logits.reduce(0.0) { $0 + exp(Double($1) - peak) }
        let normalizer = peak + log(total)
        let ranked = logits.indices.filter { $0 > 6 }.sorted { logits[$0] > logits[$1] }.prefix(NextWords.topTokens)
        var result: [ScoredNextWord] = []
        for index in ranked where result.count < NextWords.count {
            guard let text = decode(Int32(index)), (1...6).contains(text.count), !text.contains("\u{fffd}"),
                  !text.contains(where: { NextWords.boundaries.contains($0) }),
                  text.unicodeScalars.allSatisfy({ $0.properties.isAlphabetic || $0 == "ー" }),
                  !result.contains(where: { $0.text == text }) else { continue }
            let value = Double(logits[index]) - normalizer
            guard text.count > 1 || NextWords.particles.contains(text) || value >= NextWords.singleCharacterFloor
            else { continue }
            result.append(ScoredNextWord(text: text, logProbabilitySum: value, tokenCount: 1))
        }
        return result
    }

    /// Orders the merged suggestions by how likely each continuation is after
    /// `prompt`, the same rule V4.2 used: source evidence minus a rank cost,
    /// plus what the user taught. Keeps the given order when it cannot score
    /// at least two in time.
    func rerankPostComposition(_ values: [NextWordSuggestion], prompt: String,
                               cancelled: @escaping () -> Bool = { false }) -> [NextWordSuggestion] {
        let started = ProcessInfo.processInfo.systemUptime
        let stop = { cancelled() || ProcessInfo.processInfo.systemUptime - started > NextWords.rerankBudget }
        let context = Self.nextWordContext(prompt)
        guard !stop(), values.count > 1, !context.isEmpty else { return values }
        var continuations: [String] = []
        var slot: [String: Int] = [:]
        var slots: [Int?] = []
        for value in values {
            let text = value.nativePrediction?.text ?? value.text
            guard !text.isEmpty else { slots.append(nil); continue }
            if slot[text] == nil { slot[text] = continuations.count; continuations.append(text) }
            slots.append(slot[text])
        }
        guard continuations.count > 1,
              let scores = try? scoreLM(context: context, candidates: continuations, cancelled: stop),
              !stop() else { return values }
        let eligible = values.indices.filter { index in slots[index].map { scores[$0] != nil } ?? false }
        guard eligible.count > 1 else { return values }
        let sums = eligible.map { scores[slots[$0]!]! }
        let order = sums.indices.sorted { sums[$0] == sums[$1] ? $0 < $1 : sums[$0] > sums[$1] }
        var result = values
        for (rank, index) in order.enumerated() {
            let position = eligible[index]
            result[position].modelScore = sums[index]
            result[position].score = PostCompositionSuggestionReranker.Policy.sourceEvidence
                - PostCompositionSuggestionReranker.Policy.orderCost * log1p(Double(rank)) + result[position].userScore
        }
        return result.indices.sorted {
            result[$0].score == result[$1].score ? $0 < $1 : result[$0].score > result[$1].score
        }.map { result[$0] }
    }
}
