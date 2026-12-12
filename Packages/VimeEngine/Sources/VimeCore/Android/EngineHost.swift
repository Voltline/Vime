#if os(Android)
import Foundation

/// Drives the Android keyboard through VimeCore's input sessions.
///
/// Every call returns the keyboard's state as JSON:
///   edits       what to do to the text field, in order:
///               {"insert": s} {"delete": n} {"return": true} {"move": n}
///   composing   whether a composition is open
///   preedit     the marked text to show in the field
///   candidates  [{"text", "note"?}] the strip: candidates while composing,
///               next-word suggestions after a commit
///   syllables   leading readings supplied by the composing session
///               candidate items also carry "ruby" (a reading shown above
///               it), "suggestion" (a next-word suggestion), "correction"
///               (a respelled input) and "late" {"id", "changed"} (the lead
///               a late correction replaced, for the correction mark)
///   stale       the candidates belong to the previous input (still computing)
///   space, enter  the space and return keys' titles while composing
/// Sessions also publish on their own (candidates computed in the
/// background, a commit finishing later); `onUpdate` carries those.
@MainActor
public final class EngineHost {
    public enum Language: Int { case chinese = 0, japanese = 1, korean = 2 }
    /// The Chinese layouts, by the codes the keyboard sends; other languages
    /// send 0 (Japanese and Korean take their pads' keys on the keyboard side).
    static let chineseLayouts: [ChineseKeyboardLayout] = [.fullPinyin, .nineKey, .shuangpin, .bopomofo, .cangjie, .quick, .wubi, .jyutping]

    public static var shared: EngineHost?

    /// Called with a state (possibly with edits) the sessions publish outside a call.
    public var onUpdate: ((String) -> Void)?

    var language = Language.chinese
    var chineseLayout = ChineseKeyboardLayout.fullPinyin
    var isNineKey: Bool { language == .chinese && chineseLayout == .nineKey }
    var sessions: [Language: any KeyboardInputSession] = [:]
    var session: any KeyboardInputSession { current() }
    var tokens: [CandidateSelectionToken] = []
    var expandedTokens: [CandidateSelectionToken] = []
    var kanaToggle: (key: Int, output: Character, time: TimeInterval)?
    var leftContext = ""
    private(set) var privateInput = false

    /// Learning policy is immutable for the lifetime of each session, so
    /// queued operations cannot inherit the next editor's permissions.
    public func setPrivateInput(_ enabled: Bool) {
        guard enabled != privateInput else { return }
        let outgoing = sessions
        sessions.removeAll()
        for old in outgoing.values {
            old.onCandidatesChange = nil
            old.onCommittedEdits = nil
            old.reset(preservingContext: false)
            old.releaseInactiveResources()
        }
        tokens = []
        expandedTokens = []
        leftContext = ""
        privateInput = enabled
        calibrationBackspace(bulk: true)
        releaseModelTransientBuffers()
    }

    public init() {}

    // MARK: Configuration

    public func setMode(language: Int, layout: Int) -> String {
        let nextLanguage = Language(rawValue: language) ?? .chinese
        let nextLayout = Self.chineseLayouts.indices.contains(layout) && nextLanguage == .chinese
            ? Self.chineseLayouts[layout] : chineseLayout
        var edits: [KeyboardEdit] = []
        let languageChanged = nextLanguage != self.language
        if languageChanged, let old = sessions[self.language] {
            if old.isComposing { edits = old.confirmAll() }
            old.releaseLanguageModels()
        }
        self.language = nextLanguage
        kanaToggle = nil
        if nextLanguage == .chinese {
            // Stored as on iOS: 简/繁 keeps one choice for the simplified
            // layouts and another for the traditional ones (KeyboardPreferences).
            let preferences = KeyboardPreferences()
            preferences.chineseLayout = nextLayout
            chineseLayout = nextLayout
            if let chinese = sessions[.chinese] {
                chinese.setChineseLayout(nextLayout, shuangpin: preferences.shuangpinScheme)
                chinese.setTraditionalChinese(preferences.traditionalChinese)
            }
        }
        if languageChanged {
            syncExclusionPolicy()
            current().prepareForInput()
            warmUpLanguageModel()
        }
        return state(edits)
    }

    /// The text before the caret, outside the composition, for ranking and
    /// next-word suggestions.
    public func setLeftContext(_ text: String) { leftContext = text }

    /// Records the text field's text around the caret so `KeyboardSentMessage`
    /// detects sent messages (field emptied externally) and supplies first-sentence
    /// context for the next message, matching iOS's `KeyboardViewController`.
    /// `{"doc": String, "before": String, "after": String, "ownDeletion": Bool}`
    public func observeDocument(_ json: String) {
        guard !privateInput else { return }
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let doc = obj["doc"] as? String ?? ""
        let before = obj["before"] as? String ?? ""
        let after = obj["after"] as? String ?? ""
        let ownDeletion = (obj["ownDeletion"] as? Bool) ?? false
        leftContext = before
        KeyboardSentMessage.shared.observe(document: doc, before: before, after: after, ownDeletion: ownDeletion)
    }

    /// A new text field: drop the composition and per-field state.
    public func startInput() -> String {
        kanaToggle = nil
        leftContext = ""
        syncExclusionPolicy()
        _ = JapaneseCandidateWorker.LanguageModelStorage.shared.resumeAfterPressure()
        session.reset(preservingContext: false)
        session.prepareForInput()
        warmUpLanguageModel()
        return state([])
    }

    // Android has no StoreKit storefront. Use the same device-region fallback
    // as the iOS keyboard before a storefront has been supplied.
    static var region: String?

    func syncExclusionPolicy() {
        let store = KeyboardPreferences().store
        let active = LearningExclusionPolicy.isActive(storefront: nil, region: Self.region)
        store.set(active ? "CHN" : "GLOBAL", forKey: LearningExclusionPolicy.storefrontKey)
    }

    /// Prewarms the active language's on-device model on the background model queue
    /// so the very first keystroke can use neural ranking, generation, and next-word suggestions.
    func warmUpLanguageModel() {
        guard Self.languageModels else { return }
        let preferences = KeyboardPreferences()
        switch language {
        case .chinese:
            guard preferences.chineseLanguageModel else { return }
            ChineseCandidateRanking.warmUp()
        case .japanese:
            guard preferences.candidateRanking == .languageModel else { return }
            let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
            guard !storage.isReady(for: .japanese), !storage.isSuspended else { return }
            JapaneseCandidateWorker.modelQueue.async {
                _ = storage.japaneseV6Model
            }
        case .korean:
            return  // Korean has no language model; its lexicon loads with the session.
        }
    }

    /// Drops transient KV/prefix caches when the keyboard hides while keeping weights warm.
    public func releaseModelTransientBuffers() {
        KeyboardSentMessage.shared.forget()
        ChineseCandidateRanking.forgetPrefix()
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        JapaneseCandidateWorker.modelQueue.async {
            if storage.isReady(for: .japanese) {
                storage.japaneseV6Model?.batch.releaseTransientBuffers()
            }
            if storage.isReady(for: .chinese) {
                storage.chineseModel?.batch.releaseTransientBuffers()
            }
        }
    }

    public func releaseInactiveResources() {
        for session in sessions.values { session.releaseInactiveResources() }
        releaseModelTransientBuffers()
    }

    public func handleMemoryPressure() {
        for session in sessions.values { session.handleMemoryPressure() }
    }

    /// The field's text or caret changed outside the keyboard.
    public func hostChanged() -> String {
        session.didApplyEdits([])
        return state([])
    }

    // MARK: Keys

    public func type(_ text: String) -> String { kanaToggle = nil; return run(session.type(text)) }
    public func backspace() -> String { kanaToggle = nil; calibrationBackspace(bulk: false); return run(session.backspace()) }
    public func space() -> String { kanaToggle = nil; return run(session.space()) }
    public func enter() -> String { kanaToggle = nil; return run(session.enter()) }
    public func confirm() -> String { kanaToggle = nil; return run(session.confirmAll()) }
    public func insertLiteral(_ text: String) -> String { kanaToggle = nil; return run(session.insertLiteral(text)) }

    public func select(_ index: Int) -> String {
        kanaToggle = nil
        guard tokens.indices.contains(index) else { return state([]) }
        return run(session.chooseCandidate(tokens[index]))
    }

    public func chooseSyllable(_ syllable: String) -> String { run(session.chooseLeadingSyllable(syllable)) }

    /// A key of the 12-key kana pad: `key` 0–9 is あ…わ, `flick` 0–4 centre,
    /// left, up, right, down. A centre tap on the same key within the toggle
    /// interval steps the last kana through the key's cycle, as on iOS.
    public func kana(key: Int, flick: Int) -> String {
        guard KeyboardKanaLayout.keys.indices.contains(key), (0..<5).contains(flick) else { return state([]) }
        let now = Date.timeIntervalSinceReferenceDate
        if flick == 0, let toggle = kanaToggle, toggle.key == key,
           now - toggle.time < KeyboardKanaLayout.toggleInterval,
           let next = KeyboardKanaLayout.next(after: toggle.output, key: key),
           let edits = session.replaceLastKana({ $0 == toggle.output ? next : nil }) {
            kanaToggle = (key, next, now)
            return run(edits)
        }
        let text = KeyboardKanaLayout.keys[key][flick]
        guard !text.isEmpty else { return state([]) }
        let edits = session.type(text)
        kanaToggle = flick == 0 ? (key, Character(text), now) : nil
        return run(edits)
    }

    /// The ゛゜小 key: steps the last kana through its marks.
    public func kanaModifier() -> String {
        kanaToggle = nil
        guard let edits = session.replaceLastKana(KeyboardKanaLayout.modified) else { return state([]) }
        return run(edits)
    }

    /// The kana pad's punctuation key (、。？！…).
    public func kanaPunctuation(flick: Int) -> String {
        kanaToggle = nil
        let marks = KeyboardKanaLayout.punctuation
        guard marks.indices.contains(flick) else { return state([]) }
        return run(session.insertLiteral(marks[flick]))
    }

    // MARK: Sessions

    private func current() -> any KeyboardInputSession {
        if let existing = sessions[language] { return existing }
        let made: any KeyboardInputSession = switch language {
        case .chinese: Self.makeChineseSession(learning: !privateInput) ?? KeyboardSession(asynchronousCandidates: true, permitsLearning: !privateInput)
        case .japanese: KeyboardSession(asynchronousCandidates: true, permitsLearning: !privateInput)
        case .korean: KoreanInputSession(learning: privateInput ? KoreanPersonalLearningStore(directory: nil) : .shared,
                                         permitsLearning: !privateInput,
                                         englishWords: KoreanEnglishWords(bundle: .keyboardResources))
        }
        bind(made, as: language)
        sessions[language] = made
        return made
    }

    /// Creates the Chinese session with `ChineseLearnedWords.shared()` enabled on Android
    /// (matching the iOS keyboard extension's learned-word persistence).
    private static func makeChineseSession(learning: Bool) -> ChineseInputSession? {
        #if os(Android)
        guard let data = RimeEngine.bundledData else { return nil }
        DispatchQueue.global(qos: .utility).async {
            _ = (ChineseEmoji.simplified.count, ChineseEmoji.traditional.count, ChineseEmoji.pinyin.count)
        }
        let learned = ChineseLearnedWords.shared()
        return ChineseInputSession(
            engine: RimeEngine(data: data, userDirectory: learned.userDirectory, learnedWords: learned, permitsLearning: learning),
            exclusionsApply: { true }
        )
        #else
        return ChineseInputSession.bundled()
        #endif
    }

    private func bind(_ session: any KeyboardInputSession, as language: Language) {
        applyPreferences(to: session)
        session.setChineseLayout(chineseLayout, shuangpin: KeyboardPreferences().shuangpinScheme)
        session.leftContextProvider = { [weak self] in self?.leftContext }
        session.onCandidatesChange = { [weak self, weak session] in
            guard let self, let session, session === self.sessions[self.language] else { return }
            self.onUpdate?(self.state([]))
        }
        session.onCommittedEdits = { [weak self, weak session] batch in
            guard let self, let session, session === self.sessions[self.language],
                  batch.hostEpoch == session.hostEpoch else { return }
            session.didApplyEdits(batch.edits)
            self.recordCalibrationEdits(batch.edits)
            self.onUpdate?(self.state(batch.edits))
        }
        session.prepareForInput()
    }

    func run(_ edits: [KeyboardEdit]) -> String {
        if !edits.isEmpty { session.didApplyEdits(edits); recordCalibrationEdits(edits) }
        return state(edits)
    }

    // MARK: State

    static func isGloballyHidden(_ text: String) -> Bool {
        KeyboardEmojiAvailability.isRegionallyHidden(text, excluded: KeyboardEmojiAvailability.excluded(in: region))
    }

    func state(_ edits: [KeyboardEdit]) -> String {
        let session = self.session
        if !session.isComposing { session.endReconversion() }
        let strip = session.stripPresentations.filter { !Self.isGloballyHidden($0.text) }.prefix(60)
        tokens = strip.compactMap(\.selectionToken)
        var value: [String: Any] = [
            "edits": edits.flatMap(Self.encode),
            "composing": session.isComposing,
            "preedit": session.markedText?.text ?? (session.isComposing ? session.composition : ""),
            "candidates": strip.map(Self.encode),
        ]
        if session.isComposing, session.inputTraits.language == .chinese {
            value["syllables"] = session.leadingSyllables
            if let current = session.currentLeadingSyllable { value["syllable"] = current }
        }
        let traits = session.inputTraits
        if let space = traits.compositionSpaceTitle { value["space"] = space }
        value["enter"] = traits.compositionReturnTitle
        value["language"] = traits.language.rawValue
        value["traditional"] = traits.traditionalChinese
        if traits.supportsPrimaryVariant { value["mode"] = traits.modeLabel }
        value["comma"] = traits.comma
        value["period"] = traits.period
        value["strip"] = session.showsStrip
        if !session.isComposing, let commit = session.reconvertibleCommit { value["reconvert"] = commit.reading }
        if let range = session.conversionRangeDescription { value["range"] = range }
        // What the keyboard's own keys need from the session (KeyboardView+Keys).
        if let prolonged = traits.prolongedInput { value["prolonged"] = prolonged }
        if session.suppressesEnglishCompletions { value["suppressEnglish"] = true }
        if traits.language == .japanese, let number = JapaneseNumberForms.digitString(session.markedText?.text ?? "") {
            value["numberForms"] = [JapaneseNumberForms.positional(number), JapaneseNumberForms.digitwise(number),
                                    JapaneseNumberForms.daiji(number)].compactMap { $0 }
        }
        if traits.convertsNumbers { value["convertsNumbers"] = true }
        if !traits.compositionInputSymbols.isEmpty { value["compositionSymbols"] = traits.compositionInputSymbols.sorted() }
        value["alternate"] = traits.alternateLanguage.rawValue
        value["chineseLayout"] = chineseLayout.rawValue
        // The strip still shows the previous input's list: keep its look, refuse its taps.
        if !session.candidatesAreCurrent { value["stale"] = true }
        if !session.correctedLeadingSyllables.isEmpty { value["correctedSyllables"] = session.correctedLeadingSyllables.sorted() }
        guard let data = try? JSONSerialization.data(withJSONObject: value),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    /// A candidate for the strip or the grid: its text, the note under it
    /// (a meaning or a suggested reading) and the reading above it (ruby),
    /// apart as KeyboardCandidateButton draws them.
    static func encode(_ candidate: CandidatePresentation) -> [String: Any] {
        var item: [String: Any] = ["text": candidate.text]
        if let note = candidate.annotation { item["note"] = note }
        if let ruby = candidate.rubyReading { item["ruby"] = ruby }
        if candidate.selectionToken?.kind == .suggestion { item["suggestion"] = true }
        if candidate.correction != nil { item["correction"] = true }
        if let late = candidate.lateCorrection { item["late"] = ["id": late.id, "changed": late.changed] }
        return item
    }

    private static func encode(_ edit: KeyboardEdit) -> [[String: Any]] {
        switch edit {
        case .insert(let text): [["insert": text]]
        case .deleteBackward: [["delete": 1]]
        case .returnKey: [["return": true]]
        case .insertPair(let opening, let closing):
            [["insert": opening + closing], ["move": -closing.count]]
        case .moveCursor(let horizontal, _): horizontal == 0 ? [] : [["move": horizontal]]
        case .deleteToLineStart, .undoLineDeletion: []
        }
    }
}

extension EngineHost {
    /// Points Vime's file locations at the app's folders before any session
    /// starts: settings and learning under `data`, lexicons from `resources`.
    public static func configure(data: URL, resources: URL, cache: URL) {
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        // Foundation derives Application Support, UserDefaults and the
        // temporary directory from these.
        setenv("HOME", data.path, 1)
        setenv("XDG_DATA_HOME", data.appendingPathComponent("share").path, 1)
        setenv("XDG_CONFIG_HOME", data.appendingPathComponent("config").path, 1)
        setenv("TMPDIR", cache.path, 1)
        #if os(Android)
        let container = data.appendingPathComponent("container", isDirectory: true)
        try? FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        VimePlatform.containerURL = container
        VimePlatform.resourcesURL = resources
        let resourceBundle = Bundle.keyboardResources
        // GlideLexicon builds the word buckets lazily under a lock. Avoid
        // parsing the entire dictionary on the first English keypress.
        DispatchQueue.global(qos: .utility).async { _ = EngineHost.englishKeys.count }
        JapaneseCandidateWorker.LanguageModelStorage.testBundle = resourceBundle
        let zhModel = resources.appendingPathComponent("TinyChineseV2KVBatchV4FP32KVINT8.mlmodelc/model.vimeml").path
        let jaModel = resources.appendingPathComponent("TinyJapaneseV6KVBatchV4FP32KVINT8.mlmodelc/model.vimeml").path
        Self.languageModels = FileManager.default.fileExists(atPath: zhModel) || FileManager.default.fileExists(atPath: jaModel)
        #endif
    }
}
#endif
