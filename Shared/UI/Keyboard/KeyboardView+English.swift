import VimeCore
import UIKit

extension KeyboardView {
    /// Two spaces released within this window after a word become ". ".
    static let doubleSpaceInterval: TimeInterval = 0.6

    func space(at now: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        let quick = lastSpaceTap != 0 && now >= lastSpaceTap && now - lastSpaceTap < Self.doubleSpaceInterval
        lastSpaceTap = now
        if glideCommit != nil, consumeSpaceAfterGlide() { return }
        if quick, appliedPreferences?.doubleSpacePeriod == true, session.inputTraits.isEnglish, !session.isComposing,
           let context = editableWordContext(), context.hasSuffix(" "),
           // A closing quote or bracket may follow the word: (hello) → (hello).
           let word = context.dropLast().last(where: { !"\"')]}”’»".contains($0) }), word.isLetter || word.isNumber,
           context.dropLast().last.map({ !$0.isWhitespace }) == true {
            lastSpaceTap = 0
            apply(session.perform(.backspace) + session.perform(.literal(". ")))
            return
        }
        let fix = pendingContractionFix()
        contractionKept = nil
        if let fix { apply(Array(repeating: .deleteBackward, count: fix.typed.count) + [.insert(fix.fixed)]) }
        // Shift then space inserts the other width in Japanese mode, like a letter consumes it.
        let alternate = shifted && !session.inputTraits.isEnglish && !session.isComposing
        if alternate && !capsLocked { shifted = false; updateKeyLabels() }
        apply(session.space(alternateWidth: alternate))
        if let fix { contractionFix = fix }
        announceConversion()
    }

    /// Fixed-count deletions are valid only at a collapsed caret at a word boundary.
    private func editableWordContext() -> String? {
        if let provider = learningContextProvider {
            guard let anchor = provider(), !anchor.hasSelection else { return nil }
            if let next = anchor.after?.first, next.isLetter || next.isNumber || next == "'" || next == "’" {
                return nil
            }
            return anchor.before
        }
        guard selectedTextProvider?()?.isEmpty != false else { return nil }
        return leftContextProvider?()
    }

    /// The English word before the caret and its fixed spelling, when
    /// Space should fix it.
    private func pendingContractionFix() -> (typed: String, fixed: String)? {
        guard appliedPreferences?.englishContractions == true, session.inputTraits.isEnglish, !session.isComposing,
              latinField == nil, autocorrectionType != .no, let context = editableWordContext() else { return nil }
        let word = String(context.reversed().prefix(while: \.isLetter).reversed())
        guard !word.isEmpty, word.allSatisfy(\.isASCII), word != contractionKept else { return nil }
        // Part of a longer token (an address, a path, a name with digits) stays as typed.
        let before = context.dropLast(word.count).last
        guard before.map({ $0.isWhitespace || "([\"“‘".contains($0) }) ?? true,
              let fixed = EnglishContractions.fix(word) else { return nil }
        return (word, fixed)
    }

    /// A delete right after Space fixed a word puts the typed word back,
    /// without the space. False when there is nothing to undo.
    func undoContractionFix() -> Bool {
        guard let fix = contractionFix, let context = editableWordContext(), context.hasSuffix(fix.fixed + " ") else {
            contractionFix = nil; return false
        }
        apply(Array(repeating: .deleteBackward, count: fix.fixed.count + 1) + [.insert(fix.typed)])
        contractionKept = fix.typed
        return true
    }

    /// VoiceOver says only the key's name, so after Space say which
    /// conversion is now shown. Queued, so it follows the key's own speech.
    func announceConversion() {
        guard UIAccessibility.isVoiceOverRunning, session.isComposing,
              let text = session.markedText?.text, !text.isEmpty else { return }
        UIAccessibility.post(notification: .announcement, argument: NSAttributedString(
            string: text, attributes: [.accessibilitySpeechQueueAnnouncement: true]))
    }

    /// Follows the field's capitalization while typing English. Only edits
    /// and host changes re-evaluate it, so a manual Shift stays until used.
    func updateAutoCapitalization() {
        guard appliedPreferences?.autoCapitalize == true, session.inputTraits.isEnglish, !capsLocked,
              !session.isComposing, page == .letters else { return }
        let wanted = Self.capitalizes(after: leftContextProvider?() ?? "", type: autocapitalizationType)
        guard wanted != shifted else { return }
        shifted = wanted
        updateKeyLabels()
    }

    static func capitalizes(after text: String, type: UITextAutocapitalizationType) -> Bool {
        switch type {
        case .allCharacters: return true
        case .words: return text.last?.isWhitespace ?? true
        case .sentences:
            guard let last = text.last else { return true }
            guard last.isWhitespace else { return false }
            if last.isNewline { return true }
            // A closing quote or bracket after the mark still ends the
            // sentence: "Stop!" he… → "Stop!" He.
            guard let end = text.last(where: { !$0.isWhitespace && !"\"'”’)]»」』）".contains($0) }) else { return true }
            return ".!?。！？".contains(end)
        default: return false
        }
    }

    /// Stores the host's text replacements and contact names; kana shortcuts join
    /// Japanese conversion, ASCII shortcuts & Chinese contact names join Chinese
    /// conversion, and Latin shortcuts are offered as English words.
    func setTextReplacements(_ pairs: [(shortcut: String, phrase: String)], contacts: [String] = []) {
        // The lexicon is requested on every appearance and rarely changes.
        let pairsSame = pairs.elementsEqual(systemTextReplacements, by: { $0 == $1 })
        let contactsSame = contacts == systemContactNames
        guard !pairsSame || !contactsSame else { return }
        systemTextReplacements = pairs
        systemContactNames = contacts
        applyTextReplacements()
    }

    func applyTextReplacements() {
        let enabled = appliedPreferences?.textReplacements == true
        let replacements = enabled ? systemTextReplacements : []
        let contacts = enabled ? systemContactNames : []
        JapaneseSystemShortcuts.update(replacements)
        Self.pendingLexiconUpdate?.cancel()
        if !enabled {
            // Withdraw Chinese shortcuts before refreshing the visible menu.
            // The serial update below also follows any already-running build.
            ChineseSystemLexicon.update(replacements: [], contacts: [])
        }
        refresh()
        // Spelling contact names in pinyin takes a system transform per name:
        // 500 names cost about 180 ms, which on the main thread held up the
        // first keys of every new keyboard process. A serial queue keeps the
        // last update the one that stays.
        let update = DispatchWorkItem {
            ChineseSystemLexicon.update(replacements: replacements, contacts: contacts)
        }
        Self.pendingLexiconUpdate = update
        update.notify(queue: .main) { [weak self, weak update] in
            MainActor.assumeIsolated {
                guard let update, Self.pendingLexiconUpdate === update else { return }
                Self.pendingLexiconUpdate = nil
                self?.refresh()
            }
        }
        Self.systemLexiconQueue.async(execute: update)
    }

    private static var pendingLexiconUpdate: DispatchWorkItem?
    static let systemLexiconQueue = DispatchQueue(label: "com.Voltline.Vime.systemLexicon", qos: .userInitiated)

    /// The space a suggested or glided word takes, given the character after
    /// the caret: none before a space already there, or before punctuation
    /// that follows a word ("hello." rather than "hello ."). A straight quote
    /// right after a word closes it: "hello" rather than "hello ".
    static func autoSpace(before next: Character?) -> String {
        guard let next else { return " " }
        return next.isWhitespace || ".,!?;:)]}”’»」』）\"'".contains(next) ? "" : " "
    }

    /// The word before the caret, for completions and Latin shortcuts.
    static func trailingWord(in text: String) -> String {
        String(text.reversed().prefix { $0.isLetter || $0.isNumber || $0 == "'" }.reversed())
    }

    /// Suggestions for the English word before the caret: the user's iOS text
    /// replacements first, then spelling completions. Choosing one replaces
    /// the word and adds a space.
    func englishWordItems() -> [KeyboardQuickCandidate] {
        guard session.inputTraits.isEnglish, !session.suppressesEnglishCompletions,
              page == .letters, panel == .keyboard, !session.isComposing,
              let preferences = appliedPreferences, preferences.textReplacements || preferences.englishCompletion,
              onReplaceText != nil, let anchor = learningContextProvider?(), !anchor.hasSelection,
              let before = anchor.before else { return [] }
        // The caret inside a word (hel|lo) has no whole word before it to replace.
        let next = anchor.after?.first
        if let next, next.isLetter || next.isNumber || next == "'" { return [] }
        let space = Self.autoSpace(before: next)
        let word = Self.trailingWord(in: before)
        guard !word.isEmpty else { return [] }
        var titles: [String] = []
        if preferences.textReplacements {
            titles += replacementPhrases[word.folding(options: .caseInsensitive, locale: nil)] ?? []
        }
        // An address or user name takes no spelling or emoji suggestions; a
        // text replacement (an address for its shortcut) still comes.
        if preferences.englishCompletion, latinField == nil {
            titles += completions(for: word)
            // As on the system keyboard: the emoji a word names, in its place.
            titles += KeyboardEmojiSearch.english(word, tones: self.preferences.emojiTones)
        }
        var seen: Set<String> = [word]
        return titles.filter { seen.insert($0).inserted }.prefix(8).map {
            .init(title: $0, action: .replacement(KeyboardTextReplacement(anchor: anchor, markedText: nil,
                committedSuffix: word, text: $0 + space, kind: .word)))
        }
    }

    /// Up to three spelling completions in the word's own case.
    func completions(for word: String) -> [String] {
        guard word.count >= 2, word.allSatisfy({ $0.isLetter || $0 == "'" }), word.allSatisfy(\.isASCII) else { return [] }
        if let cached = completionCache, cached.word == word { return cached.values }
        let found = sharedTextChecker().completions(forPartialWordRange: NSRange(location: 0, length: word.utf16.count),
            in: word, language: "en_US") ?? []
        let values = found.prefix(3).map { value -> String in
            // All caps takes two capitals: "I'" is just a capital I (I'm, not I'M).
            if word.filter(\.isLetter).count >= 2, word.allSatisfy({ !$0.isLetter || $0.isUppercase }) { return value.uppercased() }
            if word.first?.isUppercase == true { return value.prefix(1).uppercased() + value.dropFirst() }
            return value
        }
        // UITextChecker answers nothing while its English data loads; ask again
        // next time. Once it works, a word with no completions is kept too, or
        // every refresh while it is typed asks the checker again (~2.5 ms).
        if !values.isEmpty || englishCheckerWorks { completionCache = (word, values) }
        return values
    }
}
