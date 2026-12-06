import UIKit

// Feedback, scroll styling, skins and theme.
extension KeyboardView {
    func playFeedback(_ style: KeyboardHaptics.Style = .letter) {
        let sound = appliedPreferences?.sound ?? preferences.sound
        let intensity = appliedPreferences?.hapticIntensity ?? preferences.hapticIntensity
        haptics.preset = appliedPreferences?.hapticPreset ?? preferences.hapticPreset
        switch style {
        case .tick, .cursorTick:
            haptics.play(intensity: intensity, style: style)
        case .repeatDelete:
            let allowed = haptics.play(intensity: intensity, style: .repeatDelete)
            if allowed && sound && hasFullAccess {
                playKeySound()
            }
        case .letter, .utility:
            if sound && hasFullAccess {
                // Apple documents audio (including input clicks) as an open-access
                // capability for extensions. Never invoke a denied audio path that
                // could stall input. Visual feedback and haptic attempts are separate.
                playKeySound()
            }
            haptics.play(intensity: intensity, style: style)
        }
    }

    func playKeySound() {
        KeySoundPlayer.shared.play(appliedPreferences?.keySound ?? preferences.keySound)
    }

    @objc func toolbarFeedback() { playFeedback(.utility) }

    func configureScroll(_ scroll: UIScrollView) {
        scroll.backgroundColor = KeyboardTouchBacking.color
        scroll.contentInsetAdjustmentBehavior = .never
        if #available(iOS 26.0, *) {
            // Candidate text is foreground content, not content behind a toolbar.
            for edge in [scroll.topEdgeEffect, scroll.bottomEdgeEffect, scroll.leftEdgeEffect, scroll.rightEdgeEffect] {
                edge.isHidden = true
            }
        }
    }

    func applyKeySkins() {
        for (key, _) in rows.flatMap({ $0 }) {
            let identifier = key.accessibilityIdentifier?.replacingOccurrences(of: "vime.key.", with: "") ?? ""
            let semantic: String
            if key === shiftKey { semantic = "shift" }
            else if key === returnKey { semantic = "return" }
            else if letterKeys.contains(where: { $0 === key }) { semantic = "letter." + identifier }
            else if key.repeats { semantic = "backspace" }
            else if key.accessibilityIdentifier == "vime.number.emoji" { semantic = "emoji" }
            // The kana pad's ABC key switches language; only page keys are "numbers".
            else if key.accessibilityIdentifier == "vime.key.language" { semantic = "language" }
            else if ["123", "ABC", "#+=", "かな"].contains(key.title(for: .normal) ?? "") { semantic = "numbers" }
            else { semantic = identifier }
            key.applySkin(KeyboardPalette.skin, key: semantic)
        }
        invalidateKeyGrid()
    }
    /// Midnight is always dark; the other themes follow the system. Not the
    /// field's keyboardAppearance: iOS snapshots a backgrounded host in dark
    /// mode, the proxy keeps reporting .dark once the host is back, and the
    /// keys stayed dark in a light app (Q139, reverted 12-06).
    func applyInterfaceStyle() {
        let style: UIUserInterfaceStyle = preferences.theme == .midnight ? .dark : .unspecified
        if overrideUserInterfaceStyle != style { overrideUserInterfaceStyle = style }
    }

    func applyTheme() {
        // Font choices bump the skin revision, which brings the keyboard here.
        KeyboardCustomFonts.shared.sync()
        KeyboardPalette.theme = preferences.theme
        let document = preferences.theme == .custom ? try? KeyboardSkinStore().load(preferences.customSkinID) : nil
        KeyboardPalette.skin = document.map { KeyboardSkinAppearance($0, reusing: skinCanvas.appearance) }
        skinCanvas.appearance = KeyboardPalette.skin
        brandArtwork.image = KeyboardPalette.skin?.image(for: "brand")
        brandButton.setImage(brandArtwork.image == nil ? KeyboardGlyphs.logo() : nil, for: .normal)
        applyKeySkins()
        applyInterfaceStyle()
        backgroundColor = document.map { KeyboardSkinAppearance.color($0.palette.background) } ?? preferences.theme.background
        header.backgroundColor = document.map { KeyboardSkinAppearance.color($0.palette.key).withAlphaComponent(0.88) } ?? .clear
        setNeedsLayout()
        for row in rows {
            for (key, _) in row {
                key.fillColor = key.isUtility ? KeyboardPalette.utility : KeyboardPalette.key
                key.setTitleColor(KeyboardPalette.text, for: .normal)
                key.tintColor = KeyboardPalette.text
            }
        }
        for button in stripButtons + spareCandidateButtons { button.applyTheme() }
        for button in panelCandidates + sparePanelButtons {
            button.applyTheme()
            button.tintColor = KeyboardPalette.text
        }
        // The logo sits directly on the toolbar; only the trailing controls get a backing.
        for button in [undoButton, modeButton, expandButton] { button.backgroundColor = KeyboardPalette.key }
        if showsNextWordClose { expandButton.backgroundColor = .clear }
        clipboardSuggestion.applyTheme()
        quickCandidates.applyTheme()
        reconvertChip?.configuration?.baseForegroundColor = KeyboardPalette.accent
        numberSymbolRail?.applyTheme()
        syllableRail?.applyTheme()
        clipboardHistoryPanel?.applyTheme()
        undoButton.tintColor = KeyboardPalette.accent
        deletePrompt.applyTheme()
        forgetPrompt?.applyTheme()
        panelTitle.textColor = KeyboardPalette.text
        gestureHint.textColor = KeyboardPalette.text
        settingsPanel?.applyTheme()
        editPanel?.applyTheme()
        symbolPanel?.applyTheme()
        refresh()
    }
}
