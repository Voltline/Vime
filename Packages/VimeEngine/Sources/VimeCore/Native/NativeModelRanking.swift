#if canImport(VimeNative)
import Foundation
import VimeNative

/// Scores a native ranking batch with the keyboard's own models, on the
/// model queue the old sessions use, and orders it as the old sessions did:
/// the dictionary order is the prior, each place further down costing
/// `placePenalty` log probability, and the model decides the rest.
///
/// The host adds the adjustments to its dictionary costs, about 1000 per
/// unit of log probability, so the 256 scale of Native/model/host_scorer.hpp
/// lets a common word keep a place the context clearly argues against
/// (县 over 先 for xian). Adjustments a whole step apart impose the order.
nonisolated enum NativeModelRanking {
    /// Scores that take longer than this are dropped; a later key cancels
    /// them sooner. Matches ChineseCandidateRanking.lateWindow.
    static let deadline: TimeInterval = ChineseCandidateRanking.lateWindow

    static func costs(for job: NativeRanking, japanese: Bool, context: String) async -> [Int32]? {
        let request = ChineseCandidateRanking.Request(deadline: ProcessInfo.processInfo.systemUptime + deadline)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                JapaneseCandidateWorker.modelQueue.async {
                    continuation.resume(returning: score(job, japanese: japanese, context: context, request: request))
                }
            }
        } onCancel: {
            request.cancel()
        }
    }

    /// nil when the model is cold (it loads for later keys), suspended or late.
    private static func score(_ job: NativeRanking, japanese: Bool, context: String,
                              request: ChineseCandidateRanking.Request) -> [Int32]? {
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        let warm = storage.isReady(for: japanese ? .japanese : .chinese)
        let cancelled = { request.isCancelled || storage.isSuspended }
        guard !cancelled(), job.candidates.count > 1 else { return nil }
        var values: [Double?]
        if japanese {
            guard let model = storage.japaneseV6Model, warm else { return nil }
            let reading = JapaneseLanguageModelV6.toHiragana(job.reading)
            guard let task = try? model.scoreTask(reading: reading, context: context, candidates: job.candidates,
                                                   cancelled: cancelled),
                  let lm = try? model.scoreLM(context: context, candidates: job.candidates, cancelled: cancelled),
                  task.count == job.candidates.count, lm.count == job.candidates.count else { return nil }
            values = zip(task, lm).map { task, lm in
                guard let task, let lm else { return nil }
                return task + JapaneseLanguageModelV6.rescoreWeight * lm
            }
            return adjustments(values, placePenalty: JapaneseLanguageModelV6.RerankStability.placePenalty)
        } else {
            guard let model = storage.chineseModel, warm,
                  let scores = try? model.scores(context: context, candidates: job.candidates, cancelled: cancelled),
                  scores.count == job.candidates.count else { return nil }
            values = mixedInputScores(scores, corrections: job.mixedCorrections, context: context)
        }
        guard !cancelled() else { return nil }
        return adjustments(values, placePenalty: ChineseCandidateRanking.placePenalty)
    }

    /// A frequent shorter word can outscore a deliberate abbreviation even
    /// with no context. Keep it available without promoting it on frequency alone.
    static func mixedInputScores(_ scores: [Double], corrections: UInt32, context: String) -> [Double] {
        guard corrections != 0, let lead = scores.first else { return scores }
        let margin = ChineseSentenceCorrection.leadMargin(partial: true)
        var result = scores
        for i in scores.indices where corrections & (1 << i) != 0 {
            if context.isEmpty || scores[i] - lead <= margin {
                result[i] = min(scores[i], lead)
            }
        }
        return result
    }

    /// One step per place: wider than any gap between two shown candidates.
    static let step: Int32 = 1_000_000

    /// Adjustments that put the candidates in the order of their score less
    /// `placePenalty` per place. Unscored candidates keep their order after
    /// the scored ones; nil when nothing was scored.
    static func adjustments(_ values: [Double?], placePenalty: Double) -> [Int32]? {
        guard values.contains(where: { $0?.isFinite == true }) else { return nil }
        let order = values.indices.sorted { a, b in
            func value(_ i: Int) -> Double? {
                values[i].flatMap { $0.isFinite ? $0 - placePenalty * Double(i) : nil }
            }
            switch (value(a), value(b)) {
            case let (x?, y?): return x != y ? x > y : a < b
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a < b
            }
        }
        var result = [Int32](repeating: 0, count: values.count)
        for (place, index) in order.enumerated() { result[index] = Int32(place) * step }
        return result
    }
}
#endif
