import Foundation

/// Whole-sentence Chinese candidates generated under the pinyin typed, then
/// rescored by the reranking model with the text before the caret.
///
/// In v2 task mode (`decodingMode == .task`), `ChineseInputSession` schedules
/// a single pause-triggered generation and weighs its top sentence against the
/// current lead with `decide`. Any failure — keys no sentence spells, no model,
/// suspension, cancellation or the deadline — returns nil, and the caller keeps
/// Rime's candidates. When only rescoring fails, generation scores alone decide.
nonisolated enum ChineseSentenceGeneration {
    /// Development switch (App Group defaults); on unless set to false.
    static let developmentSwitchKey = "vime.development.chineseSentenceGeneration"
    static var isEnabled: Bool {
        UserDefaults(suiteName: KeyboardPreferences.appGroup)?.object(forKey: developmentSwitchKey) as? Bool ?? true
    }
    static let mode: ChineseConstrainedGeneration.Mode = .lm
    /// The search's beam and limits; the eval client overrides them.
    nonisolated(unsafe) static var parameters = ChineseConstrainedGeneration.Parameters()
    /// How generated sentences and Rime's whole-input candidates are weighed
    /// against each other; the eval client overrides it.
    struct Tuning: Sendable, Codable {
        /// Weight of the reranking model's log probability against the task model's.
        var rescoreWeight = 1.6
        /// One pool: Rime's first whole-input candidates are scored by the task
        /// model too, and every sentence competes on the same total. Off: only
        /// generated sentences, gated on the reranking model alone.
        var unified = true
        /// Full-syllable input (nihaoshijie) joins the pool too, but the lead
        /// there is already Rime's reranked best, so the search's best needs
        /// `fullLeadMargin` over it. Abbreviated or mixed input (nhsj, woxhd)
        /// is where Rime is weakest: its lead is right about one time in six,
        /// the search's best about one in three. Offline (12-06, with the
        /// correction overtaking on full syllables): ab full +27/−8, typo +32/−6.
        var unifiedFullSyllables = true
        /// Rime candidates that join the pool.
        var rimePool = 0
        /// Per-token bonus: the search favors sentences that pack into fewer,
        /// longer tokens, each of which costs one probability less.
        var tokenBonus = 0.0
        /// Total a sentence needs over the current lead to take rank 1. For
        /// abbreviated input none: the search's best leads unless the lead
        /// is protected (a learned word, a phrase, or a tolerated slip).
        var leadMargin = -Double.infinity
        /// The same for full-syllable input.
        var fullLeadMargin = 1.0
        /// Keep a lead the keys do not spell as typed (Rime's tolerance read
        /// zhogn as 中): the task model scores it under the slip, unfairly low.
        var toleranceGuard = true
        /// Total, against the better of the lead and the best, a second sentence needs to show.
        var secondaryMargin = -2.0
    }
    nonisolated(unsafe) static var tuning = Tuning()
    /// Eval harness hook: each unified pool weighed (model queue), with the
    /// lead and whether it was protected. Nil in the keyboard.
    nonisolated(unsafe) static var poolObserver: (([Pooled], String, Bool) -> Void)?
    /// Weight of the reranking model's log probability against the generator's.
    static var rescoreWeight: Double { tuning.rescoreWeight }
    /// Input lengths eligible for pause-triggered sentence generation.
    static let letters = 4...48
    /// Generated lead replaces the current lead only when its LM score beats it by at least this much.
    static let leadMargin = 3.0
    /// Minimum LM score lead over the current lead required to show at rank 2.
    static let showMargin = 0.0
    /// Maximum number of generated candidates surfaced to the candidate bar.
    static let maxShown = 2
    /// Minimum LM score gap vs `max(currentScore, topModelScore)` to show a supplementary rank-2/3 alternative.
    static let secondaryMargin = -3.5

    /// Whether `input` is eligible for pause-triggered generation: lowercase
    /// letters in range, with apostrophes between syllables (typed, or put
    /// there by a syllable picked from the panel) but none first.
    static func wants(_ input: String) -> Bool {
        guard input.first != "'", input.allSatisfy({ ("a"..."z").contains($0) || $0 == "'" }) else { return false }
        return letters.contains(plainKeys(input).count)
    }

    /// The letters alone, as the task model reads them; apostrophes stay
    /// syllable breaks only for the search (`ChinesePinyinKeys`).
    static func plainKeys(_ keys: String) -> String { keys.filter { $0 != "'" } }

    /// Whether every piece between apostrophes reads as full syllables.
    static func isFullSyllables(_ keys: String) -> Bool {
        let pieces = keys.split(separator: "'")
        return !pieces.isEmpty && pieces.allSatisfy { PinyinSpellingCorrection.isFullSyllables(String($0)) }
    }

    struct Decision: Equatable, Sendable {
        let candidates: [Candidate]
        /// True when the generated sentence should take rank 1; false for rank 2+.
        let leads: Bool
        var candidate: Candidate { candidates[0] }
        init(candidates: [Candidate], leads: Bool) {
            self.candidates = candidates
            self.leads = leads
        }
        init(candidate: Candidate, leads: Bool) {
            self.candidates = [candidate]
            self.leads = leads
        }
    }

    /// Decides whether `generated` should show against `currentLead`, using LM scores
    /// computed with the same model and context. Protected leads (user phrases,
    /// learned words, or whole-input Rime dictionary words) are never displaced.
    static func decide(generated: Candidate, currentLead: String, currentScore: Double,
                       generatedScore: Double, leadProtected: Bool) -> Decision? {
        guard !generated.text.isEmpty, generated.text != currentLead,
              currentScore.isFinite, generatedScore.isFinite else { return nil }
        let margin = generatedScore - currentScore
        if !leadProtected, margin >= leadMargin {
            return Decision(candidate: generated, leads: true)
        }
        if margin >= showMargin {
            return Decision(candidate: generated, leads: false)
        }
        return nil
    }

    /// Decides which ranked generated candidates (up to `maxShown`) should show against
    /// `currentLead` (or fill the top slot when `currentLead == nil`, e.g. `!coversInput`).
    static func decide(ranked: [Candidate], currentLead: String?, currentScore: Double?,
                       leadProtected: Bool) -> Decision? {
        guard let currentLead else {
            var seen: Set<String> = []
            let picked = ranked.filter { !$0.text.isEmpty && seen.insert($0.text).inserted }.prefix(maxShown)
            guard !picked.isEmpty else { return nil }
            return Decision(candidates: Array(picked), leads: !leadProtected)
        }
        guard let currentScore, currentScore.isFinite else { return nil }
        let valid = ranked.filter { !$0.text.isEmpty && $0.modelScore?.isFinite == true }
        guard let top = valid.first, let topModelScore = top.modelScore else { return nil }

        var leads = false
        var picked: [Candidate] = []
        var seen: Set<String> = [currentLead]

        if top.text != currentLead {
            let margin = topModelScore - currentScore
            if !leadProtected && margin >= leadMargin {
                leads = true
                picked.append(top)
                seen.insert(top.text)
            } else if margin >= showMargin {
                picked.append(top)
                seen.insert(top.text)
            }
        }

        let referenceScore = max(currentScore, topModelScore)
        for candidate in valid where picked.count < maxShown {
            guard seen.insert(candidate.text).inserted,
                  candidate.modelScore! - referenceScore >= secondaryMargin else { continue }
            picked.append(candidate)
        }
        guard !picked.isEmpty else { return nil }
        return Decision(candidates: picked, leads: leads)
    }

    /// A sentence in the unified pool: its task-model score under the keys,
    /// the reranking model's after the context, and its token count.
    struct Pooled: Equatable, Sendable {
        let text: String
        let task: Double
        let model: Double
        let tokens: Int
        /// Its place among Rime's candidates, if it is one of them.
        var rimeRank: Int? = nil
        /// Whether the search found it (else only Rime or the lead put it in).
        var generated = true
        var total: Double { task + tuning.rescoreWeight * model + tuning.tokenBonus * Double(tokens) }
        var candidate: Candidate { Candidate(text: text, generationScore: task, modelScore: model, score: total) }
    }

    /// Weighs every sentence of the pool, the current lead's among them, on
    /// one total: the best takes rank 1 when it clears `leadMargin` over the
    /// lead (never over a protected one), else shows second; one more shows
    /// within `secondaryMargin`. nil when the lead is not in the pool.
    static func decide(pool: [Pooled], currentLead: String, leadProtected: Bool, fullSyllables: Bool = false) -> Decision? {
        guard let lead = pool.first(where: { $0.text == currentLead }) else { return nil }
        let ranked = pool.enumerated().sorted { a, b in
            a.element.total != b.element.total ? a.element.total > b.element.total : a.offset < b.offset
        }.map(\.element)
        guard let top = ranked.first, top.total.isFinite else { return nil }
        var leads = false
        var picked: [Candidate] = []
        var seen: Set<String> = [currentLead]
        if top.text != currentLead {
            let margin = top.total - lead.total
            if !leadProtected && margin >= (fullSyllables ? tuning.fullLeadMargin : tuning.leadMargin) {
                leads = true
            }
            if leads || margin >= showMargin {
                picked.append(top.candidate)
                seen.insert(top.text)
            }
        }
        let reference = max(lead.total, top.total)
        for sentence in ranked where picked.count < maxShown {
            guard seen.insert(sentence.text).inserted, sentence.total - reference >= tuning.secondaryMargin else { continue }
            picked.append(sentence.candidate)
        }
        guard !picked.isEmpty else { return nil }
        return Decision(candidates: picked, leads: leads)
    }

    /// The task model's scores of fixed sentences under the search's own
    /// prompt (`prompt` = [BOS, CTX] context [READ] keys [OUT]): each one's
    /// tokens and EOS, all in one batched call. nil for a sentence that does
    /// not encode back to itself, or when the call fails. Model queue.
    static func taskScores(_ texts: [String], prompt: [Int32], generator: Storage.Generator,
                           cancelled: () -> Bool) -> [ChineseConstrainedGeneration.Result?] {
        typealias Search = ChineseConstrainedGeneration
        let encoded: [[Int32]?] = texts.map { text in
            guard let ids = try? generator.tokenizer.encode(text), !ids.isEmpty,
                  (try? generator.tokenizer.decode(ids))?.utf8.elementsEqual(text.utf8) == true,
                  !ids.contains(where: { (Search.bos...Search.outputMarker).contains($0) })
            else { return nil }
            return ids
        }
        let rows = encoded.compactMap { $0.map { [prompt[prompt.count - 1]] + $0 + [Search.eos] } }
        guard prompt.count >= 2, !rows.isEmpty,
              let prefix = try? generator.model.batch.prefix(Array(prompt.dropLast())),
              let values = try? generator.model.batch.scores(after: prefix, rows: rows, cancelled: cancelled),
              values.count == rows.count
        else { return texts.map { _ in nil } }
        var next = 0
        return zip(texts, encoded).map { text, ids in
            guard let ids else { return nil }
            defer { next += 1 }
            return Search.Result(text: text, tokens: ids, score: values[next].reduce(0) { $0 + Double($1) })
        }
    }

    struct Candidate: Equatable, Sendable {
        let text: String
        let generationScore: Double
        /// The reranking model's log probability after the context, when it scored.
        let modelScore: Double?
        let score: Double
    }

    /// generation + `rescoreWeight` × model, best first; the generation
    /// scores alone when `modelScores` is nil or does not fit.
    static func rescored(_ generated: [ChineseConstrainedGeneration.Result], modelScores: [Double]?) -> [Candidate] {
        let fits = modelScores.map { $0.count == generated.count && $0.allSatisfy(\.isFinite) } ?? false
        let candidates = generated.enumerated().map { index, result in
            let model = fits ? modelScores![index] : nil
            return Candidate(text: result.text, generationScore: result.score, modelScore: model,
                             score: result.score + rescoreWeight * (model ?? 0))
        }
        return candidates.enumerated().sorted { a, b in
            a.element.score != b.element.score ? a.element.score > b.element.score : a.offset < b.offset
        }.map(\.element)
    }

    /// Drops what `allows` refuses (the same exclusions Rime's candidates go
    /// through) and rescores with `scorer`; nil when nothing is left or
    /// `cancelled`. Model queue.
    static func finished(_ generated: [ChineseConstrainedGeneration.Result], context: String,
                         scorer: ChineseLanguageModel?, allows: (String) -> Bool,
                         cancelled: () -> Bool) -> [Candidate]? {
        let allowed = generated.filter { allows($0.text) }
        guard !allowed.isEmpty, !cancelled() else { return nil }
        let scores = scorer.flatMap {
            try? $0.scores(context: context, candidates: allowed.map(\.text), cancelled: cancelled)
        }
        guard !cancelled() else { return nil }
        return rescored(allowed, modelScores: scores)
    }

    /// A fresh search for all of `keys` at once, then `finished`. Model queue.
    static func candidates(keys: String, leftContext: String, generator: Storage.Generator,
                           parameters: ChineseConstrainedGeneration.Parameters = Self.parameters,
                           scorer: ChineseLanguageModel?, allows: (String) -> Bool,
                           cancelled: () -> Bool) -> [Candidate]? {
        let context = VimeLanguageModel.sentenceContext(leftContext)
        guard let typed = ChinesePinyinKeys(keys) else { return nil }
        let generated: [ChineseConstrainedGeneration.Result]
        switch generator.mode {
        case .task:
            guard let parts = try? ChineseConstrainedGeneration.taskPromptParts(
                      context: context, keys: plainKeys(keys), tokenizer: generator.tokenizer),
                  let output = try? ChineseConstrainedGeneration.generateTask(
                      model: generator.model, vocabulary: generator.vocabulary, lexicon: generator.lexicon,
                      keys: typed, contextPrefix: parts.contextPrefix, keySuffix: parts.keySuffix,
                      parameters: parameters, cancelled: cancelled)
            else { return nil }
            generated = output.results
        case .lm:
            guard let prompt = try? ChineseConstrainedGeneration.prompt(.lm, context: context, keys: "",
                                                                        tokenizer: generator.tokenizer),
                  let session = try? ChineseIncrementalGeneration(model: generator.model, vocabulary: generator.vocabulary,
                                                                  lexicon: generator.lexicon, prompt: prompt, parameters: parameters),
                  let output = try? session.update(typed, cancelled: cancelled)
            else { return nil }
            generated = output
        }
        return finished(generated, context: context, scorer: scorer, allows: allows, cancelled: cancelled)
    }

    /// Whether `generate` rescores with the reranking model in lm mode (v1);
    /// task mode (v2) always rescores with its own LM scores.
    static let rescores = false

    /// Generates on the model queue (v2: task mode with self rescoring;
    /// v1: incremental lm mode reused across keystrokes), and reports on the
    /// main queue: the generated sentences that `allows` keeps, best first, or
    /// nil (cancelled, no model, nothing spelled).
    static func generate(keys: String, leftContext: String, request: ChineseCandidateRanking.Request,
                         allows: @escaping @Sendable (String) -> Bool,
                         completion: @escaping @MainActor ([Candidate]?) -> Void) {
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        JapaneseCandidateWorker.modelQueue.async {
            var result: [Candidate]?
            let stop = { request.isCancelled || storage.isSuspended }
            let context = VimeLanguageModel.sentenceContext(leftContext)
            if !stop(), let model = storage.chineseModel, let typed = ChinesePinyinKeys(keys),
               let generator = Storage.shared.generator(for: model) {
                switch model.decodingMode {
                case .task:
                    result = candidates(keys: keys, leftContext: leftContext, generator: generator,
                                        scorer: model, allows: allows, cancelled: stop)
                case .lm:
                    if let session = Storage.shared.session(context: context, model: model),
                       let generated = try? session.update(typed, cancelled: stop) {
                        result = finished(generated, context: context, scorer: rescores ? model : nil, allows: allows,
                                          cancelled: stop)
                    }
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(result) } }
        }
    }

    /// Transforms a simplified `decision` into display script (e.g. Traditional Chinese)
    /// on the model queue, deduplicating against `currentLeadDisplay` in the same script.
    /// Any candidate whose conversion fails (returns nil or empty) is dropped; if nothing
    /// remains, returns nil so simplified text never leaks in traditional mode.
    static func applyTransform(_ decision: Decision, currentLeadDisplay: String?,
                               transform: (String) -> String?) -> Decision? {
        var seen: Set<String> = []
        if let currentLeadDisplay, !currentLeadDisplay.isEmpty { seen.insert(currentLeadDisplay) }
        var converted: [Candidate] = []
        var leads = decision.leads
        for (index, candidate) in decision.candidates.enumerated() {
            guard let text = transform(candidate.text), !text.isEmpty, seen.insert(text).inserted else {
                if index == 0 { leads = false }
                continue
            }
            converted.append(Candidate(
                text: text,
                generationScore: candidate.generationScore,
                modelScore: candidate.modelScore,
                score: candidate.score
            ))
        }
        guard !converted.isEmpty else { return nil }
        return Decision(candidates: converted, leads: leads)
    }

    /// Runs v2 task-mode generation on the model queue, weighs its ranked candidates
    /// against `currentLead` (or surfaces them when `currentLead == nil`) in one
    /// batched LM call, applies an optional output `transform` (e.g. OpenCC) before
    /// hopping back, and delivers a placement decision on the main queue.
    /// Never records keystroke fallback latency.
    static func generateAndWeigh(
        keys: String,
        leftContext: String,
        personalContext: String? = nil,
        personalInput: String? = nil,
        currentLead: String?,
        currentLeadDisplay: String? = nil,
        leadProtected: Bool,
        rimeCandidates: [String] = [],
        wholePieces: Bool = false,
        request: ChineseCandidateRanking.Request,
        allows: @escaping @Sendable (String) -> Bool,
        transform: (@Sendable (String) -> String?)? = nil,
        completion: @escaping @MainActor (Decision?) -> Void
    ) {
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        JapaneseCandidateWorker.modelQueue.async {
            var decision: Decision?
            let stop = { request.isCancelled || storage.isSuspended }
            if !stop(), let model = storage.chineseModel, model.decodingMode == .task,
               let generator = Storage.shared.generator(for: model),
               // Input that reads as full syllables is searched as such, like
               // Rime: no lone initials (xianzai never as xian z ai).
               // Shuangpin keys: each piece one syllable whole (`wholePieces`).
               let typed = ChinesePinyinKeys(keys, wholeSyllables: isFullSyllables(keys), wholePieces: wholePieces) {
                let context = VimeLanguageModel.sentenceContext(leftContext)
                if let parts = try? ChineseConstrainedGeneration.taskPromptParts(
                       context: context, keys: plainKeys(keys), tokenizer: generator.tokenizer),
                   let output = try? ChineseConstrainedGeneration.generateTask(
                       model: generator.model, vocabulary: generator.vocabulary, lexicon: generator.lexicon,
                       keys: typed, contextPrefix: parts.contextPrefix, keySuffix: parts.keySuffix,
                       parameters: parameters, cancelled: stop) {
                    var convertedBySimplified: [String: String] = [:]
                    let allowed: [ChineseConstrainedGeneration.Result]
                    if let transform {
                        allowed = output.results.filter { result in
                            guard allows(result.text),
                                  let converted = transform(result.text), !converted.isEmpty,
                                  allows(converted) else { return false }
                            convertedBySimplified[result.text] = converted
                            return true
                        }
                    } else {
                        allowed = output.results.filter { allows($0.text) }
                    }
                    if !allowed.isEmpty, !stop(), tuning.unified, let currentLead,
                       tuning.unifiedFullSyllables || !isFullSyllables(keys) {
                        // Rime's candidates and the lead join the generated sentences.
                        var seen = Set(allowed.map(\.text))
                        let extras = ([currentLead] + rimeCandidates.prefix(tuning.rimePool)).filter { text in
                            guard seen.insert(text).inserted else { return false }
                            guard text != currentLead else { return true }
                            guard allows(text) else { return false }
                            if let transform {
                                guard let converted = transform(text), !converted.isEmpty, allows(converted) else { return false }
                                convertedBySimplified[text] = converted
                            }
                            return true
                        }
                        let scored = taskScores(extras, prompt: parts.contextPrefix + parts.keySuffix,
                                                generator: generator, cancelled: stop).compactMap { $0 }
                        let members = allowed + scored
                        if !stop(), let lm = try? model.scores(context: context, candidates: members.map(\.text), cancelled: stop),
                           lm.count == members.count, !stop() {
                            let cache = ChinesePersonalRankingCache.shared
                            let prevText = personalContext ?? leftContext
                            let inputKey = personalInput ?? keys
                            let pool = zip(members, lm).map { member, score in
                                Pooled(text: member.text, task: member.score,
                                       model: score + cache.adjustment(prevText: prevText, input: inputKey, candidate: member.text),
                                       tokens: member.tokens.count, rimeRank: rimeCandidates.firstIndex(of: member.text),
                                       generated: allowed.contains { $0.text == member.text })
                            }.filter { $0.model.isFinite && $0.task.isFinite }
                            let tolerated = tuning.toleranceGuard && PinyinSpellingCorrection.letterSpans(
                                of: currentLead, in: plainKeys(keys), lexicon: generator.lexicon) == nil
                            poolObserver?(pool, currentLead, leadProtected || tolerated)
                            if let raw = decide(pool: pool, currentLead: currentLead,
                                                leadProtected: leadProtected || tolerated, fullSyllables: isFullSyllables(keys)) {
                                decision = transform == nil ? raw
                                    : applyTransform(raw, currentLeadDisplay: currentLeadDisplay,
                                                     transform: { convertedBySimplified[$0] })
                            }
                        }
                    } else if !allowed.isEmpty, !stop() {
                        var textsToScore = allowed.map(\.text)
                        let existingLeadIndex = currentLead.flatMap { textsToScore.firstIndex(of: $0) }
                        let appendedLead = currentLead != nil && existingLeadIndex == nil
                        if appendedLead, let currentLead { textsToScore.append(currentLead) }

                        if let allScores = try? model.scores(context: context, candidates: textsToScore, cancelled: stop),
                           allScores.count == textsToScore.count, !stop() {
                            let cache = ChinesePersonalRankingCache.shared
                            let prevText = personalContext ?? leftContext
                            let inputKey = personalInput ?? keys
                            let adjustedScores = zip(textsToScore, allScores).map { text, score in
                                score + cache.adjustment(prevText: prevText, input: inputKey, candidate: text)
                            }
                            let modelScores = Array(adjustedScores.prefix(allowed.count))
                            let ranked = rescored(allowed, modelScores: modelScores)
                            let currentScore: Double? = existingLeadIndex.map { adjustedScores[$0] }
                                ?? (appendedLead ? adjustedScores.last : nil)
                            if let raw = decide(ranked: ranked, currentLead: currentLead,
                                                currentScore: currentScore, leadProtected: leadProtected) {
                                if transform != nil {
                                    decision = applyTransform(raw, currentLeadDisplay: currentLeadDisplay,
                                                              transform: { convertedBySimplified[$0] })
                                } else {
                                    decision = raw
                                }
                            }
                        }
                    }
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(decision) } }
        }
    }

    /// Nine-key: the digits stand for several letters each, so Rime's
    /// sentences miss the one meant about two times in five, and the task
    /// model cannot read them. At a pause the search spells the digits
    /// with whole syllables under the plain language model (lm mode), and
    /// its sentences join Rime's whole-input ones in one pool weighed by
    /// the language model after the context. Offline (12-05, 1,184 chat
    /// sentences, full pinyin typed as digits, with the message just sent as
    /// context): the sentence meant is among Rime's 60 % of the time, among
    /// the pool 80 %, and first 58–59 %.
    enum NineKey {
        /// Digit counts eligible.
        static let digits = 4...48
        /// Each place down Rime's whole-input candidates costs this much.
        static let rimePlace = 0.5
        /// A sentence both Rime and the search found gains this much
        /// (offline 0.5 beat 1.0 by about half a point top 1).
        static let agreement = 0.5
        /// Rime's whole-input candidates that join the pool.
        static let rimePool = 16
        /// Weight of the reading prior (`ChinesePinyinLexicon.readingPrior`):
        /// a digit run fits a rare reading as well as a common one, so a
        /// sentence read through rare readings is less likely what was meant
        /// (offline +1.2 to +1.5 points top 1).
        static let reading = 0.5
        /// The prior of a sentence no reading types the digits as.
        static let unread = -10.0

        /// Digits alone, or digits after syllables picked from the bar
        /// (xiong'486): picking one tells the search more, so it keeps going
        /// (offline +7 to +10 points top 1 after a pick). At least two digits
        /// stay to search, and the keys in all fit `digits`.
        static func wants(_ input: String) -> Bool {
            let segments = NineKeyPinyin.segments(input)
            guard case .digits(let tail)? = segments.last, tail.count >= 2,
                  segments.dropLast().allSatisfy({ if case .letters = $0 { true } else { false } }) else { return false }
            return digits.contains(input.filter { $0 != "'" && $0 != " " }.count)
        }

        struct Member: Equatable {
            let text: String
            let model: Double
            let total: Double
        }

        /// Each distinct sentence once, with its total: the model's score
        /// (`scores[text]`), less `rimePlace` per place among Rime's unless
        /// the search found it too, plus `agreement` when both found it, plus
        /// `reading` times its reading prior when `prior` is given. Rime's
        /// order first, then the search's.
        static func pool(rime: [String], generated: [String], scores: [String: Double],
                         prior: ((String) -> Double?)? = nil) -> [Member] {
            let found = Set(generated), known = Set(rime)
            func read(_ text: String) -> Double { prior.map { reading * ($0(text) ?? unread) } ?? 0 }
            var seen = Set<String>(), members: [Member] = []
            for (place, text) in rime.enumerated() where seen.insert(text).inserted {
                guard let model = scores[text], model.isFinite else { continue }
                // A sentence the search found as well is weighed as the search's:
                // Rime's place says nothing more once the model agrees.
                let agreed = found.contains(text)
                members.append(Member(text: text, model: model, total: model
                    - (agreed ? 0 : rimePlace * Double(place)) + (agreed ? agreement : 0) + read(text)))
            }
            for text in generated where seen.insert(text).inserted {
                guard let model = scores[text], model.isFinite else { continue }
                members.append(Member(text: text, model: model,
                                      total: model + (known.contains(text) ? agreement : 0) + read(text)))
            }
            return members
        }

        /// The best of the pool takes rank 1 when it beats the lead (never
        /// a protected one), else shows second; one more shows within
        /// `Tuning.secondaryMargin` of the better of the two. nil when the
        /// lead is not in the pool or nothing new shows.
        static func decide(pool: [Member], currentLead: String, leadProtected: Bool) -> Decision? {
            guard let lead = pool.first(where: { $0.text == currentLead }) else { return nil }
            let ranked = pool.enumerated().sorted { a, b in
                a.element.total != b.element.total ? a.element.total > b.element.total : a.offset < b.offset
            }.map(\.element)
            guard let top = ranked.first else { return nil }
            func candidate(_ member: Member) -> Candidate {
                Candidate(text: member.text, generationScore: member.total, modelScore: member.model, score: member.total)
            }
            var leads = false, picked: [Candidate] = [], seen: Set<String> = [currentLead]
            if top.text != currentLead, top.total > lead.total {
                leads = !leadProtected
                picked.append(candidate(top))
                seen.insert(top.text)
            }
            let reference = max(lead.total, top.total)
            for member in ranked where picked.count < maxShown {
                guard seen.insert(member.text).inserted, member.total - reference >= tuning.secondaryMargin else { continue }
                picked.append(candidate(member))
            }
            guard !picked.isEmpty else { return nil }
            return Decision(candidates: picked, leads: leads)
        }
    }

    /// The nine-key pause: searches `digits` (lm mode, whole syllables) on
    /// the model queue, weighs its sentences with Rime's (`NineKey.pool`)
    /// and reports the placement on the main queue; nil on any failure.
    static func generateAndWeighNineKey(
        digits: String,
        leftContext: String,
        personalContext: String? = nil,
        personalInput: String? = nil,
        currentLead: String,
        currentLeadDisplay: String? = nil,
        leadProtected: Bool,
        rimeCandidates: [String],
        request: ChineseCandidateRanking.Request,
        allows: @escaping @Sendable (String) -> Bool,
        transform: (@Sendable (String) -> String?)? = nil,
        completion: @escaping @MainActor (Decision?) -> Void
    ) {
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        JapaneseCandidateWorker.modelQueue.async {
            var decision: Decision?
            let stop = { request.isCancelled || storage.isSuspended }
            let context = VimeLanguageModel.sentenceContext(leftContext)
            if !stop(), let model = storage.chineseModel,
               let generator = Storage.shared.generator(for: model),
               let typed = ChinesePinyinKeys(nineKeyDigits: digits),
               // Kept while the context stays: a later pause runs only the new
               // digits, and one the deadline cut short goes on from where it stopped.
               let session = Storage.shared.session(context: context, model: model),
               let generated = try? session.update(typed, cancelled: stop), !stop() {
                var converted: [String: String] = [:]
                func admits(_ text: String) -> Bool {
                    guard allows(text) else { return false }
                    guard let transform else { return true }
                    guard let display = transform(text), !display.isEmpty, allows(display) else { return false }
                    converted[text] = display
                    return true
                }
                let searched = generated.map(\.text).filter(admits)
                let rime = Array(rimeCandidates.prefix(NineKey.rimePool)).filter { $0 == currentLead || admits($0) }
                if transform != nil, converted[currentLead] == nil, let display = transform?(currentLead) {
                    converted[currentLead] = display
                }
                var texts: [String] = []
                for text in rime + searched + [currentLead] where !texts.contains(text) { texts.append(text) }
                if !searched.isEmpty,
                   let lm = try? model.scores(context: context, candidates: texts, cancelled: stop),
                   lm.count == texts.count, !stop() {
                    let cache = ChinesePersonalRankingCache.shared
                    let prevText = personalContext ?? leftContext
                    let inputKey = personalInput ?? digits
                    var scores: [String: Double] = [:]
                    for (text, score) in zip(texts, lm) {
                        scores[text] = score + cache.adjustment(prevText: prevText, input: inputKey, candidate: text)
                    }
                    let lead = rime.contains(currentLead) ? rime : [currentLead] + rime
                    let pool = NineKey.pool(rime: lead, generated: searched, scores: scores) {
                        generator.lexicon.readingPrior($0, keys: typed)
                    }
                    if let raw = NineKey.decide(pool: pool, currentLead: currentLead, leadProtected: leadProtected) {
                        decision = transform == nil ? raw
                            : applyTransform(raw, currentLeadDisplay: currentLeadDisplay, transform: { converted[$0] })
                    }
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(decision) } }
        }
    }

    /// What the search needs on top of the Chinese model (whose package and
    /// tokenizer it uses): its usable tokens, the dictionary, and the search
    /// of the current context. Dropped with the model by
    /// `ChineseCandidateRanking.release()`, and rebuilt when the model is
    /// another instance. Model queue.
    final class Storage: @unchecked Sendable {
        static let shared = Storage()
        struct Generator {
            let mode: ChineseConstrainedGeneration.Mode
            let model: ChineseKVGenerator
            let tokenizer: VimeSentenceTokenizer
            let vocabulary: ChineseConstrainedGeneration.Vocabulary
            let lexicon: ChinesePinyinLexicon
        }
        private var cached: (owner: ObjectIdentifier, generator: Generator)?
        private var current: ChineseIncrementalGeneration<ChineseKVGenerator>?

        func generator(for model: ChineseLanguageModel) -> Generator? {
            dispatchPrecondition(condition: .onQueue(JapaneseCandidateWorker.modelQueue))
            if let cached, cached.owner == ObjectIdentifier(model) { return cached.generator }
            release()
            guard let generator = Self.generator(for: model) else { return nil }
            cached = (ObjectIdentifier(model), generator)
            return generator
        }

        /// The search's tokens and dictionary for `model`; nil without Rime's table.
        static func generator(for model: ChineseLanguageModel) -> Generator? {
            autoreleasepool {
                guard let lexicon = ChinesePinyinLexicon.bundled else { return nil }
                let vocabulary = ChineseConstrainedGeneration.Vocabulary(
                    tokenizer: model.tokenizer, size: model.batch.vocabularySize, lexicon: lexicon)
                return Generator(mode: model.decodingMode, model: ChineseKVGenerator(batch: model.batch),
                                 tokenizer: model.tokenizer, vocabulary: vocabulary, lexicon: lexicon)
            }
        }

        /// The search after `context`, kept while the context stays the same.
        func session(context: String, model: ChineseLanguageModel) -> ChineseIncrementalGeneration<ChineseKVGenerator>? {
            guard let generator = generator(for: model),
                  let prompt = try? ChineseConstrainedGeneration.prompt(.lm, context: context, keys: "",
                                                                        tokenizer: generator.tokenizer)
            else { return nil }
            if let current, current.prompt == prompt { return current }
            current = try? ChineseIncrementalGeneration(model: generator.model, vocabulary: generator.vocabulary,
                                                        lexicon: generator.lexicon, prompt: prompt, parameters: parameters)
            return current
        }

        func release() {
            dispatchPrecondition(condition: .onQueue(JapaneseCandidateWorker.modelQueue))
            cached = nil; current = nil
        }

        /// Keeps the tokens and dictionary; the next session starts from the prompt.
        func forgetSession() {
            dispatchPrecondition(condition: .onQueue(JapaneseCandidateWorker.modelQueue))
            current = nil
        }
    }
}
