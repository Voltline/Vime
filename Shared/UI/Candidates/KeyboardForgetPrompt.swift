import VimeCore
import UIKit

/// What a long press on a candidate offers: one of its characters (以词定字)
/// and removing what Vime learned for it. It covers the whole keyboard: the
/// bubble under the candidate acts, and a touch anywhere else sends
/// `.touchDown` to dismiss it without typing.
final class KeyboardForgetPrompt: UIControl {
    private let highlight = UIView()
    private let bubble = UIView()
    private let shape = CAShapeLayer()
    let confirm = UIButton(type: .system)
    /// The candidate the bubble is about; a new list invalidates it.
    var token: CandidateSelectionToken?
    /// The long-pressed candidate, in this view's coordinates.
    private var anchor = CGRect.zero
    private var characterButtons: [UIButton] = []
    /// A character of the candidate was chosen, by its offset.
    var onCharacter: ((Int) -> Void)?
    private static let characterWidth: CGFloat = 44
    private static let minimumCharacterWidth: CGFloat = 30

    private static let arrow = CGSize(width: 16, height: 8)
    private static let cardHeight: CGFloat = 44

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "vime.forget.prompt"
        highlight.isUserInteractionEnabled = false
        highlight.layer.cornerCurve = .continuous
        bubble.layer.addSublayer(shape)
        bubble.layer.shadowColor = UIColor.black.cgColor
        bubble.layer.shadowOpacity = 0.18
        bubble.layer.shadowRadius = 8
        bubble.layer.shadowOffset = CGSize(width: 0, height: 2)
        confirm.setTitle(String(localized: "删除学习记录"), for: .normal)
        confirm.titleLabel?.font = .systemFont(ofSize: 16)
        confirm.titleLabel?.adjustsFontSizeToFitWidth = true
        confirm.titleLabel?.minimumScaleFactor = 0.7
        confirm.accessibilityIdentifier = "vime.forget.confirm"
        bubble.addSubview(confirm)
        addSubview(highlight)
        addSubview(bubble)
        applyTheme()
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (prompt: KeyboardForgetPrompt, _: UITraitCollection) in
            prompt.applyTheme()
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// `forgetting` names the learned candidate, if it can be forgotten;
    /// `characters` are offered one by one when there are any.
    func present(forgetting text: String?, characters: [String] = [], token: CandidateSelectionToken, anchor: CGRect) {
        self.token = token
        self.anchor = anchor
        confirm.isHidden = text == nil
        if let text { confirm.accessibilityLabel = String(localized: "删除「\(text)」的学习记录？") }
        characterButtons.forEach { $0.removeFromSuperview() }
        characterButtons = characters.enumerated().map { offset, character in
            let button = UIButton(type: .system)
            button.setTitle(character, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 22)
            button.tintColor = KeyboardPalette.text
            button.accessibilityIdentifier = "vime.candidate.character.\(offset)"
            button.accessibilityLabel = String(localized: "只输入「\(character)」")
            button.addAction(UIAction { [weak self] _ in self?.onCharacter?(offset) }, for: .touchUpInside)
            bubble.addSubview(button)
            return button
        }
        isHidden = false
        setNeedsLayout()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, bounds.contains(point) else { return nil }
        for button in characterButtons + [confirm] where !button.isHidden {
            if button.bounds.contains(button.convert(point, from: self)) { return button }
        }
        return self
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let pillHeight = min(anchor.height, 34)
        highlight.frame = CGRect(x: anchor.minX, y: anchor.midY - pillHeight / 2, width: anchor.width, height: pillHeight)
        highlight.layer.cornerRadius = pillHeight / 2

        let arrow = Self.arrow, cardHeight = Self.cardHeight, radius: CGFloat = 12
        let confirmWidth = confirm.isHidden ? 0 : ceil(confirm.intrinsicContentSize.width) + 40
        // A long word's characters narrow so the confirm button keeps its width.
        let available = bounds.width - 16
        let characterWidth = characterButtons.isEmpty ? 0 : max(Self.minimumCharacterWidth,
            min(Self.characterWidth, (available - confirmWidth - 8) / CGFloat(characterButtons.count)))
        let charactersWidth = CGFloat(characterButtons.count) * characterWidth
        let width = min(available, characterButtons.isEmpty ? max(120, confirmWidth) : charactersWidth + confirmWidth + 8)
        let x = min(max(8, anchor.midX - width / 2), bounds.width - 8 - width)
        // Below the candidate by default; above it when the keyboard ends first.
        let below = highlight.frame.maxY + 2 + arrow.height + cardHeight <= bounds.height - 4
        let y = below ? highlight.frame.maxY + 2 : highlight.frame.minY - 2 - arrow.height - cardHeight
        bubble.frame = CGRect(x: x, y: y, width: width, height: arrow.height + cardHeight)
        let card = CGRect(x: 0, y: below ? arrow.height : 0, width: width, height: cardHeight)
        let start = card.minX + (characterButtons.isEmpty ? 0 : 4)
        for (offset, button) in characterButtons.enumerated() {
            button.frame = CGRect(x: start + CGFloat(offset) * characterWidth, y: card.minY, width: characterWidth, height: card.height)
        }
        confirm.frame = CGRect(x: start + charactersWidth, y: card.minY, width: card.maxX - start - charactersWidth, height: card.height)
        let tip = min(max(anchor.midX - x, radius + arrow.width / 2), width - radius - arrow.width / 2)

        let path = UIBezierPath(roundedRect: card, cornerRadius: radius)
        let base = below ? card.minY : card.maxY
        let peak = below ? 0 : bubble.bounds.height
        let triangle = UIBezierPath()
        triangle.move(to: CGPoint(x: tip - arrow.width / 2, y: base))
        triangle.addLine(to: CGPoint(x: tip, y: peak))
        triangle.addLine(to: CGPoint(x: tip + arrow.width / 2, y: base))
        triangle.close()
        path.append(triangle)
        shape.path = path.cgPath
        bubble.layer.shadowPath = path.cgPath
    }

    func applyTheme() {
        highlight.backgroundColor = KeyboardPalette.text.withAlphaComponent(0.12)
        // Skins can make keys translucent; the bubble floats over keys, so it stays opaque.
        shape.fillColor = KeyboardPalette.key.resolvedColor(with: traitCollection).withAlphaComponent(1).cgColor
        confirm.tintColor = .systemRed
        characterButtons.forEach { $0.tintColor = KeyboardPalette.text }
    }
}
