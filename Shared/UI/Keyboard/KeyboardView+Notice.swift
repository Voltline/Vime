import UIKit

/// A short message over the keys, for what an app would show as an alert:
/// a keyboard extension may not present UIAlertController (UIKit aborts it).
extension KeyboardView {
    static let noticeIdentifier = "vime.keyboard.notice"

    /// Shows `text` as a dark toast near the bottom of the keyboard for a few
    /// seconds, clear of panel titles; a tap puts it away. A new notice
    /// replaces the one showing.
    func showNotice(_ text: String) {
        dismissNotice()
        let container = UIControl()
        container.accessibilityIdentifier = Self.noticeIdentifier
        container.isAccessibilityElement = true
        container.accessibilityLabel = text
        // Inverted colors and a shadow keep it apart from whatever it covers.
        container.backgroundColor = .label
        container.layer.shadowColor = UIColor.black.cgColor
        container.layer.shadowOpacity = 0.2
        container.layer.shadowRadius = 8
        container.layer.shadowOffset = CGSize(width: 0, height: 2)
        container.layer.cornerRadius = 12
        container.layer.cornerCurve = .continuous
        container.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .systemBackground
        label.textAlignment = .center
        label.numberOfLines = 0
        label.isUserInteractionEnabled = false
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        addSubview(container)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
            container.centerXAnchor.constraint(equalTo: centerXAnchor),
            container.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            container.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            container.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
        ])
        container.addAction(UIAction { [weak container] _ in container?.removeFromSuperview() }, for: .touchUpInside)
        UIAccessibility.post(notification: .announcement, argument: text)
        // Fade only after the wait: an animation with a delay sets alpha to 0
        // at once, and hit testing reads that value, so taps would fall
        // through to the keys under a notice still on screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak container] in
            guard let container, container.superview != nil else { return }
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseIn]) {
                container.alpha = 0
            } completion: { _ in container.removeFromSuperview() }
        }
    }

    func dismissNotice() {
        for view in subviews where view.accessibilityIdentifier == Self.noticeIdentifier { view.removeFromSuperview() }
    }
}
