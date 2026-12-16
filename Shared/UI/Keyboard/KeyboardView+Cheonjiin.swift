import VimeCore
import UIKit

// The Korean 천지인 pad, laid out as the flick kana pad: the vowel strokes
// ㅣ ㆍ ㅡ on top, the consonant keys below, and utility keys either side.
extension KeyboardView {
    /// Key titles, the consonants each cycles through, and stable IDs.
    static let cheonjiinConsonantTitles = ["ㄱㅋ", "ㄴㄹ", "ㄷㅌ", "ㅂㅍ", "ㅅㅎ", "ㅈㅊ", "ㅇㅁ"]
    static let cheonjiinPunctuation = [".", ",", "?", "!", "~"]

    func buildCheonjiinKeys() {
        func letter(_ title: String, stroke: Character, identifier: String, label: String) -> (KeyboardKey, CGFloat) {
            let item = key(title, weight: 1) { [weak self] in
                guard let self else { return }
                KeyboardPerformance.record(.touchUpToType, since: self.keysContainer.releaseStartedAt)
                guard let session = self.session as? KoreanInputSession else { return }
                self.apply(session.typeCheonjiin(stroke))
            }
            item.0.showsPreview = previewsEnabled
            item.0.previewHold = previewHold
            item.0.accessibilityLabel = label
            item.0.accessibilityIdentifier = "vime.cheonjiin." + identifier
            // Touch calibration learns each key by its first stroke or jamo,
            // apart from the 2-beolsik keys (see hitCalibrationKorean).
            item.0.correctionLetter = stroke
            letterKeys.append(item.0)
            return item
        }
        func vowel(_ index: Int) -> (KeyboardKey, CGFloat) {
            let stroke = CheonjiinComposer.vowelStrokes[index]
            return letter(String(stroke), stroke: stroke, identifier: ["i", "dot", "eu"][index],
                          label: [String(localized: "ㅣ（竖）"), String(localized: "ㆍ（点）"), String(localized: "ㅡ（横）")][index])
        }
        func consonant(_ index: Int) -> (KeyboardKey, CGFloat) {
            let cycle = CheonjiinComposer.consonantKeys[index]
            return letter(Self.cheonjiinConsonantTitles[index], stroke: cycle[0], identifier: "c\(index)",
                          label: cycle.map { KoreanLayout.voiceOverLabel(for: $0) }.joined(separator: " "))
        }
        let next = symbol("arrow.right", label: String(localized: "下一个字"), weight: 1) { [weak self] in
            guard let self, let session = self.session as? KoreanInputSession else { return }
            // Ends a consonant's cycle so its key starts a new one; with
            // nothing to end, moves the caret like the kana pad.
            if !session.endCheonjiinCycle() && !session.isComposing {
                self.apply([.moveCursor(horizontal: 1, vertical: 0)])
            }
        }
        next.0.accessibilityIdentifier = "vime.cheonjiin.next"
        let emoji = symbol("face.smiling", label: String(localized: "表情"), weight: 1) { [weak self] in self?.tapEmojiKey() }
        emoji.0.accessibilityIdentifier = "vime.key.emoji"
        let letters = key("ABC", utility: true, weight: 1) { [weak self] in self?.languageKeyTapped() }
        letters.0.accessibilityIdentifier = "vime.key.language"
        letters.0.accessibilityLabel = session.inputTraits.languageSwitchAccessibilityLabel
        configureQuickSwitch(letters.0)
        let numbers = key("123", utility: true, weight: 1) { [weak self] in
            guard let self else { return }
            self.page = .numbers
            self.rebuildKeys()
        }
        let space = key(String(localized: "空格"), utility: true, weight: 1) { [weak self] in self?.space() }
        space.0.accessibilityIdentifier = "vime.key.space"
        spaceKey = space.0
        let enter = key(String(localized: "换行"), utility: true, weight: 1) { [weak self] in self?.returnTapped() }
        enter.0.accessibilityIdentifier = "vime.key.return"
        configureReturnHold(enter.0)
        returnKey = enter.0
        // A tap cycles . , ? ! like a consonant key; swipes (hinted on the
        // key) enter one mark at once.
        let punctuation = key(".", weight: 1) { [weak self] in
            guard let self, let session = self.session as? KoreanInputSession else { return }
            self.apply(session.typeCheonjiinPunctuation())
        }
        punctuation.0.flickOutputs = Self.cheonjiinPunctuation
        punctuation.0.flickAction = { [weak self, weak button = punctuation.0] flick in
            guard let self else { return }
            if flick == .center { button?.action?(); return }
            self.apply(self.session.perform(.literal(Self.cheonjiinPunctuation[flick.rawValue])))
        }
        punctuation.0.accessibilityLabel = String(localized: "标点")
        punctuation.0.accessibilityIdentifier = "vime.cheonjiin.punctuation"
        punctuation.0.correctionLetter = "."
        let symbols = key(String(localized: "符号"), utility: true, weight: 1) { [weak self] in self?.openSymbolPanel(mode: .symbols) }
        symbols.0.accessibilityIdentifier = "vime.key.symbols"
        rows = [[next, vowel(0), vowel(1), vowel(2), deleteKey(weight: 1)],
                [emoji, consonant(0), consonant(1), consonant(2), space],
                [letters, consonant(3), consonant(4), consonant(5), enter],
                [numbers, punctuation, consonant(6), symbols]]
    }
}
