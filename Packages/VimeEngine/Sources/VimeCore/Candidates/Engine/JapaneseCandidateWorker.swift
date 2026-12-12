import Foundation
import os
import KanaKanjiConverterModule

/// Converter state stays on candidateQueue; the shared model and tokenizer stay
/// on modelQueue. Only immutable request snapshots cross between the two.
@MainActor
public final class JapaneseCandidateWorker {
    static var isLanguageModelSuspendedForMemoryPressure: Bool { LanguageModelStorage.shared.isSuspended }
    // Neural ranking can participate before the first display, but never hold
    // dictionary candidates behind a cold model or an unbounded scoring request.
    // Give contextual disambiguation enough time for multiple complete scores;
    // first publication still freezes order for the current composition revision.
    nonisolated(unsafe) static var initialRankingWindow: TimeInterval = 0.060
    nonisolated static let initialRankingCandidateLimit = 8
    /// Early corrections must leave time to reach the main queue before the
    /// first display's deadline.
    nonisolated static let correctionPublicationMargin: TimeInterval = 0.008

    nonisolated struct ResourceState: Equatable, Sendable {
        let engineLoaded: Bool
        let modelLoaded: Bool
        let modelSuspendedForMemoryPressure: Bool
        let modelLoadCount: Int
    }
    nonisolated static let candidateQueue = DispatchQueue(
        label: "com.Voltline.Vime.candidates", qos: .userInitiated, autoreleaseFrequency: .workItem)
    /// Shared by every worker: one model, with serialized Core ML/tokenizer use.
    /// Internal visibility also allows deterministic queue-isolation tests.
    nonisolated static let modelQueue = DispatchQueue(
        label: "com.Voltline.Vime.languageModel", qos: .userInitiated, autoreleaseFrequency: .workItem)
    /// The keyboard's one language model. The extension cannot hold the
    /// Japanese and Chinese models together, so asking for the other language
    /// releases the loaded one first.
    public nonisolated final class LanguageModelStorage: @unchecked Sendable {
        enum Language: Sendable { case japanese, chinese }
        public static let shared = LanguageModelStorage()
        /// Overridden by `VimeTestEnvironment` so unit tests load keyboard-extension-only
        /// model packages from the test bundle instead of the host app's `Bundle.main`.
        nonisolated(unsafe) static var testBundle: Bundle?
        // Readiness and the pressure gate cross queues; model access remains
        // confined to modelQueue. Never wait for cold initialization to publish.
        private let lock = NSLock()
        private var suspended = false
        private var handledRetryID: String?
        private var readyLanguage: Language?
        var isSuspended: Bool { lock.lock(); defer { lock.unlock() }; return suspended }
        /// The Japanese model is loaded and usable.
        var isReady: Bool { isReady(for: .japanese) }
        func isReady(for language: Language) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return readyLanguage == language && !suspended
        }
        /// When memory pressure last suspended the model (system uptime).
        private var suspendedAt: TimeInterval?
        /// Warnings in a row, each within `pressureWindow` of the one before;
        /// every one doubles the wait before the model comes back.
        private var pressureStreak = 0
        private var lastPressureAt: TimeInterval?
        func setSuspended(_ value: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
            lock.lock()
            suspended = value; suspendedAt = value ? now : nil
            if value {
                let recent = lastPressureAt.map { now - $0 < Self.pressureWindow } ?? false
                pressureStreak = recent ? pressureStreak + 1 : 1
                lastPressureAt = now
            }
            lock.unlock()
            KeyboardExtensionStatus.update { $0.modelPaused = value }
        }
        /// A pressure pause lasts 15 s, then 30 s, 60 s… up to five minutes
        /// while warnings keep coming; ten quiet minutes start over. The
        /// extension must also have `resumeMemory` left before the model
        /// comes back, so a phone that stays short does not reload it into
        /// the next warning.
        public static let resumeDelays: [TimeInterval] = [15, 30, 60, 120, 300]
        static let pressureWindow: TimeInterval = 600
        static let resumeMemory = 96 << 20
        /// The wait for the current pause.
        var resumeDelay: TimeInterval {
            lock.lock(); defer { lock.unlock() }
            return Self.resumeDelays[min(max(pressureStreak, 1), Self.resumeDelays.count) - 1]
        }
        /// Seconds until the current pause may lift; nil when there is none.
        public func resumeWait(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval? {
            let delay = resumeDelay
            lock.lock(); defer { lock.unlock() }
            guard suspended, let since = suspendedAt else { return nil }
            return max(0, since + delay - now)
        }
        /// Lifts a pressure pause once its wait is over and `available`
        /// (bytes; 0 where the system sets no limit) is at least
        /// `resumeMemory`. The model then loads with the next request, with
        /// no notice: the dictionary covered the gap. True when it lifted.
        @discardableResult
        public func resumeAfterPressure() -> Bool { resumeAfterPressure(available: ProcessMemory.available()) }

        func resumeAfterPressure(now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                                 available: Int = ProcessMemory.available()) -> Bool {
            let delay = resumeDelay
            lock.lock()
            guard suspended, let since = suspendedAt, now - since >= delay,
                  available == 0 || available >= Self.resumeMemory
            else { lock.unlock(); return false }
            suspended = false; suspendedAt = nil
            lock.unlock()
            KeyboardExtensionStatus.update { $0.modelPaused = false }
            return true
        }
        func retry(requestID: String) -> Bool {
            lock.lock()
            guard requestID != handledRetryID else { lock.unlock(); return false }
            handledRetryID = requestID
            suspended = false; suspendedAt = nil
            lock.unlock()
            KeyboardExtensionStatus.update { $0.modelPaused = false }
            return true
        }
        private var loadedChineseVersion: ChineseLanguageModel.Version?
        private var loadedJapaneseVersion: JapaneseLanguageModelV6.Version?
        var chineseModelVersion: ChineseLanguageModel.Version? {
            lock.lock(); defer { lock.unlock() }
            return readyLanguage == .chinese ? loadedChineseVersion : nil
        }
        var japaneseModelVersion: JapaneseLanguageModelV6.Version? {
            lock.lock(); defer { lock.unlock() }
            return readyLanguage == .japanese ? loadedJapaneseVersion : nil
        }
        private func setReady(_ value: Language?, chineseVersion: ChineseLanguageModel.Version? = nil,
                              japaneseVersion: JapaneseLanguageModelV6.Version? = nil) {
            lock.lock()
            readyLanguage = value
            loadedChineseVersion = value == .chinese ? chineseVersion : nil
            loadedJapaneseVersion = value == .japanese ? japaneseVersion : nil
            lock.unlock()
        }
        private var cachedModel: VimeLanguageModel?
        private var cachedJapaneseV6: JapaneseLanguageModelV6?
        private var cachedChinese: ChineseLanguageModel?
        private var cachedLanguage: Language = .japanese
        private var attempted = false
        private var loadCount = 0
        func release() {
            dispatchPrecondition(condition: .onQueue(JapaneseCandidateWorker.modelQueue))
            setReady(nil)
            cachedModel = nil; cachedJapaneseV6 = nil; cachedChinese = nil; attempted = false
        }
        /// Releases the model only when it is `language`'s.
        func release(_ language: Language) {
            dispatchPrecondition(condition: .onQueue(JapaneseCandidateWorker.modelQueue))
            if cachedLanguage == language { release() }
        }
        func resourceState(engineLoaded: Bool) -> ResourceState {
            dispatchPrecondition(condition: .onQueue(JapaneseCandidateWorker.modelQueue))
            return ResourceState(engineLoaded: engineLoaded,
                modelLoaded: (cachedModel != nil || cachedJapaneseV6 != nil) && cachedLanguage == .japanese,
                modelSuspendedForMemoryPressure: isSuspended, modelLoadCount: loadCount)
        }
        /// The Japanese V4.2 model (when V4.2 is active or fell back to).
        var model: VimeLanguageModel? {
            load(.japanese)
            return isSuspended ? nil : cachedModel
        }
        /// The Japanese V6 (`vimeml-ja-v6-20m`) model (when V6 is active).
        var japaneseV6Model: JapaneseLanguageModelV6? {
            load(.japanese)
            return isSuspended ? nil : cachedJapaneseV6
        }
        /// The Chinese model.
        var chineseModel: ChineseLanguageModel? {
            load(.chinese)
            return isSuspended ? nil : cachedChinese
        }
        /// Uses `model` as the loaded Chinese model, for tests, whose bundle
        /// carries the model the keyboard's main bundle would.
        func useChinese(_ model: ChineseLanguageModel) {
            dispatchPrecondition(condition: .onQueue(JapaneseCandidateWorker.modelQueue))
            release()
            cachedLanguage = .chinese
            attempted = true
            cachedChinese = model
            setReady(.chinese, chineseVersion: model.version)
        }
        private func load(_ language: Language) {
            dispatchPrecondition(condition: .onQueue(JapaneseCandidateWorker.modelQueue))
            guard !isSuspended else { return }
            if language != cachedLanguage {
                release()
                cachedLanguage = language
            }
            if language == .japanese, let loadedVersion = japaneseModelVersion,
               loadedVersion != JapaneseLanguageModelV6.configuredVersion {
                release()
                cachedLanguage = .japanese
            }
            if language == .chinese, let loaded = cachedChinese, loaded.version != ChineseLanguageModel.effectiveVersion {
                release()
                ChineseSentenceGeneration.Storage.shared.release()
                cachedLanguage = .chinese
            }
            guard !attempted else { return }
            attempted = true
            let log = Logger(subsystem: "com.Voltline.Vime", category: "LanguageModel")
            let started = ProcessInfo.processInfo.systemUptime
            do {
                let resourceBundle = Self.testBundle ?? .main
                var japaneseV6: JapaneseLanguageModelV6?, chinese: ChineseLanguageModel?
                try autoreleasepool {
                    switch language {
                    case .japanese:
                        japaneseV6 = try JapaneseLanguageModelV6(bundle: resourceBundle, preload: true)
                    case .chinese:
                        chinese = try ChineseLanguageModel(bundle: resourceBundle, version: .v2, preload: true)
                    }
                }
                let version = japaneseV6?.modelVersion ?? chinese?.modelVersion ?? ""
                loadCount += 1
                let milliseconds = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
                VimeExtensionAudit.recordModelLoad(version: version, milliseconds: milliseconds)
                log.notice("Model \(version, privacy: .public) loaded in \(milliseconds) ms; footprint \(VimeLanguageModel.footprintMB()) MB")
                // A warning received during synchronous loading must not
                // publish the new model or start its first prediction.
                guard !isSuspended else { return }
                cachedModel = nil; cachedJapaneseV6 = japaneseV6; cachedChinese = chinese
                let jaVersion: JapaneseLanguageModelV6.Version? = japaneseV6 != nil ? .v6 : nil
                setReady(language, chineseVersion: chinese?.version, japaneseVersion: jaVersion)
                KeyboardExtensionStatus.update { $0.modelVersion = version; $0.modelPaused = false }
            } catch {
                log.error("Model unavailable (\(String(describing: error), privacy: .public)); retaining dictionary candidates.")
            }
        }
    }
    private nonisolated final class Storage: @unchecked Sendable {
        private var cachedEngine: JapaneseCandidateEngine?
        private let resetRequests: KeyboardLearningResetRequests?
        private var observedResetID: String?
        private func discardStaleLearning() {
            let requested = resetRequests.map { [$0.requestID, $0.japanese.requestID].map { $0 ?? "" }.joined(separator: "|") }
            if requested != observedResetID {
                // Do not flush a converter holding pre-reset native memory.
                cachedEngine = nil
                observedResetID = requested
            }
        }
        var engineLoaded: Bool { cachedEngine != nil }
        func handleMemoryPressure() {
            cachedEngine?.discardTransientCaches()
        }
        func releaseInactiveResources() {
            // Persist before dropping the converter, dictionary and every
            // session lattice, even if UIKit keeps the hidden controller alive.
            resetCachedEngine(preservingContext: false)
            cachedEngine = nil
        }
        let memoryDirectoryURL: URL?
        let permitsLearning: Bool
        init(memoryDirectoryURL: URL?, resetRequests: KeyboardLearningResetRequests?, permitsLearning: Bool) {
            self.permitsLearning = permitsLearning
            self.memoryDirectoryURL = memoryDirectoryURL
            self.resetRequests = resetRequests
            observedResetID = resetRequests.map { [$0.requestID, $0.japanese.requestID].map { $0 ?? "" }.joined(separator: "|") }
        }
        var engine: JapaneseCandidateEngine {
            discardStaleLearning()
            if let resetRequests {
                // Everything, or Japanese alone: either clears the same stores.
                let pending = [resetRequests, resetRequests.japanese].compactMap { requests in
                    requests.requestID.flatMap { $0 != requests.completedID ? (requests, $0) : nil }
                }
                if !pending.isEmpty {
                    let fresh = JapaneseCandidateEngine(memoryDirectoryURL: memoryDirectoryURL, learningEnabled: true)
                    // Clear both native conversion memory and Vime's preferences.
                    // Failed persistence leaves the request pending for a later retry.
                    if fresh.clearLearning() {
                        for (requests, id) in pending { requests.complete(id) }
                        resetRequests.removeJapaneseForgets(resetRequests.japaneseForgets)
                    }
                    cachedEngine = fresh
                }
            }
            let engine = cachedEngine ?? JapaneseCandidateEngine(memoryDirectoryURL: memoryDirectoryURL, learningEnabled: permitsLearning)
            cachedEngine = engine
            if let resetRequests {
                let forgets = resetRequests.japaneseForgets
                if !forgets.isEmpty { engine.forgetLearned(forgets); resetRequests.removeJapaneseForgets(forgets) }
            }
            return engine
        }
        // Reset/teardown of an unused keyboard must not initialize dictionaries
        // or learning storage merely to clear/flush an empty session.
        func resetCachedEngine(preservingContext: Bool) {
            discardStaleLearning()
            cachedEngine?.reset(preservingContext: preservingContext)
            flushCachedLearning()
        }
        func flushCachedLearning() {
            discardStaleLearning()
            cachedEngine?.flushLearning()
        }
    }
    /// Captured across pipeline hops, but only read or mutated on modelQueue.
    /// The converter queue personalizes scored values, never the mutable cache.
    private nonisolated final class SuggestionScoring: @unchecked Sendable {
        private let scoreCache = VimeLanguageModel.SuggestionScoreCache()
        var cache: VimeLanguageModel.SuggestionScoreCache {
            dispatchPrecondition(condition: .onQueue(JapaneseCandidateWorker.modelQueue))
            return scoreCache
        }
    }
    private nonisolated final class Request: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var initiallyPublished = false
        private var refinement: [CandidateSnapshot]?
        private var correction: [CandidateSnapshot]?
        private var modelPending = false
        private var correctionPending = false
        private var correctionSettled = false
        private let startedAt: TimeInterval?
        private let trace: CandidatePipelineTrace?
        init(startedAt: TimeInterval? = nil, trace: CandidatePipelineTrace? = nil) {
            self.startedAt = startedAt; self.trace = trace
        }
        func cancel() {
            lock.lock()
            let unpublished = !cancelled && !initiallyPublished
            cancelled = true; refinement = nil; correction = nil
            lock.unlock()
            if unpublished {
                trace?.cancelBeforePublication()
                KeyboardPerformance.record(.candidateRequestCancelled, since: startedAt)
            }
        }
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
        func refine(_ values: [CandidateSnapshot], before deadline: TimeInterval) {
            lock.lock(); defer { lock.unlock() }
            guard !cancelled, !initiallyPublished, ProcessInfo.processInfo.systemUptime < deadline else { return }
            refinement = values
            trace?.record(.publicationReady, values: values)
        }
        /// The first display waits for both the model and the correction search,
        /// never past its deadline.
        func expectEarlyWork(model: Bool, correction: Bool) {
            lock.lock(); modelPending = model; correctionPending = correction; lock.unlock()
        }
        /// True when nothing else holds the first display.
        func finishModel() -> Bool {
            lock.lock(); defer { lock.unlock() }
            modelPending = false
            return !correctionPending
        }
        func finishCorrection(_ values: [CandidateSnapshot]?, settled: Bool, before deadline: TimeInterval) -> Bool {
            lock.lock(); defer { lock.unlock() }
            correctionPending = false
            guard !cancelled, !initiallyPublished, ProcessInfo.processInfo.systemUptime < deadline else { return false }
            correction = values; correctionSettled = settled
            return !modelPending
        }
        /// The first display already holds a complete correction search.
        var correctionsSettled: Bool { lock.lock(); defer { lock.unlock() }; return initiallyPublished && correctionSettled }
        private var published: [CandidateSnapshot]?
        var publishedSnapshots: [CandidateSnapshot]? { lock.lock(); defer { lock.unlock() }; return published }
        func claimInitialPublication(fallback: [CandidateSnapshot], deadline: TimeInterval) -> [CandidateSnapshot]? {
            lock.lock(); defer { lock.unlock() }
            guard !cancelled, !initiallyPublished else { return nil }
            initiallyPublished = true
            defer { refinement = nil }
            if let refinement, let startedAt {
                KeyboardPerformance.record(.candidateModelUsed, since: startedAt)
                if refinement.map(\.presentation) != fallback.map(\.presentation) {
                    KeyboardPerformance.record(.candidateModelOrderChanged, since: startedAt)
                }
            }
            defer { correction = nil }
            var result = refinement ?? fallback
            if let correction { result = CandidateCorrectionPolicy.inserting(correction, into: result) }
            if refinement == nil, ProcessInfo.processInfo.systemUptime >= deadline { trace?.expireModelWindow() }
            trace?.published(result, modelUsed: refinement != nil)
            published = result
            return result
        }
    }
    // Drain Foundation/Core ML temporaries at every request, including cancelled
    // work, instead of relying on the long-lived queue's inherited pool policy
    private let queue = JapaneseCandidateWorker.candidateQueue
    private let storage: Storage
    init(memoryDirectoryURL: URL? = nil, resetRequests: KeyboardLearningResetRequests? = nil, permitsLearning: Bool = true) {
        let requests = resetRequests ?? (memoryDirectoryURL == nil ? KeyboardLearningResetRequests() : nil)
        storage = Storage(memoryDirectoryURL: memoryDirectoryURL,
            resetRequests: permitsLearning ? requests : nil, permitsLearning: permitsLearning)
    }
    private var pending: Request?
    private var preparation: Request?
    /// The view supplies immutable presentation work, keeping UIKit/font policy
    /// out of the converter. Invoked off-main before publishing a first screen.
    var prepareCandidatePresentation: (@Sendable (CandidatePresentation, Bool) -> Void)?

    /// A Roman letter followed by kana: unconverted residue, not a pending syllable.
    nonisolated static func hasStrayLetter(_ reading: String) -> Bool {
        reading.reversed().drop { $0.isASCII }.contains { $0.isASCII && $0.isLetter }
    }

    private nonisolated static func preparePresentations(_ values: [CandidatePresentation], request: Request,
        prepare: @Sendable (CandidatePresentation, Bool) -> Void) -> Bool {
        let started = KeyboardPerformance.start()
        defer { KeyboardPerformance.record(.candidatePresentationPreparation, since: started) }
        for (index, value) in values.enumerated() {
            guard !request.isCancelled else { return false }
            prepare(value, index == 0)
        }
        return !request.isCancelled
    }

    /// Called only when a keyboard becomes visible. Hidden/unused controllers
    /// keep no converter, and queued preparation is cancelled during teardown.
    func prepareForInput() {
        cancelPreparation()
        let request = Request()
        preparation = request
        let storage = self.storage
        queue.async {
            guard !request.isCancelled else { return }
            let engine = storage.engine
            guard !request.isCancelled else { return }
            engine.prepareForInput()
        }
    }

    private func cancelPreparation() {
        preparation?.cancel()
        preparation = nil
    }

    /// Delay after the last keystroke before V6 runs background constrained generation.
    nonisolated static let generationPauseDelay: TimeInterval = 0.22

    func candidates(for composing: ComposingText, katakana: Bool, revision: Int, leftContext: String?, continuity: CandidateContinuity?,
                    ranking: CandidateRankingMode = .languageModel, conversionLength: Int? = nil, expanded: Bool = false,
                    trace: CandidatePipelineTrace? = nil,
                    onPauseMerge: (@MainActor @Sendable ([CandidateSnapshot]) -> Void)? = nil,
                    completion: @escaping @MainActor @Sendable ([CandidateSnapshot], TimeInterval?, Bool) -> Void) {
        pending?.cancel()
        // The budget includes queueing, context reconciliation and dictionary
        // work, even when performance instrumentation is disabled.
        let initialDeadline = ProcessInfo.processInfo.systemUptime + Self.initialRankingWindow
        let requestStartedAt = KeyboardPerformance.start()
        let request = Request(startedAt: requestStartedAt, trace: trace)
        pending = request
        let storage = self.storage
        let queue = self.queue
        let preparePresentation = prepareCandidatePresentation
        let prepare: @Sendable ([CandidateSnapshot]) -> Bool = { values in
            guard let preparePresentation else { return !request.isCancelled }
            return Self.preparePresentations(values.prefix(expanded ? 40 : 20).map(\.presentation),
                request: request, prepare: preparePresentation)
        }
        queue.async {
            KeyboardPerformance.record(.candidateQueueWait, since: requestStartedAt)
            guard !request.isCancelled else { return }
            // Resolve the engine once: each access checks the shared reset request.
            let engine = storage.engine
            engine.reconcileContext(leftContext)
            guard !request.isCancelled else { return }
            engine.seedContinuity(continuity)
            let computeStartedAt = KeyboardPerformance.start()
            let values = engine.candidates(for: composing, katakana: katakana, revision: revision,
                includeCorrections: false, conversionLength: conversionLength, trace: trace, cancelled: { request.isCancelled })
            KeyboardPerformance.record(.candidateCompute, since: computeStartedAt)
            let presentationStartedAt = KeyboardPerformance.start()
            guard prepare(values) else { return }
            let presentationFinishedAt = KeyboardPerformance.start()
            KeyboardPerformance.record(.candidateRequestToResult, since: requestStartedAt)
            let readyAt = KeyboardPerformance.start()
            guard !request.isCancelled else { return }
            let sentence = VimeLanguageModel.sentenceContext(leftContext ?? "")
            // BOS is also a valid model context. Personal leaders and explicit
            // script choices retain the same protection at sentence start.
            let neuralRanking = ranking == .languageModel && !LanguageModelStorage.shared.isSuspended
                && CandidateCompetitionPolicy.plan(values, katakana: katakana, maximumCandidates: Self.initialRankingCandidateLimit).slots.count > 1
            let waitForRanking = neuralRanking && LanguageModelStorage.shared.isReady
                && ProcessInfo.processInfo.systemUptime < initialDeadline
            if let trace {
                let eligible = VimeLanguageModel.rerankingSlots(values, katakana: katakana)
                let plan = CandidateCompetitionPolicy.plan(values, katakana: katakana,
                    maximumCandidates: Self.initialRankingCandidateLimit)
                trace.record(.eligible, values: eligible.map { values[$0] })
                trace.record(.planned, values: plan.slots.map { values[$0] })
                let gate: CandidatePipelineTrace.ModelGate
                if ranking != .languageModel { gate = .engineMode }
                else if katakana { gate = .katakana }
                else if LanguageModelStorage.shared.isSuspended { gate = .memoryPressure }
                else if eligible.count < 2 { gate = .insufficientCandidates }
                else if plan.slots.isEmpty { gate = .personalLeader }
                else if !LanguageModelStorage.shared.isReady { gate = .coldModel }
                else if !waitForRanking { gate = .deadlineExpired }
                else { gate = .ready }
                trace.setModelGate(gate)
            }
            if neuralRanking {
                KeyboardPerformance.record(.candidateModelEligible, since: requestStartedAt)
                if waitForRanking {
                    KeyboardPerformance.record(.candidateModelWindowAvailable, since: requestStartedAt)
                } else if LanguageModelStorage.shared.isReady, let presentationStartedAt, let presentationFinishedAt,
                          presentationStartedAt < initialDeadline,
                          presentationFinishedAt >= initialDeadline {
                    KeyboardPerformance.record(.candidateModelInitialPreparationExpired, since: requestStartedAt)
                }
            }
            // Both the timer and model completion enter this gate on MainActor.
            // Supplementary work starts only after the initial publication, so
            // fast corrections cannot arrive too early and be discarded.
            let publishInitial: @MainActor @Sendable (TimeInterval?) -> Void = { resultReadyAt in
                guard let result = request.claimInitialPublication(fallback: values, deadline: initialDeadline) else { return }
                completion(result, resultReadyAt, false)
                let supplementaryQueuedAt = KeyboardPerformance.start()
                queue.async {
                    KeyboardPerformance.record(.supplementaryQueueWait, since: supplementaryQueuedAt)
                    guard !request.isCancelled else { return }
                    let engine = storage.engine
                    let formatted = expanded
                        ? engine.addingWidthCandidates(to: values, for: composing, katakana: katakana,
                            revision: revision, conversionLength: conversionLength, cancelled: { request.isCancelled }) : values
                    let enriched = expanded && conversionLength == nil
                        ? engine.addingPrefixCandidates(to: formatted, for: composing, katakana: katakana,
                            revision: revision, cancelled: { request.isCancelled }) : formatted
                    guard !request.isCancelled else { return }
                    // Publish prefix/format choices separately from the slower
                    // correction search, retaining their native consumption payloads.
                    if enriched.map(\.presentation) != values.map(\.presentation) {
                        guard prepare(enriched) else { return }
                        let readyAt = KeyboardPerformance.start()
                        DispatchQueue.main.async {
                            if !request.isCancelled {
                                trace?.record(.supplementary, values: enriched)
                                completion(enriched, readyAt, true)
                            }
                        }
                    }
                    guard conversionLength == nil, !request.correctionsSettled else { return }
                    let correctionStartedAt = KeyboardPerformance.start()
                    let corrected = engine.addingCorrections(to: enriched, for: composing, katakana: katakana,
                        revision: revision, cancelled: { request.isCancelled })
                    KeyboardPerformance.record(.correctionCompute, since: correctionStartedAt)
                    guard !request.isCancelled, corrected.map(\.presentation) != enriched.map(\.presentation) else { return }
                    guard prepare(corrected) else { return }
                    KeyboardPerformance.record(.correctionRequestToResult, since: requestStartedAt)
                    let readyAt = KeyboardPerformance.start()
                    DispatchQueue.main.async {
                        if !request.isCancelled {
                            trace?.record(.supplementary, values: corrected)
                            completion(corrected, readyAt, true)
                        }
                    }
                }
            }
            // A stray letter inside the reading (らlめん) cannot be what the
            // user meant, so its correction may hold the first display too.
            let correctEarly = conversionLength == nil && (waitForRanking || Self.hasStrayLetter(composing.convertTarget))
            if waitForRanking || correctEarly {
                request.expectEarlyWork(model: waitForRanking, correction: correctEarly)
                let remaining = max(0, initialDeadline - ProcessInfo.processInfo.systemUptime)
                DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { publishInitial(readyAt) }
            } else {
                DispatchQueue.main.async { publishInitial(readyAt) }
            }
            if neuralRanking {
                let modelQueuedAt = KeyboardPerformance.start()
                let reading = JapaneseLanguageModelV6.toHiragana(composing.convertTarget)
                let originalInputCount = composing.input.count
                Self.modelQueue.async {
                    KeyboardPerformance.record(.modelQueueWait, since: modelQueuedAt)
                    guard !request.isCancelled, !LanguageModelStorage.shared.isSuspended else { return }
                    // Cold work warms later requests while this one's dictionary
                    // list is already visible. Expired warm work never predicts.
                    if LanguageModelStorage.shared.isReady,
                       !waitForRanking || ProcessInfo.processInfo.systemUptime >= initialDeadline {
                        if waitForRanking { trace?.setModelGate(.deadlineExpired) }
                        return
                    }
                    let v6Model = LanguageModelStorage.shared.japaneseV6Model
                    let v42Model = v6Model == nil ? LanguageModelStorage.shared.model : nil
                    if v6Model == nil && v42Model == nil { trace?.setModelGate(.modelUnavailable) }
                    guard waitForRanking, !request.isCancelled,
                          ProcessInfo.processInfo.systemUptime < initialDeadline else { return }
                    KeyboardPerformance.record(.candidateModelScoringStarted, since: requestStartedAt)
                    if let v6Model, conversionLength == nil, !katakana, !reading.isEmpty {
                        let reordered = Self.rerankWithV6(values, reading: reading, context: sentence,
                                                          continuity: continuity, model: v6Model,
                                                          cancelled: {
                            request.isCancelled || LanguageModelStorage.shared.isSuspended
                                || ProcessInfo.processInfo.systemUptime >= initialDeadline
                        })
                        if let reordered, !request.isCancelled, ProcessInfo.processInfo.systemUptime < initialDeadline {
                            KeyboardPerformance.record(.candidateModelRefinementReady, since: requestStartedAt)
                            if prepare(reordered) {
                                if ProcessInfo.processInfo.systemUptime >= initialDeadline {
                                    KeyboardPerformance.record(.candidateModelRefinementPreparationExpired, since: requestStartedAt)
                                }
                                request.refine(reordered, before: initialDeadline)
                            }
                        }
                        let rankedReadyAt = KeyboardPerformance.start()
                        if request.finishModel() { DispatchQueue.main.async { publishInitial(rankedReadyAt) } }
                        if let onPauseMerge, !request.isCancelled,
                           JapaneseLanguageModelV6.PausePolicy.wants(reading) {
                            DispatchQueue.main.asyncAfter(deadline: .now() + Self.generationPauseDelay) {
                                guard !request.isCancelled, !LanguageModelStorage.shared.isSuspended,
                                      let displayed = request.publishedSnapshots, !displayed.isEmpty else { return }
                                Self.modelQueue.async {
                                    guard !request.isCancelled, !LanguageModelStorage.shared.isSuspended,
                                          let activeV6 = LanguageModelStorage.shared.japaneseV6Model else { return }
                                    guard let updated = Self.applyPauseGenerationWithV6(
                                        displayed, reading: reading, context: sentence, revision: revision,
                                        originalInputCount: originalInputCount, model: activeV6,
                                        cancelled: { request.isCancelled || LanguageModelStorage.shared.isSuspended }
                                    ), !request.isCancelled, prepare(updated) else { return }
                                    DispatchQueue.main.async {
                                        if !request.isCancelled { onPauseMerge(updated) }
                                    }
                                }
                            }
                        }
                        return
                    }
                    _ = v42Model?.rerank(values, context: sentence,
                        katakana: katakana, maximumCandidates: Self.initialRankingCandidateLimit, trace: trace, onRefinement: {
                            guard !request.isCancelled, ProcessInfo.processInfo.systemUptime < initialDeadline else { return }
                            KeyboardPerformance.record(.candidateModelRefinementReady, since: requestStartedAt)
                            guard prepare($0) else { return }
                            if ProcessInfo.processInfo.systemUptime >= initialDeadline {
                                KeyboardPerformance.record(.candidateModelRefinementPreparationExpired, since: requestStartedAt)
                            }
                            request.refine($0, before: initialDeadline)
                        }, cancelled: {
                            request.isCancelled || LanguageModelStorage.shared.isSuspended
                                || ProcessInfo.processInfo.systemUptime >= initialDeadline
                        }) ?? values
                    let rankedReadyAt = KeyboardPerformance.start()
                    if request.finishModel() { DispatchQueue.main.async { publishInitial(rankedReadyAt) } }
                }
            }
            // The first display already waits for the model. Spend that wait on
            // the correction search, so a confident correction is ranked among
            // the literal choices instead of appended after them once visible.
            guard correctEarly else { return }
            let correctionStartedAt = KeyboardPerformance.start()
            let corrected = engine.addingCorrections(to: values, for: composing, katakana: katakana, revision: revision,
                cancelled: { request.isCancelled }, deadline: initialDeadline - Self.correctionPublicationMargin)
            KeyboardPerformance.record(.correctionCompute, since: correctionStartedAt)
            let metrics = engine.lastCorrectionMetrics
            let changed = corrected.map(\.presentation) != values.map(\.presentation)
            guard !request.isCancelled, !changed || prepare(corrected) else { return }
            if request.finishCorrection(changed ? corrected : nil, settled: !metrics.budgetExhausted && !metrics.cancelled,
                                        before: initialDeadline) {
                let correctedReadyAt = KeyboardPerformance.start()
                DispatchQueue.main.async { publishInitial(correctedReadyAt) }
            }
        }
    }

    /// Native-first prediction. Model generation/scoring uses its own queue;
    /// personalization returns to the converter queue without blocking either.
    func suggestions(prompt: String, leftContext: String, useLanguageModel: Bool,
                     completion: @escaping @MainActor @Sendable ([NextWordSuggestion]) -> Void) {
        pending?.cancel()
        let request = Request()
        pending = request
        let storage = self.storage
        let preparePresentation = prepareCandidatePresentation
        let prepare: @Sendable ([NextWordSuggestion]) -> Bool = { values in
            guard let preparePresentation else { return !request.isCancelled }
            return Self.preparePresentations(values.prefix(20).map(\.presentation), request: request, prepare: preparePresentation)
        }
        queue.async {
            guard !request.isCancelled else { return }
            let native = storage.engine.postCompositionSuggestions(leftContext: leftContext)
            guard !request.isCancelled else { return }
            let base = PostCompositionSuggestionReranker.merge(native: native, neural: [], leftContext: leftContext)
            if !base.isEmpty {
                guard prepare(base) else { return }
                DispatchQueue.main.async { if !request.isCancelled { completion(base) } }
            }
            guard useLanguageModel, !request.isCancelled else { return }
            let history = storage.engine.rememberedNextWords(context: prompt)
            let modelQueuedAt = KeyboardPerformance.start()
            Self.modelQueue.async {
                KeyboardPerformance.record(.modelQueueWait, since: modelQueuedAt)
                guard !request.isCancelled, !LanguageModelStorage.shared.isSuspended else { return }
                let scoring = SuggestionScoring()
                let stop = { request.isCancelled || LanguageModelStorage.shared.isSuspended }
                let v6 = LanguageModelStorage.shared.japaneseV6Model
                let words = v6 != nil
                    ? try? v6?.scoredNextWords(prompt: prompt, history: history, cancelled: stop)
                    : try? LanguageModelStorage.shared.model?.scoredNextWords(prompt: prompt, history: history, cache: scoring.cache,
                        cancelled: stop)
                guard !request.isCancelled, !LanguageModelStorage.shared.isSuspended else { return }
                Self.candidateQueue.async {
                    guard !request.isCancelled, !LanguageModelStorage.shared.isSuspended else { return }
                    let neural = storage.engine.personalizedNextWords(words?.generated ?? [], history: words?.history ?? [], context: prompt)
                    let pool = PostCompositionSuggestionReranker.merge(native: native, neural: neural, leftContext: leftContext)
                    let rankingQueuedAt = KeyboardPerformance.start()
                    guard PostCompositionSuggestionReranker.hasNewSuggestions(pool, comparedTo: base) else {
                        KeyboardPerformance.record(.suggestionFinalRankingSkipped, since: rankingQueuedAt)
                        return
                    }
                    Self.modelQueue.async {
                        KeyboardPerformance.record(.modelQueueWait, since: rankingQueuedAt)
                        guard !request.isCancelled, !LanguageModelStorage.shared.isSuspended else { return }
                        let stop = { request.isCancelled || LanguageModelStorage.shared.isSuspended }
                        let suggestions = LanguageModelStorage.shared.japaneseV6Model?.rerankPostComposition(pool, prompt: prompt, cancelled: stop)
                            ?? LanguageModelStorage.shared.model?.rerankPostComposition(pool, prompt: prompt, cache: scoring.cache,
                                cancelled: stop) ?? pool
                        guard !request.isCancelled, !suggestions.isEmpty else { return }
                        guard prepare(suggestions) else { return }
                        DispatchQueue.main.async { if !request.isCancelled { completion(suggestions) } }
                    }
                }
            }
        }
    }

    func completeNextWord(_ text: String, context: String) {
        let storage = self.storage
        queue.async { storage.engine.completeNextWord(text, context: context) }
    }

    func stageSelection(_ snapshot: CandidateSnapshot, event: CandidateLearningFeedback) {
        let storage = self.storage
        queue.async { storage.engine.stageSelection(snapshot, event: event) }
    }

    func stageNextWord(_ text: String, event: CandidateLearningFeedback) {
        let storage = self.storage
        queue.async { storage.engine.stageNextWord(text, event: event) }
    }

    func stageNativePrediction(_ prediction: NativePostCompositionPrediction, event: CandidateLearningFeedback) {
        let storage = self.storage
        queue.async { storage.engine.stageNativePrediction(prediction, event: event) }
    }
    func completeNativePrediction(_ prediction: NativePostCompositionPrediction) {
        let storage = self.storage
        queue.async { storage.engine.completeNativePrediction(prediction) }
    }

    func resolveFeedback(_ id: UUID, accepted: Bool) {
        let storage = self.storage
        queue.async { storage.engine.resolveFeedback(id, accepted: accepted) }
    }

    func complete(_ candidate: CandidateSnapshot, explicit: Bool = true) {
        let storage = self.storage
        let queue = self.queue
        queue.async {
            storage.engine.complete(candidate, explicit: explicit)
            // Persistence occurs on confirmation boundaries, never on keystrokes.
            queue.async { storage.flushCachedLearning() }
        }
    }

    func cancelPending() {
        pending?.cancel()
        pending = nil
    }

    func disableLanguageModel() {
        cancelPending()
        Self.modelQueue.async { LanguageModelStorage.shared.release(.japanese) }
    }

    func handleMemoryPressure() {
        cancelPreparation()
        LanguageModelStorage.shared.setSuspended(true)
        cancelPending()
        let storage = self.storage
        Self.modelQueue.async { LanguageModelStorage.shared.release() }
        queue.async { storage.handleMemoryPressure() }
    }

    /// An explicit retry or off-to-on settings change can reopen the pressure
    /// gate. Ordinary keystrokes and host changes must not reload the model.
    func allowLanguageModel() {
        LanguageModelStorage.shared.setSuspended(false)
    }
    /// A shared preference describes an action, but its receipt belongs to this
    /// process's model. An App preview cannot consume the extension's retry.
    func allowLanguageModel(requestID: String) -> Bool {
        LanguageModelStorage.shared.retry(requestID: requestID)
    }

    func resourceState() async -> ResourceState {
        let storage = self.storage
        return await withCheckedContinuation { continuation in
            queue.async {
                let engineLoaded = storage.engineLoaded
                Self.modelQueue.async {
                    continuation.resume(returning: LanguageModelStorage.shared.resourceState(engineLoaded: engineLoaded))
                }
            }
        }
    }

    func reset(preservingContext: Bool = false) {
        cancelPending()
        let storage = self.storage
        queue.async { storage.resetCachedEngine(preservingContext: preservingContext) }
    }

    func releaseInactiveResources() {
        cancelPreparation()
        cancelPending()
        let storage = self.storage
        queue.async { storage.releaseInactiveResources() }
    }

    func forget(_ snapshot: CandidateSnapshot) {
        cancelPending()
        let storage = self.storage
        queue.async { storage.engine.forget(snapshot) }
    }

    func clearLearning() {
        cancelPending()
        let storage = self.storage
        queue.async { storage.engine.clearLearning() }
    }

    private nonisolated static let lateMarkLock = NSLock()
    private nonisolated(unsafe) static var lateMarkCounter = 0
    private nonisolated static func nextLateMarkID() -> Int {
        lateMarkLock.lock(); defer { lateMarkLock.unlock() }
        lateMarkCounter += 1
        return lateMarkCounter
    }

    private nonisolated static func isProtectedLead(_ snapshot: CandidateSnapshot) -> Bool {
        snapshot.personalPreferenceProtectsOrder
            || snapshot.source == .userDictionary
            || snapshot.source == .rememberedConversion
    }

    /// V6 Step 1: reranks AzooKey's full-consumption top 20 candidates using
    /// `gen_score + 1.6 * lm_score` with key-to-key continuity hysteresis (`keepBonus`)
    /// and personal-leader protection.
    private nonisolated static func rerankWithV6(
        _ values: [CandidateSnapshot], reading: String, context: String,
        continuity: CandidateContinuity?, model: JapaneseLanguageModelV6, cancelled: () -> Bool
    ) -> [CandidateSnapshot]? {
        let protectLead = values.first.map(isProtectedLead) ?? false
        let startIndex = protectLead ? 1 : 0
        var topSlots: [Int] = []
        var topTexts: [String] = []
        var seen: Set<String> = protectLead ? [values[0].text] : []
        for idx in startIndex..<values.count {
            let snap = values[idx]
            guard snap.fullConsumption && !snap.text.isEmpty else { continue }
            if seen.insert(snap.text).inserted {
                topSlots.append(idx)
                topTexts.append(snap.text)
                if topSlots.count == JapaneseLanguageModelV6.azookeyLimit { break }
            }
        }
        guard topSlots.count > 1 else { return nil }
        let settledPrefix: Substring
        if let continuity {
            let prevReading = JapaneseLanguageModelV6.toHiragana(continuity.reading)
            if !prevReading.isEmpty, reading.count > prevReading.count, reading.hasPrefix(prevReading) {
                settledPrefix = continuity.surface.dropLast()
            } else {
                settledPrefix = ""
            }
        } else {
            settledPrefix = ""
        }
        guard let ordered = try? model.rerankAzooKeyWithStability(
            reading: reading, context: context, candidates: topTexts,
            settledPrefix: settledPrefix, cancelled: cancelled
        ) else { return nil }
        var byText: [String: CandidateSnapshot] = [:]
        for idx in topSlots { byText[values[idx].text] = values[idx] }
        let orderedTop = ordered.compactMap { byText[$0] }
        guard orderedTop.count == topSlots.count else { return nil }
        var reordered = values
        for (slot, snap) in zip(topSlots, orderedTop) { reordered[slot] = snap }
        return reordered
    }

    /// V6 Step 2 (pause-triggered, Chinese-aligned anti-jump policy): never reshuffles
    /// existing displayed candidates. Inserts at most 2 generated candidates at rank 2,
    /// and replaces rank 1 only when the generated candidate beats the displayed lead by
    /// both `leadFinalMargin` and `leadLMMargin` (and the lead is not personally protected).
    private nonisolated static func applyPauseGenerationWithV6(
        _ displayed: [CandidateSnapshot], reading: String, context: String,
        revision: Int, originalInputCount: Int, model: JapaneseLanguageModelV6,
        cancelled: () -> Bool
    ) -> [CandidateSnapshot]? {
        guard let currentLead = displayed.first else { return nil }
        let leadProtected = isProtectedLead(currentLead) || currentLead.hasPersonalLearning
        let displayedTop = Set(displayed.prefix(3).map(\.text))
        guard let decision = try? model.generatePauseDecision(
            reading: reading, context: context, currentLead: currentLead.text,
            displayedTop: displayedTop, leadProtected: leadProtected, cancelled: cancelled
        ), !decision.candidates.isEmpty else { return nil }

        var existingByText: [String: CandidateSnapshot] = [:]
        for snap in displayed where snap.fullConsumption && existingByText[snap.text] == nil {
            existingByText[snap.text] = snap
        }
        func makeSnapshot(for text: String, rankOffset: Int, mark: LateCorrectionMark? = nil) -> CandidateSnapshot {
            var snap: CandidateSnapshot
            if let existing = existingByText[text] {
                snap = existing
            } else {
                let candidate = Candidate(text: text, value: 0, composingCount: .inputCount(originalInputCount),
                                          lastMid: 0, data: [])
                snap = CandidateSnapshot(
                    candidate: candidate, revision: revision, source: .conversion,
                    remainingComposition: ComposingText(), originalInputCount: originalInputCount,
                    consumedInputCount: originalInputCount, queryReading: reading,
                    engineRank: displayed.count + rankOffset, engineFullConsumption: true,
                    readingOverride: reading, predictionStatus: false
                )
            }
            snap.lateCorrection = mark
            return snap
        }

        let insertedSet = Set(decision.candidates)
        // Preserve every existing candidate's exact relative order; remove only duplicates of inserted items
        // below rank 0 (rank 0 is never removed — if `decision.leads` is true it shifts down to rank 1).
        var base: [CandidateSnapshot] = [currentLead]
        base.reserveCapacity(displayed.count + decision.candidates.count)
        for snap in displayed.dropFirst() where !insertedSet.contains(snap.text) {
            base.append(snap)
        }

        if decision.leads {
            let leadText = decision.candidates[0]
            let changed = LateCorrectionMark.changedCharacters(from: currentLead.text, to: leadText)
            let mark = changed.count >= LateCorrectionMark.minimumChanges
                ? LateCorrectionMark(id: nextLateMarkID(), changed: changed) : nil
            base.insert(makeSnapshot(for: leadText, rankOffset: 0, mark: mark), at: 0)
            if decision.candidates.count > 1 {
                let extras = decision.candidates.dropFirst().enumerated().map { idx, text in
                    makeSnapshot(for: text, rankOffset: idx + 1)
                }
                base.insert(contentsOf: extras, at: min(2, base.count))
            }
        } else {
            let extras = decision.candidates.enumerated().map { idx, text in
                makeSnapshot(for: text, rankOffset: idx)
            }
            base.insert(contentsOf: extras, at: min(1, base.count))
        }
        return base
    }

    deinit {
        preparation?.cancel()
        pending?.cancel()
        let storage = self.storage
        queue.async { storage.flushCachedLearning() }
    }
}
