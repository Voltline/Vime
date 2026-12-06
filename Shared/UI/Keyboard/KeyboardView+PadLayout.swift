import UIKit

/// How the iPad rows in `KeyboardView.rows` are laid out: each key's weight
/// is its width in units of a letter key, gap included.
struct PadPlan: Equatable {
    let style: KeyboardMetrics.PadStyle
    /// A row's width in units.
    let units: CGFloat
    /// Each row's height relative to the others.
    let heights: [CGFloat]
    /// Empty units before each row's first key.
    let indents: [CGFloat]
    /// Units at the start of the bottom row that belong to the globe.
    let globeWidth: CGFloat?
}

// The docked iPad's own key plans, after Apple's iPad keyboards:
// - standard (iPad mini, 11"): four rows with delete, return, two Shift keys
//   and punctuation beside the letters; a pull down on a letter types the
//   symbol in its corner.
// - full (13"): five rows like a hardware keyboard, with a number row, tab
//   and the bracket and punctuation keys.
extension KeyboardView {
    /// The iPad plan the rows should be built for: the QWERTY-like pages and
    /// 注音. The flick and nine-key pads keep the phone's plan.
    func padRowsStyle(for style: KeyboardMetrics.PadStyle?) -> KeyboardMetrics.PadStyle? {
        guard let style else { return nil }
        if page == .letters { return usesKanaLayout || usesChineseNineKey || usesKoreanTenKey ? nil : style }
        return usesNumberPad ? nil : style
    }

    func buildPadRows(_ style: KeyboardMetrics.PadStyle) {
        let globe: CGFloat? = needsGlobe ? (style == .full ? 1.4 : 1) : nil
        lettersRowHasProlongedKey = false
        switch (page, style) {
        case (.letters, _) where bopomofoActive: buildPadBopomofo(style, globe: globe)
        case (.letters, .standard): buildStandardPadLetters(globe: globe)
        case (.letters, .full): buildFullPadLetters(globe: globe)
        case (_, .standard): buildStandardPadSymbols(globe: globe)
        case (_, .full): buildFullPadSymbols(globe: globe)
        }
        // Apple's iPad keys: the page keys come in pairs, so neither stands
        // out, and the language key is grey like the other function keys.
        numberBackKey = nil
        if let languageKey, !languageKey.isUtility {
            languageKey.isUtility = true
            languageKey.fillColor = KeyboardPalette.utility
        }
    }

    // MARK: Letters

    private func buildStandardPadLetters(globe: CGFloat?) {
        let isKorean = koreanLayoutActive
        rows.append(padLetters("qwertyuiop", isKorean: isKorean, corners: true) + [deleteKey(weight: 1.5)])
        var middle = padLetters("asdfghjkl", isKorean: isKorean, corners: true)
        var middleIndent: CGFloat = 0.5
        if shuangpinActive?.usesSemicolon == true {
            lettersRowHasProlongedKey = true
            middle.append(shuangpinSemicolonKey())
            middle.append(returnKeyItem(weight: 1.5))
            middleIndent = 0
        } else if preferences.prolongedKey, let prolongedInput = session.inputTraits.prolongedInput {
            lettersRowHasProlongedKey = true
            middle.append(prolongedKey(prolongedInput))
            middle.append(returnKeyItem(weight: 1.5))
            middleIndent = 0
        } else {
            middle.append(returnKeyItem(weight: 2))
        }
        rows.append(middle)
        rows.append([padShift(weight: 1, isKorean: isKorean)] + padLetters("zxcvbnm", isKorean: isKorean, corners: true)
            + padPunctuationKeys() + [padShift(weight: 1.5, isKorean: isKorean, right: true)])
        rows.append(standardBottomRow(globe: globe, middle: languageKeyItem(weight: 1)))
        padPlan = PadPlan(style: .standard, units: 11.5, heights: [1, 1, 1, 1],
                          indents: [0, middleIndent, 0, globe ?? 0], globeWidth: globe)
    }

    private func buildFullPadLetters(globe: CGFloat?) {
        let isKorean = koreanLayoutActive
        let table = fullSymbolTable()
        rows.append(fullNumberRow(table))
        rows.append([tabKey(weight: 1.5)] + padLetters("qwertyuiop", isKorean: isKorean, corners: false)
            + "[]\\".map { fullSymbolKey($0, table) })
        rows.append([languageKeyItem(weight: 1.75)] + padLetters("asdfghjkl", isKorean: isKorean, corners: false)
            + ";'".map { fullSymbolKey($0, table) } + [returnKeyItem(weight: 1.75)])
        rows.append([padShift(weight: 2.25, isKorean: isKorean)] + padLetters("zxcvbnm", isKorean: isKorean, corners: false)
            + ",./".map { fullSymbolKey($0, table) } + [padShift(weight: 2.25, isKorean: isKorean, right: true)])
        rows.append(fullBottomRow(globe: globe))
        padPlan = PadPlan(style: .full, units: 14.5, heights: [KeyboardMetrics.padNumberRowRatio, 1, 1, 1, 1],
                          indents: [0, 0, 0, 0, globe ?? 0], globeWidth: globe)
    }

    private func padLetters(_ letters: String, isKorean: Bool, corners: Bool) -> [(KeyboardKey, CGFloat)] {
        letters.map { character in
            // The key layout set in the app is the phone's: iPad corners keep the defaults.
            let item = letterKey(character, isKorean: isKorean, layout: KeyboardKeyLayout())
            if !corners {
                // The full-size layout has a key for every symbol, as Apple's does.
                item.0.hint = nil
                item.0.alternateTitle = nil
                item.0.alternateAction = nil
            }
            letterKeys.append(item.0)
            return item
        }
    }

    private func prolongedKey(_ text: String) -> (KeyboardKey, CGFloat) {
        let prolonged = key(text) { [weak self] in
            guard let self else { return }
            self.apply(self.session.type(text))
        }
        prolonged.0.accessibilityLabel = String(localized: "长音符号")
        prolonged.0.accessibilityIdentifier = "vime.key.prolonged"
        return prolonged
    }

    private func padShift(weight: CGFloat, isKorean: Bool, right: Bool = false) -> (KeyboardKey, CGFloat) {
        let label = isKorean ? String(localized: "切换双辅音") : String(localized: "切换大小写")
        let shift = symbol("shift", label: label, weight: weight) { [weak self] in self?.shift() }
        shift.0.accessibilityIdentifier = right ? "vime.key.shift.right" : "vime.key.shift"
        if right { padShiftKey = shift.0 } else { shiftKey = shift.0 }
        return shift
    }

    func tabKey(weight: CGFloat) -> (KeyboardKey, CGFloat) {
        let tab = symbol("arrow.right.to.line", label: String(localized: "制表符"), weight: weight) { [weak self] in
            self?.insertTab()
        }
        tab.0.accessibilityIdentifier = "vime.key.tab"
        return tab
    }

    func insertTab() {
        let edits = session.confirmAll()
        session.invalidateLearningFeedback()
        session.reset()
        apply(edits + [.insert("\t")])
    }

    func dismissKey(weight: CGFloat) -> (KeyboardKey, CGFloat) {
        let item = symbol("keyboard.chevron.compact.down", label: String(localized: "收起键盘"), weight: weight) { [weak self] in
            guard let self else { return }
            self.confirmComposition()
            self.onDismiss?()
        }
        item.0.accessibilityIdentifier = "vime.key.dismiss"
        return item
    }

    // MARK: Bottom rows

    /// .?123, emoji, space, `middle` (the language key, or 符号), .?123, hide.
    private func standardBottomRow(globe: CGFloat?, middle: (KeyboardKey, CGFloat)?) -> [(KeyboardKey, CGFloat)] {
        let fixed: CGFloat = 1.5 + 1 + (middle == nil ? 0 : 1) + 1.5 + 1
        var row = [pageToggleKey(weight: 1.5), emojiKeyItem(weight: 1), spaceKeyItem(weight: 11.5 - (globe ?? 0) - fixed)]
        if let middle { row.append(middle) }
        return row + [pageToggleKey(weight: 1.5), dismissKey(weight: 1)]
    }

    /// Apple's 13" bottom row, with emoji where its dictation key is.
    private func fullBottomRow(globe: CGFloat?) -> [(KeyboardKey, CGFloat)] {
        [pageToggleKey(weight: 1.4), emojiKeyItem(weight: 1.4), spaceKeyItem(weight: 14.5 - (globe ?? 0) - 7),
         pageToggleKey(weight: 2.1), dismissKey(weight: 2.1)]
    }

    // MARK: Symbol keys

    /// A key that types `base`, or `shifted` (shown above it) under Shift or a pull down.
    func padSymbolKey(_ base: String, shifted: String?, weight: CGFloat = 1, id: String? = nil) -> (KeyboardKey, CGFloat) {
        let item = key(Self.padKeycap(base), weight: weight) { [weak self] in
            guard let self else { return }
            KeyboardPerformance.record(.touchUpToType, since: self.keysContainer.releaseStartedAt)
            var output = base
            if let shifted, self.shifted {
                output = shifted
                if !self.capsLocked { self.shifted = false; self.updateKeyLabels() }
            }
            self.typePadSymbol(output)
        }
        item.0.accessibilityIdentifier = "vime.key.symbol." + (id ?? base)
        item.0.accessibilityLabel = base
        item.0.showsPreview = previewsEnabled
        item.0.previewHold = previewHold
        if let shifted {
            item.0.hint = Self.padKeycap(shifted)
            item.0.alternateTitle = Self.padKeycap(shifted)
            item.0.alternateAction = { [weak self] in self?.typePadSymbol(shifted) }
            padShiftedKeys.append(item.0)
        }
        return item
    }

    /// Quote pairs show their opening mark.
    static func padKeycap(_ text: String) -> String {
        text == "‘’" || text == "“”" ? String(text.prefix(1)) : text
    }

    /// Whether the paragraph before the caret holds more opening quotes than
    /// closing ones. A ’ between two letters is an apostrophe (it’s), not a close.
    static func closesQuote(opening: String, closing: String, before: String) -> Bool {
        let paragraph = Array(before.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last ?? "")
        var open = 0
        for (index, ch) in paragraph.enumerated() {
            if String(ch) == opening { open += 1; continue }
            guard String(ch) == closing, open > 0 else { continue }
            let apostrophe = closing == "’" && index > 0 && index + 1 < paragraph.count
                && paragraph[index - 1].isLetter && paragraph[index + 1].isLetter
            if !apostrophe { open -= 1 }
        }
        return open > 0
    }

    func typePadSymbol(_ text: String) {
        if text == "‘’" || text == "“”" {
            let opening = String(text.prefix(1)), closing = String(text.suffix(1))
            // The key types the closing quote over the one it put in.
            if stepOverAutoClosing(closing) { return }
            // Inside a quote opened earlier in the paragraph, the key closes it.
            if Self.closesQuote(opening: opening, closing: closing, before: session.leftContextProvider?() ?? "") {
                apply(session.insertLiteral(closing)); return
            }
            guard preferences.autoPairBrackets else { apply(session.insertLiteral(opening)); return }
            insertAutoPair(opening: opening, closing: closing)
            return
        }
        if composesNumberPageInput(text) { apply(session.type(text)) } else { insertSymbol(text) }
    }

    /// An ASCII symbol in the active language's own punctuation, when its setting is on.
    func localizedSymbol(_ ascii: String) -> String {
        switch session.inputTraits.language {
        case .chinese:
            preferences.chinesePunctuation ? (Self.chinesePunctuation[ascii] ?? ascii) : ascii
        case .japanese:
            preferences.japaneseFullWidthSymbols ? (Self.japaneseFullWidthSymbols[ascii] ?? ascii) : ascii
        case .korean, .english:
            Self.asciiSymbols[ascii] ?? ascii
        }
    }

    /// The standard layout's two keys after M: comma and period in the
    /// language's own marks, ! and ? on a pull down. Address fields put @ or /
    /// first, like the phone's comma key.
    private func padPunctuationKeys() -> [(KeyboardKey, CGFloat)] {
        let traits = session.inputTraits
        let latin = latinField != nil
        let first: String
        switch latinField {
        case .email: first = "@"
        case .url: first = "/"
        default: first = latin || traits.isEnglish ? "," : traits.comma
        }
        let period = latin || traits.isEnglish ? "." : traits.period
        let bang = latin ? "!" : localizedSymbol("!"), question = latin ? "?" : localizedSymbol("?")
        return [padSymbolKey(first, shifted: latin && first != "," ? "," : bang, id: "comma"),
                padSymbolKey(period, shifted: question, id: "period")]
    }

    /// The full-size layout's symbol keys by their place on a US keyboard:
    /// what each types, and what it types shifted, in the active language.
    func fullSymbolTable() -> [Character: (String, String)] {
        let ascii: [Character: (String, String)] = [
            "`": ("`", "~"), "1": ("1", "!"), "2": ("2", "@"), "3": ("3", "#"), "4": ("4", "$"), "5": ("5", "%"),
            "6": ("6", "^"), "7": ("7", "&"), "8": ("8", "*"), "9": ("9", "("), "0": ("0", ")"), "-": ("-", "_"),
            "=": ("=", "+"), "[": ("[", "{"), "]": ("]", "}"), "\\": ("\\", "|"), ";": (";", ":"), "'": ("'", "\""),
            ",": (",", "<"), ".": (".", ">"), "/": ("/", "?")]
        if latinField != nil { return ascii }
        switch session.inputTraits.language {
        case .english, .korean:
            return ascii
        case .chinese:
            guard preferences.chinesePunctuation else { return ascii }
            return ascii.merging([
                "`": ("·", "～"), "1": ("1", "！"), "4": ("4", "¥"), "6": ("6", "……"), "9": ("9", "（"), "0": ("0", "）"),
                "-": ("-", "——"), "[": ("【", "「"), "]": ("】", "」"), "\\": ("、", "|"), ";": ("；", "："),
                "'": ("‘’", "“”"), ",": ("，", "《"), ".": ("。", "》"), "/": ("/", "？")]) { $1 }
        case .japanese:
            let marks = japaneseMarks(["、", "。"])
            let japanese: [Character: (String, String)] = [
                "-": ("ー", "_"), "[": ("「", "{"), "]": ("」", "}"), "\\": ("¥", "|"),
                ",": (marks[0], "<"), ".": (marks[1], ">"), "/": ("・", "?")]
            guard preferences.japaneseFullWidthSymbols else { return ascii.merging(japanese) { $1 } }
            return ascii.merging([
                "`": ("｀", "〜"), "1": ("1", "！"), "2": ("2", "＠"), "3": ("3", "＃"), "4": ("4", "＄"), "5": ("5", "％"),
                "6": ("6", "＾"), "7": ("7", "＆"), "8": ("8", "＊"), "9": ("9", "（"), "0": ("0", "）"),
                "-": ("ー", "＿"), "=": ("＝", "＋"), "[": ("「", "『"), "]": ("」", "』"), "\\": ("￥", "｜"),
                ";": ("；", "："), ",": (marks[0], "＜"), ".": (marks[1], "＞"), "/": ("・", "？")]) { $1 }
        }
    }

    private func fullSymbolKey(_ place: Character, _ table: [Character: (String, String)], weight: CGFloat = 1) -> (KeyboardKey, CGFloat) {
        let (base, shifted) = table[place] ?? (String(place), String(place))
        return padSymbolKey(base, shifted: shifted, weight: weight, id: String(place))
    }

    /// ` 1 … 0 - = and delete.
    private func fullNumberRow(_ table: [Character: (String, String)]) -> [(KeyboardKey, CGFloat)] {
        "`1234567890-=".map { fullSymbolKey($0, table) } + [deleteKey(weight: 1.5)]
    }

    // MARK: Number and symbol pages

    /// Every symbol of the phone's two pages, without repeats: the iPad pages
    /// hold them in rows of their own widths.
    private func padSymbolList() -> [String] {
        let punctuation: [String] = switch session.inputTraits.language {
        case .chinese: ["。", "，", "、", "？", "！", ".", "'"]
        case .japanese: japaneseMarks(["。", "、", "？", "！", "'", "ー", "・"])
        case .korean, .english: [".", ",", "?", "!", "'", "-", "~"]
        }
        let all = ["-", "/", ":", "~", "(", ")", "…", "@", "“", "”"] + punctuation
            + ["[", "]", "{", "}", "#", "%", "^", "*", "+", "=", "_", "\\", "|", ";", "<", ">", "¥", "$", "€", "£",
               "「", "」", "『", "』", "&", "'", "\"", "`"]
        var seen = Set<String>()
        return all.filter { seen.insert($0).inserted }
    }

    /// The 13" pages: the number row already holds the digits and their
    /// shifted symbols, so each page fills 13 + 11 + 10 keys of its own.
    func fullPadSymbolPages() -> ([String], [String]) {
        let chinese = session.inputTraits.language == .chinese && (latinField == nil && preferences.chinesePunctuation)
        let japanese = session.inputTraits.language == .japanese && latinField == nil
        let punctuation: [String] = chinese ? ["。", "，", "、", "？", "！", "：", "；", "“", "”", "‘", "’", "……", "——"]
            : japanese ? japaneseMarks(["。", "、", "？", "！", "：", "；", "「", "」", "『", "』", "・", "ー", "〜"])
            : [".", ",", "?", "!", ":", ";", "'", "\"", "…", "-", "–", "—", "~"]
        let brackets = ["(", ")", "[", "]", "{", "}", "<", ">", "《", "》", "@"]
        let operators = ["#", "%", "&", "*", "+", "=", "/", "\\", "|", "_"]
        let money = ["¥", "$", "€", "£", "₩", "¢", "°", "‰", "±", "×", "÷", "≈", "≠"]
        let math = ["≤", "≥", "∞", "√", "π", "^", "§", "¶", "©", "®", "™"]
        let marks = ["←", "→", "↑", "↓", "★", "☆", "✓", "✗", "•", "`"]
        return (punctuation + brackets + operators, money + math + marks)
    }

    private func symbolCells(_ values: ArraySlice<String>) -> [(KeyboardKey, CGFloat)] {
        values.map { padSymbolKey($0, shifted: nil) }
    }

    private func pageSwitchKey(weight: CGFloat) -> (KeyboardKey, CGFloat) {
        key(page == .numbers ? "#+=" : "123", utility: true, weight: weight) { [weak self] in
            guard let self else { return }
            self.page = self.page == .numbers ? .symbols : .numbers
            self.rebuildKeys()
        }
    }

    /// 符号: the symbol panel, with the symbols the pages have no room for.
    private func symbolsPanelKey(weight: CGFloat) -> (KeyboardKey, CGFloat) {
        let item = key(String(localized: "符号"), utility: true, weight: weight) { [weak self] in
            self?.openSymbolPanel(mode: .symbols)
        }
        item.0.accessibilityIdentifier = "vime.key.symbols"
        return item
    }

    private func buildStandardPadSymbols(globe: CGFloat?) {
        let list = padSymbolList()
        let symbols = page == .numbers ? list.prefix(18) : list.dropFirst(18).prefix(28)
        var cells = symbols[...]
        func take(_ count: Int) -> [(KeyboardKey, CGFloat)] {
            defer { cells = cells.dropFirst(count) }
            return symbolCells(cells.prefix(count))
        }
        if page == .numbers {
            rows.append("1234567890".map { padSymbolKey(String($0), shifted: nil) } + [deleteKey(weight: 1.5)])
        } else {
            rows.append(take(10) + [deleteKey(weight: 1.5)])
        }
        rows.append(take(9) + [returnKeyItem(weight: 2)])
        rows.append([pageSwitchKey(weight: 1)] + take(9) + [pageSwitchKey(weight: 1.5)])
        rows.append(standardBottomRow(globe: globe, middle: symbolsPanelKey(weight: 1)))
        languageKey = nil
        padPlan = PadPlan(style: .standard, units: 11.5, heights: [1, 1, 1, 1],
                          indents: [0, 0.5, 0, globe ?? 0], globeWidth: globe)
    }

    private func buildFullPadSymbols(globe: CGFloat?) {
        let pages = fullPadSymbolPages()
        var cells = (page == .numbers ? pages.0 : pages.1)[...]
        func take(_ count: Int) -> [(KeyboardKey, CGFloat)] {
            defer { cells = cells.dropFirst(count) }
            return symbolCells(cells.prefix(count))
        }
        rows.append(fullNumberRow(fullSymbolTable()))
        rows.append([tabKey(weight: 1.5)] + take(13))
        rows.append([symbolsPanelKey(weight: 1.75)] + take(11) + [returnKeyItem(weight: 1.75)])
        // The page keys sit where the letters' Shift keys are.
        rows.append([pageSwitchKey(weight: 2.25)] + take(10) + [pageSwitchKey(weight: 2.25)])
        rows.append(fullBottomRow(globe: globe))
        languageKey = nil
        padPlan = PadPlan(style: .full, units: 14.5, heights: [KeyboardMetrics.padNumberRowRatio, 1, 1, 1, 1],
                          indents: [0, 0, 0, 0, globe ?? 0], globeWidth: globe)
    }

    // MARK: 注音

    private func buildPadBopomofo(_ style: KeyboardMetrics.PadStyle, globe: CGFloat?) {
        let symbolRows = Bopomofo.rows.map { $0.map { bopomofoKey($0) } }
        let traits = session.inputTraits
        switch style {
        case .standard:
            // 12.5 units: each row of symbols half a key right of the one above,
            // like the keys they sit on.
            rows.append(symbolRows[0] + [deleteKey(weight: 1.5)])
            rows.append(symbolRows[1] + [returnKeyItem(weight: 2)])
            rows.append(symbolRows[2] + [padSymbolKey(traits.comma, shifted: localizedSymbol("!"), weight: 1.5, id: "comma")])
            rows.append(symbolRows[3] + [padSymbolKey(traits.period, shifted: localizedSymbol("?"), id: "period")])
            let fixed: CGFloat = 1.5 + 1 + 1 + 1.5 + 1
            rows.append([pageToggleKey(weight: 1.5), emojiKeyItem(weight: 1), spaceKeyItem(weight: 12.5 - (globe ?? 0) - fixed),
                         languageKeyItem(weight: 1), pageToggleKey(weight: 1.5), dismissKey(weight: 1)])
            padPlan = PadPlan(style: .standard, units: 12.5, heights: [1, 1, 1, 1, 1],
                              indents: [0, 0.5, 1, 1.5, globe ?? 0], globeWidth: globe)
        case .full:
            // 大千 is printed on hardware keys: the symbols take the number,
            // letter and punctuation keys they sit on, and ，。？ the Shift of ㄝㄡㄥ.
            let table = fullSymbolTable()
            rows.append([fullSymbolKey("`", table)] + symbolRows[0] + [fullSymbolKey("=", table), deleteKey(weight: 1.5)])
            rows.append([tabKey(weight: 1.5)] + symbolRows[1] + "[]\\".map { fullSymbolKey($0, table) })
            rows.append([languageKeyItem(weight: 1.75)] + symbolRows[2] + [fullSymbolKey("'", table), returnKeyItem(weight: 1.75)])
            let shiftedPunctuation: [Character: String] = ["ㄝ": traits.comma, "ㄡ": traits.period, "ㄥ": localizedSymbol("?")]
            for (key, _) in symbolRows[3] {
                guard let symbol = key.accessibilityIdentifier?.last, let punctuation = shiftedPunctuation[symbol] else { continue }
                let action = key.action
                key.hint = punctuation
                key.alternateTitle = punctuation
                key.alternateAction = { [weak self] in self?.typePadSymbol(punctuation) }
                key.action = { [weak self] in
                    guard let self else { return }
                    guard self.shifted else { action?(); return }
                    if !self.capsLocked { self.shifted = false; self.updateKeyLabels() }
                    self.typePadSymbol(punctuation)
                }
                padShiftedKeys.append(key)
            }
            rows.append([padShift(weight: 2.25, isKorean: false)] + symbolRows[3] + [padShift(weight: 2.25, isKorean: false, right: true)])
            rows.append(fullBottomRow(globe: globe))
            padPlan = PadPlan(style: .full, units: 14.5, heights: [1, 1, 1, 1, 1],
                              indents: [0, 0, 0, 0, globe ?? 0], globeWidth: globe)
        }
    }

    // MARK: Layout

    /// Frames for the iPad rows, and the globe's place before the bottom row.
    func padFrames(_ plan: PadPlan, metrics: KeyboardMetrics) -> (rows: [[CGRect]], globe: CGRect?) {
        let frames = rows.enumerated().map { index, row in
            metrics.padRowFrames(row: index, heights: plan.heights, indent: plan.indents[index],
                                 weights: row.map(\.1), units: plan.units)
        }
        let globe = plan.globeWidth.map {
            metrics.padRowFrames(row: rows.count - 1, heights: plan.heights, indent: 0, weights: [$0], units: plan.units)[0]
        }
        return (frames, globe)
    }
}
