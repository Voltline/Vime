import UIKit

/// A short message over the keys, for what an app would show as an alert:
/// a keyboard extension may not present UIAlertController (UIKit aborts it).
extension KeyboardView {
    static let noticeIdentifier = "vime.keyboard.notice"

    /// Shows `text` near the top of the keyboard for a few seconds; a tap
    /// puts it away. A new notice replaces the one showing.
    func showNotice(_ text: String) {
        dismissNotice()
        let container = UIControl()
        container.accessibilityIdentifier = Self.noticeIdentifier
        container.isAccessibilityElement = true
        container.accessibilityLabel = text
        container.backgroundColor = .secondarySystemBackground
        container.layer.cornerRadius = 12
        container.layer.cornerCurve = .continuous
        container.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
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
            container.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            container.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            container.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
        ])
        container.addAction(UIAction { [weak container] _ in container?.removeFromSuperview() }, for: .touchUpInside)
        UIAccessibility.post(notification: .announcement, argument: text)
        UIView.animate(withDuration: 0.25, delay: 4, options: [.allowUserInteraction, .curveEaseIn]) {
            container.alpha = 0
        } completion: { _ in container.removeFromSuperview() }
    }

    func dismissNotice() {
        for view in subviews where view.accessibilityIdentifier == Self.noticeIdentifier { view.removeFromSuperview() }
    }
}
