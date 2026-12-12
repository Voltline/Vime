import Foundation

/// Korean 2-beolsik (두벌식) input session conforming to `KeyboardInputSession`.
///
/// Keeps the active word underlined as marked text for word completion, stem + particle
/// expansion, and jamo-level typo correction. Commits on Space, punctuation, Return,
/// or candidate selection, and unmaps Korean lexicon/learning resources on language switch.
@MainActor
public final class KoreanInputSession: KeyboardInputSession {
    static let completionLimit = 12
    static let suggestionLimit = 10

    private let lexicon: KoreanLexicon
    private let permitsLearning: Bool
    private let learning: KoreanPersonalLearningStore
    private let exclusions: LearningExclusionList
    private let exclusionsApply: () -> Bool
    private let blocklist: LearningExclusionList

    private let sessionID = UUID()
    public private(set) var hostEpoch = 0
    private var english = false
    private var composer = HangulComposer()
    /// The 천지인 pad's strokes; while there are any, `composer` is what they spell.
    private var cheonjiin = CheonjiinComposer()
    /// The time a 천지인 tap is taken at, for consonant cycling.
    var clock: () -> TimeInterval = { Date.timeIntervalSinceReferenceDate }
    /// The 천지인 punctuation key's last tap, while another tap still cycles it.
    private var punctuationCycle: (index: Int, at: TimeInterval)?
    private var generation = 0
    private var suggestionsEnabled = true
    private var exclusionsActive: Bool
    private var previousWord: String?
    /// Tracks the immediately preceding recorded commit so immediate deletion
    /// (line delete, word delete, or backspacing the committed word) reverts learning.
    private var lastRecordedCommit: (word: String, previousWord: String?, remainingChars: Int)?
    /// Preserves `lastRecordedCommit` across `invalidateLearningFeedback()` until
    /// `didApplyEdits(_:)` observes whether the following edit is `.deleteToLineStart`.
    private var pendingDeletionUndo: (word: String, previousWord: String?, remainingChars: Int)?

    private struct CandidateItem: Equatable {
        let text: String
        let isCorrection: Bool
        let isLearned: Bool
        /// An English word the 2-beolsik keys spell; commits without learning.
        var isEnglish = false
    }

    /// Korean–English mixed typing: the keys of a 2-beolsik word also offer
    /// the English word they spell (ㅗㄷㅣㅣㅐ → hello).
    private let englishWords: KoreanEnglishWords
    private var mixedEnglishEnabled = true
    /// The word so far was typed on the 천지인 pad, whose keys are not letters.
    private var wordFromCheonjiin = false

    private var items: [CandidateItem] = []
    private var presentations: [CandidatePresentation] = []
    private var suggestionItems: [CandidateItem] = []
    private var suggestionPresentations: [CandidatePresentation] = []
    private var inputStartedAt: TimeInterval?

    public var onCandidatesChange: (() -> Void)?
    public var onCommittedEdits: ((KeyboardCommitBatch) -> Void)?
    public var leftContextProvider: (() -> String?)?
    public var learningContextProvider: (() -> KeyboardLearningContext?)?

    public convenience init() { self.init(lexicon: .shared) }

    init(
        lexicon: KoreanLexicon = .shared,
        learning: KoreanPersonalLearningStore = .shared,
        permitsLearning: Bool = true,
        exclusions: LearningExclusionList = .shared,
        exclusionsApply: @escaping () -> Bool = { LearningExclusionPolicy.isActive() },
        blocklist: LearningExclusionList = PredictionBlocklist.korean,
        englishWords: KoreanEnglishWords = .shared
    ) {
        self.englishWords = englishWords
        self.lexicon = lexicon
        self.permitsLearning = permitsLearning
        self.learning = learning
        self.exclusions = exclusions
        self.exclusionsApply = exclusionsApply
        self.blocklist = blocklist
        self.exclusionsActive = exclusionsApply()
    }

    // MARK: - KeyboardInputSession State

    public var inputTraits: KeyboardInputTraits {
        KeyboardInputTraits(
            language: english ? .english : .korean,
            modeLabel: "한",
            alternateLanguage: english ? .korean : .english,
            supportsPrimaryVariant: false,
            comma: ",",
            period: ".",
            compositionSpaceTitle: KeyboardInputTraits.Titles.space,
            compositionReturnTitle: KeyboardInputTraits.Titles.newline
        )
    }

    public var isComposing: Bool { !composer.isEmpty || !cheonjiin.isEmpty }
    public var composition: String { composer.text + cheonjiin.pendingStrokes }
    public var raw: String { String(composer.jamos) }
    public var activeSyllableState: HangulComposer.ActiveSyllable? { composer.activeState }

    public var markedText: KeyboardPreedit? {
        guard isComposing else { return nil }
        return KeyboardPreedit(text: composition)
    }

    public var candidatePresentations: [CandidatePresentation] { isComposing ? presentations : [] }
    public var stripPresentations: [CandidatePresentation] { isComposing ? presentations : suggestionPresentations }
    public var showsStrip: Bool { !stripPresentations.isEmpty }
    public var candidatesAreCurrent: Bool { true }
    public var selectedIndex: Int? { nil }
    public var candidateResultReadyAt: TimeInterval? { nil }

    // MARK: - Commands

    /// Candidates are worked out inside each call, so the change is announced there too.
    public var publishesCandidatesSynchronously: Bool { true }

    public func type(_ text: String) -> [KeyboardEdit] {
        punctuationCycle = nil
        clearSuggestions()
        lastRecordedCommit = nil
        if english {
            let edits = commitComposition(recordLearning: false)
            return edits + [.insert(text)]
        }
        guard !text.isEmpty else { return [] }
        inputStartedAt = KeyboardPerformance.start()
        cheonjiin.clear()  // the composer's syllables go on from 두벌식 keys
        if composer.input(string: text) {
            refreshCandidates()
            onCandidatesChange?()
            return []
        }
        // Non-jamo input (punctuation, digits, temporary ASCII): commit active word first.
        let committed = commitComposition(recordLearning: true)
        return committed + [.insert(text)]
    }

    /// A tap on the 천지인 pad: a vowel stroke (ㅣ ㆍ ㅡ) or a consonant key
    /// named by its first consonant.
    public func typeCheonjiin(_ key: Character) -> [KeyboardEdit] {
        punctuationCycle = nil
        guard !english else { return type(String(key)) }
        clearSuggestions()
        lastRecordedCommit = nil
        if cheonjiin.isEmpty, !composer.isEmpty {
            // A word typed some other way is finished first.
            let committed = commitComposition(recordLearning: true)
            guard cheonjiin.input(key, at: clock()) else { return committed }
            wordFromCheonjiin = true
            composer = cheonjiin.composer
            refreshCandidates()
            onCandidatesChange?()
            return committed
        }
        inputStartedAt = KeyboardPerformance.start()
        guard cheonjiin.input(key, at: clock()) else { return [] }
        wordFromCheonjiin = true
        composer = cheonjiin.composer
        refreshCandidates()
        onCandidatesChange?()
        return []
    }

    /// The 천지인 next-character key: ends a consonant's cycle so the same
    /// key starts a new consonant. False when there was none to end.
    public func endCheonjiinCycle() -> Bool {
        let punctuation = punctuationCycle != nil
        punctuationCycle = nil
        return cheonjiin.endCycle() || punctuation
    }

    /// A tap on the 천지인 punctuation key: `.` first, and taps within the
    /// consonant cycle window replace it with the next of `. , ? !`.
    public func typeCheonjiinPunctuation() -> [KeyboardEdit] {
        let marks = CheonjiinComposer.punctuationCycle
        let now = clock()
        if let last = punctuationCycle, now - last.at < CheonjiinComposer.cycleInterval {
            let index = (last.index + 1) % marks.count
            punctuationCycle = (index, now)
            return [.deleteBackward, .insert(marks[index])]
        }
        let edits = insertLiteral(marks[0])
        punctuationCycle = (0, now)
        return edits
    }

    public func backspace() -> [KeyboardEdit] {
        punctuationCycle = nil
        clearSuggestions()
        if cheonjiin.backspace() {
            composer = cheonjiin.composer
            refreshCandidates()
            onCandidatesChange?()
            return []
        }
        if composer.backspace() {
            refreshCandidates()
            onCandidatesChange?()
            return []
        }
        noteDeletedBackward(count: 1)
        previousWord = nil
        return [.deleteBackward]
    }

    public func noteDeletedBackward(count: Int) {
        guard count > 0, !english, !isComposing, var commit = lastRecordedCommit else { return }
        commit.remainingChars -= count
        if commit.remainingChars <= 0 {
            revertLastRecordedCommit()
        } else {
            lastRecordedCommit = commit
        }
    }

    public func space() -> [KeyboardEdit] {
        punctuationCycle = nil
        clearSuggestions()
        if composer.isEmpty { clearComposer() }  // only ㆍ strokes: nothing to commit
        if isComposing {
            let word = flushComposer()
            clearCandidates()
            recordWord(word, insertedLength: word.count + 1)
            updateNextWordSuggestions(after: word)
            onCandidatesChange?()
            return [.insert(word + " ")]
        }
        lastRecordedCommit = nil
        return [.insert(" ")]
    }

    public func enter() -> [KeyboardEdit] {
        punctuationCycle = nil
        clearSuggestions()
        if composer.isEmpty { clearComposer() }
        if isComposing {
            let word = flushComposer()
            clearCandidates()
            // After a newline the caret moves to the next line, so deleteToLineStart
            // on the new line must not revert the word committed on the previous line.
            recordWord(word, insertedLength: word.count, trackForUndo: false)
            previousWord = nil
            onCandidatesChange?()
            return [.insert(word), .returnKey]
        }
        lastRecordedCommit = nil
        pendingDeletionUndo = nil
        previousWord = nil
        return [.returnKey]
    }

    public func confirm() -> [KeyboardEdit] { confirmAll() }

    public func confirmAll() -> [KeyboardEdit] {
        commitComposition(recordLearning: true)
    }

    public func dismissSuggestions() {
        clearSuggestions()
        onCandidatesChange?()
    }

    public func insertLiteral(_ text: String) -> [KeyboardEdit] {
        punctuationCycle = nil
        let edits = commitComposition(recordLearning: true)
        clearSuggestions()
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Keep previousWord on space so next-word suggestions remain valid if needed.
        } else {
            previousWord = nil
        }
        onCandidatesChange?()
        return edits + [.insert(text)]
    }

    public func chooseCandidate(_ token: CandidateSelectionToken) -> [KeyboardEdit] {
        punctuationCycle = nil
        guard token.sessionID == sessionID, token.generation == generation else { return [] }
        switch token.kind {
        case .composition:
            guard isComposing, items.indices.contains(token.index) else { return [] }
            let chosen = items[token.index].text
            let isEnglish = items[token.index].isEnglish
            clearComposer()
            clearCandidates()
            if isEnglish {
                // English is not a Korean word: no learning, no Korean next words.
                previousWord = nil
                lastRecordedCommit = nil
                onCandidatesChange?()
                return [.insert(chosen + " ")]
            }
            recordWord(chosen, insertedLength: chosen.count + 1)
            updateNextWordSuggestions(after: chosen)
            onCandidatesChange?()
            return [.insert(chosen + " ")]

        case .suggestion:
            guard !isComposing, suggestionItems.indices.contains(token.index) else { return [] }
            let chosen = suggestionItems[token.index].text
            clearSuggestions()
            recordWord(chosen, insertedLength: chosen.count + 1)
            updateNextWordSuggestions(after: chosen)
            onCandidatesChange?()
            return [.insert(chosen + " ")]
        }
    }

    public func activateEnglish() -> [KeyboardEdit] {
        guard !english else { return [] }
        let edits = confirmAll()
        clearSuggestions()
        english = true
        hostEpoch += 1
        onCandidatesChange?()
        return edits
    }

    public func toggleEnglish() -> [KeyboardEdit] {
        let edits = confirmAll()
        clearSuggestions()
        english.toggle()
        hostEpoch += 1
        onCandidatesChange?()
        return edits
    }

    public func togglePrimaryVariant() -> [KeyboardEdit] { [] }

    public func updateIntelligence(ranking: CandidateRankingMode, suggestionsEnabled: Bool) {
        self.suggestionsEnabled = suggestionsEnabled
        if !suggestionsEnabled {
            clearSuggestions()
            onCandidatesChange?()
        }
    }

    public func forgettableCandidate(_ token: CandidateSelectionToken) -> String? {
        guard token.sessionID == sessionID, token.generation == generation else { return nil }
        switch token.kind {
        case .composition:
            guard items.indices.contains(token.index), items[token.index].isLearned else { return nil }
            return items[token.index].text
        case .suggestion:
            guard suggestionItems.indices.contains(token.index), suggestionItems[token.index].isLearned else { return nil }
            return suggestionItems[token.index].text
        }
    }

    public func forgetCandidate(_ token: CandidateSelectionToken) {
        guard let word = forgettableCandidate(token) else { return }
        learning.forget(word: word)
        if isComposing {
            refreshCandidates()
        } else if let previousWord {
            updateNextWordSuggestions(after: previousWord)
        }
        onCandidatesChange?()
    }

    public func reset(preservingContext: Bool) {
        if !preservingContext {
            hostEpoch += 1
            previousWord = nil
            lastRecordedCommit = nil
            pendingDeletionUndo = nil
        }
        clearComposer()
        clearCandidates()
        clearSuggestions()
        learning.reloadIfModified()
        exclusionsActive = exclusionsApply()
        onCandidatesChange?()
    }

    public func prepareForInput() {
        learning.reloadIfModified()
        if mixedEnglishEnabled { warmEnglish() }
    }

    // The user can finish a word before the first asynchronous load completes.
    // Refresh the current composition on the main actor, never a saved candidate.
    private func warmEnglish() {
        englishWords.prewarm { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isComposing, self.mixedEnglishEnabled,
                      !self.wordFromCheonjiin, self.englishWords.isLoaded else { return }
                self.refreshCandidates()
                self.onCandidatesChange?()
            }
        }
    }

    public func setKoreanEnglishEnabled(_ enabled: Bool) {
        guard enabled != mixedEnglishEnabled else { return }
        mixedEnglishEnabled = enabled
        if enabled { warmEnglish() } else { englishWords.release() }
        if isComposing { refreshCandidates(); onCandidatesChange?() }
    }

    public func handleMemoryPressure() {
        releaseInactiveResources()
    }

    public func releaseInactiveResources() {
        lexicon.release()
        learning.release()
        englishWords.release()
    }

    public func releaseLanguageModels() {
        lexicon.release()
        learning.release()
    }

    public func didApplyEdits(_ edits: [KeyboardEdit]) {
        if edits.contains(.deleteToLineStart) {
            revertLastRecordedCommit()
            if let pending = pendingDeletionUndo {
                pendingDeletionUndo = nil
                learning.unrecord(word: pending.word, previousWord: pending.previousWord)
                previousWord = pending.previousWord
            }
        } else {
            pendingDeletionUndo = nil
        }
    }

    public func invalidateLearningFeedback() {
        if let commit = lastRecordedCommit {
            pendingDeletionUndo = commit
            lastRecordedCommit = nil
        }
    }

    public func takeInputTiming() -> TimeInterval? {
        defer { inputStartedAt = nil }
        return inputStartedAt
    }

    // MARK: - Internal helpers

    private func flushComposer() -> String {
        cheonjiin.clear()
        wordFromCheonjiin = false
        return composer.flush()
    }

    private func clearComposer() {
        cheonjiin.clear()
        composer.clear()
        wordFromCheonjiin = false
    }

    private func commitComposition(recordLearning: Bool) -> [KeyboardEdit] {
        guard isComposing else { return [] }
        let word = flushComposer()
        clearCandidates()
        guard !word.isEmpty else { onCandidatesChange?(); return [] }
        if recordLearning { recordWord(word, insertedLength: word.count) }
        onCandidatesChange?()
        return [.insert(word)]
    }

    private func recordWord(_ word: String, insertedLength: Int, trackForUndo: Bool = true) {
        guard permitsLearning else { return }
        let prev = previousWord
        let recorded = learning.record(
            word: word,
            previousWord: prev,
            exclusionsActive: exclusionsActive,
            exclusionList: exclusions,
            blocklist: blocklist
        )
        if recorded && trackForUndo {
            lastRecordedCommit = (word: word, previousWord: prev, remainingChars: max(1, insertedLength))
        } else {
            lastRecordedCommit = nil
        }
        previousWord = word
    }

    private func revertLastRecordedCommit() {
        guard let commit = lastRecordedCommit else { return }
        lastRecordedCommit = nil
        learning.unrecord(word: commit.word, previousWord: commit.previousWord)
        previousWord = commit.previousWord
    }

    private func clearCandidates() {
        generation += 1
        items = []
        presentations = []
    }

    private func clearSuggestions() {
        generation += 1
        suggestionItems = []
        suggestionPresentations = []
    }

    private func refreshCandidates() {
        generation += 1
        let composed = composer.text
        guard !composed.isEmpty else {
            wordFromCheonjiin = false
            items = []
            presentations = []
            return
        }

        let jamos = composer.jamos
        let jamoPrefix = String(jamos)
        var built: [CandidateItem] = []
        var seen: Set<String> = []

        func append(_ text: String, isCorrection: Bool = false, isLearned: Bool = false) {
            guard !text.isEmpty, !blocklist.matches(text), seen.insert(text).inserted else { return }
            built.append(CandidateItem(text: text, isCorrection: isCorrection, isLearned: isLearned))
        }

        // 1. User's personal learned words matching the jamo prefix:
        //    - In-lexicon words (count >= 1) and OOV words used at least twice (count >= 2) rank first.
        //    - Single-use OOV words (possible typos) stay behind lexicon completions.
        let learnedMatches = learning.matchingCompletions(jamoPrefix: jamoPrefix, limit: 6, blocklist: blocklist)
        var tentativeOOV: [KoreanPersonalLearningStore.WordRecord] = []
        for rec in learnedMatches {
            let inLexicon = lexicon.exactMatch(surface: rec.surface) != nil
            if inLexicon || rec.count >= 2 {
                append(rec.surface, isLearned: true)
            } else {
                tentativeOOV.append(rec)
            }
        }

        // 2. If the current composed text itself is a valid lexicon word, always offer it
        //    right after promoted learned words and before other completions.
        if let exact = lexicon.exactMatch(jamo: jamoPrefix), exact.surface == composed {
            append(exact.surface, isLearned: learning.isLearned(exact.surface))
        }

        // 3. Jamo-level error corrections (only when input is not already a valid word/prefix).
        let corrections = KoreanErrorCorrector.corrections(
            for: composed,
            jamos: jamos,
            lexicon: lexicon,
            blocklist: blocklist,
            limit: 3
        )
        for corr in corrections {
            append(corr.surface, isCorrection: true, isLearned: learning.isLearned(corr.surface))
        }

        // 4. Lexicon prefix completions (global top-N across the full matching prefix range).
        let lexMatches = lexicon.completions(forJamoPrefix: jamoPrefix, limit: Self.completionLimit)
        for entry in lexMatches {
            if entry.surface != composed {
                append(entry.surface, isLearned: learning.isLearned(entry.surface))
            }
            if built.count >= Self.completionLimit { break }
        }

        // 5. Stem + particle (조사) completions (e.g., 학교 -> 학교에, 학교에서).
        if built.count < Self.completionLimit {
            let particleForms = lexicon.particleCompletions(
                forComposed: composed,
                jamoPrefix: jamoPrefix,
                limit: Self.completionLimit - built.count
            )
            for form in particleForms {
                append(form, isLearned: learning.isLearned(form))
            }
        }

        // 6. Single-use OOV learned words trail behind lexicon completions.
        if built.count < Self.completionLimit {
            for rec in tentativeOOV {
                append(rec.surface, isLearned: true)
                if built.count >= Self.completionLimit { break }
            }
        }

        // 7. The English word the same keys spell (mixed typing). First when the
        //    Hangul starts no Korean word (ㅗㄷㅣㅣㅐ → hello); otherwise after the
        //    first two Korean candidates, and only a common word (해 → go).
        let koreanWord = !lexMatches.isEmpty || !learnedMatches.isEmpty || lexicon.exactMatch(jamo: jamoPrefix) != nil
        let englishCandidates = englishItems(for: jamos, afterKorean: koreanWord)
        if !englishCandidates.isEmpty {
            built.insert(contentsOf: englishCandidates, at: koreanWord ? min(Self.englishSlotAfterKorean, built.count) : 0)
        }

        items = Array(built.prefix(Self.completionLimit))
        presentations = items.enumerated().map { index, item in
            CandidatePresentation(
                text: item.text,
                source: item.isCorrection ? .typoCorrection : (item.isLearned ? .userHistory : .prediction),
                consumedInputCount: composed.count,
                correction: nil,
                selectionToken: CandidateSelectionToken(
                    sessionID: sessionID,
                    generation: generation,
                    index: index,
                    kind: .composition
                )
            )
        }
    }

    /// Where English goes while the Hangul is a Korean word or its start.
    static let englishSlotAfterKorean = 2
    /// The least frequency (natural log, per word) English needs to show
    /// beside a Korean word: about one in 100,000 words (go, to, me).
    static let commonEnglishLogFrequency: Float = -11.5

    /// The English for the keys of `jamos`: the word they spell, and while they
    /// start no Korean word, the two most frequent words they begin.
    private func englishItems(for jamos: [Character], afterKorean: Bool) -> [CandidateItem] {
        guard mixedEnglishEnabled, !wordFromCheonjiin, let keys = KoreanEnglishWords.letters(of: jamos),
              keys.count >= 2 else { return [] }
        var out: [CandidateItem] = []
        if let word = englishWords.exact(keys).first,
           !afterKorean || word.logFrequency >= Self.commonEnglishLogFrequency {
            out.append(CandidateItem(text: word.text, isCorrection: false, isLearned: false, isEnglish: true))
        }
        if !afterKorean, keys.count >= 3 {
            for word in englishWords.completions(keys, limit: 2) {
                out.append(CandidateItem(text: word.text, isCorrection: false, isLearned: false, isEnglish: true))
            }
        }
        return out
    }

    private func updateNextWordSuggestions(after word: String) {
        guard suggestionsEnabled, !english, !word.isEmpty else {
            suggestionItems = []
            suggestionPresentations = []
            return
        }
        generation += 1
        var built: [CandidateItem] = []
        var seen: Set<String> = [word]

        func append(_ text: String, isLearned: Bool) {
            guard !text.isEmpty, !blocklist.matches(text), seen.insert(text).inserted else { return }
            built.append(CandidateItem(text: text, isCorrection: false, isLearned: isLearned))
        }

        for rec in learning.nextWords(after: word, limit: 4, blocklist: blocklist) {
            append(rec.next, isLearned: true)
        }
        for next in lexicon.nextWords(after: word, limit: Self.suggestionLimit) {
            append(next.surface, isLearned: learning.isLearned(next.surface))
            if built.count >= Self.suggestionLimit { break }
        }

        suggestionItems = Array(built.prefix(Self.suggestionLimit))
        suggestionPresentations = suggestionItems.enumerated().map { index, item in
            CandidatePresentation(
                text: item.text,
                source: item.isLearned ? .userHistory : .contextPrediction,
                consumedInputCount: 0,
                correction: nil,
                selectionToken: CandidateSelectionToken(
                    sessionID: sessionID,
                    generation: generation,
                    index: index,
                    kind: .suggestion
                )
            )
        }
    }
}
