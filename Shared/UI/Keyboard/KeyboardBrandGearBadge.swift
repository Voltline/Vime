import UIKit
import VimeCore

/// The optional gear on the toolbar's V (`vime.brandGearBadge`): the eight
/// rounded teeth of the Vime-Engine mark, in the logo blue, at the top
/// right of the brand button like a badge. A ring in the toolbar's colour
/// keeps it apart from the button; the hole shows what lies under it.
final class KeyboardBrandGearBadge: UIView {
    /// The badge's diameter against the brand button's.
    static let sizeRatio: CGFloat = 0.38
    var ringColor: UIColor = KeyboardPalette.background { didSet { setNeedsDisplay() } }
    var holeColor: UIColor = KeyboardPalette.background { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityIdentifier = "vime.brand.gear"
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: KeyboardBrandGearBadge, _: UITraitCollection) in
            view.setNeedsDisplay()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The badge's frame for a brand button: centred on the button's circle
    /// at 45° up and right, the ring included.
    static func frame(for button: CGRect) -> CGRect {
        let radius = min(button.width, button.height) / 2
        let center = CGPoint(x: button.midX + radius * cos(.pi / 4), y: button.midY - radius * sin(.pi / 4))
        let side = 2 * (radius * 2 * sizeRatio / 2 + ring(for: button))
        return CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
    }

    /// 1.5 pt on a 36 pt button.
    private static func ring(for button: CGRect) -> CGFloat { min(button.width, button.height) * 1.5 / 36 }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let outer = bounds.width / 2
        // The ring is the badge's frame less the gear: 1.5 / (diameter * 0.19 + 1.5) of it.
        let gear = outer / (1 + 1.5 / (36 * Self.sizeRatio / 2))
        ringColor.resolvedColor(with: traitCollection).setFill()
        context.fillEllipse(in: bounds)
        let blue = UIColor(cgColor: VimeLogo.blue)
        blue.setFill()
        let tooth = CGSize(width: gear * 0.4, height: gear * 0.5)
        for index in 0..<8 {
            context.saveGState()
            context.translateBy(x: center.x, y: center.y)
            context.rotate(by: CGFloat(index) * .pi / 4)
            UIBezierPath(roundedRect: CGRect(x: -tooth.width / 2, y: -gear, width: tooth.width, height: tooth.height),
                         cornerRadius: gear * 0.08).fill()
            context.restoreGState()
        }
        context.fillEllipse(in: CGRect(x: center.x - gear * 0.74, y: center.y - gear * 0.74, width: gear * 1.48, height: gear * 1.48))
        holeColor.resolvedColor(with: traitCollection).setFill()
        context.fillEllipse(in: CGRect(x: center.x - gear * 0.3, y: center.y - gear * 0.3, width: gear * 0.6, height: gear * 0.6))
    }
}
