import Foundation

/// Next-word suggestions with the Chinese model: Rime's dictionary phrases
/// continuing the committed word, reordered by how likely the model finds
/// each after the sentence so far, plus a few words only the model offers
/// (its likeliest next tokens). Rime's list stands whenever the model is
/// cold, busy past the deadline or fails.
nonisolated enum ChineseModelSuggestions {
    /// How long the list waits for the model before Rime's order shows.
    static let deadline: TimeInterval = 0.12
    /// Dictionary phrases are known words; model-only tokens must beat them by this much.
    static let dictionaryBonus = 1.0
    /// Model-only words at most, and how likely a one-character one must be.
    static let modelOnlyLimit = 4
    static let singleCharacterFloor = log(0.08)
    /// Next tokens considered before filtering to words.
    static let topTokens = 40

    struct ModelWord: Equatable {
        let text: String
        let logProbability: Double
    }

    /// Rime's phrases with their model scores (nil keeps Rime's order) and the
    /// model's own words, likeliest first, each text once, at most `limit`.
    static func merged(rime: [RimeContinuation], scores: [Double]?, modelWords: [ModelWord],
                       limit: Int, display: (String) -> String) -> [RimeContinuation] {
        var entries: [(item: RimeContinuation, value: Double, order: Int)] = []
        if let scores, scores.count == rime.count {
            for (index, item) in rime.enumerated() {
                entries.append((item, scores[index] + dictionaryBonus, index))
            }
        } else {
            // Without scores Rime's order stands and model words follow it.
            for (index, item) in rime.enumerated() { entries.append((item, -Double(index), index)) }
        }
        var seen = Set(rime.map(\.genuine))
        var added = 0
        for (offset, word) in modelWords.enumerated() where added < modelOnlyLimit {
            guard seen.insert(word.text).inserted else { continue }
            added += 1
            let value = scores == nil ? -Double(rime.count + offset) : word.logProbability
            entries.append((RimeContinuation(text: display(word.text), genuine: word.text, code: ""),
                            value, rime.count + offset))
        }
        return entries.sorted { $0.value == $1.value ? $0.order < $1.order : $0.value > $1.value }
            .prefix(limit).map(\.item)
    }

    /// The model's likeliest next words after `context`: whole Han tokens of
    /// one to four characters, a lone character only when quite likely.
    static func nextWords(logits: [Float], decode: (Int32) -> String?) -> [ModelWord] {
        guard !logits.isEmpty else { return [] }
        let peak = Double(logits.max()!)
        let total = logits.reduce(0.0) { $0 + exp(Double($1) - peak) }
        let normalizer = peak + log(total)
        let reserved = ChineseLanguageModel.reservedTokens
        let ranked = logits.indices.filter { $0 > 3 && !reserved.contains(Int32($0)) }
            .sorted { logits[$0] > logits[$1] }.prefix(topTokens)
        return ranked.compactMap { index in
            guard let text = decode(Int32(index)), (1...4).contains(text.count),
                  text.unicodeScalars.allSatisfy(isHan) else { return nil }
            let value = Double(logits[index]) - normalizer
            guard text.count > 1 || value >= singleCharacterFloor else { return nil }
            return ModelWord(text: text, logProbability: value)
        }
    }

    private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F: true
        default: false
        }
    }

    /// Scores Rime's phrases and finds the model's words after `context + word`
    /// on the model queue; reports on the main queue, nil when the model is
    /// cold, suspended or misses the deadline (the caller keeps Rime's list).
    static func rank(word: String, context: String, rime: [RimeContinuation], limit: Int,
                     display: @escaping @Sendable (String) -> String,
                     completion: @escaping @MainActor ([RimeContinuation]?) -> Void) {
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        guard storage.isReady(for: .chinese) else {
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(nil) } }
            return
        }
        let request = ChineseCandidateRanking.Request(deadline: ProcessInfo.processInfo.systemUptime + deadline)
        let prompt = VimeLanguageModel.sentenceContext(context) + word
        JapaneseCandidateWorker.modelQueue.async {
            var result: [RimeContinuation]?
            let cancelled = { request.isCancelled || storage.isSuspended }
            if !cancelled(), let model = storage.chineseModel {
                result = try? suggestions(prompt: prompt, rime: rime, limit: limit, model: model,
                                          cancelled: cancelled, display: display)
                if cancelled() { result = nil }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(result) } }
        }
    }

    /// Model queue.
    private static func suggestions(prompt: String, rime: [RimeContinuation], limit: Int, model: ChineseLanguageModel,
                                    cancelled: () -> Bool, display: (String) -> String) throws -> [RimeContinuation] {
        var ids = [ChinesePrefixScoring.bos] + (try model.tokenizer.encode(prompt))
        if ids.count > VimeKVLanguageModel.contextLength {
            ids = [ChinesePrefixScoring.bos] + ids.suffix(VimeKVLanguageModel.contextLength - 1)
        }
        let logits = try model.batch.logits(ids)
        guard !cancelled() else { throw VimeLanguageModel.Failure.cancelled }
        let words = nextWords(logits: logits) { id in try? model.tokenizer.decode([id]) }
        var scores: [Double]?
        let suffixes = rime.map(\.genuine)
        if !suffixes.isEmpty, Set(suffixes).count == suffixes.count {
            // A phrase the tokenizer cannot carry keeps Rime's order for all.
            scores = try? ChinesePrefixScoring.scores(context: prompt, candidates: suffixes, model: model.batch,
                                                      tokenizer: model.tokenizer, cancelled: cancelled)
        }
        return merged(rime: rime, scores: scores, modelWords: words, limit: limit, display: display)
    }
}
