import VimeCore
import UIKit

/// Caret keys, clipboard actions and editing keys in place of the letters.
/// Five columns on three rows: the caret pad on the left, clipboard and
/// editing keys on the right. Arrows, word steps and backspace repeat while held.
final class KeyboardEditPanel: UIView {
    private(set) var buttons: [KeyboardEditAction: UIButton] = [:]
    /// The rewrites offered for the selection, shown in place of the keys
    /// after 转换 until one is chosen or 返回 is tapped.
    private(set) var transformButtons: [UIButton] = []
    private(set) var transformBack = UIButton(type: .custom)
    var showsTransforms: Bool { !transformButtons.isEmpty }
    var onTransform: ((KeyboardTextTransform) -> Void)?
    private let notice = UILabel()
    private var repeatTimer: Timer?
    private var repeatingAction: KeyboardEditAction?
    /// The repeating key under a finger, from touch-down to release.
    private var pressedAction: KeyboardEditAction?
    /// The held key is repeating: actions now are repeats, not the press.
    private(set) var isRepeating = false
    var onAction: ((KeyboardEditAction) -> Void)?
    var contentMargins = UIEdgeInsets(top: 4, left: 8, bottom: 8, right: 8) { didSet { setNeedsLayout() } }
    static let repeatDelay: TimeInterval = 0.4
    static let repeatInterval: TimeInterval = 0.08

    /// 转换 is off until it is ready to ship; its code stays for later.
    static let offersTransforms = false

    /// Copy and cut are off: hosts hand the keyboard only part of a
    /// selection (on a device, its first sentence), so they copied part of
    /// it and cut deleted the rest. Their code stays for when there is a way
    /// to read a whole selection; the system's menu copies and cuts.
    static let offersCopyAndCut = false

    /// Grid placement: column, row and width in columns. Without 复制 and
    /// 剪切, 删除 and 换行 take their cells; without 转换, 粘贴 takes its cell.
    private static let placement: [(KeyboardEditAction, CGFloat, Int, CGFloat)] = (offersCopyAndCut ? [
        (.lineStart, 0, 0, 1), (.up, 1, 0, 1), (.lineEnd, 2, 0, 1), (.copy, 3, 0, 1), (.deleteBackward, 4, 0, 1),
        (.left, 0, 1, 1), (.down, 1, 1, 1), (.right, 2, 1, 1), (.cut, 3, 1, 1), (.newline, 4, 1, 1),
    ] : [
        (.lineStart, 0, 0, 1), (.up, 1, 0, 1), (.lineEnd, 2, 0, 1), (.deleteBackward, 3, 0, 2),
        (.left, 0, 1, 1), (.down, 1, 1, 1), (.right, 2, 1, 1), (.newline, 3, 1, 2),
    ]) + [(.wordLeft, 0, 2, 1), (.wordRight, 1, 2, 1)]
        + (offersTransforms ? [(.transform, 2, 2, 1), (.paste, 3, 2, 2)] : [(.paste, 2, 2, 3)])

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "vime.edit"
        for (action, _, _, _) in Self.placement {
            let button = UIButton(type: .custom)
            button.accessibilityIdentifier = "vime.edit.\(action.rawValue)"
            button.accessibilityLabel = Self.accessibilityLabel(action)
            button.layer.cornerRadius = 10; button.layer.cornerCurve = .continuous
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.6
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            button.titleLabel?.textAlignment = .center
            if let symbol = Self.symbol(action) {
                button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)), for: .normal)
            }
            if let title = Self.title(action) {
                button.setTitle(title, for: .normal)
                if Self.symbol(action) != nil {
                    var configuration = UIButton.Configuration.plain()
                    configuration.imagePadding = 6
                    configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4)
                    configuration.titleLineBreakMode = .byTruncatingTail
                    button.configuration = configuration
                }
            }
            if action.repeats {
                button.addAction(UIAction { [weak self] _ in
                    self?.pressedAction = action
                    self?.beginRepeat(action)
                }, for: .touchDown)
                // An activation without a touch-down (VoiceOver, Switch
                // Control) still acts once. A press that slid off and came
                // back acted on its touch-down already.
                button.addAction(UIAction { [weak self] _ in
                    guard let self else { return }
                    if self.pressedAction != action { self.onAction?(action) }
                    self.pressedAction = nil
                    self.endRepeat()
                }, for: .touchUpInside)
                for event in [UIControl.Event.touchUpOutside, .touchCancel] {
                    button.addAction(UIAction { [weak self] _ in
                        self?.pressedAction = nil
                        self?.endRepeat()
                    }, for: event)
                }
                button.addAction(UIAction { [weak self] _ in self?.endRepeat() }, for: .touchDragExit)
            } else {
                button.addAction(UIAction { [weak self] _ in self?.onAction?(action) }, for: .touchUpInside)
            }
            addSubview(button)
            buttons[action] = button
        }
        transformBack.accessibilityIdentifier = "vime.edit.transform.back"
        transformBack.setTitle(String(localized: "返回"), for: .normal)
        transformBack.setImage(UIImage(systemName: "chevron.backward", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)), for: .normal)
        transformBack.layer.cornerRadius = 10; transformBack.layer.cornerCurve = .continuous
        transformBack.isHidden = true
        transformBack.addAction(UIAction { [weak self] _ in self?.hideTransforms() }, for: .touchUpInside)
        addSubview(transformBack)
        notice.font = .preferredFont(forTextStyle: .caption1)
        notice.adjustsFontForContentSizeCategory = true
        notice.adjustsFontSizeToFitWidth = true
        notice.minimumScaleFactor = 0.7
        notice.textAlignment = .center
        notice.accessibilityIdentifier = "vime.edit.notice"
        addSubview(notice)
        applyTheme()
        update(hasFullAccess: true, hasSelection: false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isHidden: Bool { didSet { if isHidden { endRepeat() } } }
    override func didMoveToWindow() { super.didMoveToWindow(); if window == nil { endRepeat() } }

    /// Copy and cut need text selected in the field; all three need Full
    /// Access, which lets a keyboard read and write the clipboard.
    func update(hasFullAccess: Bool, hasSelection: Bool) {
        for (action, button) in buttons {
            let enabled = (!action.needsClipboard || hasFullAccess) && (!action.needsSelection || hasSelection)
            button.isEnabled = enabled
            button.alpha = enabled ? 1 : 0.4
            if !hasFullAccess && action.needsClipboard {
                button.accessibilityHint = String(localized: "需要允许键盘完全访问")
            } else if action.needsSelection && !hasSelection {
                button.accessibilityHint = String(localized: "先在文本中选中文字")
            } else {
                button.accessibilityHint = nil
            }
        }
        if !hasSelection { hideTransforms() }
        notice.text = hasFullAccess ? nil
            : Self.offersCopyAndCut ? String(localized: "复制、剪切和粘贴需允许完全访问") : String(localized: "粘贴需允许完全访问")
        notice.isHidden = hasFullAccess
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let noticeHeight: CGFloat = notice.isHidden ? 0 : 22
        let area = bounds.inset(by: contentMargins)
        let spacing: CGFloat = 6
        let columns: CGFloat = 5, rows: CGFloat = 3
        let unitWidth = (area.width - spacing * (columns - 1)) / columns
        let unitHeight = max(0, (area.height - noticeHeight - spacing * (rows - 1)) / rows)
        for (action, column, row, span) in Self.placement {
            guard let button = buttons[action] else { continue }
            let x = area.minX + column * (unitWidth + spacing)
            let y = area.minY + CGFloat(row) * (unitHeight + spacing)
            button.frame = CGRect(x: x, y: y, width: span * unitWidth + (span - 1) * spacing, height: unitHeight).integral
        }
        notice.frame = CGRect(x: area.minX, y: area.maxY - noticeHeight, width: area.width, height: noticeHeight)
        // Choices fill the grid two columns wide, back in the last cell.
        let cells = transformButtons + (showsTransforms ? [transformBack] : [])
        for (index, button) in cells.enumerated() {
            let column = CGFloat(index % 2) * 2.5, row = CGFloat(index / 2)
            let width = 2.5 * unitWidth + 1.5 * spacing
            button.frame = CGRect(x: area.minX + column * (unitWidth + spacing), y: area.minY + row * (unitHeight + spacing),
                                  width: width, height: unitHeight).integral
        }
        // A narrow key stacks its symbol over its title so the title fits.
        for button in buttons.values {
            guard var configuration = button.configuration else { continue }
            let stacked = button.bounds.width < 96
            guard (configuration.imagePlacement == .top) != stacked else { continue }
            configuration.imagePlacement = stacked ? .top : .leading
            configuration.imagePadding = stacked ? 2 : 6
            button.configuration = configuration
        }
    }

    /// Shows the rewrites in place of the keys, at most five so the grid
    /// keeps a cell for 返回.
    func showTransforms(_ options: [(transform: KeyboardTextTransform, result: String)]) {
        hideTransforms()
        guard !options.isEmpty else { return }
        for (transform, result) in options.prefix(5) {
            let button = UIButton(type: .custom)
            button.accessibilityIdentifier = "vime.edit.transform.\(transform.rawValue)"
            button.accessibilityLabel = transform.title
            button.accessibilityValue = result
            var configuration = UIButton.Configuration.plain()
            configuration.title = transform.title
            configuration.subtitle = result.replacingOccurrences(of: "\n", with: " ")
            configuration.titleAlignment = .center
            configuration.titleLineBreakMode = .byTruncatingTail
            configuration.subtitleLineBreakMode = .byTruncatingTail
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6)
            button.configuration = configuration
            button.layer.cornerRadius = 10; button.layer.cornerCurve = .continuous
            button.addAction(UIAction { [weak self] _ in
                self?.hideTransforms()
                self?.onTransform?(transform)
            }, for: .touchUpInside)
            addSubview(button)
            transformButtons.append(button)
        }
        for button in buttons.values { button.isHidden = true }
        transformBack.isHidden = false
        applyTheme()
        setNeedsLayout()
        UIAccessibility.post(notification: .layoutChanged, argument: transformButtons.first)
    }

    func hideTransforms() {
        guard showsTransforms else { return }
        for button in transformButtons { button.removeFromSuperview() }
        transformButtons = []
        transformBack.isHidden = true
        for button in buttons.values { button.isHidden = false }
        setNeedsLayout()
        UIAccessibility.post(notification: .layoutChanged, argument: buttons[.transform])
    }

    func applyTheme() {
        for (action, button) in buttons {
            let utility = action == .deleteBackward || action == .newline || action.needsClipboard
            button.backgroundColor = utility ? KeyboardPalette.utility : KeyboardPalette.key
            button.tintColor = KeyboardPalette.text
            button.setTitleColor(KeyboardPalette.text, for: .normal)
            button.titleLabel?.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 15))
            if var configuration = button.configuration {
                configuration.baseForegroundColor = KeyboardPalette.text
                configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                    var attributes = attributes
                    attributes.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 15))
                    return attributes
                }
                button.configuration = configuration
            }
        }
        for button in transformButtons {
            button.backgroundColor = KeyboardPalette.key
            guard var configuration = button.configuration else { continue }
            configuration.baseForegroundColor = KeyboardPalette.text
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 15, weight: .medium))
                return attributes
            }
            configuration.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12))
                attributes.foregroundColor = KeyboardPalette.text.withAlphaComponent(0.6)
                return attributes
            }
            button.configuration = configuration
        }
        transformBack.backgroundColor = KeyboardPalette.utility
        transformBack.tintColor = KeyboardPalette.text
        transformBack.setTitleColor(KeyboardPalette.text, for: .normal)
        transformBack.titleLabel?.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 15))
        notice.textColor = KeyboardPalette.text.withAlphaComponent(0.6)
    }

    // MARK: Repeat

    private func beginRepeat(_ action: KeyboardEditAction) {
        endRepeat()
        repeatingAction = action
        onAction?(action)
        let timer = Timer(timeInterval: Self.repeatDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.startRepeating() }
        }
        repeatTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func startRepeating() {
        guard repeatingAction != nil else { return }
        isRepeating = true
        let timer = Timer(timeInterval: Self.repeatInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let action = self.repeatingAction else { return }
                self.onAction?(action)
            }
        }
        repeatTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func endRepeat() {
        repeatTimer?.invalidate(); repeatTimer = nil
        repeatingAction = nil
        isRepeating = false
    }

    // MARK: Labels

    private static func symbol(_ action: KeyboardEditAction) -> String? {
        switch action {
        case .up: "arrow.up"
        case .down: "arrow.down"
        case .left: "arrow.left"
        case .right: "arrow.right"
        case .lineStart: "arrow.left.to.line"
        case .lineEnd: "arrow.right.to.line"
        case .wordLeft: "arrow.left.circle"
        case .wordRight: "arrow.right.circle"
        case .deleteBackward: "delete.left"
        case .newline: "return"
        case .copy: "doc.on.doc"
        case .cut: "scissors"
        case .paste: "doc.on.clipboard"
        case .transform: "arrow.triangle.2.circlepath"
        }
    }

    /// Visible titles where an arrow alone would not say what the key does.
    private static func title(_ action: KeyboardEditAction) -> String? {
        switch action {
        case .lineStart: String(localized: "行首")
        case .lineEnd: String(localized: "行尾")
        case .wordLeft: String(localized: "前一词")
        case .wordRight: String(localized: "后一词")
        case .copy: String(localized: "复制")
        case .cut: String(localized: "剪切")
        case .paste: String(localized: "粘贴")
        case .newline: String(localized: "换行")
        case .transform: String(localized: "转换")
        case .up, .down, .left, .right, .deleteBackward: nil
        }
    }

    static func accessibilityLabel(_ action: KeyboardEditAction) -> String {
        switch action {
        case .up: String(localized: "光标上移一行")
        case .down: String(localized: "光标下移一行")
        case .left: String(localized: "光标左移")
        case .right: String(localized: "光标右移")
        case .lineStart: String(localized: "移到行首")
        case .lineEnd: String(localized: "移到行尾")
        case .wordLeft: String(localized: "移到前一个词")
        case .wordRight: String(localized: "移到后一个词")
        case .deleteBackward: String(localized: "删除")
        case .newline: String(localized: "插入换行")
        case .copy: String(localized: "复制")
        case .cut: String(localized: "剪切")
        case .paste: String(localized: "粘贴")
        case .transform: String(localized: "转换选中的文字")
        }
    }
}
