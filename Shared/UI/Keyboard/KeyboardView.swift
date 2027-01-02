@_spi(Personalization) import VimeCore
import UIKit

final class KeyboardView: UIView, UIInputViewAudioFeedback, UIScrollViewDelegate {
    let correctionVisibility = CorrectionVisibility()
    var hasFullAccess = true {
        didSet {
            if oldValue != hasFullAccess { updateClipboardMonitoring() }
            if oldValue != hasFullAccess { refresh() }
        }
    }
    var enableInputClicksWhenVisible: Bool { preferences.sound }
    let preferences: KeyboardPreferences
    var appliedPreferences: KeyboardPreferences.Snapshot?
    let skinCanvas = KeyboardSkinCanvas()
    /// The top corner radius of the system keyboard shell (iOS 26+ phones).
    static let shellCornerRadius: CGFloat = 23
    let brandArtwork = UIImageView()
    var onEdit: (([KeyboardEdit]) -> Void)?
    /// Called before the line-deletion swipe touches the composition, while
    /// the host still shows the text the user swiped away.
    var onLineDeletionWillBegin: (() -> Void)?
    /// Called once when a caret drag ends, so the host can catch up on the
    /// selection changes it set aside while the drag was moving the caret.
    /// A swipe on the keys starts moving the caret; the zero move follows.
    var onCursorGestureBegin: (() -> Void)?
    var onCursorGestureEnd: (() -> Void)?
    /// A caret drag is moving the caret. Each step makes the host report a
    /// selection change; refreshing the whole keyboard for each one made the
    /// caret trail the finger, so those refreshes wait for the drag to end.
    private(set) var isMovingCursor = false
    private var hostChangedDuringCursorMove = false
    /// Partial commits replace the old mark and publish its remainder in one
    /// host transaction, before processing host change notifications.
    var onEditsAndPreeditChange: (([KeyboardEdit], KeyboardPreedit?) -> Void)?
    var onSwitchKeyboard: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onOpenNumberSymbolSettings: (() -> Void)?
    var onOpenAppSettings: (() -> Void)?
    var onPreeditChange: ((KeyboardPreedit?) -> Void)?
    var onHeightChange: (() -> Void)?
    var onReplaceText: ((KeyboardTextReplacement) -> Bool)?
    var deletionAvailabilityProvider: (() -> Bool)?
    /// Whether the host text field currently contains any text (before, after, or selected).
    var documentHasTextProvider: (() -> Bool)?
    /// The host's selected text, offered for reconversion.
    var selectedTextProvider: (() -> String?)?
    var heightFactor: CGFloat = 1 {
        didSet {
            guard oldValue != heightFactor else { return }
            stopInteractions(); setNeedsLayout(); invalidateIntrinsicContentSize(); onHeightChange?()
        }
    }
    /// See `KeyboardMetrics.hostTopPadding`.
    var hostTopPadding: CGFloat = 0 {
        didSet {
            guard oldValue != hostTopPadding else { return }
            setNeedsLayout(); invalidateIntrinsicContentSize(); onHeightChange?()
        }
    }
    var canUndoLineDeletion = false { didSet { if oldValue != canUndoLineDeletion { refresh() } } }
    private var adoptedTrial = false

    /// The keyboard alone sets `allowedField`, so a preview in the app learns nothing.
    func configurePersonalization(_ target: any KeyboardInputSession) {
        guard let input = target as? ChineseInputSession, correctionVisibility.allowedField != nil,
              let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup)
        else { return }
        let store = preferences.store
        let directory = group.appendingPathComponent(PersonalizationMetrics.folder, isDirectory: true)
        preferences.migratePersonalization()
        if !adoptedTrial {
            adoptedTrial = true
            ChinesePersonalRankingCache.shared.adoptTrial(in: directory, resetID: preferences.snapshot.learningResetID)
        }
        input.configurePersonalization(spelling: preferences.personalizesSpelling,
            corrections: preferences.personalizesCorrections, semantic: preferences.personalizesSemantic,
            resetID: preferences.snapshot.learningResetID,
            semanticClearID: store.string(forKey: ChineseInputSession.semanticClearKey), defaults: store,
            directory: directory, field: { [weak self] in self?.correctionVisibility.allowedField?() })
    }

    func reloadPreferences() {
        configurePersonalization(session)
        let next = preferences.snapshot
        let previous = appliedPreferences
        if previous == nil || next.learningResetID != previous?.learningResetID {
            ChinesePersonalRankingCache.shared.applyResetIfNeeded(resetID: next.learningResetID)
        }
        guard next != previous else { return }
        appliedPreferences = next
        keyLayout = next.keyLayout
        heightFactor = CGFloat(next.heightFactor)
        if next.keyCornerRadius != previous?.keyCornerRadius {
            KeyboardKey.baseCornerRadius = CGFloat(next.keyCornerRadius)
            invalidateKeyGrid(); numberSymbolRail?.setNeedsLayout()
        }
        // The keys are rebuilt at most once below, whatever asked for it.
        var needsRebuild = false, switched = false
        if followsInputLanguage, let previous, next.inputLanguage != previous.inputLanguage {
            switchSession(to: Self.session(for: next.inputLanguage)) // Rebuilds with the new layout already.
            switched = true
        } else if next.chineseInputEnabled != previous?.chineseInputEnabled
                    || next.japaneseInputEnabled != previous?.japaneseInputEnabled
                    || next.koreanInputEnabled != previous?.koreanInputEnabled {
            needsRebuild = true // The language key gains, loses, or updates its swipe-up switch.
        }
        settingsPanel?.enabledLanguages = enabledPrimaryLanguages
        settingsPanel?.showsInputLanguage = enabledPrimaryLanguages.count > 1 && followsInputLanguage
        session.updateIntelligence(ranking: next.candidateRanking, suggestionsEnabled: next.phraseSuggestions)
        session.setFullWidthSpace(next.fullWidthSpace)
        session.setLiveConversion(next.liveConversion)
        session.setJapanesePunctuation(next.japanesePunctuation)
        session.setPinyinLookupEnabled(next.pinyinLookupInJapanese)
        session.setKatakanaEnglishEnabled(next.katakanaEnglish)
        session.setKoreanEnglishEnabled(next.koreanEnglish)
        session.setTraditionalChinese(next.traditionalChinese)
        session.setTaiwanTraditional(next.taiwanTraditional)
        session.setChineseLanguageModel(next.chineseLanguageModel)
        session.setFuzzyPinyin(next.fuzzyPinyin)
        // A Chinese custom keyboard types full pinyin, whatever the Chinese layout.
        let customChinese = next.customKeyboard?.engine == .chinese && wantedPadStyle == nil
        session.setChineseLayout(customChinese ? .fullPinyin : next.chineseLayout, shuangpin: next.shuangpinScheme)
        session.setRadicalLookup(next.chineseRadicalLookup)
        session.setSpecialConversionFormats(date: next.chineseDateFormat, time: next.chineseTimeFormat)
        applyNeuralRetry()
        if next.learningResetID != previous?.learningResetID {
            KoreanPersonalLearningStore.shared.applyResetIfNeeded(resetID: next.learningResetID)
            session.reset()
            session.prepareForInput()
            publishPreedit()
            refresh()
        }
        if next.clipboardSuggestions != previous?.clipboardSuggestions { updateClipboardMonitoring() }
        if next.nineKeyNumbers != previous?.nineKeyNumbers || next.kanaLayout != previous?.kanaLayout
            || next.japanesePunctuation != previous?.japanesePunctuation
            || next.keyLayout != previous?.keyLayout
            || next.customKeyboard != previous?.customKeyboard
            || next.customKeyboardSwitches != previous?.customKeyboardSwitches {
            needsRebuild = true
        }
        if needsRebuild && !switched { rebuildKeys() }
        if next.oneHanded != previous?.oneHanded { setNeedsLayout() }
        if next.numberSymbols != previous?.numberSymbols { numberSymbolRail?.present(next.numberSymbols) }
        if next.autoCapitalize != previous?.autoCapitalize { updateAutoCapitalization() }
        if next.textReplacements != previous?.textReplacements { applyTextReplacements() }
        else if next.englishCompletion != previous?.englishCompletion { refresh() }
        if next.previews != previous?.previews {
            for key in letterKeys { key.showsPreview = next.previews }
        }
        if next.theme != previous?.theme || next.customSkinID != previous?.customSkinID || next.skinRevision != previous?.skinRevision { applyTheme() }
        if next.toolbarItems != previous?.toolbarItems || next.brandGearBadge != previous?.brandGearBadge { refresh() }
        settingsPanel?.update(hasFullAccess: hasFullAccess)
    }
    /// Enabled primary languages in canonical left-to-right order (`あ`, `中`, `한`).
    var enabledPrimaryLanguages: [KeyboardInputLanguage] {
        var result: [KeyboardInputLanguage] = []
        if preferences.japaneseInputEnabled { result.append(.japanese) }
        if preferences.chineseInputEnabled && RimeEngine.bundledData != nil { result.append(.chinese) }
        if preferences.koreanInputEnabled { result.append(.korean) }
        return result.isEmpty ? [.japanese] : result
    }

    /// The primary language owned by the current session (even while temporarily in English).
    var activePrimaryLanguage: KeyboardInputLanguage {
        if session is ChineseInputSession { return .chinese }
        if session is KoreanInputSession { return .korean }
        return .japanese
    }

    /// Other enabled primary languages reachable by swiping up on the language key,
    /// preserving canonical left-to-right order (`あ`, `中`, `한`):
    /// - Japanese active -> `[.chinese, .korean]`
    /// - Chinese active  -> `[.japanese, .korean]`
    /// - Korean active   -> `[.japanese, .chinese]`
    var quickSwitchLanguages: [KeyboardInputLanguage] {
        guard followsInputLanguage else { return [] }
        let enabled = enabledPrimaryLanguages
        guard enabled.count > 1 else { return [] }
        let active = activePrimaryLanguage
        return enabled.filter { $0 != active }
    }

    /// The language a single swipe up on the language key switches to, or nil when
    /// only one primary language is enabled or this keyboard has a fixed session.
    var quickSwitchLanguage: KeyboardInputLanguage? {
        quickSwitchLanguages.first
    }

    /// Switches between enabled primary languages without opening the app.
    /// The choice is stored so the app and next keyboard open in the same language.
    func switchInputLanguage(to language: KeyboardInputLanguage) {
        guard followsInputLanguage, language != .english else { return }
        switch language {
        case .japanese: guard preferences.japaneseInputEnabled else { return }
        case .chinese: guard preferences.chineseInputEnabled && RimeEngine.bundledData != nil else { return }
        case .korean: guard preferences.koreanInputEnabled else { return }
        case .english: return
        }
        preferences.customKeyboardID = nil
        preferences.inputLanguage = language
        reloadPreferences()
    }

    /// Swipe up on the language key: the target shows as a corner hint.
    func consumeLanguageSwitchGuardDecision() -> LanguageSwitchGuard.Evaluation {
        consumeKeyGuardDecision(for: "vime.key.language", guard: languageSwitchGuard)
    }

    /// The emoji key gets the language key's guard against grazes while
    /// typing, with its own retry window.
    func consumeEmojiKeyGuardDecision() -> LanguageSwitchGuard.Evaluation {
        let emoji = pendingGuardedTouchContexts.keys.first { $0 != "vime.key.language" } ?? "vime.key.emoji"
        return consumeKeyGuardDecision(for: emoji, guard: emojiKeyGuard)
    }

    private func consumeKeyGuardDecision(for identifier: String, guard keyGuard: LanguageSwitchGuard) -> LanguageSwitchGuard.Evaluation {
        let pending = pendingGuardedTouchContexts.removeValue(forKey: identifier)
        let context = pending.map {
            LanguageSwitchGuard.TapContext(
                dx: $0.dx,
                dy: $0.dy,
                ikiSinceLastLetter: $0.ikiSinceLastLetter,
                hasOtherHeldKey: $0.hasOtherHeldKey,
                isComposing: session.isComposing,
                timestamp: $0.timestamp
            )
        }
        return keyGuard.evaluate(context: context)
    }

    static func switchAccessibilityLabel(for target: KeyboardInputLanguage) -> String {
        switch target {
        case .japanese: String(localized: "切换到日语")
        case .chinese: String(localized: "切换到中文")
        case .korean: String(localized: "切换到韩语")
        case .english: String(localized: "切换到英文")
        }
    }

    func configureQuickSwitch(_ key: KeyboardKey) {
        if let rotation = rotationTargets {
            configureRotationSwitch(key, targets: rotation)
            return
        }
        let targets = quickSwitchLanguages
        if targets.isEmpty {
            key.hint = nil; key.alternateTitle = nil; key.alternateAccessibilityName = nil
            key.alternateAction = nil; key.swipeOptions = nil
            return
        }
        if targets.count == 1, let target = targets.first {
            let glyph = target.glyph
            key.hint = glyph
            key.alternateTitle = glyph
            key.alternateAccessibilityName = Self.switchAccessibilityLabel(for: target)
            key.alternateAction = { [weak self] in self?.switchInputLanguage(to: target) }
            key.swipeOptions = nil
            return
        }
        // Three enabled primary languages: swipe up-left picks targets[0], swipe up-right picks targets[1].
        key.hint = "\(targets[0].glyph)·\(targets[1].glyph)"
        key.alternateTitle = nil
        key.alternateAccessibilityName = nil
        key.alternateAction = nil
        key.swipeOptions = targets.prefix(2).map { target in
            KeyboardKey.SwipeOption(
                title: target.glyph,
                accessibilityName: Self.switchAccessibilityLabel(for: target),
                action: { [weak self] in self?.switchInputLanguage(to: target) }
            )
        }
    }

    /// Creates the input session for the given primary language.
    /// Never loads Chinese Rime or Korean lexicon data unless that language is selected.
    static func session(for language: KeyboardInputLanguage) -> any KeyboardInputSession {
        switch language {
        case .chinese:
            return ChineseInputSession.bundled() ?? KeyboardSession(asynchronousCandidates: true)
        case .korean:
            return KoreanInputSession()
        case .japanese, .english:
            return KeyboardSession(asynchronousCandidates: true)
        }
    }

    /// Connects a session to this view and applies the current preferences.
    // Epochs start at zero in each backend. A retained callback must also
    // belong to this binding, even if a previous session is reused.
    private var bindingID = 0

    private func bind(_ session: any KeyboardInputSession) {
        bindingID &+= 1
        let binding = bindingID
        configurePersonalization(session)
        session.setCandidatePresentationPreparation { KeyboardCandidateTextMetrics.prepare($0, first: $1) }
        session.updateIntelligence(ranking: preferences.candidateRanking, suggestionsEnabled: preferences.phraseSuggestions)
        session.setFullWidthSpace(preferences.fullWidthSpace)
        session.setPinyinLookupEnabled(preferences.pinyinLookupInJapanese)
        session.setKatakanaEnglishEnabled(preferences.katakanaEnglish)
        session.setKoreanEnglishEnabled(preferences.koreanEnglish)
        session.setTraditionalChinese(preferences.traditionalChinese)
        session.setTaiwanTraditional(preferences.taiwanTraditional)
        session.setChineseLanguageModel(preferences.chineseLanguageModel)
        session.setFuzzyPinyin(preferences.fuzzyPinyin)
        session.setChineseLayout(preferences.chineseLayout, shuangpin: preferences.shuangpinScheme)
        session.setRadicalLookup(preferences.chineseRadicalLookup)
        session.setSpecialConversionFormats(date: preferences.chineseDateFormat, time: preferences.chineseTimeFormat)
        session.setLiveConversion(preferences.liveConversion)
        session.setJapanesePunctuation(preferences.japanesePunctuation)
        (session as? ChineseInputSession)?.emojiTonesProvider = { [weak self] in self?.preferences.emojiTones ?? [:] }
        applyNeuralRetry()
        session.onCommittedEdits = { [weak self] batch in
            guard let self, self.bindingID == binding, batch.hostEpoch == self.session.hostEpoch else { return }
            self.apply(batch.edits)
        }
        session.onCandidatesChange = { [weak self] in
            guard let self, self.bindingID == binding else { return }
            if self.session.publishesCandidatesSynchronously {
                // Usually a key's own call: its apply refreshes right after,
                // and this turn's refresh would be the same work again.
                guard !self.candidatesAwaitRefresh else { return }
                self.candidatesAwaitRefresh = true
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.bindingID == binding, self.candidatesAwaitRefresh else { return }
                    self.publishPreedit()
                    self.refresh(candidateUpdate: true)
                }
                return
            }
            self.publishPreedit()
            let publicationStartedAt = KeyboardPerformance.start()
            self.refresh(candidateUpdate: true)
            if let startedAt = self.session.candidateInitialRequestStartedAt,
               let token = self.stripButtons.first?.selectionToken {
                self.pendingCandidateTiming = (startedAt, token)
                // Interactive timing is delivered by the next layout pass.
                self.setNeedsLayout()
            }
            KeyboardPerformance.record(.candidatePublication, since: publicationStartedAt)
            KeyboardPerformance.record(.resultToCandidateUI, since: self.session.candidateResultReadyAt)
        }
    }

    /// Replaces the input language's session. What was being typed goes to
    /// the host first; the old session sends nothing afterwards.
    func switchSession(to next: any KeyboardInputSession) {
        apply(session.confirmAll())
        session.finishLearningFeedback()
        session.onCommittedEdits = nil
        session.onCandidatesChange = nil
        session.reset()
        session.releaseLanguageModels()
        invalidateEditingContext(keepingPairs: true)
        pendingCandidateTiming = nil
        candidatesAwaitRefresh = false
        correctionVisibility.cancel()
        next.leftContextProvider = session.leftContextProvider
        next.learningContextProvider = session.learningContextProvider
        session = next
        bind(next)
        shifted = false; capsLocked = false
        next.prepareForInput()
        rebuildKeys()
        publishPreedit()
        refresh()
    }

    func applyNeuralRetry() {
        guard preferences.candidateRanking == .languageModel || preferences.chineseLanguageModel,
              let id = preferences.neuralRetryID else { return }
        session.retryLanguageModel(requestID: id)
    }
    weak var inputModeListTarget: AnyObject? { didSet { configureGlobe() } }
    var inputModeListAction: Selector? { didSet { configureGlobe() } }
    var needsGlobe = false { didSet { if oldValue != needsGlobe { configureGlobe(); setNeedsLayout() } } }
    var showsFooter = true { didSet { if oldValue != showsFooter { setNeedsLayout(); invalidateIntrinsicContentSize(); onHeightChange?() } } }
    var compact = false { didSet { if oldValue != compact { setNeedsLayout(); invalidateIntrinsicContentSize(); onHeightChange?() } } }
    /// Running on an iPad; a docked, full-width keyboard uses the iPad layout.
    var pad = false { didSet { if oldValue != pad { setNeedsLayout(); invalidateIntrinsicContentSize(); onHeightChange?() } } }
    /// A 13" iPad, whose docked keyboard uses the full-size layout.
    var padLarge = false { didSet { if oldValue != padLarge { setNeedsLayout(); invalidateIntrinsicContentSize(); onHeightChange?() } } }
    func preferredHeight(for width: CGFloat) -> CGFloat {
        KeyboardMetrics(width: width > 0 ? width : 440, compact: compact, showsFooter: showsFooter, heightFactor: heightFactor,
            hostTopPadding: hostTopPadding, pad: pad, padLarge: padLarge).height
    }
    /// The iPad plan for the current width, or nil for the phone plan.
    var wantedPadStyle: KeyboardMetrics.PadStyle? {
        KeyboardMetrics(width: bounds.width > 0 ? bounds.width : 440, compact: compact, showsFooter: showsFooter,
            pad: pad, padLarge: padLarge).padStyle
    }
    /// How the current rows are laid out on an iPad, set when they are built.
    var padPlan: PadPlan?
    /// Where the iPad rows leave room for the globe, once laid out.
    var padGlobeFrame: CGRect?
    /// The right Shift of the iPad rows; `shiftKey` is the left one.
    var padShiftKey: KeyboardKey?
    /// iPad keys with a second symbol above the first: Shift or a pull down types it.
    var padShiftedKeys: [KeyboardKey] = []
    var returnKeyType: UIReturnKeyType = .default { didSet { if oldValue != returnKeyType { refresh() } } }
    var keyboardType: UIKeyboardType = .default {
        didSet {
            guard oldValue != keyboardType else { return }
            let before = FieldKeys(latin: Self.latinField(keyboardType: oldValue, contentType: textContentType), page: page,
                                   numeric: Self.numericKeyboardTypes.contains(oldValue))
            if [.numberPad, .decimalPad, .phonePad, .asciiCapableNumberPad, .numbersAndPunctuation].contains(keyboardType) { page = .numbers }
            else { page = .letters }
            guard !settingField else { return }
            fieldDidChange(from: before)
        }
    }
    var textContentType: UITextContentType? {
        didSet {
            guard oldValue != textContentType, !settingField else { return }
            fieldDidChange(from: FieldKeys(latin: Self.latinField(keyboardType: keyboardType, contentType: oldValue),
                                           page: page, numeric: Self.numericKeyboardTypes.contains(keyboardType)))
        }
    }
    private var settingField = false
    /// What of a field the keys are built for.
    private struct FieldKeys: Equatable {
        let latin: LatinField?
        let page: Page
        let numeric: Bool
    }
    private var fieldKeys: FieldKeys {
        FieldKeys(latin: latinField, page: page, numeric: Self.numericKeyboardTypes.contains(keyboardType))
    }
    /// A new field's keyboard and content type together: an address field
    /// sets both, and the keys are rebuilt once rather than for each.
    func setField(keyboardType: UIKeyboardType, textContentType: UITextContentType?) {
        guard keyboardType != self.keyboardType || textContentType != self.textContentType else { return }
        let before = fieldKeys
        settingField = true
        self.textContentType = textContentType
        self.keyboardType = keyboardType
        settingField = false
        fieldDidChange(from: before)
    }

    /// A field that takes Latin text only, by its keyboard or content type.
    enum LatinField { case email, url, other }
    var latinField: LatinField? { Self.latinField(keyboardType: keyboardType, contentType: textContentType) }
    static func latinField(keyboardType: UIKeyboardType, contentType: UITextContentType?) -> LatinField? {
        if keyboardType == .emailAddress || contentType == .emailAddress { return .email }
        if keyboardType == .URL || contentType == .URL { return .url }
        if keyboardType == .asciiCapable || contentType == .username { return .other }
        return nil
    }
    /// Set when a Latin-only field switched the keyboard to English, so the
    /// next ordinary field gets the language back. Choosing a language in
    /// the field keeps that choice instead.
    var restoresLanguageAfterLatinField = false
    /// A synchronous session changed its candidates; cleared by the next refresh.
    var candidatesAwaitRefresh = false

    private func fieldDidChange(from before: FieldKeys) {
        let isLatin = latinField != nil, wasLatin = before.latin != nil
        if isLatin && !wasLatin {
            restoresLanguageAfterLatinField = !session.inputTraits.isEnglish
            if restoresLanguageAfterLatinField { switchLanguageForField() }
        } else if !isLatin && wasLatin {
            if restoresLanguageAfterLatinField && session.inputTraits.isEnglish { switchLanguageForField() }
            restoresLanguageAfterLatinField = false
        }
        // Moving between ordinary fields (a message box, a search field)
        // keeps the keys; an address field, a number field or a page
        // change does not. A language switch above rebuilds here too.
        if fieldKeys != before || builtLanguage != session.inputTraits.language { rebuildKeys() } else { refresh() }
        updateAutoCapitalization()
    }

    private func switchLanguageForField() {
        applyLanguageToggle()
        shifted = false
        capsLocked = false
    }

    enum Page { case letters, numbers, symbols }
    private(set) var session: any KeyboardInputSession
    /// Built from the stored input language, so a change in the app swaps
    /// the session. Views given a session keep it.
    var followsInputLanguage = false { didSet { if oldValue != followsInputLanguage { rebuildKeys() } } }
    var displayedCandidates: [CandidatePresentation] = []
    var displayedSelection: Int?
    var pendingCandidateTiming: (startedAt: TimeInterval, token: CandidateSelectionToken)?
    var page: Page = .letters
    /// The language the keys were last built for, so a rebuild can tell it changed.
    var builtLanguage: KeyboardInputLanguage?
    var shifted = false
    var capsLocked = false
    var lastShiftTap: TimeInterval = 0
    var lastSpaceTap: TimeInterval = 0
    /// The word Space just fixed (dont → don't), until the next edit; a
    /// delete right after puts the typed word back.
    var contractionFix: (typed: String, fixed: String)?
    /// The word a delete just put back; the next Space leaves it as typed.
    var contractionKept: String?
    /// Brackets and quotes the keyboard closed itself, innermost last, each
    /// with the last few characters before the caret right after its opening
    /// mark (hosts give a window of text that drops its start as one types).
    var autoPairs: [(closing: String, tail: String)] = []
    /// Every iOS text replacement the host lexicon supplied, kana or Latin.
    var systemTextReplacements: [(shortcut: String, phrase: String)] = [] {
        didSet {
            var index: [String: [String]] = [:]
            for (shortcut, phrase) in systemTextReplacements {
                index[shortcut.folding(options: .caseInsensitive, locale: nil), default: []].append(phrase)
            }
            replacementPhrases = index
        }
    }
    private(set) var replacementPhrases: [String: [String]] = [:]
    var systemContactNames: [String] = []
    /// Refreshes ask several times per key, so the last word's completions are kept.
    var completionCache: (word: String, values: [String])?
    /// Whether an English spelling begins some word, for hit correction.
    var englishPrefixCache: [String: Bool] = [:]
    /// The glided word last typed, for its space, delete and alternatives.
    var glideCommit: GlideCommit?
    var applyingGlide = false
    /// The finger's recent positions while gliding, with when it was there.
    var glideTrailPoints: [(point: CGPoint, time: CFTimeInterval)] = []
    var glideTrail: GlideTrailLayer?
    var glideTrailLink: CADisplayLink?
    var hitCalibration: KeyHitCalibration = .shared
    var hitCalibrationTracker = HitCalibrationTracker()
    /// Whether the built letters page has the prolonged-sound key (ー) in its
    /// middle row; that row's keys sit half a key over, so it calibrates apart.
    var lettersRowHasProlongedKey = false
    var autocapitalizationType: UITextAutocapitalizationType = .sentences {
        didSet { if oldValue != autocapitalizationType { updateAutoCapitalization() } }
    }
    /// The field's own autocorrection setting; `.no` (a terminal, a code
    /// editor) keeps Space from rewriting what was typed.
    var autocorrectionType: UITextAutocorrectionType = .default
    enum Panel { case keyboard, candidates, settings, symbols, clipboardHistory, edit }
    var panel: Panel = .keyboard {
        didSet {
            if (oldValue == .candidates) != (panel == .candidates) {
                session.setExpandedCandidates(panel == .candidates)
            }
        }
    }
    var previewsEnabled: Bool { preferences.previews }
    /// How long a key preview stays after the finger lifts.
    var previewHold: TimeInterval { 0.07 }
    let haptics = KeyboardHaptics()
    let header = UIView()
    let candidateScroll = KeyboardCandidateScrollView()
    let candidateRow = UIView()
    let quickCandidates = KeyboardQuickCandidateStrip()
    let clipboardSuggestion = ClipboardSuggestionView()
    let clipboard: KeyboardClipboard
    var clipboardTimer: Timer?
    var clipboardActive = true
    /// The header arrow closes next-word suggestions or emoji search instead
    /// of the keyboard.
    var showsNextWordClose = false
    /// Typed readings search emoji; results replace the toolbar's candidates.
    var emojiSearchActive = false
    var clipboardHistoryPanel: ClipboardHistoryPanel?
    var editPanel: KeyboardEditPanel?
    var editPasteboard = KeyboardEditPasteboard.system
    /// Chinese script conversion for the selection rewrites, from the bundled
    /// OpenCC data whether or not Chinese input has started.
    var textTransformConverter: KeyboardTextTransform.Converter = { RimeEngine.convertOpenCC($0, config: $1) }
    var historyRequest = 0
    var stripButtons: [KeyboardCandidateButton] = []
    var spareCandidateButtons: [KeyboardCandidateButton] = []
    /// Leads the next-word row after a conversion and returns it to its reading.
    var reconvertChip: UIButton?
    /// Shown after a long press on a learned candidate.
    var forgetPrompt: KeyboardForgetPrompt?
    var displayedReconversion: String?
    /// The host text a reconversion replaced, until its composition ends.
    var reconversionOriginal: String?
    var displayedLanguage: KeyboardInputLanguage?
    var displayedAlternateLanguage: KeyboardInputLanguage?
    let brandButton = KeyboardToolbarButton(type: .custom)
    /// The logo on a floating backing like the trailing controls: only in
    /// builds installed by Scripts/install_device.sh (VIME_DEVICE_BUILD);
    /// shipped builds keep it straight on the toolbar.
    static var brandKeyHasBacking: Bool {
        #if VIME_DEVICE_BUILD
        true
        #else
        false
        #endif
    }
    let globeButton = UIButton(type: .custom)
    /// A custom button: a system one cross-fades its new title and fades
    /// back from the highlight, which made the toggle feel slow.
    let modeButton = KeyboardToolbarButton(type: .custom)
    let undoButton = KeyboardToolbarButton(type: .system)
    let expandButton = KeyboardToolbarButton(type: .system)
    /// The buttons the user may add to the toolbar (`vime.toolbarItems`).
    let editToolbarButton = KeyboardToolbarButton(type: .system)
    let clipboardToolbarButton = KeyboardToolbarButton(type: .system)
    let emojiToolbarButton = KeyboardToolbarButton(type: .system)
    let brandGear = KeyboardBrandGearBadge()
    /// The clipboard history was opened from the toolbar: its back button
    /// returns to the keys, not to the quick settings.
    var clipboardHistoryFromToolbar = false
    var toolbarItems: [KeyboardToolbarItem] { appliedPreferences?.toolbarItems ?? preferences.toolbarItems }
    var showsBrandGear: Bool { appliedPreferences?.brandGearBadge ?? preferences.brandGearBadge }
    /// Fills the strip beside one-handed keys and restores full width.
    let oneHandedButton = UIButton(type: .system)
    let divider = UIView()
    let panelTitle = UILabel()
    let shortenRange = KeyboardToolbarButton(type: .system)
    let lengthenRange = KeyboardToolbarButton(type: .system)
    let wholeRange = KeyboardToolbarButton(type: .system)
    static let panelPageSize = 40
    var panelLimit = KeyboardView.panelPageSize
    var panelHighlight: Int?
    let gestureHint = UILabel()
    let deletePrompt = KeyboardDeletePrompt()
    /// What the delete key's stepwise swipe took, the latest last, so a
    /// step back gives it back (KeyboardView+Keys).
    var deleteStepsTaken: [DeleteStepItem] = []
    /// The composition's keys still left while the stepwise swipe works on
    /// a composition, nil otherwise. Kept here, as Chinese applies a
    /// backspace after the call returns.
    var deleteStepsKeys: String?
    let previewOverlay = UIView()
    let keysContainer = KeyboardTouchSurface()
    let panelScroll = KeyboardCandidateScrollView()
    /// Chinese: the syllables the input can start with, left of the panel.
    let syllableColumn = UIScrollView()
    let syllableDivider = UIView()
    var syllableButtons: [UIButton] = []
    var panelCandidates: [KeyboardCandidateButton] = []
    var sparePanelButtons: [KeyboardCandidateButton] = []
    var settingsPanel: KeyboardSettingsPanel?
    var symbolPanel: KeyboardSymbolPanel?
    var rows: [[(KeyboardKey, CGFloat)]] = []
    var rebuildingKeys = false
    /// Every candidate refresh requests layout. The key grid (frames, fonts,
    /// skin metrics, touch regions) depends only on these inputs, so it is laid
    /// out again when one changes rather than on every keystroke.
    struct KeyGridLayout: Equatable {
        let size: CGSize
        let compact: Bool
        let pad: Bool
        let padLarge: Bool
        let showsFooter: Bool
        let heightFactor: CGFloat
        let page: Page
        let numberPad: Bool
        let kana: Bool
        let oneHanded: KeyboardOneHandedSide
        let generation: Int
    }
    var keyGridGeneration = 0
    var laidOutKeyGrid: KeyGridLayout?
    var laidOutCandidateStripHeight: CGFloat = -1
    /// iPad's docked keyboard draws candidates larger, like its keys.
    var candidateFontScale: CGFloat = 1
    var textChecker: UITextChecker?
    /// Set once UITextChecker has shown it has English data.
    var englishCheckerReady = false
    func sharedTextChecker() -> UITextChecker {
        if let textChecker { return textChecker }
        let checker = UITextChecker()
        textChecker = checker
        return checker
    }
    func invalidateKeyGrid() { keyGridGeneration &+= 1; setNeedsLayout() }
    var letterKeys: [KeyboardKey] = [] {
        didSet { displayedUppercase = nil }
    }
    var displayedUppercase: Bool?
    var displayedToolbar: ToolbarLayout?
    var displayedSyllables: SyllableState?
    /// The custom keyboard the current rows were built for, and its text keys.
    var customRowsActive: KeyboardCustomKeyboard?
    var customTextKeys: [(KeyboardKey, KeyboardCustomKeyboard.Key)] = []
    var shiftKey: KeyboardKey?
    var spaceKey: KeyboardKey?
    /// The comma key beside the space on the letter keys, outside address fields.
    var punctuationKey: KeyboardKey?
    var languageKey: KeyboardKey?
    var languageSwitchGuard: LanguageSwitchGuard = .shared
    var emojiKeyGuard = LanguageSwitchGuard()
    private var pendingGuardedTouchContexts: [String: KeyboardTouchSurface.LanguageKeyTouchContext] = [:]
    var returnKey: KeyboardKey?
    var numberSymbolRail: KeyboardNumberSymbolRail?
    /// The user's swipe symbols and bottom row (iPhone full keyboard).
    var keyLayout = KeyboardKeyLayout()
    /// Widths of a rearranged letters bottom row between 123 and return, in
    /// design points with nil for the space bar; nil keeps the standard row.
    var bottomRowWidths: [CGFloat?]?
    var numberBackKey: KeyboardKey?
    /// On a docked iPad, .?123 keeps the full rows; the nine-key number pad
    /// serves only fields that take numbers alone.
    var usesNumberPad: Bool {
        page == .numbers && preferences.nineKeyNumbers
            && (wantedPadStyle == nil || Self.numericKeyboardTypes.contains(keyboardType))
    }
    static let numericKeyboardTypes: [UIKeyboardType] = [.numberPad, .decimalPad, .phonePad, .asciiCapableNumberPad]
    /// Chinese input on the nine-key pad; English keeps QWERTY.
    var prefersChineseNineKey: Bool {
        preferences.chineseLayout == .nineKey && session.inputTraits.language == .chinese
    }
    var usesChineseNineKey: Bool { page == .letters && prefersChineseNineKey && !usesCustomKeyboard }
    /// The layout the current rows were built for.
    var chineseNineKeyActive = false
    /// The syllables of the nine-key input, or punctuation with none.
    var syllableRail: KeyboardNumberSymbolRail?
    /// The nine-key pad's 1 key: punctuation, or a syllable break while typing.
    var nineKeyBreakKey: KeyboardKey?
    /// The 双拼 scheme whose finals the letter keys should show.
    var wantedShuangpin: ShuangpinScheme? {
        page == .letters && preferences.chineseLayout == .shuangpin && session.inputTraits.language == .chinese
            && !usesCustomKeyboard ? preferences.shuangpinScheme : nil
    }
    /// The 双拼 scheme the current letter keys show, and their hints.
    var shuangpinActive: ShuangpinScheme?
    var shuangpinHints: [Character: String]?
    /// Rows laid out as the number pad: a rail beside three rows of keys.
    var padGridActive: Bool { usesNumberPad || chineseNineKeyActive }
    /// Japanese input on the flick pad; English keeps QWERTY.
    var prefersKanaLayout: Bool { preferences.kanaLayout && session.inputTraits.language == .japanese }
    var usesKanaLayout: Bool { page == .letters && prefersKanaLayout && !usesCustomKeyboard }
    /// The layout the current rows were built for.
    var kanaLayoutActive = false
    /// Korean 2-beolsik letter plane active on the letters page.
    var usesBopomofo: Bool {
        page == .letters && preferences.chineseLayout == .bopomofo && session.inputTraits.language == .chinese
            && !usesCustomKeyboard
    }
    var bopomofoActive = false
    /// The language whose layout the settings panel offers.
    var layoutLanguage: KeyboardInputLanguage? {
        switch session {
        case is ChineseInputSession: .chinese
        case is KoreanInputSession: .korean
        default: .japanese
        }
    }
    /// The shape code layout (仓颉, 速成, 五笔) whose roots the letter keys show.
    /// The 26-key pinyin layouts, whose held vowels offer the four tones.
    var typesPinyinTones: Bool {
        page == .letters && session.inputTraits.language == .chinese && !usesCustomKeyboard
            && [.fullPinyin, .shuangpin].contains(preferences.chineseLayout)
    }

    var usesShapeLayout: ChineseShapeLayout? {
        guard page == .letters, session.inputTraits.language == .chinese, !usesCustomKeyboard else { return nil }
        return preferences.chineseLayout.shapeSchema.map(ChineseShapeLayout.init(schema:))
    }
    var shapeLayoutActive: ChineseShapeLayout?
    var cangjieActive: Bool { shapeLayoutActive != nil }
    var usesKoreanLayout: Bool { page == .letters && session.inputTraits.language == .korean && !preferences.koreanTenKey && !usesCustomKeyboard }
    var koreanLayoutActive = false
    /// Korean on the 천지인 ten-key pad; English keeps QWERTY.
    var usesKoreanTenKey: Bool { page == .letters && session.inputTraits.language == .korean && preferences.koreanTenKey && !usesCustomKeyboard }
    var koreanTenKeyActive = false
    /// Rows laid out as the flick pad: utility columns beside three letter
    /// columns, with return spanning the last two rows.
    var flickGridActive: Bool { kanaLayoutActive || koreanTenKeyActive }
    /// The last toggle-input tap: key row in KeyboardKanaLayout.keys, what it entered, and when.
    var kanaToggle: (key: Int, output: Character, time: TimeInterval)?

    override convenience init(frame: CGRect) {
        let preferences = KeyboardPreferences()
        self.init(frame: frame, session: Self.session(for: preferences.inputLanguage), preferences: preferences,
                  followsInputLanguage: true)
    }

    /// `followsInputLanguage` is an argument, not set afterwards: a property
    /// set inside an initializer skips its didSet, and the keys built here
    /// would otherwise lack the language switch until the next rebuild.
    init(frame: CGRect, session: any KeyboardInputSession, preferences: KeyboardPreferences = KeyboardPreferences(),
         clipboard: KeyboardClipboard? = nil, followsInputLanguage: Bool = false) {
        self.session = session
        self.preferences = preferences
        self.followsInputLanguage = followsInputLanguage
        self.clipboard = clipboard ?? KeyboardClipboard()
        super.init(frame: frame)
        KeyboardCandidateTextMetrics.prepareFonts()
        heightFactor = CGFloat(preferences.heightFactor)
        KeyboardKey.baseCornerRadius = CGFloat(preferences.keyCornerRadius)
        KeyboardPalette.theme = preferences.theme
        bind(session)
        appliedPreferences = preferences.snapshot
        keyLayout = appliedPreferences?.keyLayout ?? KeyboardKeyLayout()
        backgroundColor = .clear
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        accessibilityIdentifier = "vime.keyboard"
        insertSubview(skinCanvas, at: 0)
        // The host's shell has rounded top corners; when it leaves no padding
        // above us, a square skin would cover them. Round only what paints a
        // background, so key popups are never clipped.
        for layer in [layer, skinCanvas.layer, header.layer] {
            layer.cornerRadius = Self.shellCornerRadius
            layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        }
        skinCanvas.layer.masksToBounds = true
        addSubview(header)
        addSubview(keysContainer)
        addSubview(panelScroll)
        panelScroll.isHidden = true
        addSubview(syllableColumn)
        addSubview(syllableDivider)
        syllableColumn.isHidden = true
        syllableDivider.isHidden = true
        header.addSubview(brandButton)
        brandButton.setImage(KeyboardGlyphs.logo(), for: .normal)
        brandArtwork.contentMode = .scaleAspectFit; brandArtwork.isUserInteractionEnabled = false
        brandButton.addSubview(brandArtwork)
        brandButton.tintColor = UIColor(cgColor: VimeLogo.blue)
        brandButton.accessibilityIdentifier = "vime.brand.settings"
        brandButton.accessibilityLabel = String(localized: "键盘设置")
        brandButton.addTarget(self, action: #selector(toggleSettings), for: .touchUpInside)
        header.addSubview(brandGear)
        addSubview(globeButton)
        globeButton.setImage(Self.footerGlobe, for: .normal)
        globeButton.accessibilityLabel = String(localized: "切换系统键盘")
        globeButton.addTarget(self, action: #selector(switchKeyboard), for: .touchUpInside)
        header.addSubview(modeButton)
        modeButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        modeButton.backgroundColor = KeyboardPalette.key
        modeButton.addTarget(self, action: #selector(toggleKana), for: .touchUpInside)
        modeButton.accessibilityLabel = String(localized: "切换平假名和片假名")
        header.addSubview(undoButton)
        undoButton.setImage(UIImage(systemName: "arrow.uturn.backward"), for: .normal)
        undoButton.accessibilityLabel = String(localized: "撤回刚才的删行")
        undoButton.accessibilityIdentifier = "vime.delete.undo"
        undoButton.addAction(UIAction { [weak self] _ in self?.apply([.undoLineDeletion]) }, for: .touchUpInside)
        header.addSubview(candidateScroll)
        candidateScroll.accessibilityIdentifier = "vime.candidates"
        configureScroll(candidateScroll, backed: false)
        configureScroll(panelScroll)
        panelScroll.accessibilityIdentifier = "vime.candidates.panel"
        configureScroll(syllableColumn)
        syllableColumn.accessibilityIdentifier = "vime.syllables"
        candidateScroll.showsHorizontalScrollIndicator = false
        candidateScroll.addSubview(candidateRow)
        header.addSubview(quickCandidates)
        quickCandidates.onSelect = { [weak self] in self?.selectQuickCandidate($0) }
        header.addSubview(clipboardSuggestion)
        clipboardSuggestion.onPaste = { [weak self] text in
            guard let self, self.canUseClipboardSuggestion(text) else { return }
            self.playFeedback()
            self.insertClipboardText(text)
            self.clipboard.consume()
        }
        clipboardSuggestion.onDismiss = { [weak self] text in
            guard let self, self.canUseClipboardSuggestion(text) else { return }
            self.playFeedback()
            self.clipboard.consume()
        }
        self.clipboard.onChange = { [weak self] in
            guard let self else { return }
            if !self.clipboardActive || self.window == nil || !self.preferences.clipboardSuggestions || !self.hasFullAccess {
                self.clipboard.clear()
            }
            if self.panel == .clipboardHistory { self.reloadClipboardHistory() }
            self.refresh()
        }
        header.addSubview(expandButton)
        expandButton.backgroundColor = KeyboardPalette.key
        expandButton.addTarget(self, action: #selector(headerArrow), for: .touchUpInside)
        expandButton.accessibilityLabel = String(localized: "展开候选词")
        for (button, symbol, label, identifier, action) in [
            (editToolbarButton, "character.cursor.ibeam", String(localized: "文本编辑"), "vime.toolbar.edit",
             UIAction { [weak self] _ in self?.openEditPanel() }),
            (clipboardToolbarButton, "doc.on.clipboard", String(localized: "剪贴板历史"), "vime.toolbar.clipboard",
             UIAction { [weak self] _ in self?.openClipboardHistory(fromToolbar: true) }),
            (emojiToolbarButton, "face.smiling", String(localized: "表情"), "vime.toolbar.emoji",
             UIAction { [weak self] _ in self?.toggleEmoji() })] {
            header.addSubview(button)
            button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)),
                            for: .normal)
            button.accessibilityLabel = label
            button.accessibilityIdentifier = identifier
            button.addAction(action, for: .touchUpInside)
            button.isHidden = true
        }
        addSubview(divider)
        addSubview(oneHandedButton)
        oneHandedButton.isHidden = true
        oneHandedButton.accessibilityIdentifier = "vime.oneHanded.restore"
        oneHandedButton.accessibilityLabel = String(localized: "恢复全宽键盘")
        oneHandedButton.addTarget(self, action: #selector(leaveOneHandedMode), for: .touchUpInside)
        panelTitle.font = .systemFont(ofSize: 16, weight: .medium)
        panelTitle.accessibilityIdentifier = "vime.candidates.title"
        panelTitle.isUserInteractionEnabled = false
        header.addSubview(panelTitle)
        for (button, title, label, identifier, action, symbol, trailing) in [
            (shortenRange, String(localized: "缩短"), String(localized: "缩短转换范围"), "vime.segment.shorten", #selector(shortenConversion), "arrow.left.to.line", false),
            (lengthenRange, String(localized: "延长"), String(localized: "加长转换范围"), "vime.segment.lengthen", #selector(lengthenConversion), "arrow.right.to.line", true),
            (wholeRange, String(localized: "整句"), String(localized: "恢复整句转换"), "vime.segment.whole", #selector(wholeConversion), nil, false)] {
            // A capsule on the key colour, so the target shows where it is.
            var configuration = UIButton.Configuration.plain()
            configuration.title = title
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = .systemFont(ofSize: 15, weight: .medium)
                return attributes
            }
            if let symbol {
                configuration.image = UIImage(systemName: symbol,
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
                configuration.imagePadding = 3
                configuration.imagePlacement = trailing ? .trailing : .leading
            }
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)
            configuration.background.cornerRadius = 0
            configuration.cornerStyle = .capsule
            button.configuration = configuration
            button.accessibilityIdentifier = identifier
            button.accessibilityLabel = label
            button.addTarget(self, action: action, for: .touchUpInside)
            header.addSubview(button)
        }
        panelTitle.lineBreakMode = .byTruncatingMiddle
        panelScroll.delegate = self
        gestureHint.font = .systemFont(ofSize: 18, weight: .medium)
        gestureHint.textAlignment = .center
        gestureHint.isUserInteractionEnabled = false
        gestureHint.isHidden = true
        gestureHint.accessibilityIdentifier = "vime.gesture.hint"
        addSubview(gestureHint)
        addSubview(deletePrompt)
        deletePrompt.isHidden = true
        previewOverlay.isUserInteractionEnabled = false
        previewOverlay.accessibilityIdentifier = "vime.key.preview.overlay"
        previewOverlay.layer.zPosition = 1
        addSubview(previewOverlay)
        keysContainer.onLanguageKeyPressContext = { [weak self] context in
            self?.pendingGuardedTouchContexts = [context.keyIdentifier: context]
        }
        keysContainer.onAnyNonLanguageKeyDown = { [weak self] ts in
            self?.languageSwitchGuard.noteOtherActivity(at: ts)
            self?.emojiKeyGuard.noteOtherActivity(at: ts)
        }
        keysContainer.onGestureChange = { [weak self] gesture in
            guard let self else { return }
            let moving = gesture == .horizontalCursor || gesture == .spaceCursor
            if self.isMovingCursor && !moving {
                self.isMovingCursor = false
                self.onCursorGestureEnd?()
                if self.hostChangedDuringCursorMove { self.hostChangedDuringCursorMove = false; self.hostContextDidChange() }
            }
            if gesture == .horizontalCursor || gesture == .spaceCursor {
                self.invalidateEditingContext()
                self.playFeedback(.tick)
                self.confirmComposition()
                self.session.finishLearningFeedback()
                // A zero move starts a new caret gesture and resets its column.
                self.onCursorGestureBegin?()
                self.onEdit?([.moveCursor(horizontal: 0, vertical: 0)])
                self.isMovingCursor = true
            }
            if gesture == .deleteSteps {
                self.deleteStepsTaken = []
                self.deleteStepsKeys = self.hasCompositionToDelete ? self.session.raw : nil
                self.session.invalidateLearningFeedback()
            } else if gesture == nil {
                self.clearDeleteSteps()
            }
            for row in self.rows { for (key, _) in row { key.alpha = gesture == .horizontalCursor || gesture == .spaceCursor ? 0 : 1 } }
            self.gestureHint.text = String(localized: "上下左右移动光标")
            self.gestureHint.isHidden = gesture != .horizontalCursor && gesture != .spaceCursor
            // The delete key's track: up or left, clearing or stepping.
            if gesture == .deleteLine || gesture == .deleteSteps {
                let swapped = self.preferences.deleteSwipeSwapped
                let steps = gesture == .deleteSteps
                self.deletePrompt.purpose = steps ? .steps : .clear
                self.deletePrompt.direction = steps != swapped ? .left : .up
                self.deletePrompt.reach = 0
                self.deletePrompt.stepsCaption = self.deleteStepsHint
                self.deletePrompt.isHidden = false
                self.layoutIfNeeded(); self.bringSubviewToFront(self.deletePrompt)
            } else {
                self.deletePrompt.isHidden = true
            }
            self.bringSubviewToFront(self.gestureHint)
        }
        keysContainer.letterPrior = { [weak self] held in self?.hitCorrectionPrior(held: held) }
        keysContainer.keepsTouched = { [weak self] in self?.keepsPinyinKey($0, over: $1, at: $2, held: $3) ?? false }
        keysContainer.letterModel = { [weak self] letter in
            self?.hitCalibrationModel(for: letter)
                ?? .init(dx: 0, dy: 0, varX: KeyHitCalibration.defaultVarX, varY: KeyHitCalibration.defaultVarY, weight: 0, count: 0)
        }
        keysContainer.onLetterTapComplete = { [weak self] outcome in
            self?.recordCalibratedLetterTap(outcome)
            self?.notePinyinTouch(outcome)
        }
        keysContainer.allowsSwipeCursor = { [weak self] in !(self?.session.isComposing ?? false) }
        keysContainer.allowsGlide = { [weak self] in self?.glideTypingActive ?? false }
        keysContainer.onGlide = { [weak self] in self?.handleGlide($0) }
        keysContainer.onCursorMove = { [weak self] x, y in
            guard let self else { return }
            self.session.finishLearningFeedback()
            self.onEdit?([.moveCursor(horizontal: x, vertical: y)])
            self.playFeedback(.cursorTick)
        }
        keysContainer.deleteSwipeSwapped = { [weak self] in self?.preferences.deleteSwipeSwapped ?? false }
        keysContainer.onDeleteStep = { [weak self] in self?.stepDelete($0) }
        keysContainer.onDeleteStepsReach = { [weak self] in self?.deletePrompt.reach = $0 }
        keysContainer.onDeletePressChange = { [weak self] held in
            guard let self, !held else { return }
            self.deletePrompt.isHidden = true
        }
        keysContainer.onDeleteArmedChange = { [weak self] in self?.deletePrompt.armed = $0 }
        keysContainer.onDeleteLine = { [weak self] in
            guard let self else { return }
            self.recordCalibrationBackspace(bulk: true)
            // With a composition, the swipe takes only the composition and
            // leaves the host's text alone: the host's context can lag behind
            // the mark, so the line around it cannot be told apart reliably.
            let composing = self.hasCompositionToDelete
            if !composing { self.onLineDeletionWillBegin?() }
            self.session.invalidateLearningFeedback()
            self.session.reset()
            // The line's suggestions go with it.
            self.session.dismissSuggestions()
            self.apply(composing ? [] : [.deleteToLineStart])
        }
        divider.isHidden = true
        for button in [brandButton, modeButton, undoButton, expandButton, editToolbarButton, clipboardToolbarButton, emojiToolbarButton] {
            button.addTarget(self, action: #selector(toolbarFeedback), for: .touchDown)
        }
        configureGlobe()
        rebuildKeys()
        applyTheme()
        refresh()
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) {
            (view: KeyboardView, _: UITraitCollection) in
            view.languageKey?.setImage(view.languageGlyph(view.session.inputTraits), for: .normal)
            view.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateClipboardMonitoring()
    }

    deinit { clipboardTimer?.invalidate() }
    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: preferredHeight(for: bounds.width)) }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, alpha >= 0.01, bounds.contains(point) else {
            KeyboardTouchDiagnostics.record("KeyboardView.hitTest", point: point, view: self, detail: "outside/hidden/disabled")
            return nil
        }
        // A layout switch can be followed by another touch before the next
        // display frame. Resolve against the new keys, never removed objects.
        layoutIfNeeded()
        // The forget bubble takes every touch until it is answered or dismissed.
        if let forgetPrompt, !forgetPrompt.isHidden {
            return forgetPrompt.hitTest(convert(point, to: forgetPrompt), with: event)
        }
        if !header.isHidden, header.frame.contains(point) {
            // Visual circles stay small. Resolve their larger targets here so
            // neighboring controls never compete, and a miss cannot type a key.
            // Each target is at least 44 pt, reaches halfway across the 8 pt gap
            // to its neighbour, and spans the header's full height, so no tap
            // between two controls or above and below them is lost.
            let controls = [globeButton, brandButton, undoButton, modeButton, expandButton, editToolbarButton, clipboardToolbarButton,
                            emojiToolbarButton, shortenRange, lengthenRange, wholeRange]
            // Only controls that sit in the header compete: the footer's globe
            // shares its x range with the brand button but lies below the keys.
            // Frames are compared in this view's space, since the globe and the
            // header controls have different superviews.
            let target = controls.filter { !$0.isHidden && $0.isEnabled && $0.alpha >= 0.01 }
                .map { ($0, $0.convert($0.bounds, to: self)) }
                .filter { _, frame in
                    guard header.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return false }
                    let wide = frame.insetBy(dx: -max(4, (44 - frame.width) / 2), dy: 0)
                    return point.x >= wide.minX && point.x <= wide.maxX
                        && point.y >= min(header.frame.minY, frame.midY - 22) && point.y <= max(header.frame.maxY, frame.midY + 22)
                }.min { lhs, rhs in
                    abs(lhs.1.midX - point.x) < abs(rhs.1.midX - point.x)
                }?.0
            if let target { return target }
        }
        let hit = super.hitTest(point, with: event)
        // Real toolbar/candidate/globe controls keep their own interactions.
        // Empty space in the key plane routes to a key. The toolbar is reserved
        // for controls and must never insert a letter when a tap misses them.
        if !keysContainer.isHidden, (hit === self || hit === header),
           keysContainer.containsKey(at: keysContainer.convert(point, from: self)) {
            KeyboardTouchDiagnostics.record("KeyboardView.hitTest", point: point, view: self, result: keysContainer)
            return keysContainer
        }
        KeyboardTouchDiagnostics.record("KeyboardView.hitTest", point: point, view: self, result: hit)
        return hit
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Cancelling a delete during a page change can synchronously request
        // layout. Do not lay out the old rows using the new page's geometry.
        guard !rebuildingKeys else { return }
        skinCanvas.frame = bounds
        let width = bounds.width
        guard width > 0 else { return }
        let metrics = KeyboardMetrics(width: width, compact: compact, showsFooter: showsFooter,
            heightFactor: heightFactor, availableHeight: bounds.height, hostTopPadding: hostTopPadding, pad: pad, padLarge: padLarge)
        // Rotation, docking or undocking can change the iPad plan.
        if !rebuildingKeys, padRowsStyle(for: metrics.padStyle) != padPlan?.style { rebuildKeys() }
        let fontScale: CGFloat = metrics.padStyle == nil ? 1 : 1.2
        if fontScale != candidateFontScale {
            candidateFontScale = fontScale
            for button in stripButtons + spareCandidateButtons + panelCandidates + sparePanelButtons {
                button.fontScale = fontScale
            }
            quickCandidates.fontScale = fontScale
            laidOutCandidateStripHeight = -1
        }
        // A phone without the system globe bar gets ours in the toolbar, like the
        // docked iPad, rather than a footer band that holds nothing else.
        let globeInToolbar = (metrics.showsToolbarGlobe && padPlan == nil) || (needsGlobe && !showsFooter && metrics.padStyle == nil)
        let scale = metrics.scale
        let xScale = width / 440
        let aligned = metrics.alignsToolbarToKeys
        let toolbarLeft = aligned ? metrics.contentLeft : metrics.toolbarEdgeInset
        let headerHeight = metrics.headerHeight
        header.frame = CGRect(x: 0, y: 0, width: width, height: headerHeight)
        let diameter = metrics.toolbarButtonDiameter
        // The host's padding already sits above a toolbar that gave its inset back.
        let centerY = metrics.hostPaddingFromHeader > 0 ? metrics.toolbarTop + diameter / 2 : max(22, metrics.toolbarTop + diameter / 2)
        brandButton.frame = CGRect(x: globeInToolbar ? metrics.leadingToolbarFrame(index: 1).minX : toolbarLeft,
            y: centerY - diameter / 2, width: diameter, height: diameter)
        brandArtwork.frame = brandButton.bounds.insetBy(dx: 2, dy: 2)
        brandButton.layer.cornerRadius = diameter / 2
        brandButton.imageView?.isHidden = brandArtwork.image != nil
        brandGear.frame = KeyboardBrandGearBadge.frame(for: brandButton.frame)
        // Dismiss stands rightmost; the user's buttons follow leftwards in
        // their order, and undo comes after the visible ones.
        expandButton.frame = metrics.trailingToolbarFrame(index: 0)
        // Without dismiss, the user's buttons take the rightmost place.
        var slot = expandButton.isHidden ? 0 : 1
        for item in KeyboardToolbarItem.trailingOrder(toolbarItems) {
            guard let button = toolbarButton(for: item), !button.isHidden else { continue }
            button.frame = metrics.trailingToolbarFrame(index: slot)
            slot += 1
        }
        undoButton.frame = metrics.trailingToolbarFrame(index: slot)
        for button in [undoButton, modeButton, expandButton, editToolbarButton, clipboardToolbarButton, emojiToolbarButton] {
            button.layer.cornerRadius = diameter / 2
        }
        // A toolbar globe keeps its place beside every toolbar state.
        let stripLeft = globeInToolbar ? metrics.leadingToolbarFrame(index: 0).midX + 22 + 2
            : aligned ? metrics.contentLeft : 4 * xScale
        // With the host's padding given back, the strip stays centred on the toolbar.
        let stripTop = metrics.hostPaddingFromHeader > 0 ? max(0, centerY - (headerHeight - 6) / 2) : 3
        candidateScroll.frame = CGRect(x: stripLeft, y: stripTop, width: expandButton.frame.midX - 22 - stripLeft,
            height: headerHeight - 6)
        if !candidateScroll.isHidden || !quickCandidates.isHidden {
            var left = candidateScroll.frame.minX
            if !brandButton.isHidden { left = brandButton.frame.midX + 22 + 2 }
            let right = candidateScroll.frame.maxX
            candidateScroll.frame = CGRect(x: left, y: candidateScroll.frame.minY,
                width: max(0, right - left), height: candidateScroll.frame.height)
        }
        let previewLeft = (brandButton.isHidden ? brandButton.frame.minX : brandButton.frame.maxX) + 8
        let previewRight = aligned ? metrics.contentRight : width - 12 * xScale
        clipboardSuggestion.frame = CGRect(x: previewLeft, y: brandButton.frame.minY,
            width: max(0, previewRight - previewLeft), height: diameter)
        quickCandidates.frame = candidateScroll.frame
        // The bubble points at a candidate frame from before a resize.
        if let forgetPrompt, forgetPrompt.frame != bounds { dismissForgetPrompt() }
        if laidOutCandidateStripHeight != candidateScroll.bounds.height {
            layoutCandidateStrip()
        }
        // Range controls are capsules as tall as the toolbar circles, 8 pt
        // apart; hitTest widens each target to meet its neighbours.
        if !shortenRange.isHidden {
            var rangeRight = expandButton.frame.minX
            for control in [wholeRange, lengthenRange, shortenRange] {
                let width = max(44, ceil(control.intrinsicContentSize.width))
                control.frame = CGRect(x: rangeRight - 8 - width, y: centerY - diameter / 2, width: width, height: diameter)
                rangeRight = control.frame.minX
            }
        }
        let titleLeft = globeInToolbar ? metrics.leadingToolbarFrame(index: 0).maxX + 12 : toolbarLeft
        let titleRight = shortenRange.isHidden ? expandButton.frame.midX - 22 : shortenRange.frame.minX
        panelTitle.frame = CGRect(x: titleLeft, y: centerY - diameter / 2,
            width: max(0, titleRight - 8 - titleLeft), height: diameter)
        divider.frame = CGRect(x: expandButton.frame.midX - 22, y: centerY - 12, width: 0.5, height: 24)
        if panel == .settings || panel == .edit {
            panelTitle.frame = CGRect(x: brandButton.frame.maxX + 12, y: brandButton.frame.minY,
                width: max(0, expandButton.frame.minX - brandButton.frame.maxX - 24), height: diameter)
        }
        keysContainer.frame = bounds
        let body = CGRect(x: 0, y: headerHeight, width: width, height: metrics.contentHeight - headerHeight)
        gestureHint.frame = body
        panelScroll.frame = body
        symbolPanel?.compact = compact
        symbolPanel?.regular = metrics.regular
        symbolPanel?.frame = bounds
        previewOverlay.frame = bounds
        settingsPanel?.frame = body
        editPanel?.frame = body
        // Lists keep a readable width on an iPad rather than spanning the screen.
        let listInset = metrics.regular ? max(metrics.contentLeft, (width - Self.padListWidth) / 2) : nil
        clipboardHistoryPanel?.headerHeight = headerHeight
        clipboardHistoryPanel?.contentMargins = UIEdgeInsets(top: 0, left: listInset ?? (compact ? metrics.contentLeft : 12),
            bottom: 0, right: listInset ?? (compact ? width - metrics.contentRight : 12))
        clipboardHistoryPanel?.frame = CGRect(x: 0, y: 0, width: width, height: metrics.contentHeight)
        editPanel?.contentMargins = UIEdgeInsets(top: 4, left: listInset ?? (compact ? metrics.contentLeft : 8),
            bottom: 8, right: listInset ?? (compact ? width - metrics.contentRight : 8))
        settingsPanel?.setContentMargins(left: listInset ?? (compact ? metrics.contentLeft : 12),
            right: listInset ?? (compact ? width - metrics.contentRight : 12))
        let keyGrid = KeyGridLayout(size: bounds.size, compact: compact, pad: pad, padLarge: padLarge, showsFooter: showsFooter,
            heightFactor: heightFactor, page: page, numberPad: padGridActive, kana: flickGridActive,
            oneHanded: activeOneHandedSide, generation: keyGridGeneration)
        if keyGrid != laidOutKeyGrid {
            laidOutKeyGrid = keyGrid
            layoutKeyGrid(metrics: metrics)
        }
        layoutOneHandedButton(keysTop: headerHeight, keysBottom: metrics.contentHeight)
        globeButton.isHidden = !(showsFooter || globeInToolbar) || panel == .symbols || (globeInToolbar && header.isHidden)
        if let slot = padGlobeFrame {
            // The iPad rows leave the globe a key's place at the bottom left.
            globeButton.isHidden = !needsGlobe || panel != .keyboard
            globeButton.frame = slot
            globeButton.layer.cornerRadius = KeyboardKey.baseCornerRadius * metrics.scale
            globeButton.backgroundColor = KeyboardPalette.utility
            if globeButton.image(for: .normal) !== Self.padGlobe { globeButton.setImage(Self.padGlobe, for: .normal) }
            globeButton.tintColor = KeyboardPalette.text
            bringSubviewToFront(globeButton)
        } else if globeInToolbar {
            globeButton.frame = metrics.leadingToolbarFrame(index: 0)
            globeButton.layer.cornerRadius = diameter / 2
        } else {
            globeButton.frame = CGRect(x: 22 * xScale, y: metrics.contentHeight + (compact ? 0 : 17 * scale), width: 40 * scale, height: compact ? 34 : 40 * scale)
            globeButton.layer.cornerRadius = 0
        }
        if padGlobeFrame == nil {
            globeButton.backgroundColor = globeInToolbar ? KeyboardPalette.key : .clear
            let globe = globeInToolbar ? Self.toolbarGlobe : Self.footerGlobe
            if globeButton.image(for: .normal) !== globe { globeButton.setImage(globe, for: .normal) }
            globeButton.tintColor = globeInToolbar ? KeyboardPalette.secondaryText : KeyboardPalette.text
        }
        bringSubviewToFront(header)
        if globeInToolbar { bringSubviewToFront(globeButton) }
        if !deletePrompt.isHidden { bringSubviewToFront(deletePrompt) }
        // Candidate refreshes and layout changes must never raise a sibling
        // above held key previews. This overlay also stays transparent to input.
        bringSubviewToFront(previewOverlay)
        if panel == .candidates {
            var panelLeft: CGFloat = aligned ? metrics.contentLeft : 8
            var panelWidth: CGFloat = aligned ? metrics.contentWidth : width - 20
            if !syllableColumn.isHidden {
                // The syllable column takes the panel's first slot; candidates
                // keep their grid in the rest.
                syllableColumn.frame = CGRect(x: panelLeft, y: body.minY, width: Self.syllableColumnWidth, height: body.height)
                syllableDivider.frame = CGRect(x: syllableColumn.frame.maxX + 3.75, y: body.minY + 6, width: 0.5, height: body.height - 12)
                layoutSyllableColumn()
                panelLeft += Self.syllableColumnWidth + 8
                panelWidth -= Self.syllableColumnWidth + 8
            }
            let columns = metrics.regular ? max(5, Int(panelWidth / 150)) : width > 600 ? 5 : 3
            let cellWidth = aligned ? (panelWidth + 8) / CGFloat(columns) : panelWidth / CGFloat(columns)
            // Long sentences take wider slots, up to a whole row and two lines;
            // short words keep the column grid (KeyboardCandidatePanelLayout).
            let lineHeight = ceil(UIFont.systemFont(ofSize: KeyboardCandidateButton.titleFontSize * candidateFontScale).lineHeight)
            let panelLayout = KeyboardCandidatePanelLayout(widths: panelCandidates.map(\.presentationWidth),
                left: panelLeft, cellWidth: cellWidth, gap: aligned ? 8 : 5, columns: columns, extraLineHeight: lineHeight)
            for (button, item) in zip(panelCandidates, panelLayout.items) {
                button.titleLines = item.lines
                if button.frame != item.frame { button.frame = item.frame }
            }
            panelScroll.contentSize = CGSize(width: width, height: panelLayout.contentHeight)
        }
        if let timing = pendingCandidateTiming {
            pendingCandidateTiming = nil
            if window != nil, panel == .keyboard || panel == .candidates,
               session.candidatesAreCurrent, stripButtons.first?.selectionToken == timing.token {
                KeyboardPerformance.record(.inputToCandidateInteractive, since: timing.startedAt)
                KeyTimingRecorder.shared.candidatesInteractive(typedAt: timing.startedAt, keyboard: self)
            } else {
                KeyTimingRecorder.shared.skipped(typedAt: timing.startedAt, reason: window == nil ? "window"
                    : !(panel == .keyboard || panel == .candidates) ? "panel"
                    : !session.candidatesAreCurrent ? "notCurrent" : "token")
            }
        }
    }

    static let footerGlobe = UIImage(systemName: "globe", withConfiguration: UIImage.SymbolConfiguration(pointSize: 27, weight: .regular))
    static let toolbarGlobe = UIImage(systemName: "globe", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular))
    static let padGlobe = UIImage(systemName: "globe", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular))
    /// Settings and clipboard history stay this wide on an iPad.
    static let padListWidth: CGFloat = 640

    func apply(_ edits: [KeyboardEdit]) {
        var edits = edits
        if !edits.isEmpty { contractionFix = nil }
        if !applyingGlide {
            if glideCommit != nil { edits = glidePunctuationEdits(edits) }
            if !edits.isEmpty { glideCommit = nil }
        }
        // The paste suggestion is offered for the moment the keyboard opens.
        // Typing, a commit or a delete passes it by, and it does not return
        // when the composition is deleted again. Moving the cursor keeps it.
        if clipboard.text != nil,
           session.isComposing || edits.contains(where: { if case .moveCursor = $0 { false } else { true } }) {
            clipboard.consume()
        }
        if !edits.isEmpty, let onEditsAndPreeditChange {
            onEditsAndPreeditChange(edits, session.markedText)
        } else {
            if !edits.isEmpty { onEdit?(edits) }
            publishPreedit()
        }
        if !session.isComposing && panel == .candidates { panel = .keyboard }
        else if !edits.isEmpty && panel == .candidates {
            // A committed prefix starts a new suffix candidate list. Keeping
            // the old page can hide its leading candidates above the viewport.
            panelLimit = Self.panelPageSize
            panelScroll.setContentOffset(.zero, animated: false)
        }
        if !edits.isEmpty {
            session.didApplyEdits(edits)
            recordCalibrationEdits(edits)
        }
        KeyboardPerformance.record(.typeToMarked, since: session.takeInputTiming())
        refresh()
        if !edits.isEmpty { updateAutoCapitalization() }
    }

    func publishPreedit() {
        onPreeditChange?(session.markedText)
    }

    var leftContextProvider: (() -> String?)? {
        get { session.leftContextProvider }
        set { session.leftContextProvider = newValue }
    }

    var learningContextProvider: (() -> KeyboardLearningContext?)? {
        get { session.learningContextProvider }
        set { session.learningContextProvider = newValue }
    }

    func hostContextDidChange() {
        if isMovingCursor { hostChangedDuringCursorMove = true; return }
        session.didApplyEdits([]); refresh(); updateAutoCapitalization()
    }
    func finishLearningFeedback() { session.finishLearningFeedback() }
    // A matching suffix alone cannot identify the word at the previous caret.
    /// A language switch keeps the brackets the keyboard closed: they are
    /// in the text either way, and `currentAutoPair` checks them against it.
    func invalidateEditingContext(keepingPairs: Bool = false) {
        kanaToggle = nil
        lastShiftTap = 0
        if !keepingPairs { autoPairs = [] }
        glideCommit = nil
        contractionFix = nil
        contractionKept = nil
        lastSpaceTap = 0
    }

    func prepareForInput() {
        invalidateEditingContext()
        session.prepareForInput()
        if (appliedPreferences?.hapticIntensity ?? preferences.hapticIntensity) > 0 {
            haptics.preset = appliedPreferences?.hapticPreset ?? preferences.hapticPreset
            haptics.prepare()
        }
        if (appliedPreferences?.sound ?? preferences.sound) && hasFullAccess {
            KeySoundPlayer.shared.prepare(appliedPreferences?.keySound ?? preferences.keySound)
        }
        // The first English word would otherwise read the emoji names on the main thread.
        if appliedPreferences?.englishCompletion ?? preferences.englishCompletion {
            DispatchQueue.global(qos: .utility).async { KeyboardEmojiSearch.warm() }
        }
    }

    func resetComposition() {
        invalidateEditingContext()
        emojiSearchActive = false
        session.reset()
        if panel == .candidates { panel = .keyboard }
        onPreeditChange?(nil)
        refresh()
    }

    func confirmComposition() { apply(session.confirmAll()) }

    private func clearDeleteSteps() {
        deleteStepsTaken = []
        deleteStepsKeys = nil
        deletePrompt.stepsCaption = deleteStepsHint
    }

    func stopInteractions() {
        keysContainer.cancelAllPresses()
        clearDeleteSteps()
        for row in rows { for (key, _) in row { key.stopTracking() } }
        // Panels' held keys repeat on timers of their own.
        editPanel?.endRepeat()
        symbolPanel?.endDeleting()
    }

    func releaseInactiveResources() {
        setClipboardActive(false)
        hitCalibrationTracker.pendingTaps.removeAll()
        hitCalibrationTracker.deletedStack.removeAll()
        hitCalibration.flushAsync()
        session.releaseInactiveResources()
        spareCandidateButtons.removeAll(keepingCapacity: false)
        sparePanelButtons.removeAll(keepingCapacity: false)
        textChecker = nil
        englishPrefixCache.removeAll(keepingCapacity: false)
        completionCache = nil
        GlideLexicon.shared.release()
        GlideLexicon.pinyin.release()
        symbolPanel?.isHidden = true // Cancel this panel's preparation; retain the bounded shared bitmaps.
        symbolPanel?.removeFromSuperview(); symbolPanel = nil
        haptics.release()
        if panel == .symbols { panel = .keyboard }
    }

    func handleMemoryPressure() {
        clipboard.clear()
        clipboardHistoryPanel?.present([])
        if panel == .clipboardHistory { panel = .keyboard }
        KeyboardEmojiImages.clear()
        spareCandidateButtons.removeAll(keepingCapacity: false)
        sparePanelButtons.removeAll(keepingCapacity: false)
        textChecker = nil
        englishPrefixCache.removeAll(keepingCapacity: false)
        completionCache = nil
        GlideLexicon.shared.release()
        GlideLexicon.pinyin.release()
        if panel != .symbols { symbolPanel?.isHidden = true; symbolPanel?.removeFromSuperview(); symbolPanel = nil }
        haptics.release()
        KeySoundPlayer.shared.release()
        session.handleMemoryPressure()
        refresh()
    }
}
