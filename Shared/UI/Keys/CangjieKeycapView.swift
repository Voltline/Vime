import VimeCore
import UIKit

/// Keycap presentation for Cangjie (倉頡), Quick (速成) and 五笔 letter keys:
/// a large centered radical with its uppercase Latin letter tucked in the
/// bottom-trailing corner (the inverse hierarchy of 双拼's `keyHints`).
///
/// Stage B calls `configureKey(_:letter:)` and `updateMetrics(on:scale:compact:)`
/// from `KeyboardView+Keys.swift`; `CangjieKeycapView` can also be embedded
/// standalone (for example in previews or settings).
final class CangjieKeycapView: UIView {
    let radicalLabel = UILabel()
    let letterLabel = UILabel()

    init(letter: Character) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false

        radicalLabel.text = CangjieRadicals.radical(for: letter) ?? String(letter).uppercased()
        radicalLabel.textAlignment = .center
        radicalLabel.textColor = KeyboardPalette.text
        radicalLabel.font = .systemFont(ofSize: 21)
        addSubview(radicalLabel)

        letterLabel.text = String(letter).uppercased()
        letterLabel.textAlignment = .right
        letterLabel.textColor = Self.cornerLetterColor(for: traitCollection)
        letterLabel.font = .systemFont(ofSize: 9, weight: .medium)
        addSubview(letterLabel)

        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (view: CangjieKeycapView, _) in
            view.radicalLabel.textColor = KeyboardPalette.text
            view.letterLabel.textColor = Self.cornerLetterColor(for: view.traitCollection)
        }
    }

    private static func cornerLetterColor(for traitCollection: UITraitCollection) -> UIColor {
        let alpha: CGFloat = traitCollection.accessibilityContrast == .high ? 0.8 : 0.55
        return KeyboardPalette.text.withAlphaComponent(alpha)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyMetrics(radicalFontSize: CGFloat, scale: CGFloat, compact: Bool) {
        radicalLabel.font = .systemFont(ofSize: radicalFontSize)
        letterLabel.font = .systemFont(ofSize: compact ? 8 : 9 * scale, weight: .medium)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        radicalLabel.frame = bounds
        let insetX: CGFloat = 3
        let insetY: CGFloat = 2
        let letterHeight = max(10, ceil(letterLabel.font.lineHeight))
        letterLabel.frame = CGRect(
            x: insetX,
            y: max(0, bounds.height - letterHeight - insetY),
            width: max(0, bounds.width - insetX * 2),
            height: letterHeight
        )
    }

    // MARK: - KeyboardKey integration helpers (for Stage B)

    private static let cornerBadgeTag = 0x434A_4B43 // "CJKC"

    /// Configures a `KeyboardKey` with the centered Cangjie radical as its main
    /// title, its VoiceOver label (`"日，A"`), and a small uppercase Latin letter
    /// badge in the bottom-trailing corner so it never collides with top-center
    /// swipe-up symbol hints.
    /// `roots` maps lowercase letters to what their keys show: the 仓颉
    /// radicals by default, or 五笔's key names. A letter without one (五笔's
    /// Z) keeps its plain letter key.
    static func configureKey(_ key: KeyboardKey, letter: Character,
                             roots: [Character: String] = CangjieRadicals.mapping) {
        key.correctionLetter = letter
        guard let lower = String(letter).lowercased().first, let radical = roots[lower] else { return }
        key.setTitle(radical, for: .normal)
        key.accessibilityLabel = "\(radical)，\(String(lower).uppercased())"

        let badge: UILabel
        if let existing = key.viewWithTag(cornerBadgeTag) as? UILabel {
            badge = existing
        } else {
            let label = UILabel()
            label.tag = cornerBadgeTag
            label.isUserInteractionEnabled = false
            label.isAccessibilityElement = false
            label.textAlignment = .right
            label.translatesAutoresizingMaskIntoConstraints = false
            key.addSubview(label)
            NSLayoutConstraint.activate([
                label.trailingAnchor.constraint(equalTo: key.trailingAnchor, constant: -3),
                label.bottomAnchor.constraint(equalTo: key.bottomAnchor, constant: -2),
            ])
            badge = label
        }
        badge.text = String(letter).uppercased()
        badge.textColor = cornerLetterColor(for: key.traitCollection)
        badge.font = .systemFont(ofSize: 9, weight: .medium)
        badge.isHidden = key.hasSkinArtwork
    }

    /// Updates the corner Latin letter badge font and visibility when key
    /// metrics or skins change.
    static func updateMetrics(on key: KeyboardKey, scale: CGFloat, compact: Bool) {
        guard let badge = key.viewWithTag(cornerBadgeTag) as? UILabel else { return }
        badge.font = .systemFont(ofSize: compact ? 8 : 9 * scale, weight: .medium)
        badge.textColor = cornerLetterColor(for: key.traitCollection)
        badge.isHidden = key.hasSkinArtwork
    }

    /// Removes any Cangjie corner letter badge from a reused `KeyboardKey`.
    static func removeBadge(from key: KeyboardKey) {
        key.viewWithTag(cornerBadgeTag)?.removeFromSuperview()
    }
}
