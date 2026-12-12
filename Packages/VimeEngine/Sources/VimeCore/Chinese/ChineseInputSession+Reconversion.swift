import Foundation

/// The layout a reconversion set aside: its reading is pinyin, which 九宫格,
/// 双拼, 注音, 仓颉 and 速成 cannot type, so the composition runs on the
/// full-pinyin schema and the user's layout returns when it ends.
nonisolated struct ChineseReconversionLayout {
    let layout: ChineseKeyboardLayout
    let shuangpin: ShuangpinScheme
    /// The reading itself is being typed.
    var typing = true
}

extension ChineseInputSession {
    public func reconvert(_ reading: [String], chineseLayout layout: ChineseKeyboardLayout, shuangpin: ShuangpinScheme) -> [KeyboardEdit] {
        guard !reading.isEmpty else { return [] }
        var edits = endReconversion(confirming: true)
        if layout != .fullPinyin {
            setChineseLayout(.fullPinyin)
            reconversionLayout = ChineseReconversionLayout(layout: layout, shuangpin: shuangpin)
        }
        for (index, syllable) in reading.enumerated() {
            if index > 0 { edits += type("'") }
            edits += type(syllable)
        }
        reconversionLayout?.typing = false
        return edits
    }

    /// A key of the user's own layout ends a reconversion: the highlighted
    /// candidate is committed and the key types in that layout. Nil when no
    /// reconversion holds the layout.
    func typeEndingReconversion(_ text: String) -> [KeyboardEdit]? {
        guard let held = reconversionLayout, !held.typing else { return nil }
        // An apostrophe still separates the pinyin being edited.
        if text == "'" && isComposing { return nil }
        return endReconversion(confirming: true) + type(text)
    }

    /// Returns the user's layout once the reconversion's composition is gone.
    public func endReconversion() {
        guard !isComposing else { return }
        _ = endReconversion(confirming: false)
    }

    private func endReconversion(confirming: Bool) -> [KeyboardEdit] {
        guard let held = reconversionLayout else { return [] }
        reconversionLayout = nil
        let edits = confirming && isComposing ? confirm() : []
        setChineseLayout(held.layout, shuangpin: held.shuangpin)
        return edits
    }
}
