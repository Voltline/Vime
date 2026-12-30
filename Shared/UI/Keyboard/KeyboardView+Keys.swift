import VimeCore
import UIKit

// Key rows: building each page, layout and touch regions, and key actions.
extension KeyboardView {
    func shouldConvertNumber(_ text: String) -> Bool {
        session.inputTraits.convertsNumbers && keyboardType == .default && preferences.japaneseNumberForms
            && !text.isEmpty && text.allSatisfy { $0.isASCII && $0.isNumber }
    }
    func composesNumberPageInput(_ text: String) -> Bool {
        if session.acceptsCompositionSymbol(text) { return true }
        if shouldConvertNumber(text) { return true }
        let mark = session.markedText?.text ?? ""
        let numeric = !mark.isEmpty && mark.allSatisfy { "0123456789０１２３４５６７８９.．".contains($0) }
        return session.isComposing && !numeric && session.inputTraits.compositionInputSymbols.contains(text)
    }

    /// The ABC key's title on the number pages and in the symbol panel.
    static func backKeyFont(compact: Bool, scale: CGFloat) -> UIFont {
        .systemFont(ofSize: compact ? 14 : 16 * scale, weight: .medium)
    }

    func layoutKeyGrid(metrics: KeyboardMetrics) {
        let scale = metrics.scale
        let pad = padPlan.map { padFrames($0, metrics: metrics) }
        padGlobeFrame = pad?.globe
        keysContainer.pullDownSymbols = padPlan != nil
        let customFrames = customRowsActive != nil ? customKeyFrames(metrics: metrics) : []
        for (rowIndex, row) in rows.enumerated() {
            for (column, pair) in row.enumerated() {
                if let pad {
                    pair.0.frame = pad.rows[rowIndex][column]
                    layoutPadKey(pair.0, bottomRow: rowIndex == rows.count - 1)
                    continue
                }
                if flickGridActive {
                    pair.0.frame = metrics.kanaFrame(row: rowIndex, column: column, rows: pair.0 === returnKey ? 2 : 1)
                } else if bopomofoActive {
                    pair.0.frame = metrics.bopomofoFrame(row: rowIndex, column: column, count: row.count)
                    if rowIndex == rows.count - 1, let widths = bottomRowWidths {
                        let custom = metrics.bottomFrame(column: column, middle: widths)
                        pair.0.frame.origin.x = custom.minX; pair.0.frame.size.width = custom.width
                    }
                } else if rowIndex == rows.count - 1, let widths = bottomRowWidths {
                    pair.0.frame = metrics.bottomFrame(column: column, middle: widths)
                } else if rowIndex < customFrames.count {
                    pair.0.frame = customFrames[rowIndex][column]
                } else if customRowsActive != nil {
                    // However many custom rows there are, the bottom row keeps its place.
                    pair.0.frame = metrics.frame(row: 3, column: column, bottomKeys: row.count)
                } else if padGridActive {
                    pair.0.frame = metrics.numberPadFrame(row: rowIndex, column: column + (rowIndex < 3 ? 1 : 0), equalColumns: usesNumberPad)
                } else {
                    pair.0.frame = metrics.frame(row: rowIndex, column: column, letters: page == .letters,
                                                prolonged: rowIndex == 1 && row.count == 10, bottomKeys: row.count)
                }
                pair.0.frame = oneHandedFrame(pair.0.frame)
                pair.0.layer.cornerRadius = KeyboardKey.baseCornerRadius * scale
                // Compact phone keys are shorter despite the wider viewport.
                // Typography follows their height rather than landscape width.
                let textScale = compact ? scale : min(scale, metrics.keyHeight / 46.5)
                let bottomRow = rowIndex == rows.count - 1
                var fontSize: CGFloat = compact ? (bottomRow ? 13 : 18)
                    : (bottomRow ? 15 : 21) * textScale
                if bopomofoActive && !bottomRow { fontSize = compact ? 16 : 19 * textScale }
                if padGridActive {
                    let isDigit = Int(pair.0.title(for: .normal) ?? "") != nil
                        || (chineseNineKeyActive && letterKeys.contains { $0 === pair.0 })
                    fontSize = compact ? (isDigit ? 18 : rowIndex == 3 ? 13 : 15)
                        : (isDigit ? 20 : rowIndex == 3 ? 14 : 16) * textScale
                    pair.0.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: compact ? 16 : 18 * textScale),
                        forImageIn: .normal)
                }
                if flickGridActive {
                    let kana = koreanTenKeyActive ? letterKeys.contains { $0 === pair.0 }
                        : pair.0.flickOutputs != nil && pair.0.title(for: .normal)?.count == 1
                    fontSize = compact ? (kana ? 20 : 14) : (kana ? 23 : 16) * textScale
                    pair.0.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: compact ? 16 : 18 * textScale),
                        forImageIn: .normal)
                }
                pair.0.hintLabel.font = .systemFont(ofSize: compact ? 8 : 9 * textScale)
                // Every ABC key back to the letters reads alike (KeyboardSymbolPanel too).
                pair.0.titleLabel?.font = pair.0 === numberBackKey
                    ? Self.backKeyFont(compact: compact, scale: textScale) : .systemFont(ofSize: fontSize)
                pair.0.applySkinMetrics(size: fontSize, scale: textScale)
                // An imported font takes priority over the skin's own font style.
                if KeyboardCustomFonts.shared.face(for: .keys) != nil {
                    let size = pair.0 === numberBackKey ? (compact ? 14 : 16 * textScale)
                        : pair.0.hasSkinArtwork ? min(fontSize, 18 * textScale) : fontSize
                    pair.0.titleLabel?.font = KeyboardCustomFonts.shared.font(.keys, size: size)
                }
                if cangjieActive {
                    CangjieKeycapView.updateMetrics(on: pair.0, scale: textScale, compact: compact)
                }
            }
        }
        if padGridActive, let rail = usesNumberPad ? numberSymbolRail : syllableRail {
            let top = metrics.numberPadFrame(row: 0, column: 0, equalColumns: usesNumberPad)
            let bottom = metrics.numberPadFrame(row: 2, column: 0, equalColumns: usesNumberPad)
            rail.frame = oneHandedFrame(top.union(bottom))
            rail.scale = scale
            rail.layoutIfNeeded()
        }
        updateTouchBounds(metrics: metrics)
        if let key = rows.flatMap({ $0 }).first(where: { $0.0.isDelete })?.0 {
            // The track covers the key and reaches one key height above it,
            // into the toolbar when the key sits on the top row.
            let top = max(4 * scale, key.frame.minY - metrics.keyHeight - 8 * scale)
            let left = max(0, key.frame.maxX - 240 * scale)
            deletePrompt.keySize = key.frame.size
            deletePrompt.frame = CGRect(x: left, y: top, width: key.frame.maxX - left, height: key.frame.maxY - top)
        }
    }

    /// iPad keys: type sized to the key, which is taller than any phone key.
    private func layoutPadKey(_ key: KeyboardKey, bottomRow: Bool) {
        let height = key.frame.height
        let textScale = min(1.3, height / 46.5)
        key.layer.cornerRadius = KeyboardKey.baseCornerRadius * min(1.3, max(1, height / 46.5))
        let isLetter = letterKeys.contains { $0 === key }
        // Labels follow the key height, from a 56 pt mini key to a 76 pt 13" one.
        let utilitySize = min(21, max(17, height * 0.29))
        let fontSize: CGFloat
        if key === numberBackKey || bottomRow || key.isUtility || key === returnKey { fontSize = utilitySize }
        else if bopomofoActive && isLetter { fontSize = min(28, height * 0.44) }
        else if key.hint != nil && !isLetter { fontSize = min(26, height * 0.39) }
        else { fontSize = min(30, height * 0.44) }
        key.hintLabel.font = .systemFont(ofSize: min(16, max(12, height * 0.22)))
        key.titleLabel?.font = key === numberBackKey || key === returnKey
            ? .systemFont(ofSize: fontSize, weight: .medium) : .systemFont(ofSize: fontSize)
        key.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: utilitySize + 2), forImageIn: .normal)
        key.applySkinMetrics(size: fontSize, scale: textScale)
        if cangjieActive { CangjieKeycapView.updateMetrics(on: key, scale: textScale, compact: false) }
    }

    func updateTouchBounds(metrics: KeyboardMetrics) {
        var regions: [KeyboardTouchSurface.Region] = []
        let area = oneHandedKeyArea
        for (rowIndex, row) in rows.enumerated() {
            guard let first = row.first?.0 else { continue }
            let top = rowIndex == 0
                ? metrics.headerHeight
                : (rows[rowIndex - 1][0].0.frame.maxY + first.frame.minY) / 2
            let bottom = rowIndex == rows.count - 1
                ? bounds.height
                : (first.frame.maxY + rows[rowIndex + 1][0].0.frame.minY) / 2
            for (column, pair) in row.enumerated() {
                let key = pair.0
                // Boundaries lie in the gaps, never inside a painted key. This
                // respects wide utility keys as well as staggered letter rows.
                let leading = padGridActive && rowIndex < 3
                    ? (oneHandedFrame(metrics.numberPadFrame(row: rowIndex, column: 0, equalColumns: usesNumberPad)).maxX + first.frame.minX) / 2 : area.lowerBound
                let left = column == 0 ? leading : (row[column - 1].0.frame.maxX + key.frame.minX) / 2
                var right = column == row.count - 1 ? area.upperBound : (key.frame.maxX + row[column + 1].0.frame.minX) / 2
                var bottom = bottom
                // The flick pad's 確定 spans two rows: it owns the rest of the
                // column, and the row beside its lower half stops at the gap.
                if flickGridActive, let tall = returnKey {
                    if key === tall { bottom = bounds.height }
                    else if column == row.count - 1, tall.frame.minX > key.frame.maxX, tall.frame.maxY > key.frame.minY {
                        right = (key.frame.maxX + tall.frame.minX) / 2
                    }
                }
                key.touchBounds = CGRect(x: left - key.frame.minX, y: top - key.frame.minY,
                                         width: right - left, height: bottom - top)
                regions.append(.init(key: key, body: key.frame,
                                     cell: CGRect(x: left, y: top, width: right - left, height: bottom - top)))
            }
        }
        keysContainer.regions = regions
        keysContainer.scale = metrics.scale
    }

    static func numberPadTitle(_ value: String) -> String {
        switch value {
        case "空格": String(localized: "空格")
        case "符号": String(localized: "符号")
        case "换行": String(localized: "换行")
        default: value
        }
    }

    func key(_ title: String, utility: Bool = false, weight: CGFloat = 1, action: @escaping () -> Void) -> (KeyboardKey, CGFloat) {
        let button = KeyboardKey(title: title)
        button.previewContainer = previewOverlay
        button.action = action
        let style: KeyboardHaptics.Style = utility ? .utility : .letter
        button.feedback = { [weak self] in self?.playFeedback(style) }
        button.onAlternateActivate = { [weak self] in self?.playFeedback(.tick) }
        if utility {
            button.isUtility = true
            button.fillColor = KeyboardPalette.utility
            button.titleLabel?.font = .systemFont(ofSize: 16)
            // VoiceOver would read the page key "123" as a number.
            if title == "123" { button.accessibilityLabel = String(localized: "数字") }
        }
        keysContainer.addSubview(button)
        return (button, weight)
    }

    func symbol(_ name: String, label: String, weight: CGFloat, action: @escaping () -> Void) -> (KeyboardKey, CGFloat) {
        let button = KeyboardKey(symbol: name)
        button.previewContainer = previewOverlay
        button.accessibilityLabel = label
        button.isUtility = true
        button.fillColor = KeyboardPalette.utility
        button.action = action
        button.feedback = { [weak self] in self?.playFeedback(.utility) }
        keysContainer.addSubview(button)
        return (button, weight)
    }

    func rebuildKeys() {
        rebuildingKeys = true
        defer { rebuildingKeys = false; invalidateKeyGrid(); animateRebuild() }
        keysContainer.cancelAllPresses()
        keysContainer.regions = []
        for row in rows { for (button, _) in row { button.stopTracking(); button.removeFromSuperview() } }
        rows = []
        letterKeys = []
        customRowsActive = nil
        customTextKeys = []
        shiftKey = nil
        spaceKey = nil
        languageKey = nil
        returnKey = nil
        numberBackKey = nil
        nineKeyBreakKey = nil
        punctuationKey = nil
        bottomRowWidths = nil
        kanaLayoutActive = usesKanaLayout
        chineseNineKeyActive = usesChineseNineKey
        koreanLayoutActive = usesKoreanLayout
        koreanTenKeyActive = usesKoreanTenKey
        shuangpinActive = wantedShuangpin
        bopomofoActive = usesBopomofo
        shapeLayoutActive = usesShapeLayout
        shuangpinHints = shuangpinActive?.keyHints
        kanaToggle = nil
        padPlan = nil
        padShiftKey = nil
        padShiftedKeys = []
        padGlobeFrame = nil
        if let style = padRowsStyle(for: wantedPadStyle) {
            buildPadRows(style)
            applyKeySkins(); updateKeyLabels(); refresh(); setNeedsLayout(); return
        }
        if kanaLayoutActive {
            buildKanaKeys()
            applyKeySkins(); updateKeyLabels(); refresh(); setNeedsLayout(); return
        }
        if koreanTenKeyActive {
            buildCheonjiinKeys()
            applyKeySkins(); updateKeyLabels(); refresh(); setNeedsLayout(); return
        }
        if chineseNineKeyActive {
            buildChineseNineKeys()
            applyKeySkins(); updateKeyLabels(); refresh(); setNeedsLayout(); return
        }
        if let custom = customKeyboardLayout {
            buildCustomRows(custom)
        } else if page == .letters && bopomofoActive {
            buildBopomofoRows()
        } else if page == .letters {
            let isKorean = koreanLayoutActive
            for letters in ["qwertyuiop", "asdfghjkl", "zxcvbnm"] {
                var row: [(KeyboardKey, CGFloat)] = []
                if letters == "zxcvbnm" {
                    let shiftLabel = isKorean ? String(localized: "切换双辅音") : String(localized: "切换大小写")
                    let shift = symbol("shift", label: shiftLabel, weight: 1.35) { [weak self] in self?.shift() }
                    shift.0.accessibilityIdentifier = "vime.key.shift"
                    shiftKey = shift.0
                    row.append(shift)
                }
                for character in letters {
                    let item = letterKey(character, isKorean: isKorean)
                    letterKeys.append(item.0)
                    row.append(item)
                }
                if letters == "zxcvbnm" { row.append(deleteKey(weight: 1.35)) }
                if letters == "asdfghjkl" { lettersRowHasProlongedKey = false }
                if letters == "asdfghjkl", shuangpinActive?.usesSemicolon == true {
                    // 微软 and 搜狗 双拼 type ing on the semicolon, at the row's end as on a
                    // computer keyboard; the row then lays out like the one with ー.
                    lettersRowHasProlongedKey = true
                    row.append(shuangpinSemicolonKey())
                } else if letters == "asdfghjkl", let prolongedInput = session.inputTraits.prolongedInput {
                    lettersRowHasProlongedKey = true
                    let prolonged = key(prolongedInput) { [weak self] in
                        guard let self else { return }
                        self.apply(self.session.perform(.type(prolongedInput)))
                    }
                    prolonged.0.accessibilityLabel = String(localized: "长音符号")
                    prolonged.0.accessibilityIdentifier = "vime.key.prolonged"
                    row.append(prolonged)
                }
                rows.append(row)
            }
        } else if page == .numbers && preferences.nineKeyNumbers {
            if numberSymbolRail == nil {
                let rail = KeyboardNumberSymbolRail()
                rail.onSelect = { [weak self] symbol in
                    guard let self, self.usesNumberPad, self.panel == .keyboard else { return }
                    self.playFeedback()
                    if self.composesNumberPageInput(symbol) { self.apply(self.session.perform(.type(symbol))) }
                    else { self.insertSymbol(symbol) }
                }
                rail.onEdit = { [weak self] in
                    guard let self, self.panel == .keyboard, self.usesNumberPad else { return }
                    self.stopInteractions()
                    self.onOpenNumberSymbolSettings?()
                }
                numberSymbolRail = rail
                addSubview(rail)
            }
            numberSymbolRail?.present(preferences.numberSymbols)
            let values = [["1", "2", "3", "删除"],
                          ["4", "5", "6", "空格"],
                          ["7", "8", "9", "表情"],
                          ["ABC", "符号", "0", ".", "换行"]]
            for (r, values) in values.enumerated() {
                rows.append(values.map { value in
                    if value == "删除" { return deleteKey(weight: 1) }
                    if value == "表情" {
                        let item = symbol("face.smiling", label: String(localized: "表情"), weight: 1) { [weak self] in self?.tapEmojiKey() }
                        item.0.accessibilityIdentifier = "vime.number.emoji"
                        return item
                    }
                    // Values are stable key IDs (also accessibility IDs); titles are localized.
                    let item = key(Self.numberPadTitle(value), utility: ["ABC", "符号", "空格", "换行"].contains(value)) { [weak self] in
                        guard let self else { return }
                        switch value {
                        case "ABC": self.page = .letters; self.rebuildKeys(); self.updateAutoCapitalization()
                        case "空格": self.apply(self.session.perform(.literal(" ")))
                        case "符号": self.openSymbolPanel(mode: .symbols)
                        case "换行": self.returnTapped()
                        default:
                            let composes = self.composesNumberPageInput(value)
                            if composes { self.apply(self.session.perform(.type(value))) } else { self.insertSymbol(value) }
                        }
                    }
                    item.0.accessibilityIdentifier = "vime.number." + value
                    if value == "ABC" {
                        numberBackKey = item.0
                        if prefersKanaLayout { item.0.setTitle("かな", for: .normal); item.0.accessibilityLabel = "かな" }
                        else { item.0.accessibilityLabel = String(localized: "字母") }
                    }
                    if r == 3 && value == "换行" {
                        returnKey = item.0; item.0.accessibilityIdentifier = "vime.key.return"
                        configureReturnHold(item.0)
                    }
                    if value == "空格" {
                        spaceKey = item.0; item.0.accessibilityIdentifier = "vime.key.space"
                    }
                    return item
                })
            }
            applyKeySkins(); refresh(); setNeedsLayout(); return
        } else {
            // Digits and common symbols like the system's Chinese keyboard;
            // Chinese ends on its own punctuation, and ' separates syllables.
            // The third row always holds seven keys.
            let punctuation: [String]
            switch session.inputTraits.language {
            case .chinese:
                punctuation = ["。", "，", "、", "？", "！", ".", "'"]
            case .japanese:
                punctuation = japaneseMarks(["。", "、", "？", "！", "'", "ー", "・"])
            case .korean, .english:
                punctuation = [".", ",", "?", "!", "'", "-", "~"]
            }
            let values = page == .numbers
                ? [Array("1234567890").map(String.init), ["-", "/", ":", "~", "(", ")", "…", "@", "“", "”"], punctuation]
                : [["[", "]", "{", "}", "#", "%", "^", "*", "+", "="], ["_", "\\", "|", ";", "<", ">", "¥", "$", "€", "£"], ["「", "」", "『", "』", "&", "'", "\""]]
            for (index, values) in values.enumerated() {
                var row = values.map { value in
                    let item = key(value) { [weak self] in
                        guard let self else { return }
                        if self.composesNumberPageInput(value) {
                            self.apply(self.session.perform(.type(value)))
                        } else {
                            self.insertSymbol(value)
                        }
                    }
                    item.0.titleLabel?.font = .systemFont(ofSize: 21)
                    let variants = SymbolVariants.options(for: value)
                    if !variants.isEmpty {
                        item.0.holdOptions = { variants }
                        item.0.holdOptionAction = { [weak self] in self?.insertSymbol($0) }
                    }
                    return item
                }
                if index == 2 {
                    row.insert(key(page == .numbers ? "#+=" : "123", utility: true, weight: 1.4) { [weak self] in
                        guard let self else { return }
                        self.page = self.page == .numbers ? .symbols : .numbers
                        self.rebuildKeys()
                    }, at: 0)
                    row.append(deleteKey(weight: 1.4))
                }
                rows.append(row)
            }
        }
        var bottom = [pageToggleKey(weight: 1.25)]
        // The letters follow the user's bottom row; the number pages put 符号
        // right of the space bar, in the language key's place.
        let letterRow = Self.letterBottomRow(keyLayout.bottomRow, field: latinField)
        let middle = page == .letters ? letterRow : [.emoji, .space, .punctuation]
        for item in middle {
            switch item {
            case .emoji: bottom.append(emojiKeyItem(weight: 1))
            case .punctuation: bottom.append(punctuationKeyItem())
            case .space: bottom.append(spaceKeyItem(weight: 1))
            // The number and symbol pages leave the language switch to the letters.
            case .language: bottom.append(languageKeyItem(weight: 1))
            case .symbol(let text): bottom.append(customSymbolKeyItem(text))
            }
        }
        refreshPunctuationKey()
        bottomRowWidths = page == .letters && letterRow != KeyboardKeyLayout.defaultBottomRow
            ? middle.map(Self.bottomKeyWidth) : nil
        bottom.append(returnKeyItem(weight: 1.55))
        rows.append(bottom)
        applyKeySkins()
        updateKeyLabels()
        refresh()
        setNeedsLayout()
    }

    /// A letter key of the QWERTY plane: its letter (or jamo, or 仓颉 radical),
    /// the swipe symbol, and the 双拼 finals. `layout` gives the swipe
    /// symbols: the user's on the phone, the defaults on the iPad.
    func letterKey(_ character: Character, isKorean: Bool, layout: KeyboardKeyLayout? = nil) -> (KeyboardKey, CGFloat) {
        let value = String(character)
        let displayTitle: String
        if isKorean, let jamo = KoreanLayout.jamo(forQWERTY: character, shifted: shifted) {
            displayTitle = String(jamo)
        } else {
            displayTitle = value.uppercased()
        }
        let item = key(displayTitle) { [weak self] in
            guard let self else { return }
            KeyboardPerformance.record(.touchUpToType, since: self.keysContainer.releaseStartedAt)
            self.lastShiftTap = 0
            if self.session.inputTraits.language == .korean,
               let jamo = KoreanLayout.jamo(forQWERTY: character, shifted: self.shifted) {
                if self.shifted && !self.capsLocked { self.shifted = false; self.updateKeyLabels() }
                self.apply(self.session.perform(.type(String(jamo))))
                return
            }
            let upper = self.shifted && self.shiftTypesCapitals
            // Consume Shift first, so auto-capitalization decides the next letter.
            if self.shifted && !self.capsLocked { self.shifted = false; self.updateKeyLabels() }
            self.apply(self.session.perform(.type(upper ? value.uppercased() : value)))
        }
        item.0.showsPreview = previewsEnabled
        item.0.previewHold = previewHold
        item.0.accessibilityIdentifier = "vime.key." + value
        // Holding an English letter offers its accented forms; holding a
        // vowel in a pinyin layout offers its tones.
        item.0.holdOptions = { [weak self] in
            guard let self, !isKorean, self.shapeLayoutActive == nil else { return [] }
            let uppercase = self.shifted && self.shiftTypesCapitals
            if self.session.inputTraits.isEnglish { return LatinAccents.options(for: character, uppercase: uppercase) }
            if self.typesPinyinTones { return PinyinTones.options(for: character, uppercase: uppercase) }
            return []
        }
        item.0.holdOptionAction = { [weak self] letter in
            guard let self else { return }
            self.lastShiftTap = 0
            if self.shifted && !self.capsLocked { self.shifted = false; self.updateKeyLabels() }
            // A toned vowel is text, not part of a reading: what is being typed goes in first.
            self.apply(self.session.inputTraits.isEnglish ? self.session.perform(.type(letter)) : self.session.perform(.literal(letter)))
        }
        if isKorean, let baseJamo = KoreanLayout.jamo(forQWERTY: character, shifted: false),
           let activeJamo = KoreanLayout.jamo(forQWERTY: character, shifted: shifted) {
            item.0.correctionLetter = baseJamo
            item.0.accessibilityLabel = KoreanLayout.voiceOverLabel(for: activeJamo)
        } else if let shapeLayoutActive {
            CangjieKeycapView.configureKey(item.0, letter: character, roots: shapeLayoutActive.keyRoots)
        } else {
            item.0.correctionLetter = character
        }
        let swipeSymbol = swipeSymbol(for: value, layout: layout)
        item.0.hint = swipeSymbol
        item.0.footnote = cangjieActive ? nil : shuangpinHints?[character]
        item.0.alternateTitle = swipeSymbol
        // A letter whose swipe symbol was cleared takes no swipe, so an
        // upward tap still types the letter.
        item.0.alternateAction = swipeSymbol.map { symbol in { [weak self] in self?.insertSymbol(symbol) } }
        return item
    }

    /// Design widths of the bottom row's keys, as in the standard row; the space bar takes the rest.
    static func bottomKeyWidth(_ key: KeyboardKeyLayout.BottomKey) -> CGFloat? {
        switch key {
        case .space: nil
        case .language: 41.2
        case .emoji, .punctuation, .symbol: 36.8
        }
    }

    /// The user's bottom row for the letters. An email or web address field
    /// keeps the emoji key's place, which types @ or / there, and the
    /// punctuation key, which types the period, even when the user removed
    /// them: addresses need both.
    static func letterBottomRow(_ row: [KeyboardKeyLayout.BottomKey], field: LatinField?) -> [KeyboardKeyLayout.BottomKey] {
        guard field == .email || field == .url else { return row }
        var row = row
        if !row.contains(.punctuation) { row.insert(.punctuation, at: row.firstIndex(of: .space) ?? row.endIndex) }
        if !row.contains(.emoji), let punctuation = row.firstIndex(of: .punctuation) { row.insert(.emoji, at: punctuation) }
        return row
    }

    /// The key beside the space bar: the comma, swiping the period, on the
    /// letters; the period, swiping a hyphen, in address fields; 符号 on the
    /// number pages. English taps the period and swipes the comma
    /// (refreshPunctuationKey).
    func punctuationKeyItem() -> (KeyboardKey, CGFloat) {
        let address = latinField == .email || latinField == .url
        let comma = key(page == .letters ? (address ? "." : ",") : String(localized: "符号"), utility: page != .letters, weight: 1) { [weak self] in
            guard let self else { return }
            if self.page != .letters { self.openSymbolPanel(mode: .symbols); return }
            let traits = self.session.inputTraits
            self.apply(self.session.perform(.literal(address ? "." : (traits.isEnglish ? "." : traits.comma))))
        }
        comma.0.accessibilityIdentifier = page == .letters ? (address ? "vime.key.period" : "vime.key.comma") : "vime.key.symbols"
        comma.0.hint = page == .letters ? (address ? "-" : "°") : nil
        comma.0.alternateTitle = page == .letters ? (address ? "-" : session.inputTraits.period) : nil
        comma.0.alternateAction = { [weak self] in
            guard let self else { return }
            let traits = self.session.inputTraits
            self.apply(self.session.perform(.literal(address ? "-" : (traits.isEnglish ? "," : traits.period))))
        }
        punctuationKey = page == .letters && !address ? comma.0 : nil
        return comma
    }

    /// Where a field takes no emoji (email, web address, Latin only), the
    /// emoji key types the field's symbol: @ swiping _, or / swiping : in a
    /// web address.
    func fieldSymbolKeyItem(_ field: LatinField, weight: CGFloat) -> (KeyboardKey, CGFloat) {
        let (symbol, swipe) = field == .url ? ("/", ":") : ("@", "_")
        let item = key(symbol, weight: weight) { [weak self] in
            guard let self else { return }
            self.apply(self.session.perform(.literal(symbol)))
        }
        item.0.accessibilityIdentifier = "vime.key.field-symbol"
        item.0.accessibilityLabel = symbol
        item.0.hint = swipe
        item.0.alternateTitle = swipe
        item.0.alternateAction = { [weak self] in
            guard let self else { return }
            self.apply(self.session.perform(.literal(swipe)))
        }
        return item
    }

    /// A bottom-row key the user added; it types its text like a symbol-page key.
    func customSymbolKeyItem(_ text: String) -> (KeyboardKey, CGFloat) {
        let item = key(text) { [weak self] in self?.insertSymbol(text) }
        item.0.accessibilityLabel = text
        item.0.accessibilityIdentifier = "vime.key.symbol." + text
        return item
    }

    /// 123 on the letters, ABC (or かな) back from the number pages.
    func pageToggleKey(weight: CGFloat, title: String? = nil) -> (KeyboardKey, CGFloat) {
        let item = key(title ?? (page == .letters ? "123" : prefersKanaLayout ? "かな" : "ABC"), utility: true, weight: weight) { [weak self] in
            guard let self else { return }
            self.page = self.page == .letters ? .numbers : .letters
            self.rebuildKeys()
            // What was typed on the numbers (". ") decides the letters' Shift.
            self.updateAutoCapitalization()
        }
        // Back to the letters stands out like the number pad's return (refreshActionKeys).
        if page != .letters { numberBackKey = item.0 }
        // VoiceOver names ABC by what it does; `key` names 123.
        if title == nil, !prefersKanaLayout, page != .letters { item.0.accessibilityLabel = String(localized: "字母") }
        return item
    }

    func emojiKeyItem(weight: CGFloat) -> (KeyboardKey, CGFloat) {
        if let latinField { return fieldSymbolKeyItem(latinField, weight: weight) }
        let emoji = symbol("face.smiling", label: String(localized: "表情"), weight: weight) { [weak self] in self?.tapEmojiKey() }
        emoji.0.accessibilityIdentifier = "vime.key.emoji"
        return emoji
    }

    func spaceKeyItem(weight: CGFloat) -> (KeyboardKey, CGFloat) {
        let space = key("", weight: weight) { [weak self] in self?.space() }
        space.0.feedback = { [weak self] in self?.playFeedback(.utility) }
        space.0.accessibilityLabel = String(localized: "空格，转换候选")
        space.0.accessibilityIdentifier = "vime.key.space"
        spaceKey = space.0
        return space
    }

    /// The other language's edits. The refresh they cause would rebuild a
    /// pad that changes with the language (kana, nine-key, Korean) on its
    /// own; the caller rebuilds once after.
    func applyLanguageToggle() {
        invalidateEditingContext(keepingPairs: true)
        let edits = session.toggleEnglish()
        rebuildingKeys = true
        apply(edits)
        rebuildingKeys = false
    }

    /// A tap on any pad's language key (ABC on the kana and 천지인 pads):
    /// the other language, its keys, and Shift for where the caret is.
    func languageKeyTapped() {
        guard consumeLanguageSwitchGuardDecision().shouldToggleLanguage else { return }
        applyLanguageToggle()
        restoresLanguageAfterLatinField = false
        shifted = false
        capsLocked = false
        rebuildKeys()
        updateAutoCapitalization()
    }

    func languageKeyItem(weight: CGFloat) -> (KeyboardKey, CGFloat) {
        let language = key("", weight: weight) { [weak self] in self?.languageKeyTapped() }
        language.0.feedback = { [weak self] in self?.playFeedback(.utility) }
        language.0.setImage(languageGlyph(session.inputTraits), for: .normal)
        languageKey = language.0
        language.0.accessibilityLabel = session.inputTraits.languageSwitchAccessibilityLabel
        language.0.accessibilityIdentifier = "vime.key.language"
        configureQuickSwitch(language.0)
        return language
    }

    func returnKeyItem(weight: CGFloat) -> (KeyboardKey, CGFloat) {
        let enter = key(String(localized: "换行"), weight: weight) { [weak self] in self?.returnTapped() }
        enter.0.feedback = { [weak self] in self?.playFeedback(.utility) }
        enter.0.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
        enter.0.fillColor = KeyboardPalette.utility
        enter.0.setTitleColor(.label, for: .normal)
        enter.0.accessibilityIdentifier = "vime.key.return"
        configureReturnHold(enter.0)
        returnKey = enter.0
        return enter
    }

    /// Return on any pad. A host that clears its field after Send may not
    /// report it, so the key's accent is checked again a moment later.
    func returnTapped() {
        kanaToggle = nil
        apply(session.perform(.enter))
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    /// Holding a Send key starts a new line instead of sending: what is being
    /// typed goes in, then a carriage return, which chat apps that send on a
    /// line feed let through as a line break.
    func configureReturnHold(_ key: KeyboardKey) {
        key.holdAccessibilityName = String(localized: "换行")
        key.holdAction = { [weak self] in
            guard let self, self.returnKeyType == .send else { return false }
            self.insertLineBreak()
            return true
        }
    }

    func insertLineBreak() {
        let edits = session.perform(.confirmAll)
        session.invalidateLearningFeedback()
        session.reset()
        apply(edits + [.insert("\r")])
    }

    func deleteKey(weight: CGFloat) -> (KeyboardKey, CGFloat) {
        let item = symbol("delete.left", label: String(localized: "删除"), weight: weight) { [weak self] in
            guard let self else { return }
            guard self.hasDeletableContent else {
                // An empty field still gets the delete: QQ and other apps
                // remove a quoted reply or a mention chip on it.
                self.apply([.deleteBackward])
                return
            }
            self.recordCalibrationBackspace()
            self.kanaToggle = nil
            if self.undoContractionFix() { return }
            if self.glideCommit != nil, self.deleteGlideWord() { return }
            if self.deleteEmptyAutoPair() { return }
            self.apply(self.session.perform(.backspace))
        }
        item.0.accessibilityIdentifier = "vime.key.delete"
        item.0.repeats = true
        item.0.isDelete = true
        item.0.canRepeat = { [weak self] in self?.hasDeletableContent ?? false }
        item.0.repeatFeedback = { [weak self] in self?.playFeedback(.repeatDelete) }
        item.0.wordRepeatAction = { [weak self] in self?.deleteWordBackward() }
        return item
    }

    func deleteWordBackward() {
        guard hasDeletableContent else { return }
        kanaToggle = nil
        if (session as? ChineseInputSession)?.hasPendingGlide == true {
            apply(session.perform(.backspace))
            return
        }
        if session.isComposing {
            var edits = session.perform(.backspace)
            if session.isComposing { edits += session.perform(.backspace) }
            apply(edits)
            return
        }
        // One host backspace consumes the entire selection. Counting a
        // word from the left context would then delete unrelated text.
        if selectedTextProvider?()?.isEmpty == false || learningContextProvider?()?.hasSelection == true {
            apply(session.perform(.backspace))
            return
        }
        let before = session.leftContextProvider?() ?? ""
        let count = KeyboardTextNavigation.trailingWordDeletionCount(in: before)
        guard count > 1 else {
            apply(session.perform(.backspace))
            return
        }
        session.noteDeletedBackward(count: count)
        session.invalidateLearningFeedback()
        session.dismissSuggestions()
        apply(Array(repeating: .deleteBackward, count: count))
    }

    /// 、 and 。 as the Japanese punctuation style types them: the session
    /// maps both, so a key shows the mark it types (，． style: ，．).
    func japaneseMarks(_ values: [String]) -> [String] {
        let traits = session.inputTraits
        return values.map { $0 == "、" ? traits.comma : $0 == "。" ? traits.period : $0 }
    }

    /// One step of the delete key's stepwise swipe: `count` below zero
    /// deletes that many characters, above zero gives back that many of
    /// them, the latest first. A swipe begun on a composition steps through
    /// its keys only and leaves the host's text alone, as the line-clearing
    /// swipe does.
    func stepDelete(_ count: Int) {
        if count < 0 {
            for _ in 0 ..< -count {
                guard hasDeletableContent else { break }
                kanaToggle = nil
                if let keys = deleteStepsKeys {
                    if (session as? ChineseInputSession)?.hasPendingGlide == true {
                        // Cancel a pending gesture, never a character in the host.
                        apply(session.perform(.backspace))
                        continue
                    }
                    guard !keys.isEmpty, session.isComposing else { break }
                    let edits = session.perform(.backspace)
                    let after = session.raw
                    let taken: String
                    if after.count < keys.count, keys.hasPrefix(after) {
                        // A decoded glide can disappear in a single backspace.
                        taken = String(keys.dropFirst(after.count))
                        deleteStepsKeys = after
                    } else if session is ChineseInputSession, after.count < keys.count {
                        // With a middle caret the removed key is not the last.
                        let head = keys.commonPrefix(with: after).count
                        let tail = after.count - head
                        guard keys.hasSuffix(after.suffix(tail)) else { apply(edits); break }
                        taken = String(keys.dropFirst(head).dropLast(tail))
                        deleteStepsKeys = after
                    } else if session is ChineseInputSession, !session.candidatesAreCurrent {
                        // Rime queues ordinary end-of-input backspaces.
                        taken = String(keys.suffix(1))
                        deleteStepsKeys = String(keys.dropLast())
                    } else if session is ChineseInputSession {
                        apply(edits)
                        break
                    } else {
                        taken = ""
                    }
                    deleteStepsTaken.append(.keys(taken))
                    apply(edits)
                } else {
                    // Backspace takes the whole selection before any prefix.
                    // A delayed proxy can repeat the same selection.
                    let removed: String
                    if let selection = selectedTextProvider?(), !selection.isEmpty {
                        guard deleteStepsTaken.isEmpty else { break }
                        removed = selection
                    } else {
                        guard let last = session.leftContextProvider?()?.last else { break }
                        removed = String(last)
                    }
                    deleteStepsTaken.append(.text(removed))
                    session.noteDeletedBackward(count: removed.count)
                    apply([.deleteBackward])
                }
                playFeedback(.repeatDelete)
            }
        } else {
            for _ in 0 ..< count {
                if deleteStepsKeys == nil, selectedTextProvider?()?.isEmpty == false { break }
                guard let item = deleteStepsTaken.popLast() else { break }
                switch item {
                case .keys(let keys):
                    if !keys.isEmpty { apply(session.perform(.type(keys))) }
                    if let remaining = deleteStepsKeys, session.raw.count == remaining.count + keys.count {
                        deleteStepsKeys = session.raw
                    } else {
                        deleteStepsKeys?.append(contentsOf: keys)
                    }
                case .text(let text): apply(session.perform(.literal(restorable(text))))
                }
                playFeedback(.cursorTick)
            }
        }
        deletePrompt.stepsCaption = deleteStepsHint
    }

    /// Text the stepwise swipe gives back. A field whose return key sends
    /// (or searches, goes…) takes a line feed as that key, so a restored line
    /// break goes in as a carriage return, as holding Send does.
    func restorable(_ text: String) -> String {
        guard returnKeyType != .default, text.contains(where: \.isNewline) else { return text }
        return String(text.map { $0.isNewline ? "\r" : $0 })
    }

    /// The text the stepwise swipe has taken so far, as the document read it.
    var deleteStepsHint: String {
        let taken = deleteStepsTaken.reversed().map { item -> String in
            switch item { case .keys(let keys): keys; case .text(let text): text }
        }.joined()
        guard !taken.isEmpty else { return String(localized: "左右滑动逐字删除") }
        let shown = taken.count > 12 ? String(taken.prefix(12)) + "…" : taken
        return String(localized: "删除 \(shown)")
    }

    var hasDeletableContent: Bool {
        hasCompositionToDelete || (deletionAvailabilityProvider?() ?? true)
    }

    var hasCompositionToDelete: Bool {
        session.isComposing || (session as? ChineseInputSession)?.hasPendingGlide == true
    }

    static let bracketPairs: [String: String] = [
        "(": ")", "（": "）", "[": "]", "［": "］", "{": "}", "｛": "｝",
        "“": "”", "‘": "’", "「": "」", "『": "』", "【": "】", "〔": "〕", "〈": "〉", "《": "》",
        "〖": "〗", "〘": "〙", "〚": "〛", "⌈": "⌉", "⌊": "⌋", "⟨": "⟩"
    ]

    func insertSymbol(_ text: String) {
        if session.acceptsCompositionSymbol(text) {
            apply(session.perform(.type(text))); return
        }
        if stepOverAutoClosing(text) { return }
        guard preferences.autoPairBrackets, let closing = Self.bracketPairs[text] else {
            apply(session.perform(.literal(text))); return
        }
        insertAutoPair(opening: text, closing: closing)
    }

    /// Types both marks with the caret between them, and remembers the pair
    /// so its closing mark can be typed over or deleted with the opening.
    func insertAutoPair(opening: String, closing: String) {
        let edits = session.perform(.confirmAll)
        session.invalidateLearningFeedback()
        session.reset()
        apply(edits + [.insertPair(opening: opening, closing: closing)])
        if let before = learningContextProvider?()?.before, before.hasSuffix(opening) {
            autoPairs.append((closing, String(before.suffix(8))))
            if autoPairs.count > 16 { autoPairs.removeFirst() }
        }
    }

    /// The innermost remembered pair the caret may still be inside, or nil;
    /// pairs whose opening is gone from the text before the caret are forgotten.
    private func currentAutoPair() -> (pair: (closing: String, tail: String), before: String, after: String)? {
        guard !autoPairs.isEmpty, let context = learningContextProvider?(), !context.hasSelection,
              let before = context.before else { autoPairs.removeAll(); return nil }
        while let last = autoPairs.last, !before.contains(last.tail) { autoPairs.removeLast() }
        guard let last = autoPairs.last else { return nil }
        return (last, before, context.after ?? "")
    }

    /// Typing the closing mark of a pair the keyboard closed, with that mark
    /// right after the caret, steps over it instead of adding another.
    func stepOverAutoClosing(_ text: String) -> Bool {
        guard autoPairs.last?.closing == text, let current = currentAutoPair(),
              current.pair.closing == text, current.after.hasPrefix(text) else { return false }
        autoPairs.removeLast()
        let edits = session.perform(.confirmAll)
        session.invalidateLearningFeedback()
        session.reset()
        // A zero move first: the host lays out the caret's text for each move.
        apply(edits + [.moveCursor(horizontal: 0, vertical: 0), .moveCursor(horizontal: text.count, vertical: 0)])
        return true
    }

    /// Delete right after the opening of a pair the keyboard closed, with
    /// nothing typed inside, removes both marks.
    func deleteEmptyAutoPair() -> Bool {
        guard !session.isComposing, !autoPairs.isEmpty, let current = currentAutoPair(),
              current.before.hasSuffix(current.pair.tail), current.after.hasPrefix(current.pair.closing) else { return false }
        let closing = current.pair.closing
        autoPairs.removeLast()
        apply([.moveCursor(horizontal: 0, vertical: 0), .moveCursor(horizontal: closing.count, vertical: 0), .deleteBackward, .deleteBackward])
        return true
    }

    var returnTitle: String {
        switch returnKeyType {
        case .send: String(localized: "发送")
        case .search, .google, .yahoo: String(localized: "搜索")
        case .go: String(localized: "前往")
        case .done: String(localized: "完成")
        case .next: String(localized: "下一项")
        case .join: String(localized: "加入")
        case .route: String(localized: "路线")
        case .continue: String(localized: "继续")
        default: String(localized: "换行")
        }
    }

    /// The key beside the space: English taps the ASCII period, which it
    /// uses more, and swipes the comma; the other languages the reverse.
    func refreshPunctuationKey() {
        guard let key = punctuationKey else { return }
        let traits = session.inputTraits
        let title = traits.isEnglish ? "." : ","
        guard key.title(for: .normal) != title else { return }
        key.setTitle(title, for: .normal)
        key.accessibilityLabel = title
        key.hint = traits.isEnglish ? "," : "°"
        key.alternateTitle = traits.isEnglish ? "," : traits.period
    }

    /// Letters read lowercase until Shift makes them capitals, as Apple's do:
    /// always on the iPad, and in English on the iPhone, whose other
    /// languages keep capital keycaps.
    func refreshLetterCase() {
        guard page == .letters, !koreanLayoutActive, !cangjieActive, !bopomofoActive else { return }
        // 双拼 keycaps carry their own titles on the phone.
        guard padPlan != nil || shuangpinActive == nil else { return }
        let lowercase = padPlan != nil || session.inputTraits.isEnglish
        let upper = !lowercase || (shifted && shiftTypesCapitals)
        guard displayedUppercase != upper else { return }
        displayedUppercase = upper
        for key in letterKeys {
            guard let id = key.accessibilityIdentifier, id.hasPrefix("vime.key.") else { continue }
            let letter = String(id.dropFirst("vime.key.".count))
            let title = upper ? letter.uppercased() : letter
            if key.title(for: .normal) != title { key.setTitle(title, for: .normal) }
        }
    }

    func updateKeyLabels() {
        let active = shifted
        let locked = capsLocked && shiftTypesCapitals
        for shiftKey in [shiftKey, padShiftKey] {
            shiftKey?.setImage(UIImage(systemName: locked ? "capslock.fill" : active ? "shift.fill" : "shift"), for: .normal)
            shiftKey?.tintColor = KeyboardPalette.text
            shiftKey?.accessibilityValue = locked ? String(localized: "大写锁定") : active ? String(localized: "已开启") : nil
            shiftKey?.accessibilityTraits = active ? [.keyboardKey, .selected] : .keyboardKey
        }
        refreshLetterCase()
        refreshCustomKeyCase()
        if koreanLayoutActive && page == .letters {
            for key in letterKeys {
                guard let id = key.accessibilityIdentifier, id.hasPrefix("vime.key."),
                      let ch = id.dropFirst("vime.key.".count).first,
                      let jamo = KoreanLayout.jamo(forQWERTY: ch, shifted: active) else { continue }
                let title = String(jamo)
                if key.title(for: .normal) != title {
                    key.setTitle(title, for: .normal)
                }
                key.accessibilityLabel = KoreanLayout.voiceOverLabel(for: jamo)
            }
        }
    }

    /// Shift types a capital in English and Chinese. The Chinese session
    /// enters it as it is, after the composition, never as pinyin. In
    /// Japanese, Shift picks the other space width instead.
    var shiftTypesCapitals: Bool { session.inputTraits.language != .japanese }

    /// Shift acts on release, so a double tap is measured release to release
    /// and includes the second press. A letter between the taps, or a tap
    /// after locking, starts over.
    static let capsLockInterval: TimeInterval = 0.45

    func shift(at now: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        let elapsed = now - lastShiftTap
        if capsLocked { capsLocked = false; shifted = false; lastShiftTap = 0 }
        else if elapsed >= 0 && elapsed < Self.capsLockInterval { capsLocked = true; shifted = true; lastShiftTap = 0 }
        else { shifted.toggle(); lastShiftTap = now }
        updateKeyLabels()
    }

    /// The swipe-up symbol of a letter key, in the active language's own
    /// punctuation when its setting is on.
    func swipeSymbol(for letter: String, layout: KeyboardKeyLayout? = nil) -> String? {
        let layout = layout ?? keyLayout
        guard let hint = layout.swipeSymbol(for: letter) else { return nil }
        // An address field takes ASCII in any language, as its punctuation keys do.
        if latinField != nil { return Self.asciiSymbols[hint] ?? hint }
        // A symbol the user picked is typed as picked in English and Korean;
        // only the defaults stand in for ASCII there.
        let language = session.inputTraits.language
        if layout.swipeSymbols[letter] != nil, language == .english || language == .korean { return hint }
        return localizedSymbol(hint)
    }

    /// English and Korean swipe half-width ASCII in place of the default symbols.
    static let asciiSymbols: [String: String] = ["“": "\"", "”": "'", "·": "&", "…": "*"]

    static let chinesePunctuation: [String: String] = [
        ":": "：", ";": "；", "(": "（", ")": "）", "~": "～", "?": "？", "!": "！", "…": "……"
    ]
    static let japaneseFullWidthSymbols: [String: String] = [
        "-": "－", "/": "／", ":": "：", ";": "；", "(": "（", ")": "）", "~": "〜", "@": "＠", "#": "＃",
        "?": "？", "!": "！", "·": "・"
    ]
}

// A language switch names itself on the space bar. It starts after the keys
// are built and is presentation only, so typing never waits on it.
extension KeyboardView {
    func animateRebuild() {
        let language = session.inputTraits.language
        defer { builtLanguage = language }
        guard keysContainer.window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        if let builtLanguage, builtLanguage != language, page == .letters { flashLanguageName(language) }
    }

    /// The language's own name pops onto the space bar, stays 0.6 s, then fades.
    private func flashLanguageName(_ language: KeyboardInputLanguage) {
        guard let space = spaceKey, space.title(for: .normal)?.isEmpty ?? true else { return }
        let label = UILabel(frame: space.bounds)
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        label.text = Self.nativeName(language, traditional: session.inputTraits.traditionalChinese)
        label.font = .systemFont(ofSize: 16, weight: .semibold)
        label.textColor = KeyboardPalette.accent
        label.textAlignment = .center
        label.isUserInteractionEnabled = false
        label.isAccessibilityElement = false
        label.accessibilityIdentifier = Self.languageNameIdentifier
        space.addSubview(label)
        let pop = CAKeyframeAnimation(keyPath: "transform.scale")
        pop.values = [0.85, 1.06, 1]; pop.keyTimes = [0, 0.55, 1]; pop.duration = 0.16
        label.layer.add(pop, forKey: "pop")
        UIView.animate(withDuration: 0.2, delay: 0.6, options: [.allowUserInteraction, .curveEaseIn]) {
            label.alpha = 0
        } completion: { _ in label.removeFromSuperview() }
    }

    /// Clears the flashed language name at once, so it never sits over a
    /// title like 变换 or 确认.
    func dismissLanguageName() {
        for label in spaceKey?.subviews ?? [] where label.accessibilityIdentifier == Self.languageNameIdentifier {
            label.removeFromSuperview()
        }
    }

    static let languageNameIdentifier = "vime.space.languageName"

    /// Each language in its own script, as the system names them on the space bar.
    static func nativeName(_ language: KeyboardInputLanguage, traditional: Bool) -> String {
        switch language {
        case .chinese: traditional ? "繁體中文" : "简体中文"
        case .japanese: "日本語"
        case .korean: "한국어"
        case .english: "English"
        }
    }
}

extension KeyboardView {
    /// The semicolon key of 微软 and 搜狗 双拼: ing while composing, a semicolon otherwise.
    func shuangpinSemicolonKey() -> (KeyboardKey, CGFloat) {
        let item = key(";") { [weak self] in
            guard let self else { return }
            self.apply(self.session.perform(.type(";")))
        }
        item.0.accessibilityLabel = String(localized: "分号")
        item.0.accessibilityIdentifier = "vime.key.semicolon"
        item.0.footnote = shuangpinHints?[";"]
        return item
    }
}

/// One thing the delete key's stepwise swipe took.
enum DeleteStepItem: Equatable {
    /// Keys taken from the composition, typed again to give them back.
    case keys(String)
    /// A character of the host's text, inserted again.
    case text(String)
}
