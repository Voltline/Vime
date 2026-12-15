import Foundation

public nonisolated enum KeyboardInputLanguage: String, Sendable {
    case japanese, chinese, korean, english
    public var glyph: String {
        switch self { case .japanese: "あ"; case .chinese: "中"; case .korean: "한"; case .english: "A" }
    }
    public var accessibilityName: String {
        switch self {
        case .japanese: String(localized: "日语")
        case .chinese: String(localized: "中文")
        case .korean: String(localized: "韩语")
        case .english: String(localized: "英文")
        }
    }
}

/// Presentation policy supplied by the active backend, not inferred from kana.
public nonisolated struct KeyboardInputTraits: Equatable, Sendable {
    public let language: KeyboardInputLanguage
    public let modeLabel: String
    public var alternateLanguage: KeyboardInputLanguage = .english
    public var supportsPrimaryVariant = false
    /// Chinese input currently shows traditional characters.
    public var traditionalChinese = false
    public var primaryVariantAccessibilityLabel = Titles.switchInput
    public var prolongedInput: String? = nil
    public var compositionInputSymbols: Set<String> = []
    public var convertsNumbers = false
    public var comma = ","
    public var period = "."
    /// nil keeps the space bar as it is while composing (Chinese, as the
    /// system pinyin keyboard does); the return key still says 确认.
    public var compositionSpaceTitle: String? = Titles.confirm
    public var compositionReturnTitle = Titles.confirm
    public var isEnglish: Bool { language == .english }
    /// Sessions build traits many times a key, and each lookup costs a few
    /// microseconds; the app language cannot change while a process runs.
    enum Titles {
        static let switchInput = String(localized: "切换输入方式")
        static let confirm = String(localized: "确认")
        static let space = String(localized: "空格")
        static let newline = String(localized: "换行")
        static let switchScript = String(localized: "切换简体和繁体")
        static let switchKana = String(localized: "切换平假名和片假名")
        static let convert = String(localized: "変換")
        static let nextCandidate = String(localized: "次候補")
        static let commit = String(localized: "確定")
    }
    public var languageSwitchAccessibilityLabel: String {
        String(localized: "\((isEnglish ? alternateLanguage : language).accessibilityName)英文切换")
    }
}

public nonisolated enum KeyboardEdit: Equatable, Sendable {
    case insert(String), deleteBackward, returnKey
    case insertPair(opening: String, closing: String)
    case moveCursor(horizontal: Int, vertical: Int)
    case deleteToLineStart, undoLineDeletion
}

/// Commands/commits remain ordered; only replaceable candidate snapshots use
/// latest-wins. A backend returns edits OR emits a batch, never both for one commit.
public nonisolated struct KeyboardCommitBatch: Sendable {
    public let hostEpoch: Int
    public let edits: [KeyboardEdit]
}

/// Tokens identify one published list. The backend resolves its own native
/// candidate; UI order is never treated as an engine pointer/selection identity.
public nonisolated struct CandidateSelectionToken: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case composition, suggestion }
    let sessionID: UUID
    let generation: Int
    let index: Int
    public let kind: Kind
}

@MainActor
public protocol KeyboardInputSession: AnyObject {
    var conversionRangeDescription: String? { get }
    func adjustConversionRange(by delta: Int)
    func resetConversionRange()
    func setExpandedCandidates(_ enabled: Bool)
    var inputTraits: KeyboardInputTraits { get }
    var suppressesEnglishCompletions: Bool { get }
    var hostEpoch: Int { get }
    var isComposing: Bool { get }
    var composition: String { get }
    /// The keys typed for the composition, before kana conversion.
    var raw: String { get }
    var markedText: KeyboardPreedit? { get }
    var candidatePresentations: [CandidatePresentation] { get }
    var candidateCount: Int { get }
    func candidatePage(offset: Int, limit: Int) -> [CandidatePresentation]
    var stripPresentations: [CandidatePresentation] { get }
    var showsStrip: Bool { get }
    var candidatesAreCurrent: Bool { get }
    var selectedIndex: Int? { get }
    var candidateResultReadyAt: TimeInterval? { get }
    var candidateInitialRequestStartedAt: TimeInterval? { get }
    var neuralModeSuspendedForMemoryPressure: Bool { get }
    var onCandidatesChange: (() -> Void)? { get set }
    /// Whether `onCandidatesChange` comes inside the call that changed the
    /// candidates (a key's `type`), before the keyboard applies its edits and
    /// refreshes anyway. The keyboard then waits a turn instead of refreshing twice.
    var publishesCandidatesSynchronously: Bool { get }
    var onCommittedEdits: ((KeyboardCommitBatch) -> Void)? { get set }
    var leftContextProvider: (() -> String?)? { get set }
    var learningContextProvider: (() -> KeyboardLearningContext?)? { get set }

    func type(_ text: String) -> [KeyboardEdit]
    /// Whether `text` (e.g. a digit or decimal point from the number page or swipe-up)
    /// should feed into the active composition instead of inserting literally.
    func acceptsCompositionSymbol(_ text: String) -> Bool
    func backspace() -> [KeyboardEdit]
    /// Notifies the session that the keyboard deleted `count` characters directly
    /// without routing through `backspace()` (for example, word-delete on hold).
    func noteDeletedBackward(count: Int)
    func space() -> [KeyboardEdit]
    /// Shift picks the other space width in Japanese mode.
    func space(alternateWidth: Bool) -> [KeyboardEdit]
    func enter() -> [KeyboardEdit]
    func confirm() -> [KeyboardEdit]
    func confirmAll() -> [KeyboardEdit]
    /// Hides next-word suggestions without committing anything.
    func dismissSuggestions()
    func insertLiteral(_ text: String) -> [KeyboardEdit]
    /// Kana layouts edit the last composed character in place (repeated taps,
    /// dakuten and small kana). nil: nothing to edit; type a new character.
    func replaceLastKana(_ transform: (Character) -> Character?) -> [KeyboardEdit]?
    func chooseCandidate(_ token: CandidateSelectionToken) -> [KeyboardEdit]
    /// The user put the caret at `offset` (UTF-16) in `markedText`: later
    /// keys and BackSpace act there, the composition staying open. Nil when
    /// the session keeps its caret at the end (the host then does as before);
    /// otherwise edits to apply, usually none, and `markedText` shows the caret.
    func moveCaret(toPreeditOffset offset: Int) -> [KeyboardEdit]?
    /// Chinese: the syllables the open input can start with, for the
    /// expanded panel's column; empty when none spells a syllable.
    var leadingSyllables: [String] { get }
    /// The one Rime reads the input as starting with.
    var currentLeadingSyllable: String? { get }
    /// Those of `leadingSyllables` that respell the input (similar sounds, neighbouring keys).
    var correctedLeadingSyllables: Set<String> { get }
    func chooseLeadingSyllable(_ syllable: String) -> [KeyboardEdit]
    func activateEnglish() -> [KeyboardEdit]
    func toggleEnglish() -> [KeyboardEdit]
    func togglePrimaryVariant() -> [KeyboardEdit]
    func updateIntelligence(ranking: CandidateRankingMode, suggestionsEnabled: Bool)
    /// Backspace right after a conversion returns it to its reading.
    func setUndoesCommitOnBackspace(_ enabled: Bool)
    /// Japanese mode inserts a full-width space outside a composition.
    func setFullWidthSpace(_ enabled: Bool)
    /// The preedit shows the best conversion while typing (ライブ変換).
    func setLiveConversion(_ enabled: Bool)
    func setJapanesePunctuation(_ style: JapanesePunctuationStyle)
    /// Japanese mode also offers kanji words typed by their Mandarin reading.
    func setPinyinLookupEnabled(_ enabled: Bool)
    /// Japanese mode shows English next to katakana loanwords and offers
    /// the katakana for typed English.
    func setKatakanaEnglishEnabled(_ enabled: Bool)
    /// Chinese mode shows traditional characters.
    func setTraditionalChinese(_ enabled: Bool)
    /// Chinese traditional layouts (注音/仓颉/速成/粤拼) keep their own traditional script choice.
    func setTraditionalLayouts(_ enabled: Bool)
    /// Chinese mode swaps ASCII vs full-width punctuation marks.
    func setChinesePunctuation(_ enabled: Bool)
    /// Japanese mode uses full-width symbols by default.
    func setJapaneseFullWidthSymbols(_ enabled: Bool)
    /// Japanese number page holds digits as marked text for conversion.
    func setJapaneseNumberForms(_ enabled: Bool)
    /// Applies China-mainland learning exclusion policy.
    func setRegionCN(_ enabled: Bool)
    /// Chinese traditional characters in Taiwan forms and words.
    func setTaiwanTraditional(_ enabled: Bool)
    /// Chinese mode lets the Chinese model reorder candidates.
    func setChineseLanguageModel(_ enabled: Bool)
    /// Chinese mode also reads these similar sounds (zi for zhi).
    func setFuzzyPinyin(_ groups: FuzzyPinyin)
    /// Chinese mode reads digits 2–9 as pinyin on the nine-key pad, or
    /// two keys a syllable in the 双拼 scheme.
    func setChineseLayout(_ layout: ChineseKeyboardLayout, shuangpin: ShuangpinScheme)
    /// Chinese: show the corrected pinyin on a typo correction.
    func setCorrectionSpellingHints(_ enabled: Bool)
    /// Chinese full pinyin: input starting with u looks characters up by their components.
    func setRadicalLookup(_ enabled: Bool)
    /// Korean 2-beolsik: the keys of a word also offer the English word they spell.
    func setKoreanEnglishEnabled(_ enabled: Bool)
    /// Chinese mode writes its date and time conversions in these formats.
    func setSpecialConversionFormats(date: ChineseSpecialConversions.DateFormat, time: ChineseSpecialConversions.TimeFormat)
    /// The conversion just committed, which the toolbar offers to reconvert.
    var reconvertibleCommit: (text: String, reading: String)? { get }
    /// Deletes that conversion and restores its reading.
    func reconvertCommit() -> [KeyboardEdit]
    /// Types `reading` (KeyboardReconversion) over the host's selection.
    func reconvert(_ reading: [String], chineseLayout: ChineseKeyboardLayout, shuangpin: ShuangpinScheme) -> [KeyboardEdit]
    /// The reconversion's composition is gone; anything it set aside returns.
    func endReconversion()
    /// The text of a candidate whose learning a long press can remove.
    func forgettableCandidate(_ token: CandidateSelectionToken) -> String?
    func forgetCandidate(_ token: CandidateSelectionToken)
    /// The characters of a candidate word that can be typed alone (以词定字),
    /// or nil when it offers none.
    func candidateCharacters(_ token: CandidateSelectionToken) -> [String]?
    /// Types one character of a candidate word in place of the whole input.
    func chooseCharacter(_ token: CandidateSelectionToken, at offset: Int) -> [KeyboardEdit]
    func retryLanguageModel(requestID: String)
    func prepareForInput()
    func setCandidatePresentationPreparation(_ prepare: @escaping @Sendable (CandidatePresentation, Bool) -> Void)
    func reset(preservingContext: Bool)
    func handleMemoryPressure()
    func releaseInactiveResources()
    /// The keyboard leaves this session's language: its models go, so only
    /// the language being typed keeps any loaded.
    func releaseLanguageModels()
    func didApplyEdits(_ edits: [KeyboardEdit])
    func finishLearningFeedback()
    func invalidateLearningFeedback()
    func takeInputTiming() -> TimeInterval?
}

public extension KeyboardInputSession {
    var publishesCandidatesSynchronously: Bool { false }
    func moveCaret(toPreeditOffset offset: Int) -> [KeyboardEdit]? { nil }
    func retryLanguageModel(requestID: String) {}
    func noteDeletedBackward(count: Int) {}
    func setUndoesCommitOnBackspace(_ enabled: Bool) {}
    func space(alternateWidth: Bool) -> [KeyboardEdit] { space() }
    func setFullWidthSpace(_ enabled: Bool) {}
    func setLiveConversion(_ enabled: Bool) {}
    func setJapanesePunctuation(_ style: JapanesePunctuationStyle) {}
    func setPinyinLookupEnabled(_ enabled: Bool) {}
    func setKatakanaEnglishEnabled(_ enabled: Bool) {}
    func setTraditionalChinese(_ enabled: Bool) {}
    func setTraditionalLayouts(_ enabled: Bool) {}
    func setChinesePunctuation(_ enabled: Bool) {}
    func setJapaneseFullWidthSymbols(_ enabled: Bool) {}
    func setJapaneseNumberForms(_ enabled: Bool) {}
    func setRegionCN(_ enabled: Bool) {}
    func setTaiwanTraditional(_ enabled: Bool) {}
    func setChineseLanguageModel(_ enabled: Bool) {}
    func setFuzzyPinyin(_ groups: FuzzyPinyin) {}
    func setChineseLayout(_ layout: ChineseKeyboardLayout, shuangpin: ShuangpinScheme) {}
    func setCorrectionSpellingHints(_ enabled: Bool) {}
    func setRadicalLookup(_ enabled: Bool) {}
    func setKoreanEnglishEnabled(_ enabled: Bool) {}
    func setSpecialConversionFormats(date: ChineseSpecialConversions.DateFormat, time: ChineseSpecialConversions.TimeFormat) {}
    func acceptsCompositionSymbol(_ text: String) -> Bool { false }
    var reconvertibleCommit: (text: String, reading: String)? { nil }
    func reconvertCommit() -> [KeyboardEdit] { [] }
    func reconvert(_ reading: [String], chineseLayout: ChineseKeyboardLayout, shuangpin: ShuangpinScheme) -> [KeyboardEdit] {
        type(reading.joined())
    }
    func endReconversion() {}
    func forgettableCandidate(_ token: CandidateSelectionToken) -> String? { nil }
    func forgetCandidate(_ token: CandidateSelectionToken) {}
    func candidateCharacters(_ token: CandidateSelectionToken) -> [String]? { nil }
    func chooseCharacter(_ token: CandidateSelectionToken, at offset: Int) -> [KeyboardEdit] { [] }
    var leadingSyllables: [String] { [] }
    var currentLeadingSyllable: String? { nil }
    var correctedLeadingSyllables: Set<String> { [] }
    func chooseLeadingSyllable(_ syllable: String) -> [KeyboardEdit] { [] }
    var raw: String { "" }
    var suppressesEnglishCompletions: Bool { false }
    func prepareForInput() {}
    func setCandidatePresentationPreparation(_ prepare: @escaping @Sendable (CandidatePresentation, Bool) -> Void) {}
    var candidateInitialRequestStartedAt: TimeInterval? { nil }
    func finishLearningFeedback() {}
    var neuralModeSuspendedForMemoryPressure: Bool { false }
    func handleMemoryPressure() {}
    func releaseInactiveResources() {}
    func releaseLanguageModels() {}
    func reset() { reset(preservingContext: false) }
    var conversionRangeDescription: String? { nil }
    func adjustConversionRange(by delta: Int) {}
    func resetConversionRange() {}
    func setExpandedCandidates(_ enabled: Bool) {}
    func replaceLastKana(_ transform: (Character) -> Character?) -> [KeyboardEdit]? { nil }
    var candidateCount: Int { candidatePresentations.count }
    func candidatePage(offset: Int, limit: Int) -> [CandidatePresentation] {
        Array(candidatePresentations.dropFirst(max(0, offset)).prefix(max(0, limit)))
    }
}
