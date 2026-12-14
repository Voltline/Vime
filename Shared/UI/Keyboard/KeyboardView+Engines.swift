import VimeCore

// The keyboard types through either the native engine (one NativeInputSession
// per language over a shared NativeEngine) or the older per-language engines
// (Rime, azooKey and the Korean session). Code that needs to know which
// language or pad a session serves asks here instead of testing its type.

extension KeyboardInputSession {
    /// The primary language the session types, even while temporarily in
    /// English: the old Japanese session also serves the English layout.
    var primaryLanguage: KeyboardInputLanguage {
        switch self {
        case is ChineseInputSession: .chinese
        case is KoreanInputSession: .korean
        case let native as NativeInputSession: native.language == .english ? .japanese : native.language
        default: .japanese
        }
    }

    /// Applies a backspace later than it returns, so a quick run of deletes
    /// cannot read what each one took from `raw` (Rime does; the native
    /// engine and the others are synchronous).
    var appliesBackspaceLater: Bool { self is ChineseInputSession }

    /// The 2-beolsik syllable the session is composing, for the Korean
    /// hit-correction prior.
    var activeHangulSyllable: HangulComposer.ActiveSyllable? {
        if let korean = self as? KoreanInputSession { return korean.activeSyllableState }
        return HangulComposer.ActiveSyllable(endOf: composition)
    }
}

/// The 천지인 pad's actions, from either Korean engine.
@MainActor protocol CheonjiinInput: KeyboardInputSession {
    func typeCheonjiin(_ key: Character) -> [KeyboardEdit]
    func typeCheonjiinPunctuation() -> [KeyboardEdit]
    /// The next-character key: ends a consonant's cycle so the same key
    /// starts a new consonant; with nothing to end, moves the caret.
    func cheonjiinNext() -> [KeyboardEdit]
}

extension KoreanInputSession: CheonjiinInput {
    func cheonjiinNext() -> [KeyboardEdit] {
        endCheonjiinCycle() || isComposing ? [] : [.moveCursor(horizontal: 1, vertical: 0)]
    }
}

extension NativeInputSession: CheonjiinInput {
    func cheonjiinNext() -> [KeyboardEdit] { endCheonjiinCycle() }
}

extension KeyboardView {
    /// Creates the input session for the given primary language: the native
    /// engine's when it is turned on and the keyboard carries its dictionary,
    /// otherwise the older engine. Never loads Chinese Rime or Korean lexicon
    /// data unless that language is selected.
    static func session(for language: KeyboardInputLanguage,
                        native: Bool = false) -> any KeyboardInputSession {
        if native {
            if let engine = NativeEngine.bundled() {
                KeyboardDiagnosticLog.record(.sessionCreated, tags: ["engine": "native", "language": language.rawValue])
                return NativeInputSession(language: language == .english ? .japanese : language, engine: engine)
            }
            // The keyboard never turns the setting off itself. Only a
            // dictionary that is missing or fails its check lands here, and
            // the log says so, since nothing could be typed otherwise.
            KeyboardDiagnosticLog.record(.engineFallback, tags: ["language": language.rawValue,
                "reason": NativeEngine.bundledDictionary == nil ? "missing_dictionary" : "open_failed"])
        }
        KeyboardDiagnosticLog.record(.sessionCreated, tags: ["engine": "legacy", "language": language.rawValue])
        switch language {
        case .chinese:
            return ChineseInputSession.bundled() ?? KeyboardSession(asynchronousCandidates: true)
        case .korean:
            return KoreanInputSession()
        case .japanese, .english:
            return KeyboardSession(asynchronousCandidates: true)
        }
    }

    /// Whether the current session is the native engine's.
    var usesNativeEngine: Bool { session is NativeInputSession }
}
