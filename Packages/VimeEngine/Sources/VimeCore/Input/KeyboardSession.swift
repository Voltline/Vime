import Foundation
import os
import KanaKanjiConverterModule

enum InputMode: String, CaseIterable {
    case hiragana, katakana, english
    var label: String {
        switch self {
        case .hiragana: "あ"
        case .katakana: "ア"
        case .english: "英"
        }
    }
}

/// Owns conversion state independently of the host's marked-text range.
/// Only confirmation or literal input emits committed document edits.
@MainActor
public final class KeyboardSession: KeyboardInputSession {
    private let engine: JapaneseCandidateEngine?
    private let worker: JapaneseCandidateWorker?
    private(set) var revision = 0
    public private(set) var hostEpoch = 0
    private let presentationSessionID = UUID()
    private let selectionLog = Logger(subsystem: "com.Voltline.Vime", category: "CandidateSelection")
    private var candidateListGeneration = 0
    private(set) var candidateRequestCount = 0
    private(set) var inputStartedAt: TimeInterval?
    public private(set) var candidateResultReadyAt: TimeInterval?
    private var candidateRequestStartedAt: TimeInterval?
    public private(set) var candidateInitialRequestStartedAt: TimeInterval?
    private var candidatesPending = false
    private var pendingSpaces = 0
    // This query already resolves the trailing n. Further spaces advance the
    // same conversion, rather than restarting it and discarding queued steps.
    private var boundaryRequested = false
    /// Return pressed while a live conversion is still being computed. The
    /// commit waits for this revision's result (or a short timeout), so it
    /// commits the conversion rather than the cached transition text.
    private var pendingConfirm = false
    private var pendingConfirmTask: Task<Void, Never>?
    static let pendingConfirmTimeout: Duration = .milliseconds(350)
    public var onCandidatesChange: (() -> Void)?
    public var onCommittedEdits: ((KeyboardCommitBatch) -> Void)?
    /// Host supplies the actual left context excluding its owned marked range.
    public var leftContextProvider: (() -> String?)?
    public var learningContextProvider: (() -> KeyboardLearningContext?)?
    private var pendingFeedback: PendingCandidateFeedback?
    private var feedbackTask: Task<Void, Never>?
    private var committedLeftContext = ""
    /// The last whole conversion, while the toolbar offers to return it to
    /// its reading (and backspace does, when enabled). Any other action, or a
    /// host change, forgets it.
    private var undoableCommit: (text: String, reading: ComposingText)?
    private(set) var undoesCommitOnBackspace = false
    public func setUndoesCommitOnBackspace(_ enabled: Bool) {
        undoesCommitOnBackspace = enabled
    }
    private(set) var fullWidthSpace = false
    public func setFullWidthSpace(_ enabled: Bool) {
        fullWidthSpace = enabled
    }
    /// Live conversion (ライブ変換): the hiragana preedit shows the best
    /// conversion, and confirming commits exactly the text it shows.
    private(set) var liveConversion = false
    private(set) var punctuationStyle = JapanesePunctuationStyle.touten
    public func setJapanesePunctuation(_ style: JapanesePunctuationStyle) { punctuationStyle = style }

    public func setLiveConversion(_ enabled: Bool) {
        guard enabled != liveConversion else { return }
        flushPendingConfirm()
        liveConversion = enabled
        liveSurfaces = [:]
        if isComposing { refresh(); onCandidatesChange?() }
    }
    /// Letters shown as pinyin are not romaji, so there is nothing to convert live.
    private var convertsLive: Bool { liveConversion && mode == .hiragana && !showsPinyinLetters }
    /// Live text by reading, for this composition only. While a result is
    /// pending, the longest known prefix keeps its conversion on screen.
    private var liveSurfaces: [String: String] = [:]
    /// 中日混输: kanji words typed by their Mandarin reading, or a per-character
    /// mix of pinyin and romaji, join the candidates (PinyinLookupCandidates).
    /// Off until the view sets it from KeyboardPreferences.pinyinLookupInJapanese,
    /// so headless and test sessions keep the plain Japanese list. A change
    /// refreshes the composition, except while a candidate is selected: that
    /// list is frozen until the user commits or edits.
    var pinyinLookupEnabled = false {
        didSet {
            guard oldValue != pinyinLookupEnabled, isComposing, selectedIndex == nil else { return }
            refresh(); onCandidatesChange?()
        }
    }
    public func setPinyinLookupEnabled(_ enabled: Bool) { pinyinLookupEnabled = enabled }
    /// Katakana loanwords show their English source word, and English typed
    /// whole offers the katakana (EnglishKatakanaCandidates). Off until the
    /// view sets it from KeyboardPreferences.katakanaEnglish, like pinyin.
    var katakanaEnglishEnabled = false {
        didSet {
            // The table takes a few milliseconds to read; do it off the main thread.
            if katakanaEnglishEnabled { DispatchQueue.global(qos: .utility).async { _ = KatakanaEnglish.shared } }
            guard oldValue != katakanaEnglishEnabled, isComposing, selectedIndex == nil else { return }
            refresh(); onCandidatesChange?()
        }
    }
    public func setKatakanaEnglishEnabled(_ enabled: Bool) { katakanaEnglishEnabled = enabled }
    /// The bundled table unless a test supplies another, read on first use.
    lazy var katakanaEnglish: KatakanaEnglish? = KatakanaEnglish.shared
    /// The bundled table unless a test supplies another.
    var pinyinLookup: PinyinKanjiLookup? = PinyinKanjiLookup.shared
    public var reconvertibleCommit: (text: String, reading: String)? {
        guard !isComposing, let commit = undoableCommit else { return nil }
        return (commit.text, PreeditPresentation.kana(for: commit.reading, mode: mode))
    }
    public func reconvertCommit() -> [KeyboardEdit] { undoCommit() ?? [] }
    private var lastPublishedInput = ""
    private var composing = ComposingText()
    private var conversionLength: Int?
    private var expandedCandidates = false
    public func setExpandedCandidates(_ enabled: Bool) {
        guard enabled != expandedCandidates else { return }
        expandedCandidates = enabled
        // Closing a panel must not invalidate a candidate the user is touching.
        if enabled && isComposing { refresh(); onCandidatesChange?() }
    }
    public var conversionRangeDescription: String? {
        guard isComposing else { return nil }
        let reading = composition
        let length = conversionLength ?? reading.count
        return String(reading.prefix(length)) + "｜" + String(reading.dropFirst(length))
    }
    public func adjustConversionRange(by delta: Int) {
        flushPendingConfirm()
        guard isComposing else { return }
        if conversionLength == nil, delta == -1,
           let first = candidateSnapshots.first(where: { $0.fullConsumption && $0.lexical })?.candidate.data.first,
           first.ruby.count < composing.convertTarget.count {
            conversionLength = max(1, first.ruby.count)
        } else {
            conversionLength = max(1, min(composing.convertTarget.count,
                (conversionLength ?? composing.convertTarget.count) + delta))
        }
        refresh()
        onCandidatesChange?()
    }
    public func resetConversionRange() {
        flushPendingConfirm()
        conversionLength = nil
        if isComposing { refresh(); onCandidatesChange?() }
    }
    public var raw: String { composing.input.compactMap { if case .character(let c) = $0.piece { return String(c) }; return nil }.joined() }
    private(set) var mode: InputMode = .hiragana
    private(set) var candidateSnapshots: [CandidateSnapshot] = []
    var candidates: [String] { candidateSnapshots.map(\.text) }
    public var candidateCount: Int { candidateSnapshots.count }
    public func candidatePage(offset: Int, limit: Int) -> [CandidatePresentation] {
        let start = min(candidateSnapshots.count, max(0, offset))
        let end = min(candidateSnapshots.count, start + max(0, limit))
        return (start..<end).map { presentation(candidateSnapshots[$0].presentation, index: $0, kind: .composition) }
    }
    public var candidatePresentations: [CandidatePresentation] {
        candidatePage(offset: 0, limit: candidateSnapshots.count)
    }
    public var candidatesAreCurrent: Bool { !candidatesPending }
    public private(set) var selectedIndex: Int?
    private var previousJapaneseMode: InputMode = .hiragana
    /// Set by the view from KeyboardPreferences.
    var candidateRanking: CandidateRankingMode = .languageModel
    public var neuralModeSuspendedForMemoryPressure: Bool {
        candidateRanking == .languageModel && worker != nil
            && JapaneseCandidateWorker.isLanguageModelSuspendedForMemoryPressure
    }
    var phraseSuggestions = false
    public func retryLanguageModel(requestID: String) {
        guard candidateRanking == .languageModel,
              worker?.allowLanguageModel(requestID: requestID) == true else { return }
        // Keep the displayed list and its selection stable. The next request
        // can use the model; retrying is not a new composition revision.
        onCandidatesChange?()
    }
    public func updateIntelligence(ranking: CandidateRankingMode, suggestionsEnabled: Bool) {
        guard ranking != candidateRanking || suggestionsEnabled != phraseSuggestions else { return }
        // Next-word neural work uses this same ranking gate; engine mode keeps
        // native next-word suggestions but must release the neural model
        let usedModel = candidateRanking == .languageModel
        candidateRanking = ranking
        phraseSuggestions = suggestionsEnabled
        clearSuggestions()
        if ranking == .engine { worker?.disableLanguageModel() }
        else if !usedModel { worker?.allowLanguageModel() }
        if isComposing { refresh() }
        else { onCandidatesChange?() }
    }
    /// LM continuations shown in the candidate strip while nothing is composing.
    private var suggestionSnapshots: [NextWordSuggestion] = []
    private var suggestionAnchor: KeyboardLearningContext?
    var suggestions: [String] { suggestionSnapshots.map(\.text) }
    private var suggestionGeneration = 0
    public var stripPresentations: [CandidatePresentation] {
        isComposing ? candidatePage(offset: 0, limit: max(20, (selectedIndex ?? 0) + 1)) : suggestionSnapshots.enumerated().map {
            presentation($0.element.presentation, index: $0.offset, kind: .suggestion)
        }
    }
    public var showsStrip: Bool { isComposing || !suggestionSnapshots.isEmpty || undoableCommit != nil }

    // Synchronous mode is used by deterministic conversion tests only.
    public init(asynchronousCandidates: Bool = false, memoryDirectoryURL: URL? = nil, permitsLearning: Bool = true) {
        engine = asynchronousCandidates ? nil : JapaneseCandidateEngine(memoryDirectoryURL: memoryDirectoryURL,
            learningEnabled: permitsLearning && memoryDirectoryURL != nil)
        worker = asynchronousCandidates ? JapaneseCandidateWorker(memoryDirectoryURL: memoryDirectoryURL, permitsLearning: permitsLearning) : nil
    }

    private var compositionMode: InputMode { mode == .english ? previousJapaneseMode : mode }
    public private(set) var suppressesEnglishCompletions = false

    private static func isEnglishWordText(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "'" }
    }

    public var isComposing: Bool { !composing.isEmpty }
    public var composition: String { PreeditPresentation.kana(for: composing, mode: compositionMode) }
    var preedit: String? {
        if let live = livePreedit { return live }
        let selection = selectedIndex.map { index -> String in
            let snapshot = candidateSnapshots[index]
            // A looked-up word for the first letters leaves the rest as typed.
            if snapshot.source == .pinyinLookup, let rest = PinyinLookupCandidates.typedLetters(snapshot.remainingComposition) {
                return snapshot.text + rest
            }
            return snapshot.text + PreeditPresentation.kana(for: snapshot.remainingComposition, mode: compositionMode)
        }
        if selection == nil, showsPinyinLetters { return raw }
        return PreeditPresentation.text(for: composing, mode: compositionMode, selected: selection)
    }
    /// Letters typed as pinyin show as typed (jingji, not じんgじ), and 確定
    /// commits them, as Return does in Chinese IMEs; Space still picks a word.
    /// Once shown, letters stay for the rest of the composition, so the
    /// preedit does not flip back to kana on the next key or backspace.
    var showsPinyinLetters: Bool {
        guard pinyinLookupEnabled, pinyinLookup != nil, conversionLength == nil, isComposing,
              PinyinLookupCandidates.typedLetters(composing) != nil else { return false }
        return pinyinLettersLatched || PinyinLookupCandidates.showsLetters(composing: composing,
            lookupLeads: candidateSnapshots.first?.source == .pinyinLookup)
    }
    private var pinyinLettersLatched = false
    private func latchPinyinLetters() {
        pinyinLettersLatched = isComposing && showsPinyinLetters
    }
    var selectedText: String? { selectedIndex.map { candidateSnapshots[$0].text } }

    /// A whole-reading conversion the preedit may show before any selection.
    /// Predictions, corrections and formats wait until the user picks them.
    static func isLiveCandidate(_ value: CandidateSnapshot) -> Bool {
        !value.isPrediction && value.correction == nil && value.widthVariant == nil
            && value.exactReading && value.fullConsumption
            && ![.specialConversion, .emoji, .typoCorrection].contains(value.source)
    }

    /// The first entry of this revision's list, when it is a live candidate.
    /// Publication moves the best one there, so the strip matches the preedit.
    private var liveCandidate: CandidateSnapshot? {
        guard convertsLive, conversionLength == nil, selectedIndex == nil, candidatesAreCurrent,
              let first = candidateSnapshots.first, first.revision == revision, Self.isLiveCandidate(first) else { return nil }
        return first
    }

    private var livePreedit: String? {
        guard convertsLive, selectedIndex == nil, isComposing else { return nil }
        if conversionLength != nil {
            // The range controls confirm the first candidate for that unit.
            guard candidatesAreCurrent, let first = candidateSnapshots.first, first.revision == revision else { return nil }
            return first.text + PreeditPresentation.kana(for: first.remainingComposition, mode: mode)
        }
        if let live = liveCandidate { return live.text }
        let reading = composing.convertTarget
        guard let known = liveSurfaces.keys.filter({ reading.hasPrefix($0) }).max(by: { $0.count < $1.count }),
              let surface = liveSurfaces[known] else { return nil }
        return surface + reading.dropFirst(known.count)
    }

    private func liveOrdered(_ values: [CandidateSnapshot]) -> [CandidateSnapshot] {
        guard convertsLive, conversionLength == nil,
              let index = values.firstIndex(where: Self.isLiveCandidate), index > 0 else { return values }
        var values = values
        values.insert(values.remove(at: index), at: 0)
        return values
    }

    private func rememberLiveSurface() {
        guard let live = liveCandidate else { return }
        if liveSurfaces.count >= 128 { liveSurfaces = [:] }
        liveSurfaces[composing.convertTarget] = live.text
    }
    public var markedText: KeyboardPreedit? { preedit.map { KeyboardPreedit(text: $0) } }
    public var inputTraits: KeyboardInputTraits {
        var symbols: Set<String> = ["'", "-", "ー", "@"]
        if raw.hasPrefix("u") { symbols.insert("+") }
        if raw.contains("@") { symbols.insert(".") }
        return KeyboardInputTraits(language: mode == .english ? .english : .japanese, modeLabel: mode.label,
            alternateLanguage: mode == .english ? .japanese : .english,
            supportsPrimaryVariant: true, primaryVariantAccessibilityLabel: KeyboardInputTraits.Titles.switchKana,
            prolongedInput: mode == .english ? nil : "ー", compositionInputSymbols: symbols, convertsNumbers: mode != .english,
            comma: mode == .english ? "," : punctuationStyle.commaMark, period: mode == .english ? "。" : punctuationStyle.periodMark,
            // A live conversion is already on screen, so Space moves to the next one.
            compositionSpaceTitle: selectedIndex == nil && liveCandidate == nil ? KeyboardInputTraits.Titles.convert : KeyboardInputTraits.Titles.nextCandidate, compositionReturnTitle: KeyboardInputTraits.Titles.commit)
    }

    private func presentation(_ original: CandidatePresentation, index: Int, kind: CandidateSelectionToken.Kind) -> CandidatePresentation {
        var value = original
        value.selectionToken = CandidateSelectionToken(sessionID: presentationSessionID,
            generation: candidateListGeneration, index: index, kind: kind)
        // A loanword with nothing else to note shows its English source word.
        if katakanaEnglishEnabled, value.detailAnnotation == nil, value.correction == nil, value.rubyReading == nil,
           let hint = katakanaEnglish?.hint(for: value.text) {
            value.detailAnnotation = hint
        }
        return value
    }

    public func chooseCandidate(_ token: CandidateSelectionToken) -> [KeyboardEdit] {
        guard token.sessionID == presentationSessionID, token.generation == candidateListGeneration,
              candidatesAreCurrent, token.kind == (isComposing ? .composition : .suggestion) else { return [] }
        return chooseStrip(token.index)
    }

    /// The conversion candidate a token names, while it still names it and
    /// past choices can have taught it.
    private func learnedSnapshot(_ token: CandidateSelectionToken) -> CandidateSnapshot? {
        guard token.sessionID == presentationSessionID, token.generation == candidateListGeneration,
              candidatesAreCurrent, isComposing, token.kind == .composition,
              candidateSnapshots.indices.contains(token.index) else { return nil }
        let snapshot = candidateSnapshots[token.index]
        guard snapshot.revision == revision,
              snapshot.preferenceScope != nil, snapshot.hasPersonalLearning else { return nil }
        return snapshot
    }

    public func forgettableCandidate(_ token: CandidateSelectionToken) -> String? { learnedSnapshot(token)?.text }

    public func forgetCandidate(_ token: CandidateSelectionToken) {
        guard let snapshot = learnedSnapshot(token) else { return }
        engine?.forget(snapshot); worker?.forget(snapshot)
        liveSurfaces = [:]
        refresh(); onCandidatesChange?()
    }

    public func activateEnglish() -> [KeyboardEdit] { setMode(.english) }
    public func togglePrimaryVariant() -> [KeyboardEdit] { mode == .english ? toggleEnglish() : toggleKana() }

    public func takeInputTiming() -> TimeInterval? {
        defer { inputStartedAt = nil }
        return inputStartedAt
    }

    public func type(_ text: String) -> [KeyboardEdit] {
        inputStartedAt = KeyboardPerformance.start()
        clearSuggestions()
        if mode == .english {
            undoableCommit = nil
            finishLearningFeedback()
            if isComposing {
                let edits = commitRawAndClear()
                suppressesEnglishCompletions = Self.isEnglishWordText(text)
                return edits + [.insert(text)]
            }
            if !Self.isEnglishWordText(text) { suppressesEnglishCompletions = false }
            return [.insert(text)]
        }
        var edits: [KeyboardEdit] = []
        // Preserve the word boundary even when typing resumes before a queued
        // space conversion or Return finishes; what is shown is a safe fallback.
        if selectedIndex != nil || pendingSpaces > 0 || pendingConfirm || raw.count + text.count > 96 { edits += confirm() }
        conversionLength = nil
        RomajiConverter.insert(text.lowercased().replacingOccurrences(of: "-", with: "ー"), into: &composing)
        refresh(startedAt: inputStartedAt)
        undoableCommit = nil
        return edits
    }

    public func replaceLastKana(_ transform: (Character) -> Character?) -> [KeyboardEdit]? {
        // A selected candidate or queued conversion owns the preedit; the
        // next tap starts a new character there instead.
        guard mode != .english, selectedIndex == nil, pendingSpaces == 0, !pendingConfirm,
              let last = composing.convertTarget.last, let next = transform(last) else { return nil }
        inputStartedAt = KeyboardPerformance.start()
        clearSuggestions()
        conversionLength = nil
        composing.deleteBackwardFromCursorPosition(count: 1)
        RomajiConverter.insert(String(next), into: &composing)
        refresh(startedAt: inputStartedAt)
        return []
    }

    public func backspace() -> [KeyboardEdit] {
        // Keys apply in order: a waiting Return commits before this deletes.
        if pendingConfirm { return confirm() + backspace() }
        if undoesCommitOnBackspace, let undo = undoCommit() { return undo }
        undoableCommit = nil
        clearSuggestions()
        if selectedIndex != nil || pendingSpaces > 0 {
            // clearSuggestions cancelled the shared worker request. Restore a
            // fresh literal query, with a new revision that rejects late results.
            refresh()
            return []
        }
        guard !composing.isEmpty else {
            if var pending = pendingFeedback {
                if pending.matches(learningContextProvider?()) && pending.remaining > 0 {
                    if pending.followingText.isEmpty { pending.remaining -= 1 }
                    else { pending.followingText.removeLast() }
                    pendingFeedback = pending
                    if pending.remaining == 0 { invalidateLearningFeedback() }
                } else { invalidateLearningFeedback() }
            }
            return [.deleteBackward]
        }
        conversionLength = nil
        if showsPinyinLetters {
            // Shown letters delete one letter, not the kana they made.
            let letters = raw.dropLast()
            composing = ComposingText()
            for letter in letters { RomajiConverter.insert(String(letter), into: &composing) }
        } else {
            composing.deleteBackwardFromCursorPosition(count: 1)
        }
        refresh()
        return []
    }

    public func space() -> [KeyboardEdit] { space(alternateWidth: false) }

    public func space(alternateWidth: Bool) -> [KeyboardEdit] {
        if pendingConfirm { return confirm() + space(alternateWidth: alternateWidth) }
        guard isComposing else {
            undoableCommit = nil; finishLearningFeedback(); clearSuggestions()
            suppressesEnglishCompletions = false
            return [.insert(!inputTraits.isEnglish && fullWidthSpace != alternateWidth ? "\u{3000}" : " ")]
        }
        if mode == .english {
            if candidatesAreCurrent, !candidateSnapshots.isEmpty {
                return choose(selectedIndex ?? 0, feedbackKind: .conversionConfirmation)
            }
            return confirm()
        }
        // A trailing n already reads as ん in per-key requests; this covers a
        // request issued before that rule, such as one made by deletion.
        if PreeditPresentation.endsWithPendingN(composing), selectedIndex == nil, !boundaryRequested {
            refresh(boundary: true)
        }
        if candidatesPending {
            pendingSpaces += 1
            return []
        }
        guard !candidateSnapshots.isEmpty else { return confirm() }
        // The preedit already shows a live first candidate; Space moves on.
        let first = liveCandidate != nil && candidateSnapshots.count > 1 ? 1 : 0
        selectedIndex = selectedIndex.map { ($0 + 1) % candidateSnapshots.count } ?? first
        worker?.cancelPending()
        return []
    }

    public func enter() -> [KeyboardEdit] {
        guard isComposing else {
            undoableCommit = nil; finishLearningFeedback(); clearSuggestions()
            suppressesEnglishCompletions = false
            return [.returnKey]
        }
        if mode == .english { return confirm() }
        // A second Return, or Return before live conversion was ever shown,
        // commits now. Otherwise wait briefly for the pending conversion.
        guard !pendingConfirm, convertsLive, worker != nil, candidatesPending,
              selectedIndex == nil, conversionLength == nil else { return confirm() }
        pendingConfirm = true
        // Any commit or reset cancels this; a reissued request keeps waiting.
        pendingConfirmTask = Task { [weak self] in
            try? await Task.sleep(for: Self.pendingConfirmTimeout)
            guard !Task.isCancelled else { return }
            self?.flushPendingConfirm()
        }
        return []
    }

    /// Commits a waiting Return now, delivering its edits asynchronously.
    private func flushPendingConfirm() {
        guard pendingConfirm else { return }
        let edits = confirm()
        guard !edits.isEmpty else { return }
        onCommittedEdits?(KeyboardCommitBatch(hostEpoch: hostEpoch, edits: edits))
        onCandidatesChange?()
    }

    private func clearPendingConfirm() {
        pendingConfirm = false
        pendingConfirmTask?.cancel()
        pendingConfirmTask = nil
    }

    func choose(_ index: Int, feedbackKind: CandidateLearningFeedback.Kind = .explicitCandidate) -> [KeyboardEdit] {
        guard candidatesAreCurrent, candidateSnapshots.indices.contains(index) else { return [] }
        let snapshot = candidateSnapshots[index]
        guard snapshot.revision == revision else { return [] }
        let reading = composing
        selectionLog.debug("Selection revision=\(self.revision) rank=\(index + 1) consumedKana=\(snapshot.consumedReadingCount) remainingKana=\(snapshot.remainingComposition.convertTarget.count) full=\(snapshot.fullConsumption) source=\(snapshot.source.rawValue, privacy: .public)")
        finishLearningFeedback()
        if snapshot.source == .pinyinLookup || snapshot.source == .englishKatakana {
            // The word's reading is not the typed kana (jiancha is じあんちゃ,
            // 検察 is けんさつ), so neither Japanese learning nor preference
            // memory sees this commit: either would pair the wrong reading.
            committedLeftContext = String((committedLeftContext + snapshot.text).suffix(96))
            guard !snapshot.remainingComposition.isEmpty else {
                reset(preservingContext: true)
                requestSuggestions()
                undoableCommit = (snapshot.text, reading)
                return [.insert(snapshot.text)]
            }
            // A word for the first letters (jingji of jingjiwenti): the rest
            // stays as typed pinyin and is looked up next.
            engine?.reset(preservingContext: true)
            worker?.reset(preservingContext: true)
            undoableCommit = nil
            conversionLength = nil
            composing = snapshot.remainingComposition
            pinyinLettersLatched = true
            refresh(leftContextOverride: committedLeftContext)
            return [.insert(snapshot.text)]
        }
        if let event = beginLearningFeedback(text: snapshot.text, rank: index, kind: feedbackKind) {
            engine?.stageSelection(snapshot, event: event)
            worker?.stageSelection(snapshot, event: event)
        } else if learningContextProvider == nil {
            // Trusted/headless conversion clients have no host receipt contract.
            let deliberate = feedbackKind == .explicitCandidate || (feedbackKind == .conversionConfirmation && index > 0)
            engine?.complete(snapshot, explicit: deliberate)
            worker?.complete(snapshot, explicit: deliberate)
        } else {
            // Redacted context still completes conversion, without learning.
            let event = CandidateLearningFeedback(id: UUID(), kind: feedbackKind, rank: index,
                context: "", selectedAt: Date())
            engine?.stageSelection(snapshot, event: event); worker?.stageSelection(snapshot, event: event)
            engine?.resolveFeedback(event.id, accepted: false); worker?.resolveFeedback(event.id, accepted: false)
        }
        committedLeftContext = String((committedLeftContext + snapshot.text).suffix(96))
        conversionLength = nil
        liveSurfaces = [:]
        composing = snapshot.remainingComposition
        if composing.isEmpty { reset(preservingContext: true); requestSuggestions() }
        else { refresh(leftContextOverride: committedLeftContext) }
        engine?.flushLearning()
        if composing.isEmpty, snapshot.text != PreeditPresentation.kana(for: reading, mode: compositionMode) {
            undoableCommit = (snapshot.text, reading)
        }
        return [.insert(snapshot.text)]
    }

    func chooseStrip(_ index: Int) -> [KeyboardEdit] {
        isComposing ? choose(index) : chooseSuggestion(index)
    }

    func chooseSuggestion(_ index: Int) -> [KeyboardEdit] {
        undoableCommit = nil
        guard !isComposing, suggestionSnapshots.indices.contains(index) else { return [] }
        let suggestion = suggestionSnapshots[index]
        let text = suggestion.text
        let native = suggestion.nativePrediction
        if let provider = leftContextProvider {
            guard let actual = provider(), String(actual.suffix(96)) == committedLeftContext else {
                clearSuggestions(); return []
            }
        }
        if learningContextProvider != nil {
            guard let anchor = suggestionAnchor, let actual = learningContextProvider?(),
                  actual.document == anchor.document, actual.after == anchor.after, !actual.hasSelection,
                  let before = actual.before, String(before.suffix(96)) == committedLeftContext else {
                clearSuggestions(); return []
            }
        }
        let replaced = native?.replacedText ?? ""
        if let native, native.expectedLeftContext != committedLeftContext || !committedLeftContext.hasSuffix(replaced) {
            clearSuggestions(); return []
        }
        finishLearningFeedback()
        if let event = beginLearningFeedback(text: text, rank: index, kind: .nextWord, removingSuffix: replaced) {
            if let native {
                engine?.stageNativePrediction(native, event: event); worker?.stageNativePrediction(native, event: event)
            } else {
                engine?.stageNextWord(text, event: event); worker?.stageNextWord(text, event: event)
            }
        } else if learningContextProvider == nil {
            if let native { engine?.completeNativePrediction(native); worker?.completeNativePrediction(native) }
            else { worker?.completeNextWord(text, context: VimeLanguageModel.sentenceContext(committedLeftContext)) }
        } else if let native {
            // Redacted/unverified hosts may complete context but must not teach.
            let event = CandidateLearningFeedback(id: UUID(), kind: .nextWord, rank: index, context: "", selectedAt: Date())
            engine?.stageNativePrediction(native, event: event); worker?.stageNativePrediction(native, event: event)
            engine?.resolveFeedback(event.id, accepted: false); worker?.resolveFeedback(event.id, accepted: false)
        }
        committedLeftContext = String((String(committedLeftContext.dropLast(replaced.count)) + text).suffix(96))
        clearSuggestions()
        if native?.isTerminal != true { requestSuggestions() }
        return Array(repeating: .deleteBackward, count: replaced.count) + [.insert(text)]
    }

    /// Deletes the last conversion and restores its reading, only while the
    /// host still ends with that text.
    private func undoCommit() -> [KeyboardEdit]? {
        guard let commit = undoableCommit else { return nil }
        undoableCommit = nil
        guard !isComposing, committedLeftContext.hasSuffix(commit.text),
              leftContextProvider.map({ $0()?.hasSuffix(commit.text) == true }) ?? true else { return nil }
        invalidateLearningFeedback()
        clearSuggestions()
        committedLeftContext = String(committedLeftContext.dropLast(commit.text.count))
        composing = commit.reading
        // The restored reading shows its conversion until the new list arrives.
        if convertsLive { liveSurfaces = [commit.reading.convertTarget: commit.text] }
        refresh(leftContextOverride: committedLeftContext)
        return Array(repeating: .deleteBackward, count: commit.text.count)
    }

    public func confirm() -> [KeyboardEdit] {
        clearPendingConfirm()
        guard isComposing else { return [] }
        if let selectedIndex { return choose(selectedIndex, feedbackKind: .conversionConfirmation) }
        if liveCandidate != nil { return choose(0, feedbackKind: .conversionConfirmation) }
        if let length = conversionLength {
            // The range controls select a conversion unit, even before Space
            // establishes selectedIndex. Confirm its highlighted candidate;
            // never let the ordinary whole-reading fallback consume its suffix.
            if candidatesAreCurrent, !candidateSnapshots.isEmpty {
                return choose(0, feedbackKind: .conversionConfirmation)
            }
            // Input stays responsive if confirmation races the worker. Fall
            // back only within this unit, retaining the original Roman suffix.
            finishLearningFeedback()
            var prefix = composing
            _ = prefix.moveCursorFromCursorPosition(count: length - prefix.convertTargetCursorPosition)
            prefix = prefix.prefixToCursorPosition()
            let text = PreeditPresentation.kana(for: PreeditPresentation.finalized(prefix), mode: compositionMode)
            let remainder = CompositionSegmentBoundary.remainder(of: composing, consuming: length)
            engine?.reset(preservingContext: true)
            worker?.reset(preservingContext: true)
            committedLeftContext = String((committedLeftContext + text).suffix(96))
            conversionLength = nil
            liveSurfaces = [:]
            composing = remainder
            if composing.isEmpty { reset(preservingContext: true); requestSuggestions() }
            else { refresh(leftContextOverride: committedLeftContext) }
            return [.insert(text)]
        }
        finishLearningFeedback()
        // A live preedit still waiting for its result commits what it shows,
        // with a trailing n read as ん like the kana fallback.
        let live = livePreedit.map { PreeditPresentation.endsWithPendingN(composing) && $0.hasSuffix("n") ? String($0.dropLast()) + "ん" : $0 }
        let text = showsPinyinLetters ? raw
            : selectedText ?? live ?? PreeditPresentation.kana(for: PreeditPresentation.finalized(composing), mode: compositionMode)
        committedLeftContext = String((committedLeftContext + text).suffix(96))
        reset(preservingContext: true)
        requestSuggestions()
        return [.insert(text)]
    }

    /// Commits the raw typed characters (romaji or kana) and clears the composition
    /// without requesting next-word suggestions.
    private func commitRawAndClear() -> [KeyboardEdit] {
        clearPendingConfirm()
        finishLearningFeedback()
        let text = raw
        reset(preservingContext: true)
        guard !text.isEmpty else { return [] }
        committedLeftContext = String((committedLeftContext + text).suffix(96))
        return [.insert(text)]
    }

    /// `text` as given: the keys already type the punctuation style's
    /// marks, and a 、 or 。 picked from the symbol panel stays as picked.
    public func insertLiteral(_ text: String) -> [KeyboardEdit] {
        finishLearningFeedback()
        let edits = confirmAll()
        committedLeftContext = String((committedLeftContext + text).suffix(96))
        clearSuggestions()
        requestSuggestions()
        undoableCommit = nil
        suppressesEnglishCompletions = false
        return edits + [.insert(text)]
    }

    public func confirmAll() -> [KeyboardEdit] {
        var edits = confirm()
        if isComposing { edits += confirm() }
        return edits
    }

    func setMode(_ newMode: InputMode) -> [KeyboardEdit] {
        undoableCommit = nil
        suppressesEnglishCompletions = false
        if mode != .english && newMode != .english {
            if pendingConfirm {
                let edits = confirm()
                mode = newMode
                previousJapaneseMode = newMode
                return edits
            }
            mode = newMode
            previousJapaneseMode = newMode
            refresh()
            return []
        }
        let edits = confirmAll()
        if mode != newMode { hostEpoch += 1 }
        if newMode != .english { previousJapaneseMode = newMode }
        mode = newMode
        if mode == .english { clearSuggestions() }
        return edits
    }

    public func toggleEnglish() -> [KeyboardEdit] {
        if mode != .english {
            guard isComposing else { return setMode(.english) }
            undoableCommit = nil
            clearSuggestions()
            previousJapaneseMode = mode
            mode = .english
            suppressesEnglishCompletions = false
            return []
        }
        suppressesEnglishCompletions = false
        guard isComposing else { return setMode(previousJapaneseMode) }
        let edits = commitRawAndClear()
        mode = previousJapaneseMode
        hostEpoch += 1
        return edits
    }

    func toggleKana() -> [KeyboardEdit] {
        setMode(mode == .katakana ? .hiragana : .katakana)
    }

    public func reset(preservingContext: Bool = false) {
        undoableCommit = nil
        candidateRequestStartedAt = nil
        candidateInitialRequestStartedAt = nil
        if !preservingContext { hostEpoch += 1; suppressesEnglishCompletions = false; finishLearningFeedback() }
        candidateListGeneration += 1
        clearSuggestions()
        revision += 1
        candidatesPending = false
        pendingSpaces = 0
        clearPendingConfirm()
        boundaryRequested = false
        conversionLength = nil
        expandedCandidates = false
        liveSurfaces = [:]
        composing = ComposingText()
        pinyinLettersLatched = false
        if !preservingContext { committedLeftContext = "" }
        engine?.reset(preservingContext: preservingContext)
        worker?.reset(preservingContext: preservingContext)
        candidateSnapshots = []
        lastPublishedInput = ""
        selectedIndex = nil
    }

    public func prepareForInput() { worker?.prepareForInput() }
    public func setCandidatePresentationPreparation(_ prepare: @escaping @Sendable (CandidatePresentation, Bool) -> Void) {
        worker?.prepareCandidatePresentation = prepare
    }

    public func releaseInactiveResources() {
        reset()
        worker?.releaseInactiveResources()
    }

    func clearLearning() {
        invalidateLearningFeedback()
        reset()
        engine?.clearLearning(); worker?.clearLearning()
    }

    public func releaseLanguageModels() { worker?.disableLanguageModel() }

    public func handleMemoryPressure() {
        worker?.handleMemoryPressure()
        engine?.discardTransientCaches()
        if candidatesPending && isComposing {
            // Reissue only the cancelled, unfinished request. Keep queued space
            // presses and its finalized-reading boundary; do not clear a chosen
            // candidate, host epoch, marked text or pending learning feedback
            let spaces = pendingSpaces
            refresh(boundary: boundaryRequested)
            pendingSpaces = spaces
        } else if !isComposing {
            clearSuggestions()
            onCandidatesChange?()
        }
    }

    private func beginLearningFeedback(text: String, rank: Int, kind: CandidateLearningFeedback.Kind, removingSuffix: String = "") -> CandidateLearningFeedback? {
        guard var anchor = learningContextProvider?(), !anchor.hasSelection else { return nil }
        // UIKit reports nil around an empty field / owned preedit. Stage the
        // intent with no left anchor; accepting still requires a nonnil receipt
        // containing the committed text. A redacted host therefore never teaches.
        let original = anchor.before ?? ""
        guard original.hasSuffix(removingSuffix) else { return nil }
        let before = String(original.dropLast(removingSuffix.count))
        anchor = KeyboardLearningContext(document: anchor.document, before: before, after: anchor.after)
        let context = kind == .nextWord ? VimeLanguageModel.sentenceContext(original) : before
        let event = CandidateLearningFeedback(id: UUID(), kind: kind, rank: rank, context: context, selectedAt: Date())
        pendingFeedback = PendingCandidateFeedback(event: event, anchor: anchor, text: text, remaining: text.count)
        feedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(CandidateLearningFeedback.Policy.retentionSeconds))
            guard !Task.isCancelled, let self, self.pendingFeedback?.event.id == event.id else { return }
            self.finishLearningFeedback()
        }
        return event
    }

    /// Called after the host has applied edits and updated its owned marked range.
    public func didApplyEdits(_ edits: [KeyboardEdit] = []) {
        guard var pending = pendingFeedback else { return }
        if !pending.editsSubmitted, let insertion = edits.firstIndex(of: .insert(pending.text)) {
            for edit in edits.dropFirst(insertion + 1) {
                guard case let .insert(text) = edit else { invalidateLearningFeedback(); return }
                pending.followingText += text
            }
            pending.editsSubmitted = true
        }
        // insertText is a remote write. The proxy may still expose the old
        // document here; keep the event until a notification or the retention
        // boundary can verify it. A submitted edit alone never teaches.
        if pending.editsSubmitted && pending.matches(learningContextProvider?()) { pending.receiptVerified = true }
        pendingFeedback = pending
    }

    /// Retention timer or the next committed action closes this feedback window.
    /// Own deletions cancel feedback. Sending, navigation and field changes do
    /// not undo an already verified commit; missing receipts still never teach.
    public func finishLearningFeedback() {
        didApplyEdits()
        guard let pending = pendingFeedback else { return }
        let accepted = pending.receiptVerified && pending.remaining == pending.text.count
        feedbackTask?.cancel(); feedbackTask = nil; pendingFeedback = nil
        engine?.resolveFeedback(pending.event.id, accepted: accepted)
        worker?.resolveFeedback(pending.event.id, accepted: accepted)
    }

    public func invalidateLearningFeedback() {
        guard let pending = pendingFeedback else { return }
        feedbackTask?.cancel(); feedbackTask = nil; pendingFeedback = nil
        engine?.resolveFeedback(pending.event.id, accepted: false)
        worker?.resolveFeedback(pending.event.id, accepted: false)
    }

    public func dismissSuggestions() {
        undoableCommit = nil
        guard !isComposing, !suggestionSnapshots.isEmpty else { return }
        clearSuggestions()
    }

    private func clearSuggestions() {
        worker?.cancelPending()
        suggestionGeneration += 1
        suggestionAnchor = nil
        if !suggestionSnapshots.isEmpty { candidateListGeneration += 1; suggestionSnapshots = [] }
    }

    /// Continue the unfinished sentence after a commit. A sentence-final commit
    /// leaves no prompt, so nothing is requested.
    private func requestSuggestions() {
        guard phraseSuggestions, mode != .english, !isComposing else { return }
        let prompt = VimeLanguageModel.sentenceContext(committedLeftContext)
        guard !prompt.isEmpty else { return }
        let generation = suggestionGeneration
        let context = committedLeftContext
        let requestedHost = learningContextProvider?()
        guard let worker else {
            suggestionSnapshots = PostCompositionSuggestionReranker.merge(
                native: engine?.postCompositionSuggestions(leftContext: context) ?? [], neural: [], leftContext: context)
            suggestionAnchor = learningContextProvider?()
            candidateListGeneration += 1
            return
        }
        worker.suggestions(prompt: prompt, leftContext: context, useLanguageModel: candidateRanking == .languageModel) { [weak self] texts in
            guard let self, self.suggestionGeneration == generation, !self.isComposing, self.mode != .english else { return }
            if self.learningContextProvider != nil {
                guard let requestedHost, let actual = self.learningContextProvider?(),
                      actual.document == requestedHost.document, actual.after == requestedHost.after, !actual.hasSelection else { return }
            }
            if let provider = self.leftContextProvider {
                guard let actual = provider(), String(actual.suffix(96)) == context else { return }
            }
            self.publishSuggestions(texts)
        }
    }

    /// Published choices keep both their index and their host operation until
    /// the context changes. Later neural results may only add new choices.
    private func publishSuggestions(_ values: [NextWordSuggestion]) {
        let wasEmpty = suggestionSnapshots.isEmpty
        let count = suggestionSnapshots.count
        for value in values where suggestionSnapshots.count < 20 {
            guard !suggestionSnapshots.contains(where: {
                $0.hasSameOperation(as: value)
            }) else { continue }
            suggestionSnapshots.append(value)
        }
        guard suggestionSnapshots.count != count else { return }
        if wasEmpty {
            suggestionAnchor = learningContextProvider?()
            candidateListGeneration += 1
        }
        onCandidatesChange?()
    }

    /// The engine's list for the current composition, with words found by
    /// their Mandarin reading placed by PinyinLookupCandidates' tier rule. A
    /// range-limited conversion converts only part of the reading, so it
    /// gets none. The lookup takes well under a millisecond.
    private func addingPinyinLookup(to values: [CandidateSnapshot], revision: Int) -> [CandidateSnapshot] {
        guard conversionLength == nil, isComposing else { return values }
        var values = values
        if pinyinLookupEnabled, let pinyinLookup {
            values = PinyinLookupCandidates.merge(values, composing: composing, revision: revision, lookup: pinyinLookup,
                                                  pinyinContext: pinyinLettersLatched)
        }
        // An English word typed whole also offers its katakana.
        if katakanaEnglishEnabled, let katakanaEnglish {
            values = EnglishKatakanaCandidates.merge(values, composing: composing, revision: revision, table: katakanaEnglish)
        }
        return values
    }

    private func refresh(boundary: Bool = false, leftContextOverride: String? = nil, startedAt: TimeInterval? = nil) {
        candidateRequestStartedAt = startedAt ?? KeyboardPerformance.start()
        revision += 1
        pendingSpaces = 0
        // A trailing n reads as ん, as in other Japanese IMEs: the query gets a
        // boundary, while the live composition keeps the n so a following
        // vowel still makes な-row kana.
        let boundary = boundary || PreeditPresentation.endsWithPendingN(composing)
        boundaryRequested = boundary
        selectedIndex = nil
        // Partial confirmation requests its remainder before the host applies the
        // returned insert edit. Use the expected committed prefix for that request.
        let leftContext: String?
        if let leftContextOverride { leftContext = leftContextOverride }
        else if let provider = leftContextProvider { leftContext = provider() }
        else { leftContext = committedLeftContext }
        committedLeftContext = String((leftContext ?? "").suffix(96))
        if !isComposing { liveSurfaces = [:] }
        guard let worker else {
            engine?.reconcileContext(leftContext)
            if isComposing { candidateRequestCount += 1 }
            candidateSnapshots = engine?.candidates(for: boundary ? PreeditPresentation.finalized(composing) : composing,
                katakana: compositionMode == .katakana, revision: revision, conversionLength: conversionLength) ?? []
            if expandedCandidates {
                candidateSnapshots = engine?.addingWidthCandidates(to: candidateSnapshots,
                    for: boundary ? PreeditPresentation.finalized(composing) : composing,
                    katakana: compositionMode == .katakana, revision: revision, conversionLength: conversionLength) ?? candidateSnapshots
            }
            if expandedCandidates && conversionLength == nil {
                candidateSnapshots = engine?.addingPrefixCandidates(to: candidateSnapshots, for: composing,
                    katakana: compositionMode == .katakana, revision: revision) ?? candidateSnapshots
            }
            // Live order first: a looked-up word placed ahead of it then
            // shows letters, which turns live conversion off.
            candidateSnapshots = addingPinyinLookup(to: liveOrdered(candidateSnapshots), revision: revision)
            candidateListGeneration += 1
            latchPinyinLetters()
            rememberLiveSurface()
            return
        }
        guard isComposing else {
            candidatesPending = false
            candidateSnapshots = []
            worker.reset()
            return
        }
        // Every Roman key requests prediction, even with an unresolved suffix.
        // Retain the old presentation only until this revision's result arrives.
        candidatesPending = true
        candidateRequestCount += 1
        let requestedRevision = revision
        let requestedInput = raw
        // A word found by its Mandarin reading has another reading; the
        // engine's own first choice is what it should keep stable.
        let continuity = candidateSnapshots.first(where: { $0.source != .pinyinLookup }).map { CandidateContinuity(surface: $0.text, reading: $0.reading, input: lastPublishedInput) }
        worker.candidates(for: boundary ? PreeditPresentation.finalized(composing) : composing,
                          katakana: compositionMode == .katakana, revision: requestedRevision, leftContext: leftContext, continuity: continuity,
                          ranking: candidateRanking, conversionLength: conversionLength, expanded: expandedCandidates,
                          onPauseMerge: { [weak self] merged in
            self?.acceptPauseMergedCandidates(merged, revision: requestedRevision)
        }) { [weak self] values, resultReadyAt, supplementary in
            if let self, self.revision == requestedRevision { self.lastPublishedInput = requestedInput }
            self?.acceptCandidateUpdate(values, revision: requestedRevision, readyAt: resultReadyAt, supplementary: supplementary)
        }
    }

    func acceptCandidateUpdate(_ values: [CandidateSnapshot], revision requestedRevision: Int,
                               readyAt: TimeInterval? = nil, supplementary: Bool) {
        guard revision == requestedRevision, isComposing,
              values.allSatisfy({ $0.revision == requestedRevision }) else { return }
        // Selection freezes the complete list, including metadata and order.
        // A queued late correction can never change the user's selected text.
        if supplementary && (candidatesPending || selectedIndex != nil || pendingSpaces > 0) { return }
        candidatesPending = false
        candidateResultReadyAt = readyAt
        candidateInitialRequestStartedAt = supplementary ? nil : candidateRequestStartedAt
        // This timestamp belongs only to the synchronous publication below.
        // Menu/context notifications must not measure time since an old result.
        defer { candidateResultReadyAt = nil; candidateInitialRequestStartedAt = nil }
        if supplementary {
            // Every existing choice keeps its position for this input revision.
            // Refresh its payload/annotation in place, then append new choices.
            // Consumption is part of identity: selecting a word's prefix must
            // never silently turn into selecting the same full word.
            var updates = Dictionary(values.map { (CandidateIdentity($0), $0) }, uniquingKeysWith: { first, _ in first })
            let retained = candidateSnapshots.map { updates.removeValue(forKey: CandidateIdentity($0)) ?? $0 }
            var seen = Set(retained.map(CandidateIdentity.init))
            let appended = values.filter { seen.insert(CandidateIdentity($0)).inserted }
            let oldPresentations = candidateSnapshots.map(\.presentation)
            candidateSnapshots = retained + appended
            // A permutation or score-only refresh needs no UI rebuild. Tokens
            // remain valid because existing text/consumption/index cannot change.
            guard candidateSnapshots.map(\.presentation) != oldPresentations else { return }
        } else {
            // Supplements keep these in place like any other choice.
            candidateSnapshots = addingPinyinLookup(to: liveOrdered(values), revision: requestedRevision)
            candidateListGeneration += 1
            latchPinyinLetters()
            rememberLiveSurface()
        }
        if !supplementary {
            if pendingSpaces > 0, !candidateSnapshots.isEmpty {
                let first = liveCandidate != nil && candidateSnapshots.count > 1 ? 1 : 0
                selectedIndex = (pendingSpaces - 1 + first) % candidateSnapshots.count
            }
            pendingSpaces = 0
            // A Return pressed before this result commits what it now shows.
            if pendingConfirm { return flushPendingConfirm() }
        }
        onCandidatesChange?()
    }

    func acceptPauseMergedCandidates(_ values: [CandidateSnapshot], revision requestedRevision: Int) {
        guard revision == requestedRevision, isComposing, !candidatesPending,
              selectedIndex == nil, pendingSpaces == 0,
              values.allSatisfy({ $0.revision == requestedRevision }) else { return }
        let updated = addingPinyinLookup(to: liveOrdered(values), revision: requestedRevision)
        guard updated.map(\.presentation) != candidateSnapshots.map(\.presentation) else { return }
        candidateSnapshots = updated
        candidateListGeneration += 1
        rememberLiveSurface()
        onCandidatesChange?()
    }
}
