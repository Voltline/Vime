#if canImport(VimeNative)
import Foundation
import VimeNative

/// One input language of the keyboard, typed by the native engine.
///
/// Every command goes to the shared host and comes back as one frame: the
/// edits to apply, then the marked text, candidates and key labels as they
/// now stand. The session keeps the latest frame and answers the keyboard's
/// questions from it, so candidates are always current and published with
/// the command that changed them.
@MainActor
public final class NativeInputSession: KeyboardInputSession {
    public let language: KeyboardInputLanguage
    let engine: NativeEngine
    private var host: NativeSession { engine.host }

    /// The host's language codes and the order of its Chinese layouts.
    private static let languageCodes: [KeyboardInputLanguage: Int32] = [.chinese: 0, .japanese: 1, .korean: 2]
    private static let layouts: [ChineseKeyboardLayout] = [.fullPinyin, .nineKey, .shuangpin, .bopomofo,
                                                          .cangjie, .quick, .wubi, .jyutping]

    private(set) var frame: NativeFrame?
    private var preferences: NativePreferences = {
        var initial: NativePreferences = [.phraseSuggestions]
        if LearningExclusionPolicy.isActive() { initial.insert(.regionCN) }
        return initial
    }()
    private var chineseLayout: ChineseKeyboardLayout = .fullPinyin
    private var shuangpin: ShuangpinScheme = .flypy
    private var calendar: (date: NativeDateFormat, time: NativeTimeFormat)?
    /// The field is not private: the host may learn from it and offer
    /// next-word suggestions. The keyboard turns it off for secure and
    /// private fields, where the host neither learns nor suggests.
    public var allowsLearning = true {
        didSet {
            guard allowsLearning != oldValue else { return }
            if !allowsLearning {
                cancelAsyncModelWork()
                invalidateLearningFeedback()
                lastInserted = nil
                committedLeftContext = ""
            }
            if engine.owner === self, let next = try? host.send("privateInput", value: allowsLearning ? 0 : 1) {
                _ = accept(next)
                onCandidatesChange?()
            }
        }
    }

    var exclusionList: LearningExclusionList = .shared
    var regionPolicyOverride: (() -> Bool)?
    var chineseBlocklist: LearningExclusionList = PredictionBlocklist.shared
    var japaneseBlocklist: LearningExclusionList = PredictionBlocklist.japanese

    private var englishMode = false
    private var isPanelExpanded = false

    /// Tokens carry the list they came from: one generation for the strip,
    /// one for the expanded panel, and a monotonic state counter for async
    /// model writebacks so opening/closing the expanded grid never invalidates
    /// visible strip buttons.
    private let sessionID = UUID()
    private var stripGeneration = 0
    private var expandedGeneration = 0
    private var stateRevision = 0
    private var expanded: (generation: Int, frame: NativeFrame, items: [CandidatePresentation])?
    private var prepare: (@Sendable (CandidatePresentation, Bool) -> Void)?
    private var presentations: [CandidatePresentation] = []

    /// A choice the host can learn once the editor shows its text.
    private var pendingLearning: (frame: NativeFrame, inserted: String, confirmed: Bool)?
    var hasPendingLearning: Bool { pendingLearning != nil }
    /// The text of the latest commit, for undoing a Japanese conversion.
    private var lastInserted: String?
    /// Tracks committed text locally so offline reconversion still knows what was inserted when `leftContextProvider` is nil.
    private var committedLeftContext = ""
    private var previousFramePreedit = ""
    private var reconversionLayout: (layout: ChineseKeyboardLayout, shuangpin: ShuangpinScheme, typing: Bool)?

    /// Model ranking: Chinese has its own switch, Japanese follows the
    /// shared ranking mode, as in the old sessions.
    private var chineseModelEnabled = false
    private var japaneseModelRanking = false
    private var ranking: Task<Void, Never>?
    private var suggestionRequest: ChineseCandidateRanking.Request?
    private var sentenceRequest: ChineseCandidateRanking.Request?
    private var sentenceInput = ""
    private var generationRequest: ChineseCandidateRanking.Request?
    private var generationInput = ""
    /// How long generation may run after the pause; the eval client widens it.
    var generationWindow = ChineseCandidateRanking.lateWindow
    private var lateMark: (key: String, text: String, mark: LateCorrectionMark)?
    private static var lateMarkCount = 0
    /// The list the model reordered, so a tap made on it still lands.
    private var rankedFrom: (generation: Int, texts: [String])?

    public private(set) var hostEpoch = 0
    public var onCandidatesChange: (() -> Void)?
    public var onCommittedEdits: ((KeyboardCommitBatch) -> Void)?
    public var leftContextProvider: (() -> String?)?
    /// The host's selected text, which a reconversion reopens. Without it a
    /// reconversion types the reading where the layout can.
    public var selectedTextProvider: (() -> String?)?
    /// The skin tone last chosen for each emoji (KeyboardPreferences.emojiTones),
    /// which Chinese emoji candidates take.
    public var emojiTonesProvider: () -> [String: String] = { [:] }
    public var learningContextProvider: (() -> KeyboardLearningContext?)?

    public init(language: KeyboardInputLanguage, engine: NativeEngine) {
        self.language = language
        self.engine = engine
        self.englishMode = (language == .english)
    }

    // MARK: Commands

    /// Sends one command, keeping the frame it returns. A stale command (a
    /// touch on a list that has since changed) does nothing.
    @discardableResult
    private func run(_ command: String, value: Int32 = 0, extra: Int32 = 0, text: String = "",
                     revision: UInt64 = 0) -> [KeyboardEdit] {
        activate()
        if command == "reconvertCommit" || command == "deleteStepsBegin" ||
            command == "deleteStep" || command == "clearComposition" ||
            (command == "backspace" && !isComposing) {
            invalidateLearningFeedback()
        } else if !["state", "setExpanded", "dismissSuggestions", "handleMemoryPressure", "releaseInactiveResources"]
            .contains(command) {
            flushConfirmedLearningIfReady()
        }
        let started = ProcessInfo.processInfo.systemUptime
        do {
            let next = try host.send(command, value: value, extra: extra, text: text, revision: revision)
            Self.log(command, since: started, candidates: next.candidates.count)
            let edits = accept(next)
            scheduleRanking()
            return edits
        } catch {
            Self.log(command, since: started, error: error)
            refreshState()
            return []
        }
    }

    /// The command's name and time for the diagnostic log; never its text.
    private static func log(_ command: String, since started: TimeInterval, candidates: Int? = nil, error: Error? = nil) {
        guard KeyboardDiagnosticLog.isActive else { return }
        var status: Int32?
        switch error as? NativeSession.Failure {
        case nil: status = error == nil ? nil : -9
        case .stale: status = 5
        case .engine(let code): status = code
        case .dictionary: status = -1
        case .request: status = -2
        case .invalidText: status = -3
        }
        KeyboardDiagnosticLog.nativeCommand(command, milliseconds: (ProcessInfo.processInfo.systemUptime - started) * 1000,
                                            status: status, candidates: candidates)
    }

    /// Keeps `next` as the current frame and returns its edits.
    private func accept(_ next: NativeFrame, preserveStripGeneration: Bool = false) -> [KeyboardEdit] {
        previousFramePreedit = frame?.composing == true ? (frame?.preedit ?? "") : ""
        frame = next
        if language != .english {
            englishMode = next.language == "english"
        }
        stateRevision += 1
        if !preserveStripGeneration {
            stripGeneration += 1
        }
        rankedFrom = nil
        let openKey = Self.openKey(of: next)
        if !next.composing {
            sentenceInput = ""
            generationInput = ""
            lateMark = nil
        } else if lateMark?.key != openKey {
            lateMark = nil
        }
        presentations = Self.stripPresentations(for: next, sessionID: sessionID, generation: stripGeneration)
        if let lateMark, next.composing, presentations.first?.text == lateMark.text {
            presentations[0].lateCorrection = lateMark.mark
        }
        if isPanelExpanded {
            if next.composing, let list = try? host.send("expandedCandidates", value: 512) {
                expandedGeneration += 1
                let origRaw = list.language == "japanese" ? list.raw : nil
                let items = list.candidates.enumerated().map { index, candidate in
                    Self.presentation(candidate, token: CandidateSelectionToken(
                        sessionID: sessionID, generation: expandedGeneration, index: index,
                        kind: .composition), originalInput: origRaw)
                }
                expanded = (expandedGeneration, list, items)
            } else {
                isPanelExpanded = false
                expanded = nil
                _ = try? host.send("setExpanded", value: 0)
            }
        }
        if let prepare {
            for (index, item) in presentations.prefix(8).enumerated() { prepare(item, index == 0) }
        }
        let edits = Self.edits(of: next)
        if allowsLearning {
            for edit in edits {
                switch edit {
                case .insert(let text):
                    committedLeftContext += text
                    if committedLeftContext.unicodeScalars.count > 128 {
                        committedLeftContext = String(committedLeftContext.unicodeScalars.suffix(64))
                    }
                case .deleteBackward:
                    if !committedLeftContext.isEmpty { committedLeftContext.removeLast() }
                case .returnKey:
                    committedLeftContext += "\n"
                case .insertPair(let opening, let closing):
                    committedLeftContext += opening + closing
                case .moveCursor, .deleteToLineStart, .undoLineDeletion:
                    break
                }
            }
            if let inserted = Self.insertedText(of: next) { lastInserted = inserted }
            if learningAllowed, next.learningRevision != nil, !edits.isEmpty, let inserted = Self.insertedText(of: next) {
                pendingLearning = (next, inserted, false)
            }
        }
        return edits
    }

    private static func openKey(of frame: NativeFrame) -> String {
        (frame.chosen ?? "") + "\u{0}" + (frame.openRaw ?? frame.raw ?? "")
    }

    private func cancelAsyncModelWork() {
        ranking?.cancel()
        ranking = nil
        suggestionRequest?.cancel()
        suggestionRequest = nil
        sentenceRequest?.cancel()
        sentenceRequest = nil
        generationRequest?.cancel()
        generationRequest = nil
    }

    private func simplified(_ text: String) -> String {
        text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
    }

    private func currentRegionCN() -> Bool {
        preferences.contains(.regionCN)
    }

    private func chineseBlockedOrExcluded(_ text: String, regionCN: Bool) -> Bool {
        guard !text.isEmpty else { return false }
        let simp = simplified(text)
        if chineseBlocklist.matches(text) || (simp != text && chineseBlocklist.matches(simp)) {
            return true
        }
        if !LearningExclusionPolicy.allowsLearning(text, active: regionCN, list: exclusionList) ||
            (simp != text && !LearningExclusionPolicy.allowsLearning(simp, active: regionCN, list: exclusionList)) {
            return true
        }
        return false
    }

    private func japaneseBlockedOrExcluded(_ text: String, regionCN: Bool) -> Bool {
        guard !text.isEmpty else { return false }
        return japaneseBlocklist.matches(text) ||
            !LearningExclusionPolicy.allowsLearning(text, active: regionCN, list: exclusionList)
    }

    private var ranksWithModel: Bool {
        switch language {
        case .chinese: chineseModelEnabled && ![.cangjie, .quick, .wubi, .jyutping].contains(chineseLayout)
        case .japanese: japaneseModelRanking
        default: false
        }
    }

    /// Scores the shown list off the main thread and reorders it if the
    /// scores come before the next key. The host rejects a stale batch.
    private func scheduleRanking() {
        cancelAsyncModelWork()
        scheduleSuggestions()
        guard ranksWithModel, allowsLearning, !isPanelExpanded, let frame, frame.composing,
              frame.candidates.count > 1,
              let job = try? host.beginRanking(frame, budgetMicroseconds: Int32(NativeModelRanking.deadline * 1_000_000))
        else {
            scheduleSentenceCorrection()
            scheduleSentenceGeneration()
            return
        }
        let japanese = language == .japanese
        var rawCtx = leftContextProvider?() ?? committedLeftContext
        if !japanese {
            let pre = frame.preedit.replacingOccurrences(of: "\u{2006}", with: "")
            let chosenPrefix = String(pre.prefix { !$0.isASCII })
            if !chosenPrefix.isEmpty && !rawCtx.hasSuffix(chosenPrefix) {
                rawCtx += chosenPrefix
            }
        }
        var context = VimeLanguageModel.sentenceContext(rawCtx)
        if !japanese && frame.traditional {
            context = simplified(context)
        }
        let fromState = stateRevision
        let fromGen = stripGeneration
        let before = frame.candidates.map(\.text)
        ranking = Task { [weak self] in
            let costs = await NativeModelRanking.costs(for: job, japanese: japanese, context: context)
            guard !Task.isCancelled, let self, self.allowsLearning, !self.isPanelExpanded,
                  self.stateRevision == fromState, self.engine.owner === self else { return }
            if let costs, let next = try? self.host.finishRanking(job, costs: costs) {
                _ = self.accept(next)
                self.rankedFrom = (fromGen, before)
                self.onCandidatesChange?()
            }
            self.scheduleSentenceCorrection()
            self.scheduleSentenceGeneration()
        }
    }

    /// Keys for whole-sentence generation (ChineseInputSession
    /// generationPinyinKeys): full pinyin as typed, Shuangpin and Bopomofo
    /// as separated pinyin ending on an initial; nine-key digits as typed.
    private func generationKeys(openRaw: String) -> String? {
        switch chineseLayout {
        case .fullPinyin: openRaw.hasPrefix("u") ? nil : openRaw
        case .shuangpin: shuangpin.separatedPinyin(ofKeys: openRaw)
        case .bopomofo: Bopomofo.shared.pinyin(ofKeys: Bopomofo.shared.rimeKeys(for: openRaw) ?? openRaw,
                                               endingInitial: true)
        case .nineKey: openRaw
        default: nil
        }
    }

    /// After the same pause as sentence correction, the model generates
    /// sentences under the typed keys and weighs them against the lead
    /// (ChineseSentenceGeneration, as in ChineseInputSession). A new key,
    /// a changed list, or a commit cancels it.
    private func scheduleSentenceGeneration() {
        guard language == .chinese, chineseModelEnabled, allowsLearning, !isPanelExpanded,
              ChineseSentenceGeneration.isEnabled,
              let frame, frame.composing, frame.language == "chinese",
              frame.caret == frame.preedit.utf16.count,
              let openRaw = frame.openRaw, !openRaw.isEmpty,
              !openRaw.contains(where: { ("A"..."Z").contains($0) }),
              let keys = generationKeys(openRaw: openRaw)
        else { return }
        let nineKey = chineseLayout == .nineKey
        let key = Self.openKey(of: frame)
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        guard generationInput != key,
              nineKey ? (frame.chosen ?? "").isEmpty && ChineseSentenceGeneration.NineKey.wants(keys)
                      : ChineseSentenceGeneration.wants(keys),
              storage.isReady(for: .chinese), !storage.isSuspended,
              storage.chineseModelVersion == .v2,
              let first = frame.candidates.first else { return }

        // The lead, and whether it is protected from being displaced.
        let covers = first.consumed == openRaw.unicodeScalars.count && first.generated != true
            && (first.genuine ?? first.text).unicodeScalars.contains(where: { $0.properties.isIdeographic })
        let lead: String? = covers ? (first.genuine ?? first.text) : nil
        let protected = first.userPhrase == true || first.correction == true || (covers && first.sentence != true)
        guard !nineKey || lead != nil else { return }
        let rimePool = frame.candidates.filter {
            $0.consumed == openRaw.unicodeScalars.count && $0.generated != true && $0.correction != true
        }.map { $0.genuine ?? $0.text }

        var rawCtx = leftContextProvider?() ?? committedLeftContext
        let personal = rawCtx
        let chosen = frame.chosen ?? ""
        if !chosen.isEmpty && !rawCtx.hasSuffix(chosen) { rawCtx += chosen }
        let tailCtx = String(rawCtx.unicodeScalars.suffix(8))
        let context = frame.traditional ? simplified(rawCtx) : rawCtx
        let input = frame.raw ?? openRaw
        let active = currentRegionCN(), list = exclusionList, blocklist = chineseBlocklist
        let allows: @Sendable (String) -> Bool = { text in
            LearningExclusionPolicy.allowsLearning(text, active: active, list: list) && !blocklist.matches(text)
                && LearningExclusionPolicy.allowsLearning(tailCtx + text, active: active, list: list)
                && !blocklist.matches(tailCtx + text)
        }
        let scheduledState = stateRevision
        let request = ChineseCandidateRanking.Request(deadline: .infinity)
        generationRequest?.cancel()
        generationRequest = request
        generationInput = key

        DispatchQueue.main.asyncAfter(deadline: .now() + ChineseInputSession.correctionDelay) { [weak self] in
            guard let self, self.generationRequest === request, !request.isCancelled,
                  self.stateRevision == scheduledState, self.engine.owner === self else { return }
            let timed = ChineseCandidateRanking.Request(
                deadline: ProcessInfo.processInfo.systemUptime + self.generationWindow)
            self.generationRequest = timed
            let finish: @MainActor (ChineseSentenceGeneration.Decision?) -> Void = { [weak self] decision in
                self?.finishSentenceGeneration(decision, key: key, scheduledState: scheduledState, request: timed)
            }
            if nineKey, let lead {
                ChineseSentenceGeneration.generateAndWeighNineKey(
                    digits: keys, leftContext: context, personalContext: personal, personalInput: input,
                    currentLead: lead, leadProtected: protected, rimeCandidates: rimePool,
                    request: timed, allows: allows, completion: finish)
            } else {
                ChineseSentenceGeneration.generateAndWeigh(
                    keys: keys, leftContext: context, personalContext: personal, personalInput: input,
                    currentLead: lead, leadProtected: protected, rimeCandidates: rimePool,
                    wholePieces: self.chineseLayout == .shuangpin,
                    request: timed, allows: allows, completion: finish)
            }
        }
    }

    private func finishSentenceGeneration(_ decision: ChineseSentenceGeneration.Decision?, key: String,
                                          scheduledState: Int, request: ChineseCandidateRanking.Request) {
        guard generationRequest === request, !request.isCancelled else { return }
        generationRequest = nil
        guard let decision, stateRevision == scheduledState, engine.owner === self, !isPanelExpanded,
              let latest = frame, Self.openKey(of: latest) == key else { return }
        let fromGen = stripGeneration
        let before = latest.candidates.map(\.text)
        let previousLead = presentations.first?.text
        guard let next = try? host.send("setGenerated", value: decision.leads ? 1 : 0,
                                        text: decision.candidates.map(\.text).joined(separator: "\n"),
                                        revision: latest.revision) else { return }
        if decision.leads, let previous = previousLead, let newLead = next.candidates.first?.text, newLead != previous {
            let changed = LateCorrectionMark.changedCharacters(from: previous, to: newLead)
            if changed.count >= LateCorrectionMark.minimumChanges {
                Self.lateMarkCount += 1
                lateMark = (key, newLead, LateCorrectionMark(id: Self.lateMarkCount, changed: changed))
            }
        }
        _ = accept(next)
        rankedFrom = (fromGen, before)
        onCandidatesChange?()
    }

    private func scheduleSentenceCorrection() {
        guard language == .chinese, chineseModelEnabled, allowsLearning, !isPanelExpanded,
              ChineseSentenceCorrection.isEnabled,
              let frame, frame.composing, frame.language == "chinese",
              frame.caret == frame.preedit.utf16.count,
              [.fullPinyin, .shuangpin, .nineKey, .bopomofo].contains(chineseLayout),
              let openRaw = frame.openRaw, !openRaw.isEmpty,
              !(chineseLayout == .fullPinyin && openRaw.hasPrefix("u")),
              !openRaw.contains(where: { ("A"..."Z").contains($0) })
        else { return }

        let key = Self.openKey(of: frame)
        guard sentenceInput != key else { return }

        let isShuangpin = chineseLayout == .shuangpin
        let isBopomofo = chineseLayout == .bopomofo
        let isNineKey = chineseLayout == .nineKey
        let input = isBopomofo ? (Bopomofo.shared.rimeKeys(for: openRaw) ?? openRaw) : openRaw
        let wants = isNineKey ? ChineseSentenceCorrection.wantsNineKey(input)
            : isBopomofo ? ChineseSentenceCorrection.wantsBopomofo(input)
            : ChineseSentenceCorrection.wants(input, semicolon: isShuangpin && shuangpin.usesSemicolon)
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        guard wants, storage.isReady(for: .chinese), !storage.isSuspended else { return }

        let literal = frame.candidates.first
        let expectedConsumed = openRaw.unicodeScalars.count
        let literalGenuine = literal.map { $0.genuine ?? $0.text }
        let covers = literal.map { cand in
            cand.consumed == expectedConsumed
                && (cand.genuine ?? cand.text).unicodeScalars.contains(where: { $0.properties.isIdeographic })
        } ?? false
        let unspelled = isShuangpin ? shuangpin.syllables(ofKeys: input) == nil
            : isBopomofo ? Bopomofo.shared.syllables(ofKeys: input) == nil : false
        guard covers || unspelled, literal != nil || isBopomofo else { return }

        let protected = (isShuangpin || isBopomofo || isNineKey)
            && (literal?.userPhrase == true || literal?.sentence != true)
        let hint = literal?.hint ?? literal?.reading
        let lexicon = (!isShuangpin && !isBopomofo && !isNineKey) ? engine.chinesePinyinLexicon() : nil
        if !isShuangpin && !isBopomofo && !isNineKey && lexicon == nil { return }

        var rawCtx = leftContextProvider?() ?? committedLeftContext
        let chosen = frame.chosen ?? ""
        if !chosen.isEmpty && !rawCtx.hasSuffix(chosen) {
            rawCtx += chosen
        }
        let tailCtx = String(rawCtx.unicodeScalars.suffix(8))
        var context = VimeLanguageModel.sentenceContext(rawCtx)
        if frame.traditional { context = simplified(context) }

        let text = covers ? (literalGenuine ?? "") : ""
        let shuangpinScheme = shuangpin
        let scheduledState = stateRevision
        let request = ChineseCandidateRanking.Request(deadline: .infinity)
        sentenceRequest?.cancel()
        sentenceRequest = request
        sentenceInput = key

        DispatchQueue.main.asyncAfter(deadline: .now() + ChineseInputSession.correctionDelay) { [weak self] in
            guard let self, self.sentenceRequest === request, !request.isCancelled,
                  self.stateRevision == scheduledState, self.engine.owner === self else { return }
            JapaneseCandidateWorker.modelQueue.async {
                var found: (score: Double?, spellings: [(spelling: String, edit: ChineseSentenceCorrection.Edit)])?
                if !request.isCancelled, !storage.isSuspended, let model = storage.chineseModel {
                    if isBopomofo, !covers {
                        found = (nil, ChineseSentenceCorrection.bopomofoSpellings(
                            for: input, windows: ChineseSentenceCorrection.bopomofoUnspelledWindows(input: input)))
                    } else if isBopomofo {
                        if let tokens = try? model.tokenScores(context: context, text: text) {
                            let windows = ChineseSentenceCorrection.bopomofoWindows(tokens: tokens, input: input)
                            found = (tokens.reduce(0) { $0 + $1.logProbability },
                                     ChineseSentenceCorrection.bopomofoSpellings(for: input, windows: windows))
                        }
                    } else if isNineKey {
                        if let tokens = try? model.tokenScores(context: context, text: text) {
                            let windows = ChineseSentenceCorrection.nineKeyWindows(
                                tokens: tokens, input: input, reading: NineKeyPinyin.reading(of: input, hint: hint))
                            found = (tokens.reduce(0) { $0 + $1.logProbability },
                                     ChineseSentenceCorrection.nineKeySpellings(for: input, windows: windows))
                        }
                    } else if !covers, isShuangpin {
                        found = (nil, ChineseSentenceCorrection.shuangpinSpellings(for: input, scheme: shuangpinScheme, windows: nil))
                    } else if let tokens = try? model.tokenScores(context: context, text: text) {
                        let score = tokens.reduce(0) { $0 + $1.logProbability }
                        if isShuangpin {
                            let windows = ChineseSentenceCorrection.shuangpinWindows(tokens: tokens, input: input)
                            found = (score, ChineseSentenceCorrection.shuangpinSpellings(for: input, scheme: shuangpinScheme, windows: windows))
                        } else if let lexicon {
                            let windows = ChineseSentenceCorrection.windows(tokens: tokens, text: text, input: input, lexicon: lexicon)
                            found = (score, ChineseSentenceCorrection.spellings(for: input, windows: windows))
                        }
                    }
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self.lookUpSentenceSpellings(
                            found, literal: text, protected: protected, input: input, key: key,
                            tailCtx: tailCtx, context: context, isShuangpin: isShuangpin,
                            isBopomofo: isBopomofo, isNineKey: isNineKey, shuangpinScheme: shuangpinScheme,
                            scheduledState: scheduledState, request: request)
                    }
                }
            }
        }
    }

    private func lookUpSentenceSpellings(
        _ found: (score: Double?, spellings: [(spelling: String, edit: ChineseSentenceCorrection.Edit)])?,
        literal: String, protected: Bool, input: String, key: String, tailCtx: String, context: String,
        isShuangpin: Bool, isBopomofo: Bool, isNineKey: Bool, shuangpinScheme: ShuangpinScheme,
        scheduledState: Int, request: ChineseCandidateRanking.Request
    ) {
        guard sentenceRequest === request, !request.isCancelled,
              stateRevision == scheduledState, engine.owner === self,
              let currentFrame = frame, Self.openKey(of: currentFrame) == key else { return }
        guard let found, !found.spellings.isEmpty else {
            sentenceRequest = nil
            return
        }
        let edits = Dictionary(found.spellings.map { ($0.spelling, $0.edit) }, uniquingKeysWith: { first, _ in first })
        var keysOf: [String: String] = [:]
        let lookups: [String] = found.spellings.map { item in
            let spelled: [String]? = isShuangpin ? shuangpinScheme.syllables(ofKeys: item.spelling)
                : isBopomofo ? Bopomofo.shared.syllables(ofKeys: item.spelling) : nil
            guard let spelled else { return item.spelling }
            let pinyin = spelled.joined(separator: "'")
            keysOf[pinyin] = item.spelling
            return pinyin
        }
        guard !lookups.isEmpty,
              let looked = try? host.send("lookupSpellings",
                                           value: Int32(ChineseSentenceCorrection.lookupLimit),
                                           extra: isNineKey ? 1 : 0,
                                           text: lookups.joined(separator: "\n")) else {
            sentenceRequest = nil
            return
        }
        let converted: [(spelling: String, candidates: [RimeCandidate])] = (looked.spellings ?? []).map { entry in
            let originalSpelling = keysOf[entry.spelling] ?? entry.spelling
            let mapped = entry.candidates.map { item in
                RimeCandidate(text: item.text, comment: item.reading.isEmpty ? nil : item.reading,
                              genuine: item.genuine, coversInput: item.coversInput,
                              userPhrase: item.userPhrase, sentence: item.sentence)
            }
            return (originalSpelling, mapped)
        }
        let regionNow = currentRegionCN()
        let options = ChineseSentenceCorrection.options(converted, edits: edits, literal: literal) { candidate in
            !self.chineseBlockedOrExcluded(candidate, regionCN: regionNow)
                && !self.chineseBlockedOrExcluded(tailCtx + candidate, regionCN: regionNow)
        }
        guard !options.isEmpty else {
            sentenceRequest = nil
            return
        }
        let typed = (!isShuangpin && !isBopomofo && !isNineKey) ? input : nil
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        JapaneseCandidateWorker.modelQueue.async { [weak self] in
            let stop = { request.isCancelled || storage.isSuspended }
            var scores: [Double]?
            if !stop(), let model = storage.chineseModel {
                scores = try? ChinesePrefixScoring.scores(
                    context: context, candidates: options.map(\.candidate.genuine),
                    model: model.batch, tokenizer: model.tokenizer, cancelled: stop)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.sentenceRequest === request, !request.isCancelled else { return }
                    self.sentenceRequest = nil
                    guard self.stateRevision == scheduledState, self.engine.owner === self,
                          !self.isPanelExpanded, let latestFrame = self.frame,
                          Self.openKey(of: latestFrame) == key,
                          let scores,
                          let decision = ChineseSentenceCorrection.decide(
                              literal: found.score, text: literal, options: options,
                              scores: scores, protected: protected, typed: typed)
                    else { return }
                    let fromGen = self.stripGeneration
                    let before = latestFrame.candidates.map(\.text)
                    let previousLead = self.presentations.first?.text
                    guard let next = try? self.host.send("setSentenceCorrection",
                                                          value: decision.leads ? 1 : 0,
                                                          text: "\(decision.option.candidate.genuine)\t\(decision.option.candidate.comment ?? "")",
                                                          revision: latestFrame.revision)
                    else { return }
                    if decision.leads, let previous = previousLead,
                       let newLead = next.candidates.first?.text, newLead != previous {
                        let changed = LateCorrectionMark.changedCharacters(from: previous, to: newLead)
                        if changed.count >= LateCorrectionMark.minimumChanges {
                            Self.lateMarkCount += 1
                            self.lateMark = (key, newLead, LateCorrectionMark(id: Self.lateMarkCount, changed: changed))
                        }
                    }
                    _ = self.accept(next)
                    self.rankedFrom = (fromGen, before)
                    self.onCandidatesChange?()
                }
            }
        }
    }

    /// The old engine's post-composition order (JapaneseCandidateWorker):
    /// dictionary words first; the model's words and the user's history,
    /// each with the user's evidence, join them; and only when that adds a
    /// word is the whole pool reranked by the model.
    /// A replacement (日本 -> 日本語) is scored and merged as the text it
    /// adds (語), and shown again as the whole word.
    nonisolated static func rankedJapaneseSuggestions(
        base: [String], replaces: [String: String] = [:], generated: [ScoredNextWord], history: [ScoredNextWord],
        userScores: [String: Double], leftContext: String, blocklist: LearningExclusionList,
        rerank: ([NextWordSuggestion]) -> [NextWordSuggestion]
    ) -> [String] {
        var display: [String: String] = [:]
        let native = base.enumerated().map { rank, text in
            var added = text
            if let tail = replaces[text], text.hasPrefix(tail), text.count > tail.count {
                added = String(text.dropFirst(tail.count))
                if display[added] == nil { display[added] = text }
            }
            return NextWordSuggestion(text: added, source: .enginePrediction, score: -Double(rank),
                                      userScore: userScores[text] ?? 0)
        }
        func shown(_ values: [NextWordSuggestion]) -> [String] { values.map { display[$0.text] ?? $0.text } }
        let published = PostCompositionSuggestionReranker.merge(native: native, neural: [],
                                                                 leftContext: leftContext, blocklist: blocklist)
        let neural = personalizedNextWords(generated, history: history, userScores: userScores)
        let pool = PostCompositionSuggestionReranker.merge(native: native, neural: neural,
                                                           leftContext: leftContext, blocklist: blocklist)
        guard PostCompositionSuggestionReranker.hasNewSuggestions(pool, comparedTo: published) else {
            return shown(published)
        }
        return shown(rerank(pool))
    }

    /// CandidatePreferenceMemory.nextWords with the host's user scores:
    /// history must be within the admission margin of the best generated
    /// word, user evidence adds to the model's log probability, top five.
    nonisolated static func personalizedNextWords(_ generated: [ScoredNextWord], history: [ScoredNextWord],
                                                  userScores: [String: Double]) -> [NextWordSuggestion] {
        let best = generated.map(\.logProbabilitySum).max()
        var pool: [String: NextWordSuggestion] = [:]
        for (isHistory, words) in [(false, generated), (true, history)] {
            for word in words where word.logProbabilitySum.isFinite && !word.text.isEmpty {
                if isHistory, let best,
                   word.logProbabilitySum < best - CandidatePreferenceMemory.Policy.historyAdmissionMargin { continue }
                let user = userScores[word.text] ?? 0
                let value = NextWordSuggestion(text: word.text, source: isHistory ? .userHistory : .contextPrediction,
                    score: word.logProbabilitySum + user, userScore: user,
                    modelScore: word.logProbabilitySum, tokenCount: word.tokenCount)
                if let old = pool[word.text], old.score >= value.score { continue }
                pool[word.text] = value
            }
        }
        let order = Dictionary(generated.enumerated().map { ($0.element.text, $0.offset) }, uniquingKeysWith: min)
        return Array(pool.values.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            let a = order[$0.text] ?? generated.count, b = order[$1.text] ?? generated.count
            return a == b ? $0.text < $1.text : a < b
        }.prefix(5))
    }

    private func effectiveLeftContext(after word: String) -> String {
        var left = leftContextProvider?() ?? ""
        if left.isEmpty { left = committedLeftContext }
        if !previousFramePreedit.isEmpty && left.hasSuffix(previousFramePreedit) {
            left.removeLast(previousFramePreedit.count)
        }
        return left.hasSuffix(word) ? left : left + word
    }

    /// After a Chinese commit, the model reorders the dictionary's next
    /// words and adds its own (`ChineseModelSuggestions`). The dictionary's
    /// list shows at once; the model's replaces it only if it comes within
    /// the deadline and before the next key.
    private func scheduleSuggestions() {
        let regionCN = currentRegionCN()
        if language == .japanese, japaneseModelRanking, allowsLearning,
           preferences.contains(.phraseSuggestions),
           let frame, !frame.composing, frame.language == "japanese",
           frame.revision > 0,
           let word = Self.insertedText(of: frame) {
            let rev = frame.revision
            let combined = effectiveLeftContext(after: word)
            let tailCtx = String(combined.unicodeScalars.suffix(8))
            guard !japaneseBlockedOrExcluded(word, regionCN: regionCN),
                  !japaneseBlockedOrExcluded(tailCtx, regionCN: regionCN) else { return }
            let baseWords = frame.candidates.filter { $0.suggestion == true }.map(\.text)
            let baseReplaces = Dictionary(frame.candidates.compactMap { c in
                c.suggestion == true ? c.replace.map { (c.text, $0) } : nil
            }, uniquingKeysWith: { a, _ in a })
            let prompt = VimeLanguageModel.sentenceContext(combined)
            guard !prompt.isEmpty else { return }
            let fromState = stateRevision
            let fromGen = stripGeneration
            let before = frame.candidates.map(\.text)
            let req = ChineseCandidateRanking.Request(
                deadline: ProcessInfo.processInfo.systemUptime + ChineseModelSuggestions.deadline)
            suggestionRequest = req
            let blocklist = japaneseBlocklist
            let exclusions = exclusionList
            // The user's next-word history for this sentence (host memory).
            let history = try? host.send("nextWordScores", text: baseWords.joined(separator: "\n"))
            let remembered = history?.remembered ?? []
            let userScores = Dictionary((history?.scores ?? []).map { ($0.text, $0.score) },
                                        uniquingKeysWith: max)
            JapaneseCandidateWorker.modelQueue.async { [weak self] in
                let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
                guard !req.isCancelled, !storage.isSuspended else { return }
                let warm = storage.isReady(for: .japanese)
                let loaded = storage.japaneseV6Model
                let cancelled = { req.isCancelled || storage.isSuspended }
                guard warm, let v6 = loaded,
                      let scored = try? v6.scoredNextWords(prompt: prompt, history: remembered, cancelled: cancelled),
                      !req.isCancelled else { return }
                let ordered = Self.rankedJapaneseSuggestions(
                    base: baseWords, replaces: baseReplaces, generated: scored.generated, history: scored.history,
                    userScores: userScores, leftContext: combined, blocklist: blocklist
                ) { pool in v6.rerankPostComposition(pool, prompt: prompt, cancelled: cancelled) }
                guard !req.isCancelled else { return }
                var deduped: [String] = []
                for cand in ordered {
                    if cand.isEmpty || cand == word || deduped.contains(cand) { continue }
                    if blocklist.matches(cand) || blocklist.matches(tailCtx + cand) ||
                        !LearningExclusionPolicy.allowsLearning(cand, active: regionCN, list: exclusions) ||
                        !LearningExclusionPolicy.allowsLearning(tailCtx + cand, active: regionCN, list: exclusions) {
                        continue
                    }
                    deduped.append(cand)
                    if deduped.count >= 12 { break }
                }
                guard !deduped.isEmpty, deduped != baseWords else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.allowsLearning, self.preferences.contains(.phraseSuggestions),
                          self.stateRevision == fromState, self.engine.owner === self,
                          !req.isCancelled else { return }
                    if let nowLeft = self.leftContextProvider?(), !nowLeft.isEmpty, !nowLeft.hasSuffix(word) {
                        return
                    }
                    let regionNow = self.currentRegionCN()
                    let finalWords = deduped.filter { cand in
                        !self.japaneseBlockedOrExcluded(cand, regionCN: regionNow) &&
                            !self.japaneseBlockedOrExcluded(tailCtx + cand, regionCN: regionNow)
                    }
                    guard !finalWords.isEmpty, finalWords != baseWords,
                          let next = try? self.host.send("setSuggestions",
                                                         text: finalWords.joined(separator: "\n"),
                                                         revision: rev)
                    else { return }
                    _ = self.accept(next, preserveStripGeneration: !baseWords.isEmpty)
                    if baseWords.isEmpty {
                        self.rankedFrom = (fromGen, before)
                    }
                    self.onCandidatesChange?()
                }
            }
            return
        }
        guard language == .chinese, chineseModelEnabled, allowsLearning, preferences.contains(.phraseSuggestions),
              let frame, !frame.composing, frame.language == "chinese",
              frame.revision > 0,
              let word = Self.insertedText(of: frame), word.unicodeScalars.last.map(Self.isHan) == true
        else { return }
        let rev = frame.revision
        var left = leftContextProvider?() ?? ""
        if left.isEmpty { left = committedLeftContext }
        if !previousFramePreedit.isEmpty && left.hasSuffix(previousFramePreedit) {
            left.removeLast(previousFramePreedit.count)
        }
        let combined = left.hasSuffix(word) ? left : left + word
        let tailCtx = String(combined.unicodeScalars.suffix(8))
        guard !chineseBlockedOrExcluded(word, regionCN: regionCN),
              !chineseBlockedOrExcluded(tailCtx, regionCN: regionCN) else { return }
        let traditional = frame.traditional
        let wordSimp = traditional ? simplified(word) : word
        let dictionary = frame.candidates.filter { $0.suggestion == true }.map {
            RimeContinuation(text: $0.text, genuine: traditional ? simplified($0.text) : $0.text, code: "")
        }
        let rawContext = ChineseInputSession.suggestionContext(left: left, after: word, sent: nil)
        let context = traditional ? simplified(rawContext) : rawContext
        let display: @Sendable (String) -> String = { text in
            traditional ? text.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? text : text
        }
        let fromState = stateRevision
        let fromGen = stripGeneration
        let before = frame.candidates.map(\.text)
        ChineseModelSuggestions.rank(word: wordSimp, context: context, rime: dictionary,
                                     limit: ChineseInputSession.suggestionLimit, display: display) { [weak self] ranked in
            guard let self, self.allowsLearning, self.preferences.contains(.phraseSuggestions),
                  let ranked, !ranked.isEmpty, self.stateRevision == fromState, self.engine.owner === self else { return }
            if let nowLeft = self.leftContextProvider?(), !nowLeft.isEmpty, !nowLeft.hasSuffix(word) {
                return
            }
            let regionNow = self.currentRegionCN()
            let baseTexts = dictionary.map(\.text)
            var seen = Set<String>()
            var filtered: [String] = []
            for base in baseTexts {
                let simpBase = traditional ? self.simplified(base) : base
                if base.isEmpty || self.chineseBlockedOrExcluded(base, regionCN: regionNow) ||
                    self.chineseBlockedOrExcluded(tailCtx + base, regionCN: regionNow) ||
                    self.chineseBlockedOrExcluded(simpBase, regionCN: regionNow) ||
                    self.chineseBlockedOrExcluded(tailCtx + simpBase, regionCN: regionNow) {
                    continue
                }
                if seen.insert(base).inserted { filtered.append(base) }
            }
            for item in ranked {
                if filtered.count >= ChineseInputSession.suggestionLimit { break }
                let candidateText = item.text
                let checkKey = item.genuine.isEmpty ? candidateText : item.genuine
                if candidateText.isEmpty || self.chineseBlockedOrExcluded(candidateText, regionCN: regionNow) ||
                    self.chineseBlockedOrExcluded(tailCtx + candidateText, regionCN: regionNow) ||
                    self.chineseBlockedOrExcluded(checkKey, regionCN: regionNow) ||
                    self.chineseBlockedOrExcluded(tailCtx + checkKey, regionCN: regionNow) {
                    continue
                }
                if seen.insert(candidateText).inserted { filtered.append(candidateText) }
            }
            guard !filtered.isEmpty, filtered != baseTexts,
                  let next = try? self.host.send("setSuggestions",
                                                 text: filtered.joined(separator: "\n"),
                                                 revision: rev)
            else { return }
            _ = self.accept(next, preserveStripGeneration: !baseTexts.isEmpty)
            if baseTexts.isEmpty {
                self.rankedFrom = (fromGen, before)
            }
            self.onCandidatesChange?()
        }
    }

    private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F: true
        default: false
        }
    }

    private func refreshState() {
        if let state = try? host.send("state") { _ = accept(state) }
    }

    /// Points the shared host at this session's language and layout.
    private func activate() {
        engine.syncSystemLexicon()
        engine.syncEmojiTones(emojiTonesProvider())
        refreshRegionPolicy()
        guard engine.owner !== self else { return }
        engine.owner = self
        // Each step stands alone: a scheme the dictionary lacks must not
        // keep the host in the previous session's language.
        _ = try? host.configure(preferences)
        if language == .chinese { _ = try? host.setShuangpin(NativeShuangpin(rawValue: shuangpin.rawValue)) }
        if let calendar { _ = try? host.setCalendarFormat(date: calendar.date, time: calendar.time) }
        _ = try? host.startInput(allowLearning: allowsLearning)
        if let mode = try? setMode() { _ = accept(mode) }
    }

    private func refreshRegionPolicy() {
        let active = regionPolicyOverride?() ?? LearningExclusionPolicy.isActive()
        setPreference(.regionCN, active)
    }

    @discardableResult
    private func setMode() throws -> NativeFrame {
        if language == .english {
            let chinese = try host.send("setMode", value: 0, extra: 0)
            return chinese.language == "english" ? chinese : try host.send("toggleEnglish")
        }
        let layout = Int32(Self.layouts.firstIndex(of: chineseLayout) ?? 0)
        let base = try host.send("setMode", value: Self.languageCodes[language] ?? 0,
                                 extra: language == .chinese ? layout : 0)
        if englishMode && base.language != "english" {
            return try host.send("toggleEnglish")
        }
        return base
    }

    /// Without a personal store there is nothing to acknowledge, but the
    /// field still gets suggestions.
    private var learningAllowed: Bool { allowsLearning && engine.learns }

    /// Sends the whole preference set again, after one option changed.
    private func setPreference(_ option: NativePreferences, _ enabled: Bool) {
        let next = enabled ? preferences.union(option) : preferences.subtracting(option)
        guard next != preferences else { return }
        preferences = next
        guard engine.owner === self else { return }
        if let configured = try? host.configure(preferences) {
            _ = accept(configured)
            onCandidatesChange?()
        }
    }

    // MARK: Conversions

    static func edits(of frame: NativeFrame) -> [KeyboardEdit] {
        frame.edits.flatMap { edit -> [KeyboardEdit] in
            if let text = edit.insert { return [.insert(text)] }
            if let count = edit.delete { return Array(repeating: .deleteBackward, count: max(0, count)) }
            if edit.return == true { return [.returnKey] }
            if let move = edit.move { return [.moveCursor(horizontal: move, vertical: 0)] }
            return []
        }
    }

    /// The text a frame writes, for checking the editor shows it.
    static func insertedText(of frame: NativeFrame) -> String? {
        let text = frame.edits.compactMap(\.insert).joined()
        return text.isEmpty ? nil : text
    }

    static func presentation(_ candidate: NativeFrame.Candidate, token: CandidateSelectionToken,
                             originalInput: String? = nil) -> CandidatePresentation {
        let source: CandidateSource = token.kind == .suggestion ? .contextPrediction
            : candidate.emoji == true ? .emoji
            : candidate.special == true ? .specialConversion
            : candidate.suggestion == true ? .prediction
            : candidate.correction == true ? .typoCorrection : .conversion
        let correction: CorrectionSuggestion? = {
            guard candidate.correction == true,
                  let orig = candidate.originalReading, let sugg = candidate.suggestedReading,
                  !orig.isEmpty, !sugg.isEmpty else { return nil }
            let kind = candidate.correctionKind.flatMap(CorrectionKind.init(rawValue:)) ?? .phonetic
            let unit: CorrectionSuggestion.Unit = candidate.correctionRomanUnit == true ? .romanInput : .kanaReading
            var soundEdits: [CorrectionSoundEdit] = []
            if kind == .phonetic {
                let origChars = Array(orig), suggChars = Array(sugg)
                if origChars.count == suggChars.count {
                    for idx in origChars.indices where origChars[idx] != suggChars[idx] {
                        soundEdits.append(CorrectionSoundEdit(offset: idx, original: String(origChars[idx]),
                                                              replacement: String(suggChars[idx])))
                    }
                }
            }
            var item = CorrectionSuggestion(
                originalReading: orig, suggestedReading: sugg,
                correctedRomanInput: candidate.correctedRoman, kind: kind,
                rangeOffset: candidate.correctionOffset ?? 0,
                rangeLength: candidate.correctionLength ?? orig.count,
                rangeUnit: unit, errorCost: candidate.correctionCost ?? 1,
                originalInput: originalInput,
                method: soundEdits.count >= 2 ? "phoneticPair" : "topologyOrPhonetic")
            item.soundEdits = soundEdits
            return item
        }()
        return CandidatePresentation(text: candidate.text, source: source, consumedInputCount: candidate.consumed,
                                     correction: correction, selectionToken: token,
                                     detailAnnotation: candidate.replace.map { String(localized: "替换「\($0)」") }
                                        ?? candidate.note ?? candidate.hint,
                                     rubyReading: candidate.ruby)
    }

    private static func stripPresentations(for frame: NativeFrame, sessionID: UUID,
                                           generation: Int) -> [CandidatePresentation] {
        let origRaw = frame.language == "japanese" ? frame.raw : nil
        return frame.candidates.enumerated().compactMap { index, candidate in
            if frame.composing, let note = candidate.note,
               note.hasPrefix("半角片假名") || note.hasPrefix("全角英数字") {
                return nil
            }
            return presentation(candidate, token: CandidateSelectionToken(
                sessionID: sessionID, generation: generation, index: index,
                kind: frame.composing ? .composition : .suggestion), originalInput: origRaw)
        }
    }

    // MARK: State

    public var inputTraits: KeyboardInputTraits {
        let english = frame?.language == "english"
        let shown: KeyboardInputLanguage = english ? .english : language == .english ? .chinese : language
        let composing = frame?.composing == true
        switch shown {
        case .chinese:
            return KeyboardInputTraits(language: .chinese, modeLabel: frame?.mode ?? "简",
                alternateLanguage: .english, supportsPrimaryVariant: true,
                traditionalChinese: frame?.traditional == true,
                primaryVariantAccessibilityLabel: KeyboardInputTraits.Titles.switchScript,
                compositionInputSymbols: Set(frame?.compositionSymbols ?? []).union(["'"]),
                comma: frame?.comma ?? "，", period: frame?.period ?? "。",
                compositionSpaceTitle: nil)
        case .japanese:
            var symbols = Set(frame?.compositionSymbols ?? []).union(["'", "-", "ー", "@"])
            if composing { symbols.formUnion([":", "%", "/"]) }
            let rawLower = (frame?.raw ?? "").lowercased()
            if rawLower.hasPrefix("u") { symbols.insert("+") }
            if rawLower.contains("@") { symbols.insert(".") }
            return KeyboardInputTraits(language: .japanese, modeLabel: frame?.mode ?? "あ",
                alternateLanguage: .english, supportsPrimaryVariant: true,
                primaryVariantAccessibilityLabel: KeyboardInputTraits.Titles.switchKana,
                prolongedInput: frame?.prolonged ?? "ー",
                compositionInputSymbols: symbols,
                convertsNumbers: frame?.convertsNumbers ?? !preferences.contains(.disableJapaneseNumberForms),
                comma: frame?.comma ?? "、", period: frame?.period ?? "。",
                compositionSpaceTitle: (frame?.space == "次候補" || selectedIndex != nil)
                    ? KeyboardInputTraits.Titles.nextCandidate : KeyboardInputTraits.Titles.convert,
                compositionReturnTitle: KeyboardInputTraits.Titles.commit)
        case .korean:
            return KeyboardInputTraits(language: .korean, modeLabel: "한", alternateLanguage: .english,
                comma: ",", period: ".",
                compositionSpaceTitle: KeyboardInputTraits.Titles.space,
                compositionReturnTitle: KeyboardInputTraits.Titles.newline)
        case .english:
            let primary = language == .english ? KeyboardInputLanguage.chinese : language
            return KeyboardInputTraits(language: .english, modeLabel: "A", alternateLanguage: primary,
                comma: ",", period: ".", compositionSpaceTitle: composing ? KeyboardInputTraits.Titles.confirm : nil)
        }
    }

    public var isComposing: Bool { frame?.composing == true }
    public var suppressesEnglishCompletions: Bool { frame?.suppressEnglish == true }
    /// The marked text without the gaps shown between pinyin syllables.
    public var composition: String {
        isComposing ? (frame?.composition ?? (frame?.preedit ?? "").replacingOccurrences(of: "\u{2006}", with: "")) : ""
    }
    public var raw: String { isComposing ? (frame?.raw ?? composition) : "" }
    public var markedText: KeyboardPreedit? {
        guard let frame, frame.composing else { return nil }
        let shown = frame.language == "chinese" &&
            ["nineKey", "shuangpin", "jyutping"].contains(frame.chineseLayout)
            ? frame.preedit.replacingOccurrences(of: " ", with: "\u{2006}")
            : frame.preedit
        return KeyboardPreedit(text: shown, selectedRange: frame.selectedRange)
            ?? KeyboardPreedit(text: shown)
    }
    public var candidatePresentations: [CandidatePresentation] { isComposing ? presentations : [] }
    public var stripPresentations: [CandidatePresentation] { presentations }
    public var showsStrip: Bool { (frame?.strip == true && !presentations.isEmpty) || reconvertibleCommit != nil }
    public var candidatesAreCurrent: Bool { true }
    public var publishesCandidatesSynchronously: Bool { true }
    public var selectedIndex: Int? { frame?.candidates.firstIndex { $0.selected == true } }
    public var candidateResultReadyAt: TimeInterval? { nil }
    public var neuralModeSuspendedForMemoryPressure: Bool {
        ranksWithModel && JapaneseCandidateWorker.LanguageModelStorage.shared.isSuspended
    }
    public var conversionRangeDescription: String? {
        guard language == .japanese, isComposing, let range = frame?.range, range.contains("｜") else { return nil }
        return range
    }

    public var candidateCount: Int { expanded?.items.count ?? candidatePresentations.count }
    public func candidatePage(offset: Int, limit: Int) -> [CandidatePresentation] {
        let items = expanded?.items ?? candidatePresentations
        return Array(items.dropFirst(max(0, offset)).prefix(max(0, limit)))
    }

    public var leadingSyllables: [String] { isComposing ? frame?.syllables ?? [] : [] }
    public var currentLeadingSyllable: String? { isComposing ? frame?.syllable : nil }
    public var correctedLeadingSyllables: Set<String> { Set(frame?.correctedSyllables ?? []) }

    // MARK: Typing

    public func type(_ text: String) -> [KeyboardEdit] {
        if let held = reconversionLayout, !held.typing, !(text == "'" && isComposing) {
            return restoreReconversionLayout(confirming: true) + type(text)
        }
        activate()
        flushConfirmedLearningIfReady()
        let started = ProcessInfo.processInfo.systemUptime
        do {
            let next = try host.send("type", value: 0, extra: 0, text: text, revision: 0)
            Self.log("type", since: started, candidates: next.candidates.count)
            let edits = accept(next)
            scheduleRanking()
            return edits
        } catch NativeSession.Failure.engine(3) {
            Self.log("type", since: started, error: NativeSession.Failure.engine(3))
            if !text.isEmpty, composition.count + text.count <= 128,
               !(isComposing && inputTraits.compositionInputSymbols.contains(text)) {
                return insertLiteral(text)
            }
            refreshState()
            return []
        } catch {
            Self.log("type", since: started, error: error)
            refreshState()
            return []
        }
    }
    public func backspace() -> [KeyboardEdit] {
        if !isComposing && frame?.reconvert != nil {
            activate()
            noteLeftContext(afterEdits: false)
        }
        return run("backspace", extra: 1)
    }
    public func space() -> [KeyboardEdit] { run("space") }
    public func space(alternateWidth: Bool) -> [KeyboardEdit] { run(alternateWidth ? "spaceAlternate" : "space") }
    public func enter() -> [KeyboardEdit] { run("enter") }
    public func confirm() -> [KeyboardEdit] { isComposing ? run("confirmUnit") : [] }
    public func confirmAll() -> [KeyboardEdit] { isComposing ? run("confirm") : [] }
    public func insertLiteral(_ text: String) -> [KeyboardEdit] { run("insertLiteral", text: text) }
    public func dismissSuggestions() { run("dismissSuggestions") }

    /// The kana pad edits the last kana typed: a repeated tap, dakuten or
    /// small kana. The transform sees hiragana in either kana mode.
    public func replaceLastKana(_ transform: (Character) -> Character?) -> [KeyboardEdit]? {
        guard language == .japanese, frame?.language == "japanese", isComposing, selectedIndex == nil,
              let reading = frame?.range?.replacingOccurrences(of: "｜", with: ""),
              let rawLast = reading.last else { return nil }
        let last: Character = {
            guard rawLast.unicodeScalars.count == 1, let scalar = rawLast.unicodeScalars.first,
                  (0x30A1...0x30F4).contains(scalar.value),
                  let hira = UnicodeScalar(scalar.value - 0x60) else { return rawLast }
            return Character(hira)
        }()
        guard let next = transform(last) else { return nil }
        return run("replaceLastKana", text: String(next))
    }

    public func acceptsCompositionSymbol(_ text: String) -> Bool {
        guard isComposing, frame?.language == "chinese" else { return false }
        if inputTraits.compositionInputSymbols.contains(text) { return true }
        if frame?.chineseLayout == "fullPinyin", let raw = frame?.raw,
           raw == "v" || (raw.hasPrefix("v") && raw.dropFirst().allSatisfy { ("0"..."9").contains($0) || $0 == "." }) {
            return ChineseSpecialConversions.canAppendToVBuffer(raw, text: text)
        }
        // Digits join Chinese input (nihao1, v123), as in the old session;
        // nine-key has its own digits.
        return frame?.chineseLayout != "nineKey"
            && !text.isEmpty && text.unicodeScalars.allSatisfy { ("0"..."9").contains($0) }
    }

    /// Moves the caret inside the marked text, in UTF-16 units of it.
    public func moveCaret(toPreeditOffset offset: Int) -> [KeyboardEdit]? {
        guard isComposing else { return nil }
        return run("moveCaret", value: Int32(clamping: offset))
    }

    public func chooseLeadingSyllable(_ syllable: String) -> [KeyboardEdit] { run("chooseSyllable", text: syllable) }
    public func activateEnglish() -> [KeyboardEdit] { frame?.language == "english" ? [] : toggleEnglish() }
    public func toggleEnglish() -> [KeyboardEdit] {
        hostEpoch += 1
        return run("toggleEnglish")
    }

    public func togglePrimaryVariant() -> [KeyboardEdit] {
        guard frame?.language != "english" else { return [] }
        // Japanese: hiragana or katakana, kept by the host.
        if language == .japanese { return run("togglePrimaryVariant") }
        guard language == .chinese else { return [] }
        let edits = run("togglePrimaryVariant")
        let enabled = frame?.traditional == true
        let bit: NativePreferences = chineseLayout.traditionalByDefault ? .traditionalLayouts : .traditionalChinese
        if enabled {
            preferences.formUnion(bit)
        } else {
            preferences.subtract(bit)
        }
        return edits
    }

    // MARK: Candidates

    public func chooseCandidate(_ token: CandidateSelectionToken) -> [KeyboardEdit] {
        guard token.sessionID == sessionID else { return [] }
        if let expanded, token.generation == expanded.generation {
            KeyboardDiagnosticLog.count("select.expanded.index.\(min(token.index, 50) / 10 * 10)")
            return run("selectExpanded", value: Int32(token.index), revision: expanded.frame.revision)
        }
        var index = token.index
        // Tapped on the list just before the model reordered it.
        if let rankedFrom, token.generation == rankedFrom.generation, rankedFrom.texts.indices.contains(index),
           let currentFrame = frame,
           let moved = currentFrame.candidates.firstIndex(where: { $0.text == rankedFrom.texts[index] }) {
            index = moved
        } else if token.generation != stripGeneration {
            return []
        }
        guard let frame, frame.candidates.indices.contains(index) else { return [] }
        if !frame.composing {
            if learningContextProvider?()?.hasSelection == true {
                dismissSuggestions()
                return []
            }
            if let provider = leftContextProvider, let inserted = lastInserted, !inserted.isEmpty,
               !(provider() ?? "").hasSuffix(inserted) {
                dismissSuggestions()
                return []
            }
        }
        activate()
        flushConfirmedLearningIfReady()
        // Which position was chosen, and from which list: no text.
        KeyboardDiagnosticLog.count("select.\(frame.composing ? "composition" : "suggestion").index.\(min(index, 10))")
        if rankedFrom != nil { KeyboardDiagnosticLog.count("select.modelRanked") }
        let started = ProcessInfo.processInfo.systemUptime
        let picked = frame.candidates[index]
        if frame.composing, picked.generated == true, allowsLearning {
            // As ChineseInputSession.chooseGenerated: the sentence joins the
            // contextual cache that generation itself is scored with.
            ChinesePersonalRankingCache.shared.record(
                prevText: leftContextProvider?() ?? committedLeftContext,
                committed: (frame.chosen ?? "") + (picked.genuine ?? picked.text),
                input: frame.raw ?? frame.openRaw ?? "",
                exclusionsActive: currentRegionCN(), exclusionList: exclusionList)
        }
        do {
            let next = try host.select(index, in: frame)
            Self.log("select", since: started, candidates: next.candidates.count)
            let edits = accept(next)
            scheduleRanking()
            return edits
        } catch {
            Self.log("select", since: started, error: error)
            refreshState()
            return []
        }
    }

    public func setExpandedCandidates(_ enabled: Bool) {
        guard enabled else {
            isPanelExpanded = false
            if expanded != nil {
                expanded = nil
                _ = try? host.send("setExpanded", value: 0)
            }
            return
        }
        activate()
        _ = try? host.send("setExpanded", value: 1)
        guard let list = try? host.send("expandedCandidates", value: 512) else { return }
        isPanelExpanded = true
        expandedGeneration += 1
        let origRaw = list.language == "japanese" ? list.raw : nil
        let items = list.candidates.enumerated().map { index, candidate in
            Self.presentation(candidate, token: CandidateSelectionToken(
                sessionID: sessionID, generation: expandedGeneration, index: index,
                kind: list.composing ? .composition : .suggestion), originalInput: origRaw)
        }
        expanded = (expandedGeneration, list, items)
    }

    /// The actions a long press offers: characters to type one by one, and
    /// whether the word was learned and can be forgotten.
    private func actions(for token: CandidateSelectionToken) -> NativeFrame? {
        guard let source = source(of: token) else { return nil }
        return try? host.send("candidateActions", value: Int32(source.index), text: source.panel,
                              revision: source.frame.revision)
    }

    /// The list a token was taken from, while it is still the one shown; a
    /// token from an older list acts on nothing, as in the old session.
    private func source(of token: CandidateSelectionToken) -> (frame: NativeFrame, panel: String, index: Int)? {
        guard token.sessionID == sessionID else { return nil }
        if let expanded, token.generation == expanded.generation, expanded.frame.candidates.indices.contains(token.index) {
            return (expanded.frame, "expanded", token.index)
        }
        if let rankedFrom, token.generation == rankedFrom.generation, rankedFrom.texts.indices.contains(token.index),
           let frame, let moved = frame.candidates.firstIndex(where: { $0.text == rankedFrom.texts[token.index] }),
           frame.candidates.indices.contains(moved) {
            return (frame, "", moved)
        }
        if token.generation == stripGeneration, let frame, frame.candidates.indices.contains(token.index) {
            return (frame, "", token.index)
        }
        return nil
    }

    public func forgettableCandidate(_ token: CandidateSelectionToken) -> String? { actions(for: token)?.forget }
    public func forgetCandidate(_ token: CandidateSelectionToken) {
        guard let source = source(of: token) else { return }
        run("forgetCandidate", value: Int32(source.index), text: source.panel, revision: source.frame.revision)
        onCandidatesChange?()
    }

    public func candidateCharacters(_ token: CandidateSelectionToken) -> [String]? {
        guard let characters = actions(for: token)?.characters, !characters.isEmpty else { return nil }
        return characters
    }

    public func chooseCharacter(_ token: CandidateSelectionToken, at offset: Int) -> [KeyboardEdit] {
        guard let source = source(of: token) else { return [] }
        return run("chooseCharacter", value: Int32(source.index),
                   text: (source.panel.isEmpty ? "" : "expanded:") + String(offset), revision: source.frame.revision)
    }

    // MARK: Japanese conversion

    public func adjustConversionRange(by delta: Int) {
        run("adjustRange", value: Int32(clamping: delta))
        onCandidatesChange?()
    }
    public func resetConversionRange() {
        run("adjustRange", value: 0)
        onCandidatesChange?()
    }

    public var reconvertibleCommit: (text: String, reading: String)? {
        guard let reading = frame?.reconvert, let text = lastInserted else { return nil }
        return (text, reading)
    }
    public func reconvertCommit() -> [KeyboardEdit] {
        activate()
        noteLeftContext(afterEdits: false)
        return run("reconvertCommit")
    }

    /// Reopens the host's selection as a composition. The host reads it
    /// from its own dictionary, so every Chinese layout can reconvert
    /// without switching to full pinyin. When no selection exists, temporarily
    /// switches to full pinyin so non-full-pinyin layouts can still edit the reading.
    public func reconvert(_ reading: [String], chineseLayout: ChineseKeyboardLayout,
                          shuangpin: ShuangpinScheme) -> [KeyboardEdit] {
        guard allowsLearning, !reading.isEmpty, !isComposing, language != .korean else { return [] }
        if let surface = selectedTextProvider?(), !surface.isEmpty {
            let edits = run("selectionReading", value: 1, text: surface)
            if isComposing { return edits }
        }
        switch language {
        case .japanese: return type(reading.joined())
        case .chinese:
            let restoreLayout = chineseLayout != .fullPinyin ? chineseLayout : self.chineseLayout
            if restoreLayout != .fullPinyin {
                reconversionLayout = (restoreLayout, shuangpin, true)
                setChineseLayout(.fullPinyin, shuangpin: shuangpin)
            }
            let edits = type(reading.joined(separator: "'"))
            reconversionLayout?.typing = false
            return edits
        default: return []
        }
    }

    /// Returns the user's held layout once the reconversion's composition ends.
    public func endReconversion() {
        guard !isComposing else { return }
        _ = restoreReconversionLayout(confirming: false)
    }

    private func restoreReconversionLayout(confirming: Bool) -> [KeyboardEdit] {
        guard let held = reconversionLayout else { return [] }
        reconversionLayout = nil
        let edits = confirming && isComposing ? confirm() : []
        setChineseLayout(held.layout, shuangpin: held.shuangpin)
        return edits
    }

    // MARK: Korean 천지인

    public func typeCheonjiin(_ stroke: Character) -> [KeyboardEdit] { run("cheonjiin", text: String(stroke)) }
    public func endCheonjiinCycle() -> [KeyboardEdit] { run("cheonjiinNext") }
    public func typeCheonjiinPunctuation() -> [KeyboardEdit] { run("cheonjiinPunctuation") }

    // MARK: Preferences

    public func updateIntelligence(ranking: CandidateRankingMode, suggestionsEnabled: Bool) {
        let wasRanking = japaneseModelRanking
        japaneseModelRanking = ranking == .languageModel
        if !wasRanking && japaneseModelRanking {
            JapaneseCandidateWorker.LanguageModelStorage.shared.setSuspended(false)
        }
        setPreference(.phraseSuggestions, suggestionsEnabled)
    }
    public func setChineseLanguageModel(_ enabled: Bool) {
        let wasEnabled = chineseModelEnabled
        chineseModelEnabled = enabled
        if !wasEnabled && enabled {
            JapaneseCandidateWorker.LanguageModelStorage.shared.setSuspended(false)
        }
    }
    public func setUndoesCommitOnBackspace(_ enabled: Bool) { setPreference(.undoConversion, enabled) }
    public func setFullWidthSpace(_ enabled: Bool) { setPreference(.fullWidthSpace, enabled) }
    public func setLiveConversion(_ enabled: Bool) { setPreference(.liveConversion, enabled) }
    public func setJapanesePunctuation(_ style: JapanesePunctuationStyle) {
        setPreference(.japaneseComma, style.commaMark == "，")
        setPreference(.japanesePeriod, style.periodMark == "．")
    }
    public func setPinyinLookupEnabled(_ enabled: Bool) { setPreference(.pinyinLookup, enabled) }
    public func setKatakanaEnglishEnabled(_ enabled: Bool) { setPreference(.katakanaEnglish, enabled) }
    public func setTraditionalChinese(_ enabled: Bool) {
        setPreference([.traditionalChinese, .traditionalLayouts], enabled)
    }
    public func setTraditionalLayouts(_ enabled: Bool) { setPreference(.traditionalLayouts, enabled) }
    public func setChinesePunctuation(_ enabled: Bool) { setPreference(.asciiChineseSymbols, !enabled) }
    public func setJapaneseFullWidthSymbols(_ enabled: Bool) { setPreference(.asciiJapaneseSymbols, !enabled) }
    public func setJapaneseNumberForms(_ enabled: Bool) { setPreference(.disableJapaneseNumberForms, !enabled) }
    public func setRegionCN(_ enabled: Bool) {
        regionPolicyOverride = { enabled }
        setPreference(.regionCN, enabled)
    }
    public func setTaiwanTraditional(_ enabled: Bool) { setPreference(.taiwanTraditional, enabled) }
    public func setFuzzyPinyin(_ groups: FuzzyPinyin) {
        setPreference(.fuzzyRetroflex, groups.contains(.retroflex))
        setPreference(.fuzzyNasal, groups.contains(.nasal))
        setPreference(.fuzzyInitials, groups.contains(.initials))
    }
    public func setCorrectionSpellingHints(_ enabled: Bool) { setPreference(.spellingHints, enabled) }
    public func setRadicalLookup(_ enabled: Bool) { setPreference(.disableChineseRadicalLookup, !enabled) }
    public func setKoreanEnglishEnabled(_ enabled: Bool) { setPreference(.koreanOnly, !enabled) }

    public func setChineseLayout(_ layout: ChineseKeyboardLayout, shuangpin: ShuangpinScheme) {
        let changed = layout != chineseLayout || shuangpin != self.shuangpin
        chineseLayout = layout
        self.shuangpin = shuangpin
        guard changed, language == .chinese, engine.owner === self else { return }
        _ = try? host.setShuangpin(NativeShuangpin(rawValue: shuangpin.rawValue))
        if let mode = try? setMode() {
            let edits = accept(mode)
            if !edits.isEmpty {
                onCommittedEdits?(KeyboardCommitBatch(hostEpoch: hostEpoch, edits: edits))
            }
            scheduleRanking()
            onCandidatesChange?()
        }
    }

    public func setSpecialConversionFormats(date: ChineseSpecialConversions.DateFormat,
                                            time: ChineseSpecialConversions.TimeFormat) {
        guard let date = NativeDateFormat(rawValue: date.rawValue),
              let time = NativeTimeFormat(rawValue: time.rawValue) else { return }
        calendar = (date, time)
        guard engine.owner === self else { return }
        if let formatted = try? host.setCalendarFormat(date: date, time: time) {
            _ = accept(formatted)
            onCandidatesChange?()
        }
    }

    // MARK: Fields and learning

    public func prepareForInput() {
        _ = JapaneseCandidateWorker.LanguageModelStorage.shared.resumeAfterPressure()
        refreshRegionPolicy()
        activate()
        noteLeftContext()
    }

    public func reset(preservingContext: Bool) {
        cancelAsyncModelWork()
        sentenceInput = ""
        lateMark = nil
        if pendingLearning != nil { invalidateLearningFeedback() }
        if reconversionLayout != nil { _ = restoreReconversionLayout(confirming: false) }
        refreshRegionPolicy()
        if preservingContext {
            run("clearComposition")
        } else {
            hostEpoch += 1
            englishMode = (language == .english)
            isPanelExpanded = false
            expanded = nil
            lastInserted = nil
            committedLeftContext = ""
            activate()
            if let started = try? host.startInput(allowLearning: allowsLearning) {
                _ = accept(started)
                if let mode = try? setMode() { _ = accept(mode) }
            }
        }
        onCandidatesChange?()
    }

    func didResetUserLearning() {
        cancelAsyncModelWork()
        sentenceInput = ""
        lateMark = nil
        pendingLearning = nil
        lastInserted = nil
        committedLeftContext = ""
        if engine.owner === self {
            refreshState()
            onCandidatesChange?()
        }
    }

    /// Tells the host the text before the caret: it checks English
    /// replacements and continues Chinese suggestions from it.
    private func noteLeftContext(afterEdits: Bool = false) {
        guard engine.owner === self else { return }
        guard allowsLearning else {
            _ = try? host.send("setLeftContext", text: "")
            return
        }
        var context = leftContextProvider?() ?? committedLeftContext
        if afterEdits, let provided = leftContextProvider?(),
           let inserted = lastInserted, !inserted.isEmpty,
           !provided.hasSuffix(inserted) {
            context = String((provided + inserted).unicodeScalars.suffix(64))
        }
        _ = try? host.send("setLeftContext", text: context)
    }

    private func editorConfirms(_ inserted: String) -> Bool {
        guard let provider = learningContextProvider else { return true }
        return (provider()?.before ?? "").hasSuffix(inserted)
    }

    private func flushConfirmedLearningIfReady() {
        guard let pending = pendingLearning else { return }
        if pending.confirmed || editorConfirms(pending.inserted) {
            finishLearningFeedback()
        }
    }

    public func didApplyEdits(_ edits: [KeyboardEdit]) {
        if edits.isEmpty {
            if let pending = pendingLearning, editorConfirms(pending.inserted) {
                pendingLearning?.confirmed = true
            }
            noteLeftContext(afterEdits: false)
            return
        }
        let hasInsert = edits.contains {
            if case .insert = $0 { return true }
            return false
        }
        if edits.contains(.deleteToLineStart) || (!hasInsert && edits.contains(.deleteBackward)) {
            invalidateLearningFeedback()
        } else if hasInsert, let pending = pendingLearning, editorConfirms(pending.inserted) {
            pendingLearning?.confirmed = true
        }
        noteLeftContext(afterEdits: true)
    }

    /// Confirms the last choice if the editor shows it, so the host learns it.
    public func finishLearningFeedback() {
        guard let pending = pendingLearning else { return }
        pendingLearning = nil
        let accepted = learningAllowed && (pending.confirmed || editorConfirms(pending.inserted))
        try? host.didApply(pending.frame, accepted: accepted, eventID: engine.nextEventID())
    }

    public func invalidateLearningFeedback() {
        guard let pending = pendingLearning else { return }
        pendingLearning = nil
        try? host.didApply(pending.frame, accepted: false, eventID: 0)
    }

    public func retryLanguageModel(requestID: String) {
        guard ranksWithModel,
              JapaneseCandidateWorker.LanguageModelStorage.shared.retry(requestID: requestID) else { return }
        scheduleRanking()
        onCandidatesChange?()
    }

    public func handleMemoryPressure() {
        cancelAsyncModelWork()
        JapaneseCandidateWorker.LanguageModelStorage.shared.setSuspended(true)
        JapaneseCandidateWorker.modelQueue.async {
            JapaneseCandidateWorker.LanguageModelStorage.shared.release()
        }
        ChineseCandidateRanking.release()
        if engine.owner === self {
            _ = try? host.send("handleMemoryPressure")
        }
        KeyboardDiagnosticLog.record(.memoryPressureHandled, KeyboardDiagnosticLog.memory(), tags: ["engine": "native"])
    }

    public func releaseInactiveResources() {
        cancelAsyncModelWork()
        run("releaseInactiveResources")
    }

    public func releaseLanguageModels() {
        cancelAsyncModelWork()
        if language == .chinese {
            ChineseCandidateRanking.release()
        } else if language == .japanese {
            JapaneseCandidateWorker.modelQueue.async {
                JapaneseCandidateWorker.LanguageModelStorage.shared.release(.japanese)
            }
        }
    }

    public func setCandidatePresentationPreparation(_ prepare: @escaping @Sendable (CandidatePresentation, Bool) -> Void) {
        self.prepare = prepare
    }
    public func takeInputTiming() -> TimeInterval? { nil }
}
#endif
