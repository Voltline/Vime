import Foundation
import CoreGraphics

/// Measured from the supplied 1320 px screenshot (440 pt @3x).
/// These coordinates keep the small letter keys and the asymmetric bottom row
/// independent of labels, locale, and the host's return-key type.
struct KeyboardMetrics {
    /// Owned by the keyboard, never inferred from a host view's safe-area margin.
    static let toolbarTopInset: CGFloat = 8
    /// The docked iPad keyboard is at least this wide (iPad mini portrait is 744 pt).
    /// The floating keyboard is narrower and keeps the iPhone layout.
    static let padMinimumWidth: CGFloat = 600
    let width: CGFloat
    let compact: Bool
    let showsFooter: Bool
    var heightFactor: CGFloat = 1
    var availableHeight: CGFloat? = nil
    /// Padding the host already draws above the keyboard (see
    /// `KeyboardHostPadding`). A portrait phone keyboard gives it back from
    /// its own height: first the toolbar's top inset, then the key rows.
    var hostTopPadding: CGFloat = 0
    /// The keyboard runs on an iPad. Only a docked, full-width keyboard uses the iPad layout.
    var pad = false
    /// A 13" iPad (screen's short side at least 1000 pt): the full-size layout
    /// with its own number row, as on Apple's keyboard for that size.
    var padLarge = false
    /// iPad's docked keyboard: its own key plan (`padStyle`), taller rows and
    /// a toolbar that does not grow with the width.
    var regular: Bool { pad && !compact && width >= Self.padMinimumWidth }
    enum PadStyle: Equatable { case standard, full }
    var padStyle: PadStyle? { regular ? (padLarge ? .full : .standard) : nil }
    var scale: CGFloat { min(width / 440, 1.3) }
    var toolbarButtonDiameter: CGFloat { compact ? 30 : regular ? 36 : 34.5 * scale }
    /// Compact and iPad toolbars align to the painted key edges with fixed gaps;
    /// the portrait phone toolbar scales with the width.
    var alignsToolbarToKeys: Bool { compact || regular }
    // Use the painted first-row edges for every compact header and panel.
    // Toolbar gaps stay fixed even when UIKit changes the keyboard's width.
    var contentLeft: CGFloat { padStyle == nil ? frame(row: 0, column: 0).minX : padPlane.minX }
    var contentRight: CGFloat { padStyle == nil ? frame(row: 0, column: 9).maxX : padPlane.maxX }
    var contentWidth: CGFloat { contentRight - contentLeft }
    static let toolbarGap: CGFloat = 8
    /// iPad has no system globe below the keyboard; it sits at the toolbar's leading edge.
    var showsToolbarGlobe: Bool { regular && showsFooter }
    /// The portrait phone toolbar's inset from the keyboard's top and side
    /// edges: the same on both, so the corner buttons sit concentric with the
    /// keyboard's rounded corners.
    var toolbarEdgeInset: CGFloat { 12 * width / 440 }
    /// Where toolbar buttons start: the edge inset on a portrait phone, a
    /// fixed gap above the aligned compact and iPad toolbars.
    var toolbarTop: CGFloat { alignsToolbarToKeys ? Self.toolbarTopInset : toolbarEdgeInset - hostPaddingFromHeader }
    /// The host padding this layout gives back, and how much of it the header takes.
    var hostPaddingReturned: CGFloat { alignsToolbarToKeys ? 0 : max(0, hostTopPadding) }
    var hostPaddingFromHeader: CGFloat { min(hostPaddingReturned, toolbarEdgeInset) }
    func trailingToolbarFrame(index: Int) -> CGRect {
        let spacing = max(44, alignsToolbarToKeys ? toolbarButtonDiameter + Self.toolbarGap : 46 * width / 440)
        let x = alignsToolbarToKeys
            ? contentRight - toolbarButtonDiameter - CGFloat(index) * spacing
            : width - toolbarEdgeInset - toolbarButtonDiameter - CGFloat(index) * spacing
        return CGRect(x: x, y: toolbarTop, width: toolbarButtonDiameter, height: toolbarButtonDiameter)
    }
    /// The globe (when the keyboard draws one in its toolbar), then the brand button.
    func leadingToolbarFrame(index: Int) -> CGRect {
        let spacing = max(44, toolbarButtonDiameter + Self.toolbarGap)
        return CGRect(x: contentLeft + CGFloat(index) * spacing, y: toolbarTop,
                      width: toolbarButtonDiameter, height: toolbarButtonDiameter)
    }
    // Include space below the toolbar, as well as its top inset and controls.
    // Otherwise a 30 pt control at y=8 touches the first key at y=38.
    var headerHeight: CGFloat {
        compact || regular ? Self.toolbarTopInset + toolbarButtonDiameter + (regular ? 10 : 8) : max(44, 56 * scale) - hostPaddingFromHeader
    }
    /// iPad keys grow with the screen: about 64 pt on an 11" iPad in portrait and
    /// 76 pt on a 13" iPad in landscape, with a fixed 10 pt gap between rows.
    private var padKeyHeight: CGFloat {
        // The full-size plane adds a number row, so its rows start lower.
        padStyle == .full ? min(76, 20 + width * 0.04) : min(76, 44 + width * 0.024)
    }
    /// Rows of the key plane in units of a letter row: the full-size layout's
    /// number row is shorter than the others.
    private var planeRowUnits: CGFloat { padStyle == .full ? 4 + Self.padNumberRowRatio : 4 }
    private var planeGaps: CGFloat { padStyle == .full ? 4 : 3 }
    static let padNumberRowRatio: CGFloat = 0.75
    private var baseKeyHeight: CGFloat { compact ? 39 : regular ? padKeyHeight : 46.5 * scale }
    private var baseRowStep: CGFloat { compact ? 48 : regular ? padKeyHeight + 10 : 56 * scale }
    /// Space below the last row. iPad has no system bar there, so its keys need their own margin.
    private var bottomInset: CGFloat { regular ? 8 : 1.5 * scale }
    // A shorter portrait preference must not squeeze the landscape key plane
    // on its own, but the rows always fit the height UIKit actually gives.
    private var effectiveHeightFactor: CGFloat {
        guard compact else {
            guard let availableHeight, availableHeight > 0 else { return heightFactor }
            // A host can retain a shorter input-view frame across reconnects.
            // Lay out all four rows in that actual space, while preferredHeight
            // continues to use the user's factor without a feedback loop.
            let keyPlane = availableHeight - headerHeight - footerHeight - bottomInset
            return max(0.1, keyPlane / basePlaneHeight)
        }
        guard let availableHeight, availableHeight > 0 else { return max(1, heightFactor) }
        // UIKit keeps the input view's height through a rotation, so a shorter
        // portrait height can arrive in landscape (or a taller one). Fill that
        // actual key plane without feeding its imposed size into our intrinsic height.
        let keyPlane = availableHeight - headerHeight - footerHeight - bottomInset
        return max(0.1, keyPlane / basePlaneHeight)
    }
    private var basePlaneHeight: CGFloat {
        baseKeyHeight * planeRowUnits + (baseRowStep - baseKeyHeight) * planeGaps
    }
    var keyHeight: CGFloat { baseKeyHeight * effectiveHeightFactor }
    var rowStep: CGFloat { baseRowStep * effectiveHeightFactor }
    /// Rows, gaps included, from the first row's top to the last row's bottom.
    var keyPlaneHeight: CGFloat { basePlaneHeight * effectiveHeightFactor }
    var contentHeight: CGFloat { headerHeight + keyPlaneHeight + bottomInset }
    /// Four rows spread over the key plane: the flick and nine-key pads keep
    /// their four rows when the full-size iPad plane holds five.
    var gridRowStep: CGFloat { (keyPlaneHeight + rowStep - keyHeight) / 4 }
    var gridKeyHeight: CGFloat { gridRowStep - (rowStep - keyHeight) }
    // Reserve a footer only for our own globe. UIKit owns the system controls
    // outside this view; reserving them here again leaves a blank bottom band.
    // The iPad globe lives in the toolbar instead.
    var footerHeight: CGFloat { showsFooter && !regular ? (compact ? 36 : 78 * scale) : 0 }
    // Laid out in a given height, the key rows already fill what is left.
    var height: CGFloat {
        contentHeight + footerHeight - (availableHeight == nil ? hostPaddingReturned - hostPaddingFromHeader : 0)
    }

    // MARK: iPad key plane

    static let padGap: CGFloat = 10
    /// Row width in key units: the standard iPad rows are 11.5 keys wide,
    /// the full-size ones 14.5 (numbers, tab, and the brackets on the right).
    var padRowUnits: CGFloat { padStyle == .full ? 14.5 : 11.5 }
    /// The standard layout's keys stop growing at this pitch; the extra
    /// width becomes margins. The full-size layout spans the screen like Apple's.
    static let padMaximumUnit: CGFloat = 96
    /// The painted span of the iPad rows.
    var padPlane: CGRect {
        let available = width - 12 + Self.padGap
        var unit = available / padRowUnits
        if padStyle == .standard { unit = min(unit, Self.padMaximumUnit) }
        let span = unit * padRowUnits - Self.padGap
        return CGRect(x: (width - span) / 2, y: headerHeight, width: span, height: keyPlaneHeight)
    }
    /// The phone's flick and nine-key pads keep their plan on an iPad: no
    /// wider than this, centered under the toolbar.
    static let padGridMaximumWidth: CGFloat = 660
    private var gridSpan: (width: CGFloat, left: CGFloat) {
        guard regular, width > Self.padGridMaximumWidth else { return (width, 0) }
        return (Self.padGridMaximumWidth, (width - Self.padGridMaximumWidth) / 2)
    }

    /// One iPad row of keys measured in units (`weights`), after `indent`
    /// units of empty space. `heights` are the relative heights of all rows.
    func padRowFrames(row: Int, heights: [CGFloat], indent: CGFloat, weights: [CGFloat], units: CGFloat) -> [CGRect] {
        let plane = padPlane
        let gap = rowStep - keyHeight
        let total = heights.reduce(0, +)
        let rowsHeight = keyPlaneHeight - gap * CGFloat(heights.count - 1)
        let y = plane.minY + heights[..<row].reduce(0, +) / total * rowsHeight + CGFloat(row) * gap
        let height = heights[row] / total * rowsHeight
        let unit = (plane.width + Self.padGap) / units
        var x = plane.minX + indent * unit
        return weights.map { weight in
            defer { x += weight * unit }
            return CGRect(x: x, y: y, width: weight * unit - Self.padGap, height: height)
        }
    }

    func numberPadFrame(row: Int, column: Int, equalColumns: Bool = false) -> CGRect {
        // Digits occupy the central 3 × 3 grid; utilities flank it in
        // columns of one width, as on the kana pad. The number pad's side
        // columns are 10% narrower than an even fifth, the digits share the rest.
        let positions: [CGFloat] = equalColumns ? [5, 84.08, 176.69, 269.3, 361.92] : [5, 74, 173.3, 272.7, 372]
        let widths: [CGFloat] = equalColumns ? [73.08, 86.61, 86.61, 86.61, 73.08] : [63, 93.3, 93.3, 93.3, 63]
        let span = gridSpan
        return CGRect(x: span.left + positions[column] * span.width / 440, y: headerHeight + CGFloat(row) * gridRowStep,
                      width: widths[column] * span.width / 440, height: gridKeyHeight)
    }

    /// Flick kana: a 3 × 4 grid of kana keys between two utility columns.
    /// A key spanning two rows (確定) covers the gap between them.
    func kanaFrame(row: Int, column: Int, rows span: Int = 1) -> CGRect {
        let positions: [CGFloat] = [5, 74, 173.3, 272.7, 372]
        let widths: [CGFloat] = [63, 93.3, 93.3, 93.3, 63]
        let grid = gridSpan
        return CGRect(x: grid.left + positions[column] * grid.width / 440, y: headerHeight + CGFloat(row) * gridRowStep,
                      width: widths[column] * grid.width / 440, height: gridKeyHeight + CGFloat(span - 1) * gridRowStep)
    }

    /// `bottomKeys` is 5 on the number and symbol pages, which have no
    /// language key: 符号 takes its place and the space bar the comma's.
    /// A rearranged bottom row: 123 and return keep their frames, the keys
    /// between them keep their standard widths (`middle`, nil for the space
    /// bar), and the space bar takes what is left.
    func bottomFrame(column: Int, middle: [CGFloat?]) -> CGRect {
        let standard = frame(row: 3, column: 0)
        guard column > 0 else { return standard }
        let returnKey = frame(row: 3, column: 5)
        guard column <= middle.count else { return returnKey }
        let xScale = width / 440
        let start: CGFloat = 70.7, end: CGFloat = 342.3, gap: CGFloat = 6.6
        let fixed = middle.compactMap { $0 }.reduce(0, +)
        let spaces = CGFloat(middle.count - middle.compactMap { $0 }.count)
        let flexible = max(36.8, (end - start - fixed - gap * CGFloat(middle.count - 1)) / max(1, spaces))
        var x = start
        for index in 0..<(column - 1) { x += (middle[index] ?? flexible) + gap }
        return CGRect(x: x * xScale, y: standard.minY, width: (middle[column - 1] ?? flexible) * xScale, height: standard.height)
    }

    func frame(row: Int, column: Int, letters: Bool = true, prolonged: Bool = false, bottomKeys: Int = 6) -> CGRect {
        let xScale = width / 440
        let y = headerHeight + CGFloat(row) * rowStep
        let x: CGFloat
        let keyWidth: CGFloat
        if row == 3 {
            let positions: [CGFloat] = [5, 70.7, 114.5, 158.3, 301.1, 348.6]
            let widths: [CGFloat] = [59.8, 36.8, 36.8, 136.5, 41.2, 86.4]
            if bottomKeys == 5 && column >= 2 {
                // ABC, emoji, space, 符号 (where the language key is), return.
                x = column == 2 ? positions[2] : positions[column + 1]
                keyWidth = column == 2 ? positions[4] - 6.3 - positions[2] : widths[column + 1]
            } else {
                x = positions[column]
                keyWidth = widths[column]
            }
        } else if letters && row == 1 && !prolonged {
            x = 27.5 + CGFloat(column) * 43.75
            keyWidth = 36.8
        } else if row == 2 {
            let positions: [CGFloat] = [5, 70.7, 114.5, 158.3, 202.1, 245.9, 289.7, 333.5, 385.4]
            x = positions[column]
            keyWidth = column == 0 || column == 8 ? 49.6 : 36.8
        } else {
            x = 5 + CGFloat(column) * 43.8
            keyWidth = 36.8
        }
        return CGRect(x: x * xScale, y: y, width: keyWidth * xScale, height: keyHeight)
    }
}
