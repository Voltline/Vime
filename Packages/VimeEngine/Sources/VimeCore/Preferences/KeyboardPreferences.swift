import Foundation

public struct KeyboardPreferences {
    public nonisolated static let appGroup = "group.com.Voltline.Vime"
    public static let heightRange = 0.85...1.60
    public static let keyCornerRadiusRange = 0.0...16.0
    public static let defaultKeyCornerRadius = 6.2
    private let defaults: UserDefaults
    private let heightDefaults: UserDefaults
    private static let sharedStoreLock = NSLock()
    private nonisolated(unsafe) static var cachedSharedStore: UserDefaults?
    private nonisolated(unsafe) static var cachedSharedStoreChecked = false
    private nonisolated(unsafe) static var migratedDefaultSharedStore = false

    public init(defaults: UserDefaults = .standard, heightDefaults: UserDefaults? = nil, sharedDefaults: UserDefaults? = nil) {
        let usesDefaultShared = sharedDefaults == nil && defaults === UserDefaults.standard
        let shared = sharedDefaults ?? (usesDefaultShared ? Self.sharedStore() : nil)
        self.defaults = shared ?? defaults
        self.heightDefaults = heightDefaults ?? shared ?? defaults
        if usesDefaultShared {
            Self.sharedStoreLock.lock()
            let shouldMigrate = !Self.migratedDefaultSharedStore
            if shouldMigrate { Self.migratedDefaultSharedStore = true }
            Self.sharedStoreLock.unlock()
            if shouldMigrate {
                Self.migrate(from: defaults, to: self.defaults, shared: shared)
            }
        } else {
            Self.migrate(from: defaults, to: self.defaults, shared: shared)
        }
    }

    private static func migrate(from defaults: UserDefaults, to target: UserDefaults, shared: UserDefaults?) {
        // Preserve each existing shared choice; migrate legacy per-process values
        // only when the corresponding App Group key has never been set.
        if let shared, shared !== defaults {
            for key in Self.sharedKeys where shared.object(forKey: key) == nil {
                if let value = defaults.object(forKey: key) { shared.set(value, forKey: key) }
            }
        }
        if target.object(forKey: "vime.hapticIntensity") == nil {
            let legacy = min(5, max(0, target.object(forKey: "vime.hapticLevel") as? Int ?? 3))
            target.set(Double(legacy) / 5, forKey: "vime.hapticIntensity")
        }
    }

    /// The App Group store when this process can reach it (cached per process).
    public nonisolated static func sharedStore() -> UserDefaults? {
        sharedStoreLock.lock()
        defer { sharedStoreLock.unlock() }
        if cachedSharedStoreChecked { return cachedSharedStore }
        cachedSharedStoreChecked = true
        if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) != nil {
            cachedSharedStore = UserDefaults(suiteName: appGroup)
        }
        return cachedSharedStore
    }
    private static let sharedKeys = ["vime.sound", "vime.hapticLevel", "vime.hapticIntensity", "vime.hapticPreset", "vime.keySound", "vime.nineKeyNumbers", "vime.kanaLayout", "vime.koreanTenKey",
        "vime.prolongedKey", "vime.japaneseNumberForms", "vime.previews", "vime.previewHold", "vime.theme", "vime.candidateRanking", "vime.phraseSuggestions", "vime.clipboardSuggestions", "vime.autoPairBrackets", "vime.autoCapitalize", "vime.doubleSpacePeriod", "vime.englishContractions", "vime.undoConversionOnBackspace", "vime.fullWidthSpace", "vime.liveConversion", "vime.textReplacements", "vime.englishCompletion", "vime.glideTyping", "vime.deleteSwipeSwapped", "vime.toolbarItems", "vime.brandGearBadge", "vime.oneHanded", "vime.customSkinID", "vime.skinRevision", "vime.numberSymbols", "vime.keyLayout", "vime.customKeyboards", "vime.customKeyboard", "vime.inputLanguage",
        "vime.chineseInputEnabled", "vime.japaneseInputEnabled", "vime.koreanInputEnabled", "vime.pinyinLookupInJapanese", "vime.katakanaEnglish", "vime.koreanEnglish", "vime.traditionalChinese", "vime.traditionalChineseTraditionalLayouts", "vime.taiwanTraditional", "vime.chineseLanguageModel", "vime.chineseModelVersion", "vime.japaneseModelVersion",
        "vime.fuzzyRetroflex", "vime.fuzzyNasal", "vime.fuzzyInitials", "vime.chinesePunctuation", "vime.japaneseFullWidthSymbols", "vime.japanesePunctuation", "vime.correctionSpellingHints", "vime.chineseRadicalLookup",
        "vime.chineseDateFormat", "vime.chineseTimeFormat", "vime.chineseLayout", "vime.shuangpinScheme", "vime.nativeEngine", "vime.diagnosticLog"]
    public var store: UserDefaults { defaults }
    /// Settings a backup carries: the user's choices, not the skin in use
    /// (skins travel on their own), model versions or per-device state. Nor
    /// clipboard reading: turning it on asks for consent on this device, and
    /// turning it off deletes the history and pinned entries.
    static let backupKeys: [String] = sharedKeys.filter {
        !["vime.customSkinID", "vime.skinRevision", "vime.chineseModelVersion", "vime.japaneseModelVersion", "vime.hapticLevel",
          "vime.clipboardSuggestions", "vime.nativeEngine", "vime.diagnosticLog"].contains($0)
    } + ["vime.emojiTones", "vime.heightFactor", "vime.keyCornerRadius"]
    public struct Snapshot: Equatable {
        public let heightFactor: Double
        public let keyCornerRadius: Double
        public let sound: Bool
        public let hapticIntensity: Double
        public let hapticPreset: HapticPreset
        public let keySound: KeySoundScheme
        public let nineKeyNumbers: Bool
        public let kanaLayout: Bool
        let koreanTenKey: Bool
        public let prolongedKey: Bool
        public let previews: Bool
        public let previewHold: Double
        public let theme: KeyboardTheme
        public let customSkinID: String
        public let skinRevision: Int
        public let candidateRanking: CandidateRankingMode
        public let phraseSuggestions: Bool
        public let clipboardSuggestions: Bool
        let autoPairBrackets: Bool
        public let autoCapitalize: Bool
        public let doubleSpacePeriod: Bool
        public let englishContractions: Bool
        public let undoConversionOnBackspace: Bool
        public let fullWidthSpace: Bool
        public let liveConversion: Bool
        public let textReplacements: Bool
        public let englishCompletion: Bool
        public let glideTyping: Bool
        public let oneHanded: KeyboardOneHandedSide
        public let numberSymbols: [String]
        public let keyLayout: KeyboardKeyLayout
        public let customKeyboard: KeyboardCustomKeyboard?
        public let customKeyboardSwitches: [KeyboardCustomKeyboard]
        let neuralRetryID: String?
        public let learningResetID: String?
        public let inputLanguage: KeyboardInputLanguage
        public let chineseInputEnabled: Bool
        public let japaneseInputEnabled: Bool
        public let koreanInputEnabled: Bool
        public let pinyinLookupInJapanese: Bool
        public let katakanaEnglish: Bool
        public let koreanEnglish: Bool
        public let traditionalChinese: Bool
        public let taiwanTraditional: Bool
        public let chineseLanguageModel: Bool
        let chineseModelVersion: ChineseLanguageModel.Version
        let japaneseModelVersion: JapaneseLanguageModelV6.Version
        public let fuzzyPinyin: FuzzyPinyin
        public let chinesePunctuation: Bool
        public let japaneseFullWidthSymbols: Bool
        public let japanesePunctuation: JapanesePunctuationStyle
        public let correctionSpellingHints: Bool
        public let chineseRadicalLookup: Bool
        public let chineseDateFormat: ChineseSpecialConversions.DateFormat
        public let chineseTimeFormat: ChineseSpecialConversions.TimeFormat
        public let chineseLayout: ChineseKeyboardLayout
        public let shuangpinScheme: ShuangpinScheme
        public var toolbarItems: [KeyboardToolbarItem] = KeyboardToolbarItem.defaults
        public var brandGearBadge = false
        public var nativeEngine = true
        public var japaneseNumberForms = false
    }
    public var snapshot: Snapshot {
        Snapshot(heightFactor: heightFactor, keyCornerRadius: keyCornerRadius, sound: sound, hapticIntensity: hapticIntensity, hapticPreset: hapticPreset, keySound: keySound,
            nineKeyNumbers: nineKeyNumbers, kanaLayout: kanaLayout, koreanTenKey: koreanTenKey, prolongedKey: prolongedKey, previews: previews,
            previewHold: previewHold,
            theme: theme, customSkinID: customSkinID, skinRevision: skinRevision, candidateRanking: candidateRanking, phraseSuggestions: phraseSuggestions,
            clipboardSuggestions: clipboardSuggestions, autoPairBrackets: autoPairBrackets,
            autoCapitalize: autoCapitalize, doubleSpacePeriod: doubleSpacePeriod, englishContractions: englishContractions,
            undoConversionOnBackspace: undoConversionOnBackspace, fullWidthSpace: fullWidthSpace, liveConversion: liveConversion, textReplacements: textReplacements,
            englishCompletion: englishCompletion, glideTyping: glideTyping, oneHanded: oneHanded, numberSymbols: numberSymbols, keyLayout: keyLayout,
            customKeyboard: activeCustomKeyboard, customKeyboardSwitches: availableCustomKeyboards,
            neuralRetryID: neuralRetryID,
            learningResetID: [learningResetRequests.requestID, learningResetRequests.chinese.requestID]
                .map { $0 ?? "" }.joined(separator: "|"),
            inputLanguage: inputLanguage, chineseInputEnabled: chineseInputEnabled, japaneseInputEnabled: japaneseInputEnabled,
            koreanInputEnabled: koreanInputEnabled,
            pinyinLookupInJapanese: pinyinLookupInJapanese, katakanaEnglish: katakanaEnglish, koreanEnglish: koreanEnglish, traditionalChinese: traditionalChinese,
            taiwanTraditional: taiwanTraditional, chineseLanguageModel: chineseLanguageModel, chineseModelVersion: chineseModelVersion, japaneseModelVersion: japaneseModelVersion, fuzzyPinyin: fuzzyPinyin,
            chinesePunctuation: chinesePunctuation, japaneseFullWidthSymbols: japaneseFullWidthSymbols, japanesePunctuation: japanesePunctuation,
            correctionSpellingHints: correctionSpellingHints, chineseRadicalLookup: chineseRadicalLookup,
            chineseDateFormat: chineseDateFormat, chineseTimeFormat: chineseTimeFormat, chineseLayout: chineseLayout,
            shuangpinScheme: shuangpinScheme, toolbarItems: toolbarItems, brandGearBadge: brandGearBadge,
            nativeEngine: nativeEngine, japaneseNumberForms: japaneseNumberForms)
    }
    public var heightFactor: Double {
        get {
            let value = heightDefaults.object(forKey: "vime.heightFactor") as? Double ?? 1
            return value.isFinite ? min(Self.heightRange.upperBound, max(Self.heightRange.lowerBound, value)) : 1
        }
        nonmutating set {
            heightDefaults.set(newValue.isFinite ? min(Self.heightRange.upperBound, max(Self.heightRange.lowerBound, newValue)) : 1,
                               forKey: "vime.heightFactor")
        }
    }
    /// The corner radius of keys under the built-in themes; custom skins keep their own.
    public var keyCornerRadius: Double {
        get {
            let value = defaults.object(forKey: "vime.keyCornerRadius") as? Double ?? Self.defaultKeyCornerRadius
            return value.isFinite ? min(Self.keyCornerRadiusRange.upperBound, max(Self.keyCornerRadiusRange.lowerBound, value))
                : Self.defaultKeyCornerRadius
        }
        nonmutating set {
            let value = newValue.isFinite ? newValue : Self.defaultKeyCornerRadius
            defaults.set(min(Self.keyCornerRadiusRange.upperBound, max(Self.keyCornerRadiusRange.lowerBound, value)),
                         forKey: "vime.keyCornerRadius")
        }
    }
    public var sound: Bool {
        get { defaults.object(forKey: "vime.sound") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "vime.sound") }
    }
    /// Which clicks play when `sound` is on.
    public var keySound: KeySoundScheme {
        get { defaults.string(forKey: "vime.keySound").flatMap(KeySoundScheme.init(rawValue:)) ?? .system }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "vime.keySound") }
    }
    /// Continuous requested strength; actual feedback depends on device hardware.
    public var hapticIntensity: Double {
        get { HapticIntensity.normalized(defaults.double(forKey: "vime.hapticIntensity")) }
        nonmutating set { defaults.set(HapticIntensity.normalized(newValue), forKey: "vime.hapticIntensity") }
    }
    /// The feel of a key press; the intensity slider scales it.
    public var hapticPreset: HapticPreset {
        get { defaults.string(forKey: "vime.hapticPreset").flatMap(HapticPreset.init(rawValue:)) ?? .standard }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "vime.hapticPreset") }
    }
    /// Compatibility for callers using the original six-level setting.
    var hapticLevel: Int {
        get { Int((hapticIntensity * 5).rounded()) }
        nonmutating set { hapticIntensity = Double(min(5, max(0, newValue))) / 5 }
    }
    public var nineKeyNumbers: Bool {
        get { defaults.object(forKey: "vime.nineKeyNumbers") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "vime.nineKeyNumbers") }
    }
    /// The keyboard's primary language, one of the input methods turned on.
    /// Chinese also needs the bundled Rime data. A stored language that is
    /// turned off reads as the first enabled language and comes back when turned on again.
    public var inputLanguage: KeyboardInputLanguage {
        get {
            let stored = KeyboardInputLanguage(rawValue: defaults.string(forKey: "vime.inputLanguage") ?? "") ?? .japanese
            switch stored {
            case .japanese where japaneseInputEnabled: return .japanese
            case .chinese where chineseInputEnabled: return .chinese
            case .korean where koreanInputEnabled: return .korean
            default:
                if japaneseInputEnabled { return .japanese }
                if chineseInputEnabled { return .chinese }
                if koreanInputEnabled { return .korean }
                return .japanese
            }
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "vime.inputLanguage") }
    }
    /// Offers Chinese pinyin input. Off, the keyboard never starts the Rime engine.
    public var chineseInputEnabled: Bool {
        get { defaults.object(forKey: "vime.chineseInputEnabled") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "vime.chineseInputEnabled") }
    }
    /// Offers Korean 2-beolsik input. Off by default; never loads Korean lexicon data while off.
    public var koreanInputEnabled: Bool {
        get { defaults.object(forKey: "vime.koreanInputEnabled") as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: "vime.koreanInputEnabled") }
    }
    /// Offers Japanese input, in the romaji or kana layout. It is off only
    /// while at least one other primary input method is on: one input method always stays.
    public var japaneseInputEnabled: Bool {
        get { (!chineseInputEnabled && !koreanInputEnabled) || (defaults.object(forKey: "vime.japaneseInputEnabled") as? Bool ?? true) }
        nonmutating set { defaults.set(newValue, forKey: "vime.japaneseInputEnabled") }
    }
    /// Japanese mode: a kanji word's Mandarin pinyin, alone or mixed with
    /// romaji, also finds it. Part of Chinese input, so false while that is off.
    /// Korean 2-beolsik: the keys of a word also offer the English word they
    /// spell (KoreanEnglishWords).
    public var koreanEnglish: Bool {
        get { defaults.object(forKey: "vime.koreanEnglish") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "vime.koreanEnglish") }
    }

    public var pinyinLookupInJapanese: Bool {
        get { chineseInputEnabled && (defaults.object(forKey: "vime.pinyinLookupInJapanese") as? Bool ?? true) }
        nonmutating set { defaults.set(newValue, forKey: "vime.pinyinLookupInJapanese") }
    }
    /// Japanese mode: katakana loanwords show their English source word, and
    /// typing the English word offers the katakana (KatakanaEnglish).
    public var katakanaEnglish: Bool {
        get { defaults.object(forKey: "vime.katakanaEnglish") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "vime.katakanaEnglish") }
    }
    /// Chinese input shows traditional characters, toggled by the 简/繁
    /// button where Japanese has the kana toggle. The simplified layouts
    /// (pinyin, 五笔) and the traditional ones (注音, 仓颉, 速成) keep a choice
    /// each: the first starts simplified, the other traditional, and
    /// switching layouts never changes either.
    public var traditionalChinese: Bool {
        get { traditionalChinese(for: chineseLayout) }
        nonmutating set { setTraditionalChinese(newValue, for: chineseLayout) }
    }
    func traditionalChinese(for layout: ChineseKeyboardLayout) -> Bool {
        defaults.object(forKey: Self.traditionalChineseKey(for: layout)) as? Bool ?? layout.traditionalByDefault
    }
    func setTraditionalChinese(_ value: Bool, for layout: ChineseKeyboardLayout) {
        defaults.set(value, forKey: Self.traditionalChineseKey(for: layout))
    }
    static func traditionalChineseKey(for layout: ChineseKeyboardLayout) -> String {
        layout.traditionalByDefault ? "vime.traditionalChineseTraditionalLayouts" : "vime.traditionalChinese"
    }
    /// Traditional Chinese in Taiwan forms and words (软件 as 軟體, OpenCC
    /// s2twp) rather than OpenCC's standard forms. Off by default. 注音 is in
    /// Taiwan forms either way; 仓颉, 速成 and 粤拼 keep their own.
    public var taiwanTraditional: Bool {
        get { defaults.bool(forKey: "vime.taiwanTraditional") }
        nonmutating set { defaults.set(newValue, forKey: "vime.taiwanTraditional") }
    }
    /// Typing goes through the native engine (NativeInputSession) instead
    /// of Rime, azooKey and the Korean session, where the keyboard carries
    /// its dictionary. On by default; turning it off is the user's choice
    /// alone, never a fallback the keyboard makes. Per device, left out of
    /// backups.
    public var nativeEngine: Bool {
        get { defaults.object(forKey: "vime.nativeEngine") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "vime.nativeEngine") }
    }
    /// Keeps the diagnostic log (KeyboardDiagnosticLog): timings, memory and
    /// errors, never what was typed, shared only by hand. On by default.
    public var diagnosticLog: Bool {
        get { defaults.object(forKey: "vime.diagnosticLog") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "vime.diagnosticLog") }
    }
    /// Chinese input lets the local Chinese model reorder Rime's candidates.
    /// Separate from candidateRanking, which is Japanese's.
    public var chineseLanguageModel: Bool {
        get { defaults.object(forKey: "vime.chineseLanguageModel") as? Bool ?? true }
        nonmutating set {
            if newValue && !chineseLanguageModel { requestNeuralRetry() }
            defaults.set(newValue, forKey: "vime.chineseLanguageModel")
        }
    }
    /// Which bundled Chinese model (and matching decoding mode) is active:
    /// v2 (task mode + self rescoring, default) or v1 (lm mode fallback).
    var chineseModelVersion: ChineseLanguageModel.Version {
        get { .v2 }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: ChineseLanguageModel.versionPreferenceKey)
        }
    }
    var japaneseModelVersion: JapaneseLanguageModelV6.Version {
        get { .v6 }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: JapaneseLanguageModelV6.versionPreferenceKey)
        }
    }
    /// Fuzzy pinyin groups for Chinese input, all off by default.
    public var fuzzyPinyin: FuzzyPinyin {
        get { FuzzyPinyin.allCases.reduce(into: FuzzyPinyin()) { if defaults.bool(forKey: $1.key) { $0.insert($1) } } }
        nonmutating set { for group in FuzzyPinyin.allCases { defaults.set(newValue.contains(group), forKey: group.key) } }
    }
    /// Japanese letters on a 12-key flick pad instead of romaji QWERTY.
    public var kanaLayout: Bool {
        get { defaults.object(forKey: "vime.kanaLayout") as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: "vime.kanaLayout") }
    }
    /// Korean letters on the 천지인 ten-key pad instead of 두벌식 QWERTY.
    public var koreanTenKey: Bool {
        get { defaults.object(forKey: "vime.koreanTenKey") as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: "vime.koreanTenKey") }
    }
    public var numberSymbols: [String] {
        get { KeyboardNumberSymbols.normalized(defaults.stringArray(forKey: "vime.numberSymbols") ?? KeyboardNumberSymbols.defaults) }
        nonmutating set { defaults.set(KeyboardNumberSymbols.normalized(newValue), forKey: "vime.numberSymbols") }
    }
    /// The user's own keyboards (KeyboardCustomKeyboard), in rotation order.
    public var customKeyboards: KeyboardCustomKeyboards {
        get { KeyboardCustomKeyboards.decode(defaults.data(forKey: "vime.customKeyboards")) }
        nonmutating set {
            let value = newValue.normalized
            if value.keyboards.isEmpty { defaults.removeObject(forKey: "vime.customKeyboards") }
            else { defaults.set(value.encoded(), forKey: "vime.customKeyboards") }
        }
    }
    /// The custom keyboard shown instead of the language's own letters, as stored.
    public var customKeyboardID: UUID? {
        get { defaults.string(forKey: "vime.customKeyboard").flatMap(UUID.init(uuidString:)) }
        nonmutating set {
            if let newValue { defaults.set(newValue.uuidString, forKey: "vime.customKeyboard") }
            else { defaults.removeObject(forKey: "vime.customKeyboard") }
        }
    }
    /// Custom keyboards in the rotation whose engine is turned on: a
    /// Japanese, Chinese or Korean keyboard needs that input method.
    public var availableCustomKeyboards: [KeyboardCustomKeyboard] {
        customKeyboards.enabledKeyboards.filter { keyboard in
            switch keyboard.engine {
            case .direct: true
            case .japanese: japaneseInputEnabled
            case .chinese: chineseInputEnabled
            case .korean: koreanInputEnabled
            }
        }
    }
    /// The custom keyboard in use, if it is still available.
    var activeCustomKeyboard: KeyboardCustomKeyboard? {
        guard let id = customKeyboardID else { return nil }
        return availableCustomKeyboards.first { $0.id == id }
    }
    public var keyLayout: KeyboardKeyLayout {
        get { KeyboardKeyLayout.decode(defaults.data(forKey: "vime.keyLayout")) }
        nonmutating set {
            if newValue.isDefault { defaults.removeObject(forKey: "vime.keyLayout") }
            else { defaults.set(newValue.encoded(), forKey: "vime.keyLayout") }
        }
    }
    static let emojiRecentLimit = 30
    /// Most recent first; shown as the first emoji category.
    public var emojiRecents: [String] { Array((defaults.stringArray(forKey: "vime.emojiRecents") ?? []).prefix(Self.emojiRecentLimit)) }
    /// The skin tone last chosen for each emoji, by its plain form.
    public var emojiTones: [String: String] {
        defaults.dictionary(forKey: "vime.emojiTones") as? [String: String] ?? [:]
    }
    public func chooseEmojiTone(_ variant: String, for key: String) {
        var tones = emojiTones
        if variant == key { tones[key] = nil } else { tones[key] = variant }
        defaults.set(tones, forKey: "vime.emojiTones")
    }
    public func recordEmoji(_ text: String) {
        let values = [text] + emojiRecents.filter { $0 != text }
        defaults.set(Array(values.prefix(Self.emojiRecentLimit)), forKey: "vime.emojiRecents")
    }
    public var prolongedKey: Bool {
        get { defaults.object(forKey: "vime.prolongedKey") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "vime.prolongedKey") }
    }
    /// Japanese number page: digits wait as marked text so they can become
    /// 一二三, 百二十三 or 壱百弐拾参. Off by default: digits go straight in.
    public var japaneseNumberForms: Bool {
        get { defaults.bool(forKey: "vime.japaneseNumberForms") }
        nonmutating set { defaults.set(newValue, forKey: "vime.japaneseNumberForms") }
    }
    public var previews: Bool {
        get { defaults.object(forKey: "vime.previews") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "vime.previews") }
    }
    /// Seconds a key preview stays after the finger lifts.
    public static let previewHoldRange: ClosedRange<Double> = 0...0.5
    public var previewHold: Double {
        get { Self.clampedPreviewHold(defaults.object(forKey: "vime.previewHold") as? Double ?? 0) }
        nonmutating set { defaults.set(Self.clampedPreviewHold(newValue), forKey: "vime.previewHold") }
    }
    static func clampedPreviewHold(_ value: Double) -> Double {
        value.isFinite ? min(previewHoldRange.upperBound, max(previewHoldRange.lowerBound, value)) : 0
    }
    public var theme: KeyboardTheme {
        get { KeyboardTheme(rawValue: defaults.string(forKey: "vime.theme") ?? "") ?? .system }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "vime.theme") }
    }
    public var customSkinID: String {
        get { defaults.string(forKey: "vime.customSkinID") ?? "" }
        nonmutating set { defaults.set(newValue, forKey: "vime.customSkinID") }
    }
    public var skinRevision: Int {
        get { defaults.integer(forKey: "vime.skinRevision") }
        nonmutating set { defaults.set(newValue, forKey: "vime.skinRevision") }
    }
    public var candidateRanking: CandidateRankingMode {
        get { Self.candidateRanking(in: defaults) }
        nonmutating set {
            if newValue == .languageModel && candidateRanking != .languageModel { requestNeuralRetry() }
            defaults.set(newValue.rawValue, forKey: "vime.candidateRanking")
        }
    }
    /// Also read by the extension audit off the main actor.
    nonisolated static func candidateRanking(in defaults: UserDefaults) -> CandidateRankingMode {
        CandidateRankingMode(rawValue: defaults.string(forKey: "vime.candidateRanking") ?? "") ?? .languageModel
    }
    public var neuralRetryID: String? { defaults.string(forKey: "vime.neuralRetryID") }
    public func requestNeuralRetry() { defaults.set(UUID().uuidString, forKey: "vime.neuralRetryID") }
    public var learningResetRequests: KeyboardLearningResetRequests { KeyboardLearningResetRequests(defaults: defaults) }
    public var phraseSuggestions: Bool {
        get { Self.phraseSuggestions(in: defaults) }
        nonmutating set { defaults.set(newValue, forKey: "vime.phraseSuggestions") }
    }
    nonisolated static func phraseSuggestions(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: "vime.phraseSuggestions") as? Bool ?? true
    }
    /// Only the containing app exposes the opt-in, alongside its explanation.
    public var clipboardSuggestions: Bool {
        get { defaults.object(forKey: "vime.clipboardSuggestions") as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: "vime.clipboardSuggestions") }
    }
    public var autoPairBrackets: Bool {
        get { defaults.object(forKey: "vime.autoPairBrackets") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "vime.autoPairBrackets") }
    }
    /// English mode only; capitalizes as the field asks.
    public var autoCapitalize: Bool {
        get { defaults.object(forKey: "vime.autoCapitalize") as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: "vime.autoCapitalize") }
    }
    /// English mode only; two quick spaces after a word insert ". ".
    public var doubleSpacePeriod: Bool {
        get { defaults.object(forKey: "vime.doubleSpacePeriod") as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: "vime.doubleSpacePeriod") }
    }
    /// English mode only; space fixes unambiguous words without their
    /// apostrophe (dont → don't) and a lone i.
    public var englishContractions: Bool {
        get { defaults.object(forKey: "vime.englishContractions") as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: "vime.englishContractions") }
    }
    public var undoConversionOnBackspace: Bool {
        get { defaults.object(forKey: "vime.undoConversionOnBackspace") as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: "vime.undoConversionOnBackspace") }
    }
    /// Swipe-up symbols on the Chinese letter keys use Chinese punctuation.
    public var chinesePunctuation: Bool {
        get { defaults.object(forKey: "vime.chinesePunctuation") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "vime.chinesePunctuation") }
    }
    /// Chinese typo corrections show the pinyin they were found by.
    public var correctionSpellingHints: Bool {
        get { defaults.object(forKey: "vime.correctionSpellingHints") as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: "vime.correctionSpellingHints") }
    }
    /// Full pinyin input starting with u looks a character up by its components (拆字).
    public var chineseRadicalLookup: Bool {
        get { defaults.object(forKey: "vime.chineseRadicalLookup") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "vime.chineseRadicalLookup") }
    }
    /// The comma and period Japanese input types: 、。 (default), ，．, 、． or ，。.
    public var japanesePunctuation: JapanesePunctuationStyle {
        get { defaults.string(forKey: "vime.japanesePunctuation").flatMap(JapanesePunctuationStyle.init) ?? .touten }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "vime.japanesePunctuation") }
    }
    /// Swipe-up symbols on the Japanese letter keys are full width.
    public var japaneseFullWidthSymbols: Bool {
        get { defaults.object(forKey: "vime.japaneseFullWidthSymbols") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "vime.japaneseFullWidthSymbols") }
    }
    /// Japanese mode only; what space inserts when nothing is being composed.
    public var fullWidthSpace: Bool {
        get { defaults.object(forKey: "vime.fullWidthSpace") as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: "vime.fullWidthSpace") }
    }
    /// The preedit shows the best conversion while typing kana.
    public var liveConversion: Bool {
        get { defaults.object(forKey: "vime.liveConversion") as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: "vime.liveConversion") }
    }
    /// Offers the iOS text replacements the keyboard can read as candidates.
    public var textReplacements: Bool {
        get { defaults.object(forKey: "vime.textReplacements") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "vime.textReplacements") }
    }
    /// English mode only; spelling completions in the candidate bar.
    public var englishCompletion: Bool {
        get { defaults.object(forKey: "vime.englishCompletion") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "vime.englishCompletion") }
    }
    /// English letters: dragging across the keys types a word, instead of
    /// a sideways swipe on a letter moving the caret. Off by default, so the
    /// caret swipe people know stays until they choose glide typing.
    /// The delete key's swipes swapped: up deletes character by character and
    /// left clears the composition or the line. Off: left steps, up clears.
    /// The toolbar's trailing buttons; unset, the default (script, dismiss).
    public var toolbarItems: [KeyboardToolbarItem] {
        get { KeyboardToolbarItem.items(from: defaults.stringArray(forKey: "vime.toolbarItems")) }
        nonmutating set {
            let value = KeyboardToolbarItem.items(from: newValue.map(\.rawValue))
            if value == KeyboardToolbarItem.defaults { defaults.removeObject(forKey: "vime.toolbarItems") }
            else { defaults.set(value.map(\.rawValue), forKey: "vime.toolbarItems") }
        }
    }
    /// A small gear on the toolbar's V, so it does not read as a collapse arrow.
    public var brandGearBadge: Bool {
        get { defaults.bool(forKey: "vime.brandGearBadge") }
        nonmutating set { defaults.set(newValue, forKey: "vime.brandGearBadge") }
    }
    public var deleteSwipeSwapped: Bool {
        get { defaults.bool(forKey: "vime.deleteSwipeSwapped") }
        nonmutating set { defaults.set(newValue, forKey: "vime.deleteSwipeSwapped") }
    }
    public var glideTyping: Bool {
        get { defaults.object(forKey: "vime.glideTyping") as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: "vime.glideTyping") }
    }
    /// Upright iPhone only; narrows the keys toward one side.
    public var oneHanded: KeyboardOneHandedSide {
        get { defaults.string(forKey: "vime.oneHanded").flatMap(KeyboardOneHandedSide.init(rawValue:)) ?? .off }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "vime.oneHanded") }
    }
    /// Date format for Chinese special conversions (`rq`, `jt`, etc.).
    public var chineseDateFormat: ChineseSpecialConversions.DateFormat {
        get { defaults.string(forKey: "vime.chineseDateFormat").flatMap(ChineseSpecialConversions.DateFormat.init(rawValue:)) ?? .chinese }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "vime.chineseDateFormat") }
    }
    /// Time format for Chinese special conversions (`sj`, `xz`, etc.).
    public var chineseTimeFormat: ChineseSpecialConversions.TimeFormat {
        get { defaults.string(forKey: "vime.chineseTimeFormat").flatMap(ChineseSpecialConversions.TimeFormat.init(rawValue:)) ?? .colon }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "vime.chineseTimeFormat") }
    }
    /// How Chinese is typed: full pinyin on QWERTY, or pinyin on nine keys.
    public var chineseLayout: ChineseKeyboardLayout {
        get { defaults.string(forKey: "vime.chineseLayout").flatMap(ChineseKeyboardLayout.init(rawValue:)) ?? .fullPinyin }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "vime.chineseLayout") }
    }
    public var shuangpinScheme: ShuangpinScheme {
        get { defaults.string(forKey: "vime.shuangpinScheme").flatMap(ShuangpinScheme.init(rawValue:)) ?? .flypy }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "vime.shuangpinScheme") }
    }
}

/// The Chinese key plane: full pinyin on QWERTY, pinyin on a phone keypad,
/// or 双拼 on QWERTY.
public nonisolated enum ChineseKeyboardLayout: String, CaseIterable, Sendable {
    case fullPinyin, nineKey, shuangpin, bopomofo
    /// 仓颉 and 速成 (shape codes); their schemas come with their own data.
    case cangjie, quick
    /// 五笔字型 86, a simplified shape code; z and pinyin look a character up.
    case wubi
    /// Cantonese 粤拼 on QWERTY, with its own dictionary.
    case jyutping

    /// The layouts the data in this build can type.
    public static var available: [ChineseKeyboardLayout] {
        allCases.filter { layout in
            guard let schema = layout.shapeSchema ?? (layout == .jyutping ? Jyutping.shared.schema : nil) else { return true }
            return RimeEngine.bundledData.map {
                FileManager.default.fileExists(atPath: $0.appendingPathComponent(schema + ".schema.yaml").path)
            } ?? false
        }
    }

    /// Its name in settings.
    public var title: String {
        switch self {
        case .fullPinyin: String(localized: "全拼")
        case .nineKey: String(localized: "九宫格")
        case .shuangpin: String(localized: "双拼")
        case .bopomofo: String(localized: "注音")
        case .cangjie: String(localized: "仓颉")
        case .quick: String(localized: "速成")
        case .wubi: String(localized: "五笔")
        case .jyutping: String(localized: "粤拼")
        }
    }

    /// One line on how it types, under its name in settings.
    public var detail: String {
        switch self {
        case .fullPinyin: String(localized: "按字母拼出完整拼音")
        case .nineKey: String(localized: "用数字键输入拼音")
        case .shuangpin: String(localized: "每字两键，声母一键、韵母一键")
        case .bopomofo: String(localized: "大千排列，默认繁体")
        case .cangjie: String(localized: "仓颉五代，按字形取码，默认繁体")
        case .quick: String(localized: "取仓颉首尾两码，默认繁体")
        case .wubi: String(localized: "五笔字型 86 版，z 加拼音反查")
        case .jyutping: String(localized: "粤语拼音，默认港式繁体")
        }
    }

    /// 注音, 仓颉, 速成 and 粤拼 are used in Taiwan and Hong Kong, so they
    /// start in traditional characters; the pinyin layouts and 五笔 start simplified.
    var traditionalByDefault: Bool {
        switch self {
        case .bopomofo, .cangjie, .quick, .jyutping: true
        case .fullPinyin, .nineKey, .shuangpin, .wubi: false
        }
    }

    /// The schema of a shape code layout.
    public var shapeSchema: String? {
        switch self {
        case .cangjie: "vime_cangjie5"
        case .quick: "vime_quick5"
        case .wubi: "vime_wubi86"
        default: nil
        }
    }
}

public nonisolated enum KeyboardOneHandedSide: String, CaseIterable, Sendable { case off, left, right }

/// Swipe selection is reversible until release; cancelled gestures never insert.
public struct KeySwipeSelection {
    public enum Policy {
        public static let activationDistance = 28.0 // Scaled points; ignore tap/rolling drift.
        public static let retentionDistance = 18.0 // Hysteresis avoids preview flicker.
        static let activationDominance = 1.5
        static let retentionDominance = 1.1
    }
    public private(set) var alternate = false
    public mutating func move(x: Double, y: Double, scale: Double = 1, allowActivation: Bool = true) {
        let up = -y / max(0.01, scale), sideways = abs(x) / max(0.01, scale)
        if alternate {
            alternate = up >= Policy.retentionDistance && up >= sideways * Policy.retentionDominance
        } else {
            alternate = allowActivation && up >= Policy.activationDistance
                && up >= sideways * Policy.activationDominance
        }
    }
    /// iPad keys type their corner symbol on a pull down, as Apple's do. It
    /// starts at a fraction of the key's height and lets go at a smaller one,
    /// so the symbol does not flicker near the threshold.
    public private(set) var downward = false
    public mutating func movePullDown(x: Double, y: Double, keyHeight: Double, allowActivation: Bool = true) {
        let down = y, sideways = abs(x)
        if alternate {
            alternate = down >= keyHeight * PullDown.retention && down >= sideways * Policy.retentionDominance
        } else {
            alternate = allowActivation && down >= keyHeight * PullDown.activation
                && down >= sideways * Policy.activationDominance
        }
        downward = alternate
    }
    enum PullDown {
        static let activation = 0.3
        static let retention = 0.18
    }
    public mutating func reset() { alternate = false; downward = false }

    public init() {}
}
