import VimeCore
import UIKit

/// A place in the language rotation: one of the built-in languages or one
/// of the user's keyboards (KeyboardCustomKeyboard).
enum KeyboardRotationEntry: Equatable {
    case language(KeyboardInputLanguage)
    case custom(KeyboardCustomKeyboard)

    var glyph: String {
        switch self {
        case .language(let language): language.glyph
        case .custom(let keyboard): keyboard.languageGlyph
        }
    }

    var name: String {
        switch self {
        case .language(let language): KeyboardView.nativeName(language, traditional: false)
        case .custom(let keyboard): keyboard.name
        }
    }

    var switchAccessibilityName: String {
        switch self {
        case .language(let language): KeyboardView.switchAccessibilityLabel(for: language)
        case .custom(let keyboard): String(localized: "切换到\(keyboard.name)")
        }
    }

    func isSame(as other: KeyboardRotationEntry) -> Bool {
        switch (self, other) {
        case (.language(let a), .language(let b)): a == b
        case (.custom(let a), .custom(let b)): a.id == b.id
        default: false
        }
    }
}

// Custom keyboards: their rows in place of the letters, and their place in
// the language rotation. Their keys carry no correction letter, so hit
// correction, touch calibration and glide typing leave them alone.
extension KeyboardView {
    /// The custom keyboard chosen in the rotation, on the phone. The iPad
    /// keeps its own layouts.
    var chosenCustomKeyboard: KeyboardCustomKeyboard? {
        guard followsInputLanguage, wantedPadStyle == nil else { return nil }
        return appliedPreferences?.customKeyboard
    }

    /// The custom keyboard whose rows the letters page shows now: not in
    /// English, which keeps QWERTY, and only with the session it types into.
    var customKeyboardLayout: KeyboardCustomKeyboard? {
        guard page == .letters, let keyboard = chosenCustomKeyboard, !session.inputTraits.isEnglish else { return nil }
        if keyboard.engine != .direct, keyboard.engine.language != session.inputTraits.language { return nil }
        return keyboard
    }

    var usesCustomKeyboard: Bool { customKeyboardLayout != nil }

    // MARK: Rows

    func buildCustomRows(_ keyboard: KeyboardCustomKeyboard) {
        customRowsActive = keyboard
        customTextKeys = []
        for keys in keyboard.rows {
            rows.append(keys.map { customKeyItem($0, engine: keyboard.engine) })
        }
    }

    private func customKeyItem(_ spec: KeyboardCustomKeyboard.Key, engine: KeyboardCustomKeyboard.Engine) -> (KeyboardKey, CGFloat) {
        let weight = CGFloat(spec.width)
        switch spec.action {
        case .text:
            let item = key(spec.keycap) { [weak self] in self?.typeCustomKey(spec, engine: engine) }
            item.0.showsPreview = previewsEnabled
            item.0.previewHold = previewHold
            item.0.accessibilityLabel = spec.label.isEmpty ? nil : spec.label
            item.0.accessibilityIdentifier = "vime.custom.key"
            if !spec.swipeUp.isEmpty {
                item.0.hint = spec.swipeUp
                item.0.alternateTitle = spec.swipeUp
                item.0.alternateAction = { [weak self] in self?.typeCustomText(spec.swipeUp, engine: engine, shiftable: false) }
            }
            if spec.keycap.count > 2 { item.0.titleLabel?.adjustsFontSizeToFitWidth = true }
            customTextKeys.append((item.0, spec))
            return (item.0, weight)
        case .delete:
            return (deleteKey(weight: weight).0, weight)
        case .shift:
            let item = symbol("shift", label: String(localized: "切换大小写"), weight: weight) { [weak self] in self?.shift() }
            item.0.accessibilityIdentifier = "vime.key.shift"
            shiftKey = item.0
            return item
        case .space:
            let item = key(String(localized: "空格"), utility: true, weight: weight) { [weak self] in self?.space() }
            item.0.accessibilityIdentifier = "vime.custom.space"
            return item
        case .returnKey:
            let item = symbol("return", label: String(localized: "换行"), weight: weight) { [weak self] in self?.returnTapped() }
            item.0.accessibilityIdentifier = "vime.custom.return"
            return item
        case .cursorLeft, .cursorRight:
            let left = spec.action == .cursorLeft
            let item = symbol(left ? "arrow.left" : "arrow.right",
                              label: left ? String(localized: "光标左移") : String(localized: "光标右移"), weight: weight) { [weak self] in
                guard let self else { return }
                if self.session.isComposing { self.confirmComposition() }
                self.apply([.moveCursor(horizontal: left ? -1 : 1, vertical: 0)])
            }
            item.0.repeats = true
            item.0.accessibilityIdentifier = left ? "vime.custom.left" : "vime.custom.right"
            return item
        }
    }

    private func typeCustomKey(_ key: KeyboardCustomKeyboard.Key, engine: KeyboardCustomKeyboard.Engine) {
        typeCustomText(key.output, engine: engine, shiftable: true)
    }

    /// Text the engine composes goes in character by character; anything
    /// else (marks, phrases) goes in as typed, after what is being composed.
    func typeCustomText(_ text: String, engine: KeyboardCustomKeyboard.Engine, shiftable: Bool) {
        lastShiftTap = 0
        var text = text
        if shiftable, shifted {
            if shiftTypesCapitals || engine == .direct { text = Self.capitalizedForShift(text) }
            if !capsLocked { shifted = false; updateKeyLabels() }
        }
        if engine != .direct, text.allSatisfy({ Self.engineComposes($0, engine: engine) }) {
            var edits: [KeyboardEdit] = []
            for character in text { edits += session.perform(.type(String(character))) }
            apply(edits)
        } else {
            insertSymbol(text)
        }
    }

    /// Shift capitalizes a key's Latin letters; other scripts stay as they are.
    static func capitalizedForShift(_ text: String) -> String {
        text.count == 1 ? text.uppercased() : text.prefix(1).uppercased() + text.dropFirst()
    }

    /// Characters each engine takes into its composition.
    static func engineComposes(_ character: Character, engine: KeyboardCustomKeyboard.Engine) -> Bool {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else { return false }
        let asciiLetter = scalar.isASCII && character.isLetter
        switch engine {
        case .direct: return false
        case .chinese: return asciiLetter
        case .japanese:
            // Romaji, hiragana, katakana and the long vowel mark.
            return asciiLetter || (0x3041...0x3096).contains(scalar.value) || (0x30A1...0x30FA).contains(scalar.value)
                || scalar.value == 0x30FC
        case .korean:
            // Compatibility jamo, as the 2-beolsik keys type them.
            return (0x3131...0x318E).contains(scalar.value)
        }
    }

    /// Keycaps of single Latin letters follow Shift, as the standard letters do.
    func refreshCustomKeyCase() {
        let upper = shifted
        for (button, key) in customTextKeys where key.label.isEmpty && key.output.count == 1 {
            let title = upper ? key.output.uppercased() : key.output
            if button.title(for: .normal) != title { button.setTitle(title, for: .normal) }
        }
    }

    // MARK: Layout

    /// Rows share the height of the three letter rows; keys are sized in
    /// letter-key units against the widest row, and narrower rows are centered.
    func customKeyFrames(metrics: KeyboardMetrics) -> [[CGRect]] {
        let rowCount = rows.count - 1
        guard rowCount > 0 else { return [] }
        let top = metrics.frame(row: 0, column: 0).minY
        let bottom = metrics.frame(row: 2, column: 0).maxY
        let gap = metrics.rowStep - metrics.keyHeight
        let height = (bottom - top - gap * CGFloat(rowCount - 1)) / CGFloat(rowCount)
        let xScale = metrics.width / 440
        let left: CGFloat = 5, span: CGFloat = 430, keyGap: CGFloat = 7
        let units = rows.prefix(rowCount).map { $0.reduce(0) { $0 + $1.1 } }
        let unit = (span + keyGap) / max(10, units.max() ?? 10)
        return rows.prefix(rowCount).enumerated().map { index, row in
            let rowSpan = units[index] * unit - keyGap
            var x = left + (span - rowSpan) / 2
            let y = top + CGFloat(index) * (height + gap)
            return row.map { pair in
                defer { x += pair.1 * unit }
                return CGRect(x: x * xScale, y: y, width: (pair.1 * unit - keyGap) * xScale, height: height)
            }
        }
    }

    // MARK: Rotation

    /// The built-in languages, then the custom keyboards in the rotation.
    var rotationEntries: [KeyboardRotationEntry] {
        var entries = enabledPrimaryLanguages.map(KeyboardRotationEntry.language)
        if wantedPadStyle == nil, followsInputLanguage {
            entries += (appliedPreferences?.customKeyboardSwitches ?? preferences.availableCustomKeyboards).map(KeyboardRotationEntry.custom)
        }
        return entries
    }

    var activeRotationEntry: KeyboardRotationEntry {
        if let keyboard = chosenCustomKeyboard { return .custom(keyboard) }
        return .language(activePrimaryLanguage)
    }

    /// With custom keyboards in the rotation, a swipe up on the language key
    /// goes to the previous (up-left) or next (up-right) entry, and a long
    /// press lists them all. Nil without custom keyboards: the built-in
    /// languages keep their own switch.
    var rotationTargets: (swipe: [KeyboardRotationEntry], all: [KeyboardRotationEntry])? {
        let entries = rotationEntries
        guard entries.contains(where: { if case .custom = $0 { true } else { false } }) else { return nil }
        let active = activeRotationEntry
        guard let index = entries.firstIndex(where: { $0.isSame(as: active) }) else {
            return (Array(entries.prefix(2)), entries)
        }
        let others = entries.enumerated().filter { $0.offset != index }.map(\.element)
        guard others.count > 1 else { return (others, others) }
        let previous = entries[(index - 1 + entries.count) % entries.count]
        let next = entries[(index + 1) % entries.count]
        return ([previous, next], others)
    }

    func configureRotationSwitch(_ key: KeyboardKey, targets: (swipe: [KeyboardRotationEntry], all: [KeyboardRotationEntry])) {
        key.holdOptions = nil; key.holdOptionAction = nil
        if targets.swipe.count == 1, let target = targets.swipe.first {
            key.hint = target.glyph
            key.alternateTitle = target.glyph
            key.alternateAccessibilityName = target.switchAccessibilityName
            key.alternateAction = { [weak self] in self?.switchRotation(to: target) }
            key.swipeOptions = nil
            return
        }
        key.hint = targets.swipe.map(\.glyph).joined(separator: "·")
        key.alternateTitle = nil
        key.alternateAccessibilityName = nil
        key.alternateAction = nil
        key.swipeOptions = targets.swipe.prefix(2).map { target in
            KeyboardKey.SwipeOption(title: target.glyph, accessibilityName: target.switchAccessibilityName,
                                    action: { [weak self] in self?.switchRotation(to: target) })
        }
        let names = targets.all.map(\.name)
        key.holdOptions = { names }
        key.holdOptionAction = { [weak self] name in
            guard let target = targets.all.first(where: { $0.name == name }) else { return }
            self?.switchRotation(to: target)
        }
    }

    /// Moves to an entry of the rotation and remembers it, like the
    /// language switch. A custom keyboard types into its engine's session.
    func switchRotation(to entry: KeyboardRotationEntry) {
        guard followsInputLanguage else { return }
        switch entry {
        case .language(let language):
            preferences.customKeyboardID = nil
            if language == preferences.inputLanguage { reloadPreferences() }
            else { switchInputLanguage(to: language) }
        case .custom(let keyboard):
            preferences.customKeyboardID = keyboard.id
            if keyboard.engine != .direct { preferences.inputLanguage = keyboard.engine.language }
            if session.inputTraits.isEnglish, keyboard.engine == .direct || keyboard.engine.language == activePrimaryLanguage {
                // Stay in this session but leave English for the custom rows.
                applyLanguageToggle()
            }
            reloadPreferences()
        }
        updateAutoCapitalization()
    }
}
