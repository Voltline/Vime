import UIKit

/// The row of letters a held key offers (é è ê …), above the key. The finger
/// slides along it to choose; the cell nearest the key starts selected.
final class KeyHoldOptionsPopup: UIView {
    let options: [String]
    private(set) var selectedIndex: Int
    private(set) var cells: [UILabel] = []
    private let padding: CGFloat = 4
    private var cellWidth: CGFloat = 0

    /// `key` is the key's frame in `container`'s coordinates.
    init(options: [String], key: CGRect, in container: CGRect) {
        self.options = options
        selectedIndex = 0
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityIdentifier = "vime.key.holdOptions"
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowOffset = CGSize(width: 0, height: 3)
        layer.shadowRadius = 6
        backgroundColor = KeyboardPalette.key.withAlphaComponent(1)

        cellWidth = min(max(key.width, 30), 44)
        let width = cellWidth * CGFloat(options.count) + padding * 2
        let height = max(44, key.height + 8)
        // The first cell sits over the key; near the right edge the row
        // shifts left and the cell over the key starts selected instead.
        var x = key.midX - padding - cellWidth / 2
        x = min(max(container.minX + 2, x), max(container.minX + 2, container.maxX - width - 2))
        let y = max(container.minY + 2, key.minY - height - 6)
        frame = CGRect(x: x, y: y, width: width, height: height)
        // An opaque rounded card: a path spares the offscreen shadow pass on
        // every frame the row is up.
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        for (index, option) in options.enumerated() {
            let cell = UILabel()
            cell.text = option
            cell.textAlignment = .center
            cell.font = .systemFont(ofSize: 24)
            cell.adjustsFontSizeToFitWidth = true
            cell.minimumScaleFactor = 0.6
            cell.layer.cornerRadius = 7
            cell.layer.cornerCurve = .continuous
            cell.layer.masksToBounds = true
            cell.accessibilityIdentifier = "vime.key.holdOption.\(index)"
            cell.frame = CGRect(x: padding + CGFloat(index) * cellWidth, y: padding, width: cellWidth, height: height - padding * 2)
            addSubview(cell)
            cells.append(cell)
        }
        selectedIndex = index(atX: key.midX)
        paint()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var selectedOption: String { options[selectedIndex] }

    /// Selects the cell under `x`, in the superview's coordinates; past
    /// either end the end cell stays selected.
    func select(atX x: CGFloat) {
        let index = index(atX: x)
        guard index != selectedIndex else { return }
        selectedIndex = index
        paint()
    }

    private func index(atX x: CGFloat) -> Int {
        guard cellWidth > 0 else { return 0 }
        let offset = (x - frame.minX - padding) / cellWidth
        return min(max(0, Int(offset.rounded(.down))), options.count - 1)
    }

    private func paint() {
        for (index, cell) in cells.enumerated() {
            let active = index == selectedIndex
            cell.backgroundColor = active ? KeyboardPalette.accent : .clear
            cell.textColor = active ? .white : KeyboardPalette.text
        }
    }
}
