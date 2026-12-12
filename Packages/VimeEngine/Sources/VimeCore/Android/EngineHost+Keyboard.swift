#if os(Android)
import Foundation
import KanaKanjiConverterModule

/// The rest of the iOS keyboard's controls for the Android keyboard: the
/// language and script toggles, the candidate panel, and the data its keys
/// and panels show (swipe symbols, held-key options, symbol and emoji pages).
extension EngineHost {
    // MARK: Toggles

    /// 中/A: English and back, inside the current language's session.
    public func toggleEnglish() -> String { kanaToggle = nil; return run(session.toggleEnglish()) }

    /// The toolbar's script button: 简/繁 in Chinese, あ/カ in Japanese.
    public func togglePrimaryVariant() -> String { kanaToggle = nil; return run(session.togglePrimaryVariant()) }

    /// × on next-word suggestions.
    public func dismissSuggestions() -> String { session.dismissSuggestions(); return state([]) }

    /// Resolve a selection while it is still selected. Do not consume it
    /// until the host confirms the same selection when the chip is tapped.
    public func selectionReading(_ json: String, begin: Bool) -> String {
        guard !privateInput, !session.isComposing,
              let input = try? JSONDecoder().decode([String: String].self, from: Data(json.utf8)),
              let text = input["text"], (1...KeyboardReconversion.maximumLength).contains(text.count)
        else { return "{}" }
        let language = session.inputTraits.language
        var reading = KeyboardReconversion.reading(for: text, language: language)
        if language == .chinese, let lexicon = ChinesePinyinLexicon.bundled {
            let simplified = input["simplified"] ?? text
            let characters = Array(simplified.unicodeScalars)
            guard characters.count == text.unicodeScalars.count,
                  characters.allSatisfy({ lexicon.contains($0) }) else { return "{}" }
            if let latin = input["pinyin"] {
                reading = ChineseReconversion.split(ChineseReconversion.letters(of: latin), into: characters, lexicon: lexicon)
            }
            if reading == nil {
                let syllables = characters.compactMap { scalar -> String? in
                    let choices = lexicon.readings[scalar] ?? []
                    return choices.count == 1 ? choices.first : nil
                }
                if syllables.count == characters.count { reading = syllables }
            }
        }
        if language == .japanese, reading == nil, let kana = input["kana"] {
            reading = KeyboardReconversion.reading(for: kana, language: .japanese)
        }
        guard let reading, !reading.isEmpty else { return "{}" }
        if !begin { return Self.json(["reading": reading.joined(separator: " ")]) }
        let edits = session.reconvert(reading, chineseLayout: chineseLayout, shuangpin: KeyboardPreferences().shuangpinScheme)
        guard session.isComposing else { return "{}" }
        return run(edits)
    }

    public func restoreSelection(_ original: String) -> String {
        guard session.isComposing, !original.isEmpty else { return state([]) }
        session.invalidateLearningFeedback()
        session.reset(preservingContext: true)
        session.endReconversion()
        return run([.insert(original)])
    }

    public func reconvertCommit() -> String { kanaToggle = nil; return run(session.reconvertCommit()) }

    public func setLiveConversion(_ enabled: Bool) -> String {
        for session in sessions.values { session.setLiveConversion(enabled) }
        return state([])
    }

    /// Japanese Shift: the space of the other width.
    public func spaceAlternate() -> String { kanaToggle = nil; return run(session.space(alternateWidth: true)) }

    /// 重输: drops what is being typed.
    public func clearComposition() -> String {
        kanaToggle = nil
        guard session.isComposing else { return state([]) }
        session.reset(preservingContext: true)
        return state([])
    }

    /// The kana pad's →: ends a toggle so the same key types a new kana;
    /// with no toggle open, moves the caret right.
    public func kanaAdvance() -> String {
        if kanaToggle != nil { kanaToggle = nil; return state([]) }
        return run([.moveCursor(horizontal: 1, vertical: 0)])
    }

    /// The kana pad's ↶: steps the last kana back through its key's cycle.
    public func kanaUndo() -> String {
        guard let edits = session.replaceLastKana(KeyboardKanaLayout.previous) else { return state([]) }
        if let toggle = kanaToggle, let previous = KeyboardKanaLayout.previous(toggle.output) {
            kanaToggle = (toggle.key, previous, Date.timeIntervalSinceReferenceDate)
        }
        return run(edits)
    }

    // MARK: Candidate panel

    /// Opens or closes the expanded candidate grid.
    public func setExpanded(_ enabled: Bool) -> String {
        session.setExpandedCandidates(enabled)
        if !enabled { expandedTokens = [] }
        return state([])
    }

    /// The grid's candidates: [{"text","note"?}], at most `limit`.
    public func expandedCandidates(limit: Int) -> String {
        let page = session.candidatePage(offset: 0, limit: max(1, limit)).filter { !Self.isGloballyHidden($0.text) }
        expandedTokens = page.compactMap(\.selectionToken)
        let items = page.map(Self.encode)
        return Self.json(["candidates": items, "range": session.conversionRangeDescription ?? ""])
    }

    public func selectExpanded(_ index: Int) -> String {
        kanaToggle = nil
        guard expandedTokens.indices.contains(index) else { return state([]) }
        return run(session.chooseCandidate(expandedTokens[index]))
    }

    /// 缩短 (-1), 延长 (+1); 0 restores the whole sentence (整句).
    public func adjustRange(_ delta: Int) -> String {
        if delta == 0 { session.resetConversionRange() } else { session.adjustConversionRange(by: delta) }
        return state([])
    }

    // MARK: Key and panel data

    /// What the keys show for the current language: each letter's swipe-up
    /// symbol, a held letter's options, and the number page's punctuation.
    public func keyInfo(_ json: String) -> String {
        let options = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
        let custom = options?["swipes"] as? [String: String] ?? [:]
        let address = options?["address"] as? Bool == true
        let preferences = KeyboardPreferences()
        let traits = session.inputTraits
        let language = traits.language
        var swipes: [String: String] = [:]
        var holds: [String: [String]] = [:]
        for letter in KeyboardKeyLayout.letters {
            if let symbol = custom[letter] ?? KeyboardKeyLayout.defaultSwipeSymbols[letter], !symbol.isEmpty {
                if !address && custom[letter] != nil && (language == .english || language == .korean) {
                    swipes[letter] = symbol
                } else {
                    swipes[letter] = Self.localized(symbol, address ? .english : language, preferences)
                }
            }
            let character = Character(letter)
            let options = language == .english ? LatinAccents.options(for: character, uppercase: false)
                : (language == .chinese && chineseLayout == .fullPinyin) ? PinyinTones.options(for: character, uppercase: false) : []
            if !options.isEmpty { holds[letter] = options }
        }
        return Self.json(["swipes": swipes, "holds": holds, "comma": traits.comma, "period": traits.period,
                          "keys": layoutKeys()])
    }

    /// What the letter keys of the current layout show (KeyboardView.letterKey,
    /// buildBopomofoRows): 双拼's initials and finals under each letter and
    /// whether ; types a final, 仓颉/速成/五笔's roots, 注音's rows, and the
    /// 2-beolsik jamo of each key, plain and with Shift.
    func layoutKeys() -> [String: Any] {
        var value: [String: Any] = [:]
        if language == .korean {
            var jamo: [String: [String]] = [:]
            for letter in KeyboardKeyLayout.letters {
                guard let character = letter.first, let plain = KoreanLayout.jamo(forQWERTY: character, shifted: false),
                      let shifted = KoreanLayout.jamo(forQWERTY: character, shifted: true) else { continue }
                jamo[letter] = [String(plain), String(shifted)]
            }
            value["korean"] = jamo
            return value
        }
        guard language == .chinese else { return value }
        switch chineseLayout {
        case .shuangpin:
            let scheme = KeyboardPreferences().shuangpinScheme
            value["hints"] = Dictionary(uniqueKeysWithValues: scheme.keyHints.map { (String($0.key), $0.value) })
            value["semicolon"] = scheme.usesSemicolon
        case .bopomofo:
            value["bopomofo"] = Bopomofo.rows.map { $0.map(String.init) }
        case .cangjie, .quick, .wubi:
            if let schema = chineseLayout.shapeSchema {
                let roots = ChineseShapeLayout(schema: schema).keyRoots
                value["roots"] = Dictionary(uniqueKeysWithValues: roots.map { (String($0.key), $0.value) })
            }
        default: break
        }
        return value
    }

    /// The symbol panel's groups for the current language (常用 first),
    /// the emoji groups with toned forms folded in, and the kaomoji groups.
    public func catalogs() -> String {
        func groups(_ list: [KeyboardSymbolCatalog.Group]) -> [[String: Any]] {
            list.map { ["name": KeyboardSymbolCatalog.title(for: $0.name), "items": $0.items.map(\.text)] }
        }
        var variants: [String: [String]] = [:]
        let emoji = KeyboardSymbolCatalog.emojiGroups.map { group -> [String: Any] in
            let visible = group.items.filter { !Self.isGloballyHidden($0.text) }
            let folded = KeyboardEmojiTones.fold(visible)
            variants.merge(folded.variants) { first, _ in first }
            return ["name": KeyboardSymbolCatalog.title(for: group.name), "items": folded.items.map(\.text)]
        }
        var symbolVariants: [String: [String]] = [:]
        let symbols = KeyboardSymbolCatalog.symbols(for: session.inputTraits.language)
        for item in symbols.flatMap(\.items) + "0123456789-/.?!'\"$€£¥&%+=<>".map({ .init(text: String($0), name: "") }) {
            let options = SymbolVariants.options(for: item.text)
            if !options.isEmpty { symbolVariants[item.text] = options }
        }
        return Self.json(["symbols": groups(symbols), "emoji": emoji, "tones": variants,
                          "kaomoji": groups(KeyboardSymbolCatalog.kaomoji), "symbolVariants": symbolVariants])
    }

    /// Emoji whose Japanese reading or English name starts with `query`.
    public func emojiSearch(_ query: String) -> String {
        var composing = ComposingText()
        let typed = String(query.prefix(64))
        RomajiConverter.insert(typed.lowercased(), into: &composing)
        let reading = composing.convertTarget
        let results = KeyboardEmojiSearch.results(reading: reading, typed: typed).filter { !Self.isGloballyHidden($0) }
        return Self.json(["results": results, "reading": reading])
    }

    static func localized(_ ascii: String, _ language: KeyboardInputLanguage, _ preferences: KeyboardPreferences) -> String {
        let chinese: [String: String] = [":": "：", ";": "；", "(": "（", ")": "）", "~": "～", "?": "？", "!": "！", "…": "……"]
        let japanese: [String: String] = ["-": "－", "/": "／", ":": "：", ";": "；", "(": "（", ")": "）", "~": "〜", "@": "＠", "#": "＃", "?": "？", "!": "！", "·": "・"]
        let ascii2: [String: String] = ["“": "\"", "”": "'", "·": "&", "…": "*"]
        switch language {
        case .chinese: return preferences.chinesePunctuation ? (chinese[ascii] ?? ascii) : ascii
        case .japanese: return preferences.japaneseFullWidthSymbols ? (japanese[ascii] ?? ascii) : ascii
        case .korean, .english: return ascii2[ascii] ?? ascii
        }
    }

    static func json(_ value: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}
#endif
