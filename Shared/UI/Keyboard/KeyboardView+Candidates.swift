import VimeCore
import UIKit

/// Scroll view for candidate strips and grids that always cancels button tracking
/// when the user drags, even after holding a candidate button longer than `delaysContentTouches`.
final class KeyboardCandidateScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

/// What the chip leading the candidate strip offers.
enum ReconvertChip: Equatable {
    /// Returns the conversion just committed to its reading.
    case commit(text: String, reading: String)
    /// Puts back the host text a reconversion replaced.
    case original(String)

    var key: String {
        switch self {
        case .commit(let text, _): "commit:" + text
        case .original(let text): "original:" + text
        }
    }
}

// Candidate strip, expanded panel, conversion range and quick candidates.
extension KeyboardView {
    func layoutCandidateStrip() {
        let height = candidateScroll.bounds.height
        var x: CGFloat = 0
        if let chip = reconvertChip, !chip.isHidden {
            chip.frame = CGRect(x: 0, y: 0, width: ceil(chip.intrinsicContentSize.width), height: height)
            x = chip.frame.maxX + 2
        }
        for button in stripButtons {
            let frame = CGRect(x: x, y: 0, width: button.presentationWidth, height: height)
            if button.frame != frame { button.frame = frame }
            if button.layer.needsLayout() { button.layoutIfNeeded() }
            x = frame.maxX + 2
        }
        let size = CGSize(width: max(0, x - 2), height: height)
        if candidateRow.frame.size != size { candidateRow.frame = CGRect(origin: .zero, size: size) }
        if candidateScroll.contentSize != size { candidateScroll.contentSize = size }
        laidOutCandidateStripHeight = height
    }

    func candidateButton() -> KeyboardCandidateButton {
        let button = KeyboardCandidateButton(frame: .zero)
        button.fontScale = candidateFontScale
        button.addTarget(self, action: #selector(selectCandidate(_:)), for: .touchUpInside)
        button.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(longPressCandidate(_:))))
        return button
    }

    func presentCandidate(_ button: KeyboardCandidateButton, presentation: CandidatePresentation, index: Int) {
        let configurationStartedAt = KeyboardPerformance.start()
        defer { KeyboardPerformance.record(.candidateButtonConfiguration, since: configurationStartedAt) }
        button.present(presentation, index: index, highlighted: session.isComposing && index == (session.selectedIndex ?? 0))
        let offersActions = presentation.selectionToken.map(candidateOffersActions) ?? false
        button.gestureRecognizers?.forEach {
            if $0 is UILongPressGestureRecognizer, $0.isEnabled != offersActions { $0.isEnabled = offersActions }
        }
        if offersActions && UIAccessibility.isVoiceOverRunning {
            button.accessibilityCustomActions = presentation.selectionToken.map(candidateAccessibilityActions)
        } else if button.accessibilityCustomActions != nil {
            button.accessibilityCustomActions = nil
        }
    }

    /// The long-press bubble's choices: each character (以词定字), then forgetting.
    func candidateAccessibilityActions(_ token: CandidateSelectionToken) -> [UIAccessibilityCustomAction] {
        var actions = (session.candidateCharacters(token) ?? []).enumerated().map { offset, character in
            UIAccessibilityCustomAction(name: String(localized: "只输入「\(character)」")) { [weak self] _ in
                guard let self else { return false }
                self.playFeedback()
                self.apply(self.session.chooseCharacter(token, at: offset))
                return true
            }
        }
        if session.forgettableCandidate(token) != nil {
            actions.append(UIAccessibilityCustomAction(name: String(localized: "删除学习记录")) { [weak self] _ in
                guard let self else { return false }
                self.playFeedback()
                self.session.forgetCandidate(token)
                return true
            })
        }
        return actions
    }

    @objc func selectCandidate(_ sender: UIButton) {
        guard let token = (sender as? KeyboardCandidateButton)?.takeSelectionToken() else { return }
        correctionVisibility.tapped(token, in: self)
        playFeedback()
        if panel == .candidates {
            // A pick that leaves input open lists the rest from its top, not
            // at the depth the old list was scrolled to.
            panelLimit = Self.panelPageSize
            panelScroll.setContentOffset(.zero, animated: false)
        }
        apply(session.perform(.choose(token)))
    }

    /// Whether a long press has something to offer: forgetting what was
    /// learned, or one of the candidate's characters.
    func candidateOffersActions(_ token: CandidateSelectionToken) -> Bool {
        session.forgettableCandidate(token) != nil || session.candidateCharacters(token) != nil
    }

    /// A long press on a candidate offers its characters one by one, and to
    /// forget what past choices taught.
    @objc func longPressCandidate(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, let button = recognizer.view as? KeyboardCandidateButton else { return }
        promptForget(button)
    }

    func promptForget(_ button: KeyboardCandidateButton) {
        guard let token = button.selectionToken else { return }
        let text = session.forgettableCandidate(token), characters = session.candidateCharacters(token) ?? []
        guard text != nil || !characters.isEmpty else { return }
        playFeedback()
        let prompt = forgetPrompt ?? {
            let prompt = KeyboardForgetPrompt()
            prompt.confirm.addTarget(self, action: #selector(confirmForget), for: .touchUpInside)
            prompt.addTarget(self, action: #selector(dismissForgetPrompt), for: .touchDown)
            prompt.onCharacter = { [weak self] offset in self?.chooseCandidateCharacter(offset) }
            addSubview(prompt)
            forgetPrompt = prompt
            return prompt
        }()
        prompt.frame = bounds
        bringSubviewToFront(prompt)
        prompt.present(forgetting: text, characters: characters, token: token, anchor: button.convert(button.bounds, to: self))
    }

    func chooseCandidateCharacter(_ offset: Int) {
        guard let token = forgetPrompt?.token else { return }
        dismissForgetPrompt()
        playFeedback()
        apply(session.chooseCharacter(token, at: offset))
    }

    @objc func confirmForget() {
        guard let token = forgetPrompt?.token else { return }
        dismissForgetPrompt()
        playFeedback()
        session.forgetCandidate(token)
    }

    @objc func dismissForgetPrompt() {
        forgetPrompt?.isHidden = true
        forgetPrompt?.token = nil
    }

    func presentReconvertChip(_ chip: ReconvertChip?) {
        guard let chip else { reconvertChip?.isHidden = true; return }
        let button = reconvertChip ?? {
            let button = UIButton(type: .custom)
            button.addTarget(self, action: #selector(reconvertCommit), for: .touchUpInside)
            candidateRow.addSubview(button)
            reconvertChip = button
            return button
        }()
        var configuration = UIButton.Configuration.plain()
        configuration.preferredSymbolConfigurationForImage = .init(pointSize: 13, weight: .semibold)
        configuration.imagePadding = 4
        configuration.contentInsets = .init(top: 0, leading: 10, bottom: 0, trailing: 10)
        switch chip {
        case .commit(let text, let reading):
            button.accessibilityIdentifier = "vime.reconvertCommit"
            configuration.image = UIImage(systemName: "arrow.uturn.backward")
            configuration.attributedTitle = AttributedString(reading, attributes: .init([.font: UIFont.systemFont(ofSize: 17 * candidateFontScale)]))
            button.accessibilityLabel = String(localized: "重新转换「\(text)」")
        case .original(let text):
            button.accessibilityIdentifier = "vime.reconvertOriginal"
            configuration.image = UIImage(systemName: "arrow.counterclockwise")
            configuration.attributedTitle = AttributedString(String(localized: "原文"), attributes: .init([.font: UIFont.systemFont(ofSize: 17 * candidateFontScale)]))
            button.accessibilityLabel = String(localized: "恢复原文「\(text)」")
        }
        configuration.baseForegroundColor = KeyboardPalette.accent
        button.configuration = configuration
        button.isHidden = false
    }

    @objc func reconvertCommit() {
        playFeedback()
        guard let original = reconversionOriginal else { apply(session.reconvertCommit()); return }
        // Inserting over the marked reading puts the selection's text back.
        reconversionOriginal = nil
        session.invalidateLearningFeedback()
        session.reset(preservingContext: true)
        session.endReconversion()
        if panel == .candidates { panel = .keyboard }
        apply([.insert(original)])
    }

    /// The reconversion entry's title, short enough to leave the row its room.
    static func reconversionTitle(_ selection: String) -> String {
        let shown = selection.count > 8 ? selection.prefix(8) + "…" : selection
        return String(localized: "重新转换「\(shown)」")
    }

    func rebuildCandidatePanel(appending: Bool = false) {
        refreshSyllableColumn()
        // Only scrolling can extend a page. A refresh may replace the
        // entire list, even if its first word still reads the same.
        var offset = 0
        let current = session.candidatesAreCurrent
        let highlight = session.isComposing ? (session.selectedIndex ?? 0) : nil
        // A scroll can arrive before the refresh for a newly current list.
        // Never leave a disabled prefix or an outdated selection on screen.
        if appending, current, panelHighlight == highlight, !UIAccessibility.isVoiceOverRunning,
           panelCandidates.count == panelLimit - Self.panelPageSize, session.candidateCount >= panelCandidates.count,
           let button = panelCandidates.first, button.isUserInteractionEnabled, let first = button.selectionToken,
           session.candidatePage(offset: 0, limit: 1).first?.selectionToken == first {
            offset = panelCandidates.count
        }
        let values = session.candidatePage(offset: offset, limit: panelLimit - offset)
        let count = offset + values.count
        while panelCandidates.count > count {
            let button = panelCandidates.removeLast()
            button.removeFromSuperview(); sparePanelButtons.append(button)
        }
        while panelCandidates.count < count {
            let button = sparePanelButtons.popLast() ?? candidateButton()
            button.backgroundColor = .clear
            button.layer.cornerRadius = 6
            // A sentence that overflows even two lines keeps its start and end.
            button.titleLabel?.lineBreakMode = .byTruncatingMiddle
            panelScroll.addSubview(button)
            panelCandidates.append(button)
        }
        panelHighlight = highlight
        for (index, value) in values.enumerated() {
            let button = panelCandidates[offset + index]
            presentCandidate(button, presentation: value, index: offset + index)
            button.isUserInteractionEnabled = current && button.selectionToken != nil
        }
    }

    static let syllableColumnWidth: CGFloat = 64

    struct SyllableState: Equatable {
        let values: [String]
        let selected: String?
        let corrected: Set<String>
        let enabled: Bool
    }

    /// The syllables the input can start with, Rime's current one marked.
    func refreshSyllableColumn() {
        let syllables = panel == .candidates ? session.leadingSyllables : []
        let current = session.currentLeadingSyllable
        let corrected = session.correctedLeadingSyllables
        let hidden = syllables.isEmpty
        let state = SyllableState(values: syllables, selected: current, corrected: corrected,
                                  enabled: session.candidatesAreCurrent)
        guard state != displayedSyllables || syllableColumn.isHidden != hidden else { return }
        if syllableColumn.isHidden != hidden || displayedSyllables?.values != syllables {
            setNeedsLayout()
            syllableColumn.setContentOffset(.zero, animated: false)
        }
        displayedSyllables = state
        syllableColumn.isHidden = hidden
        syllableDivider.isHidden = hidden
        while syllableButtons.count > syllables.count { syllableButtons.removeLast().removeFromSuperview() }
        while syllableButtons.count < syllables.count {
            let button = UIButton(type: .custom)
            button.titleLabel?.font = .systemFont(ofSize: 17 * candidateFontScale)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.7
            button.layer.cornerRadius = 6
            button.addTarget(self, action: #selector(chooseSyllable(_:)), for: .touchUpInside)
            syllableColumn.addSubview(button)
            syllableButtons.append(button)
        }
        for (button, syllable) in zip(syllableButtons, syllables) {
            let selected = syllable == current
            button.setTitle(syllable, for: .normal)
            // Corrections read as suggestions, set apart from the input's own readings.
            button.setTitleColor(selected ? KeyboardPalette.accent
                : corrected.contains(syllable) ? KeyboardPalette.secondaryText : KeyboardPalette.text, for: .normal)
            button.setTitleColor(KeyboardPalette.tertiaryText, for: .highlighted)
            button.backgroundColor = selected ? KeyboardPalette.key : .clear
            button.isSelected = selected
            button.accessibilityIdentifier = "vime.syllable.\(syllable)"
            button.accessibilityTraits = selected ? [.button, .selected] : .button
            button.isUserInteractionEnabled = state.enabled
        }
    }

    func layoutSyllableColumn() {
        let width = syllableColumn.bounds.width
        for (index, button) in syllableButtons.enumerated() {
            button.frame = CGRect(x: 0, y: CGFloat(index) * KeyboardCandidatePanelLayout.rowPitch,
                                  width: width, height: KeyboardCandidatePanelLayout.rowHeight)
        }
        syllableColumn.contentSize = CGSize(width: width,
            height: CGFloat(syllableButtons.count) * KeyboardCandidatePanelLayout.rowPitch)
    }

    @objc func chooseSyllable(_ sender: UIButton) {
        guard let syllable = sender.title(for: .normal), !sender.isSelected else { return }
        playFeedback()
        panelLimit = Self.panelPageSize
        panelScroll.setContentOffset(.zero, animated: false)
        apply(session.perform(.syllable(syllable)))
    }

    func quickCandidateItems() -> [KeyboardQuickCandidate] {
        if emojiSearchActive && panel == .keyboard { return emojiSearchItems() }
        let glided = glideCandidateItems()
        if !glided.isEmpty { return glided }
        let words = englishWordItems()
        if !words.isEmpty { return words }
        if panel == .keyboard, !session.isComposing, let selection = selectedTextProvider?(), !selection.isEmpty,
           KeyboardReconversion.reading(for: selection, language: session.inputTraits.language) != nil {
            return [.init(title: Self.reconversionTitle(selection), action: .reconvert(selection))]
        }
        guard page == .numbers else { return [] }
        // A word being converted keeps its full candidate strip. Pure numeric
        // input gets shortcuts immediately, including when digits are marked.
        let mark = session.markedText?.text ?? ""
        guard mark.isEmpty || mark.allSatisfy({ "0123456789０１２３４５６７８９.．+-−－＋*/×÷＊／()（）%％".contains($0) }) else { return [] }
        var items: [KeyboardQuickCandidate] = []
        if onReplaceText != nil, let anchor = learningContextProvider?(), !anchor.hasSelection,
           let before = anchor.before, let calculation = KeyboardCalculation.trailing(in: before + mark),
           calculation.expression.hasSuffix(mark), calculation.expression.count >= mark.count {
            let suffix = String(calculation.expression.dropLast(mark.count))
            for text in [calculation.result, calculation.equation] {
                let replacement = KeyboardTextReplacement(anchor: anchor, markedText: session.markedText?.text,
                    committedSuffix: suffix, text: text)
                items.append(.init(title: text, action: .replacement(replacement)))
            }
        }
        // Marked Japanese digits also offer their kanji forms (百二十三, 一二三,
        // 壱百弐拾参), which the symbol strip would otherwise hide.
        if session.inputTraits.language == .japanese, let number = JapaneseNumberForms.digitString(mark) {
            let forms = [JapaneseNumberForms.positional(number), JapaneseNumberForms.digitwise(number),
                         JapaneseNumberForms.daiji(number)].compactMap { $0 }
            for form in forms where !items.contains(where: { $0.title == form }) {
                items.append(.init(title: form, action: .conversion(form)))
            }
        }
        let stripSymbols = KeyboardCalculation.symbols(
            nineKey: usesNumberPad,
            language: session.inputTraits.language
        )
        items += stripSymbols.map { .init(title: $0, action: .symbol($0)) }
        return items
    }

    func selectQuickCandidate(_ item: KeyboardQuickCandidate) {
        guard quickCandidateItems().contains(item) else { refresh(); return }
        playFeedback()
        switch item.action {
        case .symbol(let text):
            insertSymbol(text)
        case .emoji(let text):
            // Inserting over the marked reading replaces it, as a candidate does.
            preferences.recordEmoji(text)
            emojiSearchActive = false
            session.invalidateLearningFeedback()
            session.reset(preservingContext: true)
            apply([.insert(text)])
        case .prompt:
            break
        case .conversion(let text):
            // Inserting over the marked digits replaces them, as a candidate does.
            session.invalidateLearningFeedback()
            session.reset(preservingContext: true)
            apply([.insert(text)])
        case .reconvert(let selection):
            // Marked text replaces the host's selection.
            guard selectedTextProvider?() == selection,
                  let reading = KeyboardReconversion.reading(for: selection, language: session.inputTraits.language)
            else { refresh(); return }
            reconversionOriginal = selection
            apply(session.reconvert(reading, chineseLayout: preferences.chineseLayout, shuangpin: preferences.shuangpinScheme))
        case .replacement(let replacement):
            guard learningContextProvider?() == replacement.anchor,
                  session.markedText?.text == replacement.markedText,
                  onReplaceText?(replacement) == true else { refresh(); return }
            didReplaceGlideWord(replacement)
            session.invalidateLearningFeedback()
            session.reset()
            if panel == .candidates { panel = .keyboard }
            refresh()
            updateAutoCapitalization()
        }
    }

    @objc func shortenConversion() {
        panelLimit = Self.panelPageSize
        session.adjustConversionRange(by: -1)
        panelScroll.setContentOffset(.zero, animated: false)
        refresh()
    }
    @objc func lengthenConversion() {
        panelLimit = Self.panelPageSize
        session.adjustConversionRange(by: 1)
        panelScroll.setContentOffset(.zero, animated: false)
        refresh()
    }
    @objc func wholeConversion() {
        panelLimit = Self.panelPageSize
        session.resetConversionRange()
        refresh()
    }
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === panelScroll, panel == .candidates, panelLimit < session.candidateCount,
              session.candidatesAreCurrent, scrollView.contentSize.height > scrollView.bounds.height,
              scrollView.contentOffset.y + scrollView.bounds.height >= scrollView.contentSize.height - 90 else { return }
        panelLimit += Self.panelPageSize
        rebuildCandidatePanel(appending: true)
        setNeedsLayout()
    }
    @objc func toggleExpanded() {
        panelLimit = Self.panelPageSize
        panel = panel == .candidates ? .keyboard : .candidates
        panelScroll.setContentOffset(.zero, animated: false)
        refresh()
    }
}
