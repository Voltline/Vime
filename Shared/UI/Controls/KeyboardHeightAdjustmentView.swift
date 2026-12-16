import VimeCore
import UIKit

final class KeyboardHeightAdjustmentView: UIView {
    var onChange: ((CGFloat) -> Void)?
    let keyboard = KeyboardView()
    private let grip = Grip()
    private let line = UIView()
    private var startingFactor: CGFloat = 1
    var factor: CGFloat = 1 {
        didSet {
            keyboard.heightFactor = factor; setNeedsLayout()
            grip.accessibilityValue = "\(Int((factor * 100).rounded()))%"
        }
    }
    override init(frame: CGRect) {
        super.init(frame: frame)
        keyboard.isUserInteractionEnabled = false; keyboard.hasFullAccess = false
        // Preview the geometry the docked keyboard uses on this device.
        keyboard.pad = UIDevice.current.userInterfaceIdiom == .pad
        addSubview(keyboard)
        grip.backgroundColor = .tertiarySystemFill; grip.layer.cornerRadius = 10
        line.backgroundColor = .secondaryLabel; line.layer.cornerRadius = 3
        grip.addSubview(line); addSubview(grip)
        grip.accessibilityIdentifier = "vime.height.grip"
        grip.isAccessibilityElement = true; grip.accessibilityLabel = String(localized: "上下拖动调整键盘高度")
        // VoiceOver cannot drag: swiping up or down on the grip steps the height.
        grip.accessibilityTraits = .adjustable
        grip.accessibilityValue = "100%"
        grip.step = { [weak self] up in self?.step(up: up) }
        grip.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag(_:))))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        let screen = window?.windowScene?.screen.bounds.size ?? .zero
        keyboard.padLarge = keyboard.pad && min(screen.width, screen.height) >= 1000
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let height = keyboard.preferredHeight(for: bounds.width)
        keyboard.frame = CGRect(x: 0, y: max(36, bounds.height - height), width: bounds.width, height: height)
        grip.frame = CGRect(x: 8, y: keyboard.frame.minY - 36, width: bounds.width - 16, height: 32)
        line.frame = CGRect(x: (grip.bounds.width - 44) / 2, y: 13, width: 44, height: 6)
    }
    func beginAdjustment() { startingFactor = factor }
    func adjust(translationY: CGFloat) {
        let metrics = KeyboardMetrics(width: max(1, bounds.width), compact: false, showsFooter: true, pad: keyboard.pad, padLarge: keyboard.padLarge)
        let keyPlane = metrics.rowStep * 3 + metrics.keyHeight
        let range = KeyboardPreferences.heightRange
        factor = min(CGFloat(range.upperBound), max(CGFloat(range.lowerBound), startingFactor - translationY / keyPlane))
        onChange?(factor)
    }
    /// One VoiceOver step: 5 percentage points within the allowed range.
    func step(up: Bool) {
        let range = KeyboardPreferences.heightRange
        let next = ((factor * 20).rounded() + (up ? 1 : -1)) / 20
        factor = min(CGFloat(range.upperBound), max(CGFloat(range.lowerBound), next))
        onChange?(factor)
    }
    private final class Grip: UIView {
        var step: ((Bool) -> Void)?
        override func accessibilityIncrement() { step?(true) }
        override func accessibilityDecrement() { step?(false) }
    }
    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        if pan.state == .began { beginAdjustment() }
        if pan.state == .began || pan.state == .changed || pan.state == .ended { adjust(translationY: pan.translation(in: self).y) }
        if pan.state == .cancelled { factor = startingFactor; onChange?(factor) }
    }
}
