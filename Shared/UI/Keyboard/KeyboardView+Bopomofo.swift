import VimeCore
import UIKit

// 注音: the 大千 keyboard's four rows of symbols above the usual bottom row.
extension KeyboardView {
    func buildBopomofoRows() {
        for (index, symbols) in Bopomofo.rows.enumerated() {
            var row: [(KeyboardKey, CGFloat)] = []
            for symbol in symbols {
                row.append(bopomofoKey(symbol))
            }
            if index == Bopomofo.rows.count - 1 { row.append(deleteKey(weight: 1)) }
            rows.append(row)
        }
    }

    func bopomofoKey(_ symbol: Character) -> (KeyboardKey, CGFloat) {
        let value = String(symbol)
        let item = key(value) { [weak self] in
            guard let self else { return }
            KeyboardPerformance.record(.touchUpToType, since: self.keysContainer.releaseStartedAt)
            self.apply(self.session.perform(.type(value)))
        }
        item.0.showsPreview = previewsEnabled
        item.0.previewHold = previewHold
        item.0.accessibilityIdentifier = "vime.key." + value
        item.0.accessibilityLabel = Self.bopomofoAccessibilityLabel(symbol)
        letterKeys.append(item.0)
        return item
    }

    /// VoiceOver reads a symbol as itself; a tone mark by its tone.
    static func bopomofoAccessibilityLabel(_ symbol: Character) -> String {
        switch symbol {
        case "ˊ": String(localized: "二声")
        case "ˇ": String(localized: "三声")
        case "ˋ": String(localized: "四声")
        case "˙": String(localized: "轻声")
        default: String(symbol)
        }
    }
}

extension KeyboardMetrics {
    /// 注音's five rows share the height of the usual four: the keys get
    /// shorter, the gaps stay. Each symbol row is laid out in eleven equal
    /// columns, a shorter row centred; the last row is the usual bottom row.
    func bopomofoFrame(row: Int, column: Int, count: Int) -> CGRect {
        let gap = rowStep - keyHeight
        let height = (rowStep * 3 + keyHeight - gap * 4) / 5
        let y = headerHeight + CGFloat(row) * (height + gap)
        if row == Bopomofo.rows.count {
            var frame = frame(row: 3, column: column, bottomKeys: count)
            frame.origin.y = y
            frame.size.height = height
            return frame
        }
        let xScale = width / 440
        let keyWidth: CGFloat = (430 - 10 * 5.5) / 11
        let step = keyWidth + 5.5
        let x = 5 + CGFloat(11 - count) * step / 2 + CGFloat(column) * step
        return CGRect(x: x * xScale, y: y, width: keyWidth * xScale, height: height)
    }
}
