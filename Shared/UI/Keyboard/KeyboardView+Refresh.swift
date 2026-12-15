import VimeCore
import UIKit

// Publishes session and panel state to the toolbar, strip, panels and keys.
extension KeyboardView {
    /// Which toolbar controls are visible. Pure: derived only from its inputs,
    /// so the visibility rules can be read (and tested) apart from UIKit.
    struct ChromeState: Equatable {
        let showsQuick: Bool
        let showsClipboard: Bool
        /// Any candidate content occupies the toolbar.
        let strip: Bool
        let hidesQuick: Bool
        let hidesHeader: Bool
        let hidesUndo: Bool
        let hidesBrand: Bool
        let hidesMode: Bool
        let hidesCandidateScroll: Bool
        let hidesDivider: Bool
        let hidesPanelTitle: Bool
        let hidesRangeControls: Bool
        /// Next-word suggestions after a commit take the whole row, with a
        /// close button where the dismiss-keyboard button was.
        let showsNextWords: Bool

        init(panel: Panel, page: Page, composing: Bool, sessionStrip: Bool, quickAvailable: Bool,
             clipboardOffered: Bool, canUndo: Bool, supportsPrimaryVariant: Bool,
             hasConversionRange: Bool, emojiSearch: Bool = false, wordCandidates: Bool = false) {
            let keyboard = panel == .keyboard
            // Composition candidates and LM suggestions share the strip.
            showsQuick = quickAvailable
            showsClipboard = clipboardOffered && !composing && !quickAvailable && keyboard
            strip = sessionStrip || showsQuick || showsClipboard
            hidesQuick = !showsQuick || !keyboard
            hidesHeader = panel == .symbols || panel == .clipboardHistory
            hidesUndo = !canUndo || strip || !keyboard
            showsNextWords = keyboard && sessionStrip && !composing && !showsQuick && !showsClipboard
            // Clipboard, calculation and reconversion offers leave the brand
            // key; English word candidates take its place as words do in CJK.
            let idleToolbar = (showsQuick || showsClipboard) && !composing && !wordCandidates
            hidesBrand = (keyboard && (page != .letters || (strip && !idleToolbar) || emojiSearch))
                || (panel == .candidates || panel == .symbols || panel == .clipboardHistory)
            hidesMode = strip || page != .letters || !keyboard || !supportsPrimaryVariant
            hidesCandidateScroll = !strip || showsQuick || showsClipboard || !keyboard
            hidesDivider = !strip || showsClipboard || !keyboard
            hidesPanelTitle = panel != .candidates && panel != .settings && panel != .edit
            hidesRangeControls = panel != .candidates || !hasConversionRange
        }
    }

    func refresh() {
        candidatesAwaitRefresh = false
        let uiStartedAt = KeyboardPerformance.start()
        defer { KeyboardPerformance.record(.candidateUIUpdate, since: uiStartedAt) }
        // Any switch between Japanese and English (language key, mode button,
        // host keyboard type) swaps the flick pad and QWERTY.
        if !rebuildingKeys && page == .letters
            && (kanaLayoutActive != usesKanaLayout || chineseNineKeyActive != usesChineseNineKey
                || koreanLayoutActive != usesKoreanLayout || koreanTenKeyActive != usesKoreanTenKey || shuangpinActive != wantedShuangpin
                || bopomofoActive != usesBopomofo || shapeLayoutActive != usesShapeLayout) { rebuildKeys(); return }
        let traits = session.inputTraits
        let composing = session.isComposing
        refreshLanguageKey(traits)
        refreshPunctuationKey()
        // 中/A changes the keycaps' case.
        refreshLetterCase()
        refreshToolbar(traits, composing: composing)
        refreshCandidateStrip()
        refreshPanels(composing: composing)
        refreshSyllableRail()
        // The question is about one list; typing or a new list closes it.
        if let token = forgetPrompt?.token, !candidateOffersActions(token) { dismissForgetPrompt() }
        refreshActionKeys(traits, composing: composing)
        setNeedsLayout()
    }

    /// The language key's pill in the keys' ink, as this keyboard resolves
    /// it (Midnight is dark whatever the system is; a skin has its own ink).
    func languageGlyph(_ traits: KeyboardInputTraits) -> UIImage {
        let ink = KeyboardPalette.text.resolvedColor(with: traitCollection)
        if let keyboard = chosenCustomKeyboard, keyboard.engine == .direct || keyboard.engine.language == activePrimaryLanguage {
            return KeyboardGlyphs.language(customGlyph: keyboard.languageGlyph, englishActive: traits.isEnglish, ink: ink)
        }
        return KeyboardGlyphs.language(active: traits.language, other: traits.alternateLanguage, ink: ink)
    }

    func refreshLanguageKey(_ traits: KeyboardInputTraits) {
        if displayedLanguage != traits.language || displayedAlternateLanguage != traits.alternateLanguage {
            languageKey?.setImage(languageGlyph(traits), for: .normal)
            displayedLanguage = traits.language
            displayedAlternateLanguage = traits.alternateLanguage
        }
        languageKey?.accessibilityValue = traits.language.accessibilityName
        languageKey?.accessibilityLabel = traits.languageSwitchAccessibilityLabel
    }

    func refreshToolbar(_ traits: KeyboardInputTraits, composing: Bool) {
        let quick = quickCandidateItems()
        let rangeDescription = session.conversionRangeDescription
        let state = ChromeState(panel: panel, page: page, composing: composing, sessionStrip: session.showsStrip,
            quickAvailable: !quick.isEmpty,
            clipboardOffered: clipboard.text != nil && (appliedPreferences?.clipboardSuggestions ?? preferences.clipboardSuggestions) && hasFullAccess && clipboardActive,
            canUndo: canUndoLineDeletion,
            supportsPrimaryVariant: traits.supportsPrimaryVariant, hasConversionRange: rangeDescription != nil,
            emojiSearch: emojiSearchActive, wordCandidates: quick.contains(where: \.isWord))
        quickCandidates.present(quick)
        quickCandidates.isHidden = state.hidesQuick
        clipboardSuggestion.present(state.showsClipboard ? clipboard.text : nil)
        clipboardSuggestion.isHidden = !state.showsClipboard
        if panel == .settings {
            settingsPanel?.showsOneHanded = !pad && !compact
            settingsPanel?.showsNumberLayout = padPlan == nil
            settingsPanel?.showsLiveConversion = session.primaryLanguage == .japanese
            settingsPanel?.layoutLanguage = layoutLanguage
            settingsPanel?.enabledLanguages = enabledPrimaryLanguages
            settingsPanel?.showsInputLanguage = enabledPrimaryLanguages.count > 1 && followsInputLanguage
            settingsPanel?.update(hasFullAccess: hasFullAccess)
        }
        header.isHidden = state.hidesHeader
        undoButton.isHidden = state.hidesUndo
        brandButton.isHidden = state.hidesBrand
        // The user's toolbar buttons show only while the toolbar is idle;
        // dismiss leaves then too when the user took it out of the list.
        let items = toolbarItems
        let idle = !state.strip && panel == .keyboard && page == .letters && !emojiSearchActive
        modeButton.isHidden = state.hidesMode || !items.contains(.script)
        for item in [KeyboardToolbarItem.edit, .clipboard, .emoji] {
            toolbarButton(for: item)?.isHidden = !idle || !items.contains(item)
        }
        modeButton.accessibilityLabel = traits.primaryVariantAccessibilityLabel
        candidateScroll.isHidden = state.hidesCandidateScroll
        expandButton.isHidden = state.showsClipboard || (idle && !composing && !items.contains(.dismiss))
        brandGear.isHidden = !showsBrandGear || brandButton.isHidden || brandArtwork.image != nil
        showsNextWordClose = state.showsNextWords || (emojiSearchActive && panel == .keyboard)
        modeButton.setTitle(traits.modeLabel, for: .normal)
        accessibilityValue = composing ? String(localized: "输入中：\(session.markedText?.text ?? "")") : traits.modeLabel
        // The open panel's close button keeps its round backing, as the range capsules beside it do.
        expandButton.backgroundColor = composing && panel == .keyboard ? .clear : KeyboardPalette.key
        divider.isHidden = state.hidesDivider
        divider.backgroundColor = KeyboardPalette.separator
        panelTitle.isHidden = state.hidesPanelTitle
        panelTitle.text = panel == .settings ? String(localized: "快捷设置")
            : panel == .edit ? String(localized: "文本编辑") : rangeDescription ?? String(localized: "候选词")
        for control in [shortenRange, lengthenRange, wholeRange] {
            control.isHidden = state.hidesRangeControls
            control.configuration?.background.backgroundColor = KeyboardPalette.key
            control.configuration?.baseForegroundColor = KeyboardPalette.accent
        }
    }

    /// Maximum full-span long Chinese sentences shown on the horizontal strip
    /// and in the vertical expanded panel. The engine still decodes the full
    /// beam (8 paths) for neural reranking, while the client trims lower-ranked
    /// full sentences so segmented-selection prefixes appear immediately.
    static let maxStripLongSentenceCandidates = 2
    static let maxExpandedLongSentenceCandidates = 2

    static func trimmedStripPresentations(
        _ presentations: [CandidatePresentation],
        primaryLanguage: KeyboardInputLanguage,
        isComposing: Bool,
        selectedIndex: Int?,
        maxLongSentences: Int = maxStripLongSentenceCandidates,
        longSentenceMinChars: Int = 4
    ) -> [CandidatePresentation] {
        guard primaryLanguage == .chinese, isComposing, selectedIndex == nil else {
            return presentations
        }
        let isPlainCandidate: (CandidatePresentation) -> Bool = { $0.correction == nil && $0.annotation == nil }
        guard let fullConsumed = presentations.first(where: isPlainCandidate)?.consumedInputCount,
              fullConsumed > 0 else {
            return presentations
        }
        // Only trim when shorter prefix candidates follow so segmented selection moves forward.
        guard presentations.contains(where: { $0.consumedInputCount > 0 && $0.consumedInputCount < fullConsumed }) else {
            return presentations
        }
        guard let firstFull = presentations.first(where: { isPlainCandidate($0) && $0.consumedInputCount == fullConsumed }),
              firstFull.text.count >= longSentenceMinChars else {
            return presentations
        }

        var kept: [CandidatePresentation] = []
        kept.reserveCapacity(presentations.count)
        var longSentenceCount = 0
        for item in presentations {
            let isLongFullSentence = isPlainCandidate(item)
                && item.consumedInputCount == fullConsumed
                && item.text.count >= longSentenceMinChars
            if isLongFullSentence {
                guard longSentenceCount < maxLongSentences else { continue }
                longSentenceCount += 1
            }
            kept.append(item)
        }
        return kept
    }

    /// Reuses strip buttons in place and keeps the scroll position when the
    /// new list only extends the displayed one.
    func refreshCandidateStrip() {
        let trimmed = Self.trimmedStripPresentations(
            session.stripPresentations,
            primaryLanguage: session.primaryLanguage,
            isComposing: session.isComposing,
            selectedIndex: session.selectedIndex
        )
        let presentations = Array(trimmed.prefix(max(20, (session.selectedIndex ?? 0) + 1)))
        let candidatesChanged = displayedCandidates != presentations
        let preservesCandidatePositions = !displayedCandidates.isEmpty && presentations.count >= displayedCandidates.count
            && zip(displayedCandidates, presentations).allSatisfy { pair in
                pair.0.text == pair.1.text && pair.0.consumedInputCount == pair.1.consumedInputCount
                    && pair.0.selectionToken == pair.1.selectionToken
            }
        let selectionChanged = displayedSelection != session.selectedIndex
        if !session.isComposing, reconversionOriginal != nil {
            reconversionOriginal = nil
            session.endReconversion()
        }
        let reconversion: ReconvertChip? = reconversionOriginal.map { .original($0) }
            ?? session.reconvertibleCommit.map { .commit(text: $0.text, reading: $0.reading) }
        let reconversionChanged = displayedReconversion != reconversion?.key
        if candidatesChanged || selectionChanged || reconversionChanged {
            displayedReconversion = reconversion?.key
            presentReconvertChip(reconversion)
            displayedCandidates = presentations
            displayedSelection = session.selectedIndex
            while stripButtons.count > displayedCandidates.count {
                let button = stripButtons.removeLast()
                button.removeFromSuperview()
                spareCandidateButtons.append(button)
            }
            while stripButtons.count < displayedCandidates.count {
                let index = stripButtons.count
                let button = spareCandidateButtons.popLast() ?? candidateButton(displayedCandidates[index], index: index)
                stripButtons.append(button)
                candidateRow.addSubview(button)
            }
            for (index, button) in stripButtons.enumerated() {
                presentCandidate(button, presentation: displayedCandidates[index], index: index)
            }
            // Frames and label layout are published here and included in timing.
            // A one-dimensional strip needs no changing Auto Layout graph.
            layoutCandidateStrip()
        }
        if let index = session.selectedIndex, stripButtons.indices.contains(index), selectionChanged {
            candidateScroll.scrollRectToVisible(stripButtons[index].frame, animated: true)
        } else if session.selectedIndex == nil && (selectionChanged || (candidatesChanged && !preservesCandidatePositions)) {
            // Backspace out of a selection returns to the first candidate,
            // even when the list itself is unchanged.
            candidateScroll.setContentOffset(.zero, animated: false)
        }
        // The retained list may belong to the previous input revision. Keep
        // its appearance, but never let a stale tap discard the newer letters.
        stripButtons.forEach { $0.isUserInteractionEnabled = session.candidatesAreCurrent && $0.selectionToken != nil }
    }

    func refreshPanels(composing: Bool) {
        let panelOpen = panel != .keyboard
        let glyph = showsNextWordClose ? Self.closeMark : panelOpen ? Self.chevronUp : Self.chevronDown
        if expandButton.image(for: .normal) !== glyph { expandButton.setImage(glyph, for: .normal) }
        // The close mark matches the clipboard preview's: no key backing.
        if showsNextWordClose { expandButton.backgroundColor = .clear }
        expandButton.accessibilityLabel = showsNextWordClose
            ? (emojiSearchActive ? String(localized: "关闭表情搜索") : String(localized: "关闭联想"))
            : panelOpen ? String(localized: "返回键盘") : composing ? String(localized: "展开候选词") : String(localized: "收起键盘")
        expandButton.accessibilityIdentifier = showsNextWordClose
            ? (emojiSearchActive ? "vime.emojiSearch.close" : "vime.suggestions.close")
            : panelOpen ? "vime.panel.close" : "vime.candidates.expand"
        numberSymbolRail?.isHidden = panelOpen || !usesNumberPad
        syllableRail?.isHidden = panelOpen || !chineseNineKeyActive
        if panelOpen { keysContainer.cancelAllPresses() }
        keysContainer.isHidden = panelOpen
        panelScroll.isHidden = panel != .candidates
        if panel != .candidates, !syllableColumn.isHidden {
            syllableColumn.isHidden = true
            syllableDivider.isHidden = true
            setNeedsLayout()
        }
        symbolPanel?.isHidden = panel != .symbols
        settingsPanel?.isHidden = panel != .settings
        clipboardHistoryPanel?.isHidden = panel != .clipboardHistory
        editPanel?.isHidden = panel != .edit
        refreshEditPanel()
        if panel == .candidates { rebuildCandidatePanel() }
        else if panel == .symbols { showSymbolPanel() }
    }

    func refreshActionKeys(_ traits: KeyboardInputTraits, composing: Bool) {
        let idleSpaceTitle = usesNumberPad || flickGridActive || chineseNineKeyActive ? String(localized: "空格") : ""
        let spaceTitle = composing && !usesNumberPad ? traits.compositionSpaceTitle ?? idleSpaceTitle : idleSpaceTitle
        // English and Korean spaces only type a space; VoiceOver says so.
        let converts = !traits.isEnglish && (traits.language == .chinese || traits.language == .japanese)
        let spaceLabel = converts ? String(localized: "空格，转换候选") : String(localized: "空格")
        if spaceKey?.accessibilityLabel != spaceLabel { spaceKey?.accessibilityLabel = spaceLabel }
        if spaceKey?.title(for: .normal) != spaceTitle {
            spaceKey?.setTitle(spaceTitle, for: .normal)
            // Typing right after a switch: the bar's own title takes over.
            if !spaceTitle.isEmpty { dismissLanguageName() }
        }
        let nextReturnTitle = composing ? traits.compositionReturnTitle : returnTitle
        if returnKey?.title(for: .normal) != nextReturnTitle {
            returnKey?.setTitle(nextReturnTitle, for: .normal)
        }
        // VoiceOver says what the key does now (发送, 搜索, 确认), not 换行.
        if returnKey?.accessibilityLabel != nextReturnTitle { returnKey?.accessibilityLabel = nextReturnTitle }
        let hasHostText = documentHasTextProvider?() ?? true
        let actionReturn = !composing && hasHostText && returnKeyType != .default && returnKeyType != .emergencyCall
        let returnFill: UIColor = returnKey?.hasSkinArtwork == true ? KeyboardPalette.key
            : actionReturn ? UIColor(cgColor: VimeLogo.blue) : KeyboardPalette.utility
        let returnTitleColor: UIColor = returnKey?.hasSkinArtwork == true ? KeyboardPalette.text
            : actionReturn ? .white : KeyboardPalette.text
        returnKey?.fillColor = returnFill
        if returnKey?.titleColor(for: .normal)?.isEqual(returnTitleColor) != true {
            returnKey?.setTitleColor(returnTitleColor, for: .normal)
        }
        if let numberBackKey, !numberBackKey.hasSkinArtwork {
            numberBackKey.fillColor = KeyboardPalette.accent
            if numberBackKey.titleColor(for: .normal)?.isEqual(UIColor.white) != true {
                numberBackKey.setTitleColor(.white, for: .normal)
            }
        }
    }

    static let chevronUp = UIImage(systemName: "chevron.up")
    static let chevronDown = UIImage(systemName: "chevron.down")
    static let closeMark = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .medium))

    /// The toolbar button that shows `item`; dismiss is the expand button.
    func toolbarButton(for item: KeyboardToolbarItem) -> UIButton? {
        switch item {
        case .script: modeButton
        case .edit: editToolbarButton
        case .clipboard: clipboardToolbarButton
        case .emoji: emojiToolbarButton
        case .dismiss: expandButton
        }
    }
}
