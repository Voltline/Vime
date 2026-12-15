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
        var initial: NativePreferences = [.phraseSuggestions, .traditionalLayouts, .disableJapaneseNumberForms]
        if LearningExclusionPolicy.isActive() { initial.insert(.regionCN) }
        return initial
    }()
    private var chineseLayout: ChineseKeyboardLayout = .fullPinyin
    private var shuangpin: ShuangpinScheme = .flypy
    private var calendar: (date: NativeDateFormat, time: NativeTimeFormat)?
    /// The field is not private: the host may learn from it and offer
    /// next-word suggestions. The keyboard turns it off for secure and
    /// private fields, where the host neither learns nor suggests.
    public var allowsLearning = true

    /// Tokens carry the list they came from: one generation per published
    /// frame, and another for the expanded panel's list.
    private let sessionID = UUID()
    private var generation = 0
    private var expanded: (generation: Int, frame: NativeFrame, items: [CandidatePresentation])?
    private var prepare: (@Sendable (CandidatePresentation, Bool) -> Void)?
    private var presentations: [CandidatePresentation] = []

    /// A choice the host can learn once the editor shows its text.
    private var pendingLearning: (frame: NativeFrame, inserted: String)?
    /// The text of the latest commit, for undoing a Japanese conversion.
    private var lastInserted: String?

    /// Model ranking: Chinese has its own switch, Japanese follows the
    /// shared ranking mode, as in the old sessions.
    private var chineseModelEnabled = false
    private var japaneseModelRanking = false
    private var ranking: Task<Void, Never>?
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
    }

    // MARK: Commands

    /// Sends one command, keeping the frame it returns. A stale command (a
    /// touch on a list that has since changed) does nothing.
    @discardableResult
    private func run(_ command: String, value: Int32 = 0, extra: Int32 = 0, text: String = "",
                     revision: UInt64 = 0) -> [KeyboardEdit] {
        activate()
        if !["state", "setExpanded", "dismissSuggestions", "handleMemoryPressure", "releaseInactiveResources"].contains(command) {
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
    private func accept(_ next: NativeFrame) -> [KeyboardEdit] {
        frame = next
        generation += 1
        expanded = nil
        rankedFrom = nil
        presentations = next.candidates.enumerated().map { index, candidate in
            Self.presentation(candidate, token: CandidateSelectionToken(
                sessionID: sessionID, generation: generation, index: index,
                kind: next.composing ? .composition : .suggestion))
        }
        if let prepare {
            for (index, item) in presentations.prefix(8).enumerated() { prepare(item, index == 0) }
        }
        let edits = Self.edits(of: next)
        if let inserted = Self.insertedText(of: next) { lastInserted = inserted }
        if learningAllowed, next.learningRevision != nil, !edits.isEmpty, let inserted = Self.insertedText(of: next) {
            pendingLearning = (next, inserted)
        }
        return edits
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
        ranking?.cancel()
        ranking = nil
        scheduleSuggestions()
        guard ranksWithModel, allowsLearning, let frame, frame.composing, frame.candidates.count > 1,
              let job = try? host.beginRanking(frame, budgetMicroseconds: Int32(NativeModelRanking.deadline * 1_000_000))
        else { return }
        let japanese = language == .japanese
        let context = String((leftContextProvider?() ?? "").suffix(64))
        let from = generation
        ranking = Task { [weak self] in
            guard let costs = await NativeModelRanking.costs(for: job, japanese: japanese, context: context),
                  !Task.isCancelled, let self, self.generation == from, self.engine.owner === self,
                  let next = try? self.host.finishRanking(job, costs: costs) else { return }
            let before = self.presentations.map(\.text)
            _ = self.accept(next)
            self.rankedFrom = (from, before)
            self.onCandidatesChange?()
        }
    }

    /// After a Chinese commit, the model reorders the dictionary's next
    /// words and adds its own (`ChineseModelSuggestions`). The dictionary's
    /// list shows at once; the model's replaces it only if it comes within
    /// the deadline and before the next key.
    private func scheduleSuggestions() {
        if language == .japanese, japaneseModelRanking, allowsLearning,
           preferences.contains(.phraseSuggestions),
           let frame, !frame.composing, frame.language == "japanese",
           let word = Self.insertedText(of: frame) {
            let baseWords = frame.candidates.filter { $0.suggestion == true }.map(\.text)
            let left = leftContextProvider?() ?? ""
            let combined = left.hasSuffix(word) ? left : left + word
            let prompt = VimeLanguageModel.sentenceContext(combined)
            guard !prompt.isEmpty else { return }
            let from = generation
            JapaneseCandidateWorker.modelQueue.async { [weak self] in
                let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
                guard storage.isReady(for: .japanese), !storage.isSuspended,
                      let v6 = storage.japaneseV6Model,
                      let scored = try? v6.scoredNextWords(prompt: prompt, history: baseWords,
                                                           cancelled: { storage.isSuspended }) else { return }
                var ordered = (scored.generated + scored.history)
                    .sorted { $0.logProbabilitySum > $1.logProbabilitySum }
                    .map(\.text)
                for item in baseWords where !ordered.contains(item) { ordered.append(item) }
                let finalWords = Array(ordered.prefix(12))
                guard !finalWords.isEmpty, finalWords != baseWords else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.generation == from, self.engine.owner === self,
                          let next = try? self.host.send("setSuggestions", text: finalWords.joined(separator: "\n"))
                    else { return }
                    _ = self.accept(next)
                    self.onCandidatesChange?()
                }
            }
            return
        }
        guard language == .chinese, chineseModelEnabled, allowsLearning, preferences.contains(.phraseSuggestions),
              let frame, !frame.composing, frame.language == "chinese",
              let word = Self.insertedText(of: frame), word.unicodeScalars.last.map(Self.isHan) == true
        else { return }
        let dictionary = frame.candidates.filter { $0.suggestion == true }.map {
            RimeContinuation(text: $0.text, genuine: $0.text, code: "")
        }
        let context = ChineseInputSession.suggestionContext(left: leftContextProvider?() ?? "", after: word, sent: nil)
        let traditional = frame.traditional
        let display: @Sendable (String) -> String = { text in
            traditional ? text.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? text : text
        }
        let from = generation
        ChineseModelSuggestions.rank(word: word, context: context, rime: dictionary,
                                     limit: ChineseInputSession.suggestionLimit, display: display) { [weak self] ranked in
            guard let self, let ranked, !ranked.isEmpty, self.generation == from, self.engine.owner === self,
                  ranked.map(\.text) != dictionary.map(\.text),
                  // The generation already orders this after the commit; the
                  // host's own list may have been refreshed from the field since.
                  let next = try? self.host.send("setSuggestions", text: ranked.map(\.text).joined(separator: "\n"))
            else { return }
            _ = self.accept(next)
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
        guard engine.owner !== self else { return }
        engine.owner = self
        // Each step stands alone: a scheme the dictionary lacks must not
        // keep the host in the previous session's language.
        _ = try? host.configure(preferences)
        if language == .chinese { _ = try? host.setShuangpin(NativeShuangpin(rawValue: shuangpin.rawValue)) }
        if let calendar { _ = try? host.setCalendarFormat(date: calendar.date, time: calendar.time) }
        _ = try? host.startInput(allowLearning: allowsLearning)
        frame = try? setMode()
    }

    @discardableResult
    private func setMode() throws -> NativeFrame {
        if language == .english {
            let chinese = try host.send("setMode", value: 0, extra: 0)
            return chinese.language == "english" ? chinese : try host.send("toggleEnglish")
        }
        let layout = Int32(Self.layouts.firstIndex(of: chineseLayout) ?? 0)
        return try host.send("setMode", value: Self.languageCodes[language] ?? 0,
                             extra: language == .chinese ? layout : 0)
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
        if let configured = try? host.configure(preferences) { _ = accept(configured) }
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

    static func presentation(_ candidate: NativeFrame.Candidate, token: CandidateSelectionToken) -> CandidatePresentation {
        let source: CandidateSource = candidate.suggestion == true ? .contextPrediction
            : candidate.correction == true ? .typoCorrection : .conversion
        return CandidatePresentation(text: candidate.text, source: source, consumedInputCount: candidate.consumed,
                                     correction: nil, selectionToken: token,
                                     detailAnnotation: candidate.note ?? candidate.hint, rubyReading: candidate.ruby)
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
            return KeyboardInputTraits(language: .japanese, modeLabel: frame?.mode ?? "あ",
                alternateLanguage: .english, supportsPrimaryVariant: true,
                primaryVariantAccessibilityLabel: KeyboardInputTraits.Titles.switchKana,
                prolongedInput: frame?.prolonged ?? "ー",
                compositionInputSymbols: Set(frame?.compositionSymbols ?? []).union(["'", "-", "ー", "@"]),
                convertsNumbers: frame?.convertsNumbers == true,
                comma: frame?.comma ?? "、", period: frame?.period ?? "。",
                compositionSpaceTitle: selectedIndex == nil ? KeyboardInputTraits.Titles.convert
                    : KeyboardInputTraits.Titles.nextCandidate,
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
        isComposing ? (frame?.preedit ?? "").replacingOccurrences(of: "\u{2006}", with: "") : ""
    }
    public var raw: String { composition }
    public var markedText: KeyboardPreedit? {
        guard let frame, frame.composing else { return nil }
        return KeyboardPreedit(text: frame.preedit, selectedRange: frame.selectedRange)
            ?? KeyboardPreedit(text: frame.preedit)
    }
    public var candidatePresentations: [CandidatePresentation] { isComposing ? presentations : [] }
    public var stripPresentations: [CandidatePresentation] { presentations }
    public var showsStrip: Bool { frame?.strip == true && !presentations.isEmpty }
    public var candidatesAreCurrent: Bool { true }
    public var publishesCandidatesSynchronously: Bool { true }
    public var selectedIndex: Int? { frame?.candidates.firstIndex { $0.selected == true } }
    public var candidateResultReadyAt: TimeInterval? { nil }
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

    public func type(_ text: String) -> [KeyboardEdit] { run("type", text: text) }
    public func backspace() -> [KeyboardEdit] { run("backspace") }
    public func space() -> [KeyboardEdit] { run("space") }
    public func space(alternateWidth: Bool) -> [KeyboardEdit] { run(alternateWidth ? "spaceAlternate" : "space") }
    public func enter() -> [KeyboardEdit] { run("enter") }
    public func confirm() -> [KeyboardEdit] { run("confirm") }
    public func confirmAll() -> [KeyboardEdit] { isComposing ? run("confirm") : [] }
    public func insertLiteral(_ text: String) -> [KeyboardEdit] { run("insertLiteral", text: text) }
    public func dismissSuggestions() { run("dismissSuggestions") }

    /// The kana pad edits the last kana typed: a repeated tap, dakuten or
    /// small kana. The transform sees hiragana in either kana mode.
    public func replaceLastKana(_ transform: (Character) -> Character?) -> [KeyboardEdit]? {
        guard language == .japanese, frame?.language == "japanese", isComposing, selectedIndex == nil,
              let reading = frame?.range?.replacingOccurrences(of: "｜", with: ""),
              let last = reading.last, let next = transform(last) else { return nil }
        return run("replaceLastKana", text: String(next))
    }

    public func acceptsCompositionSymbol(_ text: String) -> Bool {
        guard isComposing else { return false }
        if inputTraits.compositionInputSymbols.contains(text) { return true }
        // Digits join Chinese input (nihao1, v123), as in the old session;
        // nine-key has its own digits.
        return frame?.language == "chinese" && frame?.chineseLayout != "nineKey"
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
        let shapes: [ChineseKeyboardLayout] = [.bopomofo, .cangjie, .quick, .jyutping]
        let option: NativePreferences = shapes.contains(chineseLayout)
            ? .traditionalLayouts : .traditionalChinese
        let edits = run("togglePrimaryVariant")
        preferences.formSymmetricDifference(option)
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
           let moved = presentations.firstIndex(where: { $0.text == rankedFrom.texts[index] }) {
            index = moved
        } else if token.generation != generation {
            return []
        }
        guard let frame, frame.candidates.indices.contains(index) else { return [] }
        activate()
        flushConfirmedLearningIfReady()
        // Which position was chosen, and from which list: no text.
        KeyboardDiagnosticLog.count("select.\(frame.composing ? "composition" : "suggestion").index.\(min(index, 10))")
        if rankedFrom != nil { KeyboardDiagnosticLog.count("select.modelRanked") }
        let started = ProcessInfo.processInfo.systemUptime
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
            if expanded != nil {
                expanded = nil
                _ = try? host.send("setExpanded", value: 0)
            }
            return
        }
        activate()
        guard let list = try? host.send("expandedCandidates", value: 512) else { return }
        generation += 1
        let items = list.candidates.enumerated().map { index, candidate in
            Self.presentation(candidate, token: CandidateSelectionToken(
                sessionID: sessionID, generation: generation, index: index,
                kind: list.composing ? .composition : .suggestion))
        }
        expanded = (generation, list, items)
    }

    /// The actions a long press offers: characters to type one by one, and
    /// whether the word was learned and can be forgotten.
    private func actions(for token: CandidateSelectionToken) -> NativeFrame? {
        guard let source = source(of: token) else { return nil }
        return try? host.send("candidateActions", value: Int32(token.index), text: source.panel,
                              revision: source.frame.revision)
    }

    /// The list a token was taken from, while it is still the one shown; a
    /// token from an older list acts on nothing, as in the old session.
    private func source(of token: CandidateSelectionToken) -> (frame: NativeFrame, panel: String)? {
        guard token.sessionID == sessionID else { return nil }
        if let expanded, token.generation == expanded.generation { return (expanded.frame, "expanded") }
        if token.generation == generation, let frame { return (frame, "") }
        return nil
    }

    public func forgettableCandidate(_ token: CandidateSelectionToken) -> String? { actions(for: token)?.forget }
    public func forgetCandidate(_ token: CandidateSelectionToken) {
        guard let source = source(of: token) else { return }
        run("forgetCandidate", value: Int32(token.index), text: source.panel, revision: source.frame.revision)
    }

    public func candidateCharacters(_ token: CandidateSelectionToken) -> [String]? {
        guard let characters = actions(for: token)?.characters, !characters.isEmpty else { return nil }
        return characters
    }

    public func chooseCharacter(_ token: CandidateSelectionToken, at offset: Int) -> [KeyboardEdit] {
        guard let source = source(of: token) else { return [] }
        return run("chooseCharacter", value: Int32(token.index),
                   text: (source.panel.isEmpty ? "" : "expanded:") + String(offset), revision: source.frame.revision)
    }

    // MARK: Japanese conversion

    public func adjustConversionRange(by delta: Int) { run("adjustRange", value: Int32(clamping: delta)) }
    public func resetConversionRange() { run("adjustRange", value: 0) }

    public var reconvertibleCommit: (text: String, reading: String)? {
        guard let reading = frame?.reconvert, let text = lastInserted else { return nil }
        return (text, reading)
    }
    public func reconvertCommit() -> [KeyboardEdit] { run("reconvertCommit") }

    /// Reopens the host's selection as a composition. The host reads it
    /// from its own dictionary, so every Chinese layout can reconvert
    /// without switching to full pinyin.
    public func reconvert(_ reading: [String], chineseLayout: ChineseKeyboardLayout,
                          shuangpin: ShuangpinScheme) -> [KeyboardEdit] {
        guard !reading.isEmpty, !isComposing, language != .korean else { return [] }
        if let surface = selectedTextProvider?(), !surface.isEmpty {
            let edits = run("selectionReading", value: 1, text: surface)
            if isComposing { return edits }
        }
        switch language {
        case .japanese: return type(reading.joined())
        case .chinese where self.chineseLayout == .fullPinyin: return type(reading.joined(separator: "'"))
        default: return []
        }
    }

    /// The host's reconversion holds no layout, so there is nothing to return.
    public func endReconversion() {}

    // MARK: Korean 천지인

    public func typeCheonjiin(_ stroke: Character) -> [KeyboardEdit] { run("cheonjiin", text: String(stroke)) }
    public func endCheonjiinCycle() -> [KeyboardEdit] { run("cheonjiinNext") }
    public func typeCheonjiinPunctuation() -> [KeyboardEdit] { run("cheonjiinPunctuation") }

    // MARK: Preferences

    public func updateIntelligence(ranking: CandidateRankingMode, suggestionsEnabled: Bool) {
        japaneseModelRanking = ranking == .languageModel
        setPreference(.phraseSuggestions, suggestionsEnabled)
    }
    public func setChineseLanguageModel(_ enabled: Bool) { chineseModelEnabled = enabled }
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
        let shapes: [ChineseKeyboardLayout] = [.bopomofo, .cangjie, .quick, .jyutping]
        setPreference(shapes.contains(chineseLayout) ? .traditionalLayouts : .traditionalChinese, enabled)
    }
    public func setTraditionalLayouts(_ enabled: Bool) { setPreference(.traditionalLayouts, enabled) }
    public func setChinesePunctuation(_ enabled: Bool) { setPreference(.asciiChineseSymbols, !enabled) }
    public func setJapaneseFullWidthSymbols(_ enabled: Bool) { setPreference(.asciiJapaneseSymbols, !enabled) }
    public func setJapaneseNumberForms(_ enabled: Bool) { setPreference(.disableJapaneseNumberForms, !enabled) }
    public func setRegionCN(_ enabled: Bool) { setPreference(.regionCN, enabled) }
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
        if let mode = try? setMode() { _ = accept(mode) }
    }

    public func setSpecialConversionFormats(date: ChineseSpecialConversions.DateFormat,
                                            time: ChineseSpecialConversions.TimeFormat) {
        guard let date = NativeDateFormat(rawValue: date.rawValue),
              let time = NativeTimeFormat(rawValue: time.rawValue) else { return }
        calendar = (date, time)
        guard engine.owner === self else { return }
        if let formatted = try? host.setCalendarFormat(date: date, time: time) { _ = accept(formatted) }
    }

    // MARK: Fields and learning

    public func prepareForInput() {
        activate()
        noteLeftContext()
    }

    public func reset(preservingContext: Bool) {
        if pendingLearning != nil { invalidateLearningFeedback() }
        if preservingContext {
            run("clearComposition")
        } else {
            hostEpoch += 1
            lastInserted = nil
            activate()
            if let started = try? host.startInput(allowLearning: allowsLearning) {
                _ = accept(started)
                if let mode = try? setMode() { _ = accept(mode) }
            }
        }
        onCandidatesChange?()
    }

    /// Tells the host the text before the caret: it checks English
    /// replacements and continues Chinese suggestions from it.
    private func noteLeftContext() {
        guard engine.owner === self else { return }
        _ = try? host.send("setLeftContext", text: leftContextProvider?() ?? "")
    }

    private func flushConfirmedLearningIfReady() {
        guard let pending = pendingLearning else { return }
        let confirmed = learningContextProvider?().map { ($0.before ?? "").hasSuffix(pending.inserted) } ?? true
        if confirmed { finishLearningFeedback() }
    }

    public func didApplyEdits(_ edits: [KeyboardEdit]) {
        guard !edits.isEmpty else { return }
        if edits.contains(.deleteToLineStart) {
            invalidateLearningFeedback()
        }
        noteLeftContext()
        flushConfirmedLearningIfReady()
    }

    /// Confirms the last choice if the editor shows it, so the host learns it.
    public func finishLearningFeedback() {
        guard let pending = pendingLearning else { return }
        pendingLearning = nil
        let shown = learningContextProvider?().map { ($0.before ?? "").hasSuffix(pending.inserted) } ?? true
        try? host.didApply(pending.frame, accepted: shown, eventID: engine.nextEventID())
    }

    public func invalidateLearningFeedback() {
        guard let pending = pendingLearning else { return }
        pendingLearning = nil
        try? host.didApply(pending.frame, accepted: false, eventID: 0)
    }

    public func handleMemoryPressure() {
        run("handleMemoryPressure")
        KeyboardDiagnosticLog.record(.memoryPressureHandled, KeyboardDiagnosticLog.memory(), tags: ["engine": "native"])
    }
    public func releaseInactiveResources() { run("releaseInactiveResources") }
    public func setCandidatePresentationPreparation(_ prepare: @escaping @Sendable (CandidatePresentation, Bool) -> Void) {
        self.prepare = prepare
    }
    public func takeInputTiming() -> TimeInterval? { nil }
}
#endif
