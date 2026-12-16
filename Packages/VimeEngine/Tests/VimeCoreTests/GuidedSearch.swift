#if canImport(VimeNative)
import Foundation
@testable import VimeCore

/// Shadow decode. The model receives keys and native candidates, never the expected answer.
final class GuidedSearch: @unchecked Sendable {
    typealias Generation = ChineseSentenceGeneration
    typealias Search = ChineseConstrainedGeneration
    struct Output: Sendable {
        let generated: Set<String>
        let single, joint, fixed: Generation.Decision?
    }

    // Constructed and used only on modelQueue. No Rime table fallback.
    private let generator: Generation.Storage.Generator
    private let model: ChineseLanguageModel
    init?(lexicon: ChinesePinyinLexicon) {
        dispatchPrecondition(condition: .onQueue(JapaneseCandidateWorker.modelQueue))
        guard let model = JapaneseCandidateWorker.LanguageModelStorage.shared.chineseModel,
              model.decodingMode == .task else { return nil }
        self.model = model
        generator = .init(mode: model.decodingMode, model: ChineseKVGenerator(batch: model.batch),
                          tokenizer: model.tokenizer, vocabulary: Search.Vocabulary(
                            tokenizer: model.tokenizer, size: model.batch.vocabularySize, lexicon: lexicon),
                          lexicon: lexicon)
    }

    func decode(keys: String, lead: String, protected: Bool, originals: [String],
                deadline: TimeInterval) async throws -> Output? {
        try await withCheckedThrowingContinuation { continuation in
            JapaneseCandidateWorker.modelQueue.async {
                let stop = { ProcessInfo.processInfo.systemUptime >= deadline }
                do {
                    let output = try self.run(keys: keys, lead: lead, protected: protected,
                                              originals: originals, stop: stop)
                    continuation.resume(returning: stop() ? nil : output)
                } catch Search.Failure.unreachable {
                    continuation.resume(returning: nil)
                } catch {
                    if stop() { continuation.resume(returning: nil) }
                    else { continuation.resume(throwing: error) }
                }
            }
        }
    }

    private func run(keys: String, lead: String, protected: Bool, originals: [String],
                     stop: @escaping () -> Bool) throws -> Output? {
        let full = Generation.isFullSyllables(keys)
        guard !stop(), let typed = ChinesePinyinKeys(keys, wholeSyllables: full, wholePieces: false) else { return nil }
        let parts = try Search.taskPromptParts(context: "", keys: Generation.plainKeys(keys), tokenizer: generator.tokenizer)
        let output = try Search.generateTask(model: generator.model, vocabulary: generator.vocabulary,
            lexicon: generator.lexicon, keys: typed, contextPrefix: parts.contextPrefix, keySuffix: parts.keySuffix,
            parameters: Generation.parameters, cancelled: stop)
        let active = LearningExclusionPolicy.isActive()
        func allows(_ text: String) -> Bool {
            !PredictionBlocklist.shared.matches(text) &&
            LearningExclusionPolicy.allowsLearning(text, active: active, list: LearningExclusionList.shared)
        }
        let allowed = output.results.filter { allows($0.text) }
        let generated = Set(allowed.map(\.text))
        var seen = generated
        let extras = ([lead] + originals).filter { seen.insert($0).inserted && ($0 == lead || allows($0)) }
        let members = allowed + Generation.taskScores(extras, prompt: parts.contextPrefix + parts.keySuffix,
                                                       generator: generator, cancelled: stop).compactMap { $0 }
        guard !stop(), !members.isEmpty else { return nil }
        let lm = try model.scores(context: "", candidates: members.map(\.text), cancelled: stop)
        guard lm.count == members.count else { return nil }
        let pool = zip(members, lm).map { member, score in
            Generation.Pooled(text: member.text, task: member.score, model: score, tokens: member.tokens.count,
                              rimeRank: originals.firstIndex(of: member.text), generated: generated.contains(member.text))
        }.filter { $0.model.isFinite && $0.task.isFinite }
        let tolerated = PinyinSpellingCorrection.letterSpans(of: lead, in: Generation.plainKeys(keys),
                                                             lexicon: generator.lexicon) == nil
        func decide(_ subset: [Generation.Pooled]) -> Generation.Decision? {
            Generation.decide(pool: subset, currentLead: lead, leadProtected: protected || tolerated, fullSyllables: full)
        }
        return Output(generated: generated,
                      single: decide(pool.filter { $0.generated || $0.text == lead }),
                      joint: decide(pool),
                      fixed: decide(pool.filter { $0.rimeRank != nil || $0.text == lead }))
    }
}
#endif
