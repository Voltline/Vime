import VimeCore
import UIKit

final class KeyboardKey: UIButton {
    /// Owned, nonoverlapping touch cell in this key's local coordinates.
    /// The painted frame remains unchanged.
    var touchBounds: CGRect?
    var action: (() -> Void)?
    var feedback: (() -> Void)?
    /// Throttled feedback used during repeat-delete ticks; falls back to `feedback`.
    var repeatFeedback: (() -> Void)?
    /// Stage-2 accelerated repeat action (e.g. word-by-word delete after holding > 1.2s).
    var wordRepeatAction: (() -> Void)?
    /// Called once when swipe-up alternate activates (`false -> true`).
    var onAlternateActivate: (() -> Void)?
    /// Recheck the host before each repeat, including accessibility activation.
    var canRepeat: (() -> Bool)?
    var alternateAction: (() -> Void)?
    /// Two-option swipe-up selector (used when 3 primary languages are enabled:
    /// swipe up-left picks index 0, swipe up-right picks index 1).
    struct SwipeOption {
        let title: String
        let accessibilityName: String
        let action: () -> Void
    }
    var swipeOptions: [SwipeOption]?
    private var swipeOptionPopup: UIView?
    private var swipeOptionLabels: [UILabel] = []
    private var selectedSwipeOptionIndex: Int?
    /// Runs once the key has been held for `holdDelay`; when it returns
    /// true the release does nothing more, otherwise `action` runs as usual.
    var holdAction: (() -> Bool)?
    /// VoiceOver's name for the hold, which it cannot make.
    var holdAccessibilityName: String?
    static let holdDelay: TimeInterval = 0.45
    /// Letters a hold offers in a row above the key (é è ê …); the finger
    /// slides to one and the release types it through `holdOptionAction`.
    /// Asked at each press, so the letters follow the mode and Shift.
    var holdOptions: (() -> [String])?
    var holdOptionAction: ((String) -> Void)?
    private(set) var holdOptionsPopup: KeyHoldOptionsPopup?
    var showsHoldOptions: Bool { holdOptionsPopup != nil }
    private var holdTimer: Timer?
    private var holdFired = false
    var alternateTitle: String?
    /// The letter this key types, for hit correction between letter keys.
    var correctionLetter: Character?
    /// VoiceOver's name for the swipe-up action when the bubble text alone is unclear.
    var alternateAccessibilityName: String?
    /// Flick kana: outputs for center, left, up, right and down ("" = none).
    /// The touch surface resolves the direction; release calls flickAction.
    var flickOutputs: [String]? { didSet { updateFlickLabels() } }
    /// A title that already lists every output (、。?!) needs no direction hints.
    var showsFlickHints = true { didSet { updateFlickLabels() } }
    var flickAction: ((KeyFlick) -> Void)?
    private var flickLabels: [UILabel] = []
    private var swipe = KeySwipeSelection()
    private var touchOrigin = CGPoint.zero
    let hintLabel = UILabel()
    var hint: String? { didSet { hintLabel.text = hint; setNeedsLayout() } }
    /// A second hint under the title, such as a 双拼 key's finals.
    let footnoteLabel = UILabel()
    var footnote: String? { didSet { footnoteLabel.text = footnote; setNeedsLayout() } }
    private var usedAlternate = false
    var repeats = false
    /// The delete key: only it owns the swipe-to-delete gestures; other
    /// repeating keys, such as the arrow keys, only repeat.
    var isDelete = false
    var isUtility = false
    private var resolvedRepeatOccurred = false
    var showsPreview = false
    /// Seconds the preview stays after the finger lifts; 0 hides it at once.
    var previewHold: TimeInterval = 0
    private var previewHideWork: DispatchWorkItem?
    weak var previewContainer: UIView?
    var fillColor: UIColor = KeyboardPalette.key {
        didSet {
            guard !fillColor.isEqual(oldValue) else { return }
            updateAppearance()
        }
    }
    private var repeatTimer: Timer?
    private var delayTimer: Timer?
    private var accelerateTimer: Timer?
    private var preview: UILabel?
    private var previewShadowBounds: CGRect?
    private var previewWasAlternate = false
    /// Hold duration (seconds) after initial delay before repeat-delete switches to stage 2.
    static let repeatAccelerateDelay: TimeInterval = 0.78
    static let repeatStage1Interval: TimeInterval = 0.065
    static let repeatStage2WordInterval: TimeInterval = 0.11
    static let repeatStage2CharInterval: TimeInterval = 0.035
    private let artwork = UIImageView()
    private let skinCaption = KeyboardSkinCaption()
    /// The return arrow drawn instead of the return key's name, when the skin asks for it.
    private let skinIcon = UIImageView()
    /// Keeps a decorated language key recognizable whatever its artwork shows.
    private let skinBadge = UIImageView()
    private static let skinBadgeImage = UIImage(systemName: "globe")
    private var skin: KeyboardSkinAppearance?
    private var skinKeyID = ""
    private var isSkinLetter: Bool { skinKeyID.hasPrefix("letter.") || skinKeyID == "letter" }
    var hasSkinArtwork: Bool { artwork.image != nil }
    func applySkin(_ skin: KeyboardSkinAppearance?, key: String) {
        self.skin = skin
        skinKeyID = key
        artwork.image = skin?.image(for: key) ?? (key.hasPrefix("letter.") ? skin?.image(for: "letter") : nil)
        // The artwork views join the key only once it has artwork: every
        // rebuild makes about 40 keys, and most skins and themes have none.
        if artwork.image != nil, artwork.superview == nil {
            artwork.contentMode = .scaleAspectFit; artwork.isUserInteractionEnabled = false
            insertSubview(artwork, at: 0)
            skinCaption.isUserInteractionEnabled = false
            skinCaption.isAccessibilityElement = false
            skinCaption.accessibilityIdentifier = "vime.skin.caption"
            addSubview(skinCaption)
            skinBadge.image = Self.skinBadgeImage
            for view in [skinIcon, skinBadge] {
                view.contentMode = .scaleAspectFit
                view.isUserInteractionEnabled = false
                view.isAccessibilityElement = false
                addSubview(view)
            }
        }
        layer.shadowOpacity = Float(skin?.document.style.shadowOpacity ?? 0.30)
        setNeedsLayout()
    }
    func applySkinMetrics(size: CGFloat, scale: CGFloat) {
        if let skin {
            layer.cornerRadius = skin.document.style.cornerRadius * scale
            titleLabel?.font = skin.font(size: hasSkinArtwork ? min(size, 18 * scale) : size)
        }
        updateShadowPath()
    }

    /// Without a path, Core Animation derives each key's shadow from its
    /// rendered alpha in an offscreen pass. For an opaque fill without artwork
    /// that shape is exactly the rounded bounds; translucent skins keep the
    /// derived shadow, which follows their artwork and partial transparency.
    private var shadowPathShape: (bounds: CGRect, radius: CGFloat)?
    private func updateShadowPath() {
        let opaque = !hasSkinArtwork && (backgroundColor?.resolvedColor(with: traitCollection).cgColor.alpha ?? 0) >= 1
        guard opaque else {
            if shadowPathShape != nil { layer.shadowPath = nil; shadowPathShape = nil }
            return
        }
        let shape = (bounds: bounds, radius: layer.cornerRadius)
        guard shadowPathShape?.bounds != shape.bounds || shadowPathShape?.radius != shape.radius else { return }
        shadowPathShape = shape
        // Circular arcs, matching CALayer's default cornerCurve.
        let radius = min(layer.cornerRadius, bounds.width / 2, bounds.height / 2)
        layer.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    /// The unscaled corner radius of keys without a custom skin, from the preferences.
    static var baseCornerRadius = CGFloat(KeyboardPreferences.defaultKeyCornerRadius)

    init(title: String? = nil, symbol: String? = nil) {
        super.init(frame: .zero)
        layer.cornerRadius = Self.baseCornerRadius
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.30
        layer.shadowOffset = CGSize(width: 0, height: 0.8)
        layer.shadowRadius = 0
        titleLabel?.font = .systemFont(ofSize: 21, weight: .regular)
        hintLabel.font = .systemFont(ofSize: 9)
        hintLabel.textAlignment = .center
        hintLabel.isUserInteractionEnabled = false
        addSubview(hintLabel)
        footnoteLabel.font = .systemFont(ofSize: 9)
        footnoteLabel.textAlignment = .center
        footnoteLabel.adjustsFontSizeToFitWidth = true
        footnoteLabel.minimumScaleFactor = 0.6
        footnoteLabel.isUserInteractionEnabled = false
        addSubview(footnoteLabel)
        setTitleColor(KeyboardPalette.text, for: .normal)
        tintColor = KeyboardPalette.text
        if let title { setTitle(title, for: .normal); accessibilityLabel = title }
        // VoiceOver's typing modes (standard and touch typing) apply to keyboard keys.
        accessibilityTraits = .keyboardKey
        if let symbol { setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)), for: .normal) }
        // Live keyboard touches go through `KeyboardTouchSurface`; UIControl target-action is kept
        // for tests (e.g. `sendActions(for: .touchUpInside)`) and keys placed outside the touch surface.
        addTarget(self, action: #selector(down), for: .touchDown)
        addTarget(self, action: #selector(up), for: .touchUpInside)
        addTarget(self, action: #selector(cancel), for: .touchCancel)
        addTarget(self, action: #selector(upOutside), for: .touchUpOutside)
        addTarget(self, action: #selector(reenter), for: .touchDragEnter)
        updateAppearance()
        // Dynamic fills can change opacity between light and dark appearance.
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (key: KeyboardKey, _: UITraitCollection) in
            key.updateShadowPath()
        }
        registerForTraitChanges([UITraitLegibilityWeight.self, UITraitAccessibilityContrast.self]) { (key: KeyboardKey, _: UITraitCollection) in
            key.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let inside = (touchBounds ?? bounds).contains(point)
        KeyboardTouchDiagnostics.record("KeyboardKey.pointInside", point: point, view: self,
            result: inside ? self : nil)
        return inside
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyAccessibilityAppearance()
        updateShadowPath()
        hintLabel.frame = CGRect(x: 0, y: 2, width: bounds.width, height: 11)
        footnoteLabel.frame = CGRect(x: 1, y: bounds.height - 13, width: max(0, bounds.width - 2), height: 11)
        switch (hint != nil, footnote != nil) {
        case (true, true): titleLabel?.center.y = bounds.height * 0.5
        case (true, false): titleLabel?.center.y = bounds.height * 0.59
        case (false, true): titleLabel?.center.y = bounds.height * 0.42
        case (false, false): break
        }
        if let titleLabel { KeyboardCustomFonts.shared.alignBaseline(titleLabel) }
        // An image (the language key's 中/A) sits below the hint like a title
        // does; a short or narrow key (iPhone SE) shrinks it rather than overlap.
        if hint != nil, !hasSkinArtwork, let imageView, let image = imageView.image,
           image.size.width > 0, image.size.height > 0 {
            let top = hintLabel.frame.maxY + 1
            let scale = min(1, max(0, bounds.width - 6) / image.size.width,
                            max(0, bounds.height - top - 3) / image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let centerY = max(bounds.height * 0.59, top + size.height / 2)
            imageView.contentMode = .scaleAspectFit
            imageView.frame = CGRect(x: bounds.midX - size.width / 2, y: min(centerY - size.height / 2, bounds.height - 3 - size.height),
                                     width: size.width, height: size.height)
        }
        imageView?.isHidden = hasSkinArtwork
        titleLabel?.isHidden = hasSkinArtwork
        titleLabel?.alpha = hasSkinArtwork ? 0 : 1
        skinCaption.isHidden = !hasSkinArtwork
        skinIcon.isHidden = true
        skinBadge.isHidden = true
        if hasSkinArtwork {
            let content = bounds.insetBy(dx: 2, dy: 2)
            let style = skin?.document.style ?? KeyboardSkinDocument.Style()
            let color = titleColor(for: .normal) ?? KeyboardPalette.text
            let base = titleLabel?.font ?? .systemFont(ofSize: 17)
            let font = base.withSize(KeyboardSkinKeyLayout.captionSize(base.pointSize, position: style.captionPosition))
            var title = title(for: .normal)
            if skinKeyID == "space" && !style.spaceCaption { title = nil }
            let usesIcon = skinKeyID == "return" && style.returnIcon
            skinCaption.text = usesIcon ? nil : title
            skinCaption.font = font
            skinCaption.textColor = color
            skinIcon.image = usesIcon ? UIImage(systemName: "return", withConfiguration: UIImage.SymbolConfiguration(font: font)) : nil
            skinIcon.tintColor = color
            let ink: CGSize? = usesIcon ? skinIcon.image?.size : (title?.isEmpty == false ? skinCaption.glyphSize : nil)
            let frames = KeyboardSkinKeyLayout.frames(content: content, caption: ink,
                                                      position: style.captionPosition, letter: isSkinLetter)
            artwork.isHidden = frames.artwork == nil
            artwork.frame = frames.artwork ?? content
            let label: UIView = usesIcon ? skinIcon : skinCaption
            skinCaption.isHidden = usesIcon || frames.caption == nil
            skinIcon.isHidden = !usesIcon || frames.caption == nil
            if let frame = frames.caption {
                label.frame = frame
                bringSubviewToFront(label)
            }
            if skinKeyID == "language" {
                skinBadge.isHidden = false
                skinBadge.tintColor = color
                skinBadge.frame = KeyboardSkinKeyLayout.languageBadge(in: content)
                bringSubviewToFront(skinBadge)
            }
            hintLabel.isHidden = true
            footnoteLabel.isHidden = true
        } else {
            hintLabel.isHidden = false
            footnoteLabel.isHidden = footnote == nil
        }
        layoutFlickLabels()
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        touchOrigin = touch.location(in: self)
        swipe.reset()
        return super.beginTracking(touch, with: event)
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let point = touch.location(in: self)
        updateSwipe(x: point.x - touchOrigin.x, y: point.y - touchOrigin.y)
        _ = super.continueTracking(touch, with: event)
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        if let touch {
            let point = touch.location(in: self)
            updateSwipe(x: point.x - touchOrigin.x, y: point.y - touchOrigin.y, allowActivation: false)
        }
        finishSwipe(cancelled: touch == nil)
        super.endTracking(touch, with: event)
    }

    override func cancelTracking(with event: UIEvent?) {
        finishSwipe(cancelled: true)
        super.cancelTracking(with: event)
    }

    // Shared by touch tracking and regression tests; insertion happens on release only.
    @discardableResult
    func updateSwipe(x: CGFloat, y: CGFloat, allowActivation: Bool = true) -> Bool {
        guard alternateAction != nil else { return false }
        swipe.move(x: Double(x), y: Double(y), allowActivation: allowActivation && touchOrigin.y + y <= -2)
        if swipe.alternate {
            showPreview(alternateTitle ?? hint ?? "", alternate: true)
        } else if showsPreview {
            showPreview(title(for: .normal) ?? "", alternate: false)
        } else { preview?.removeFromSuperview(); preview = nil }
        return swipe.alternate
    }

    func beginResolvedPress(deferRepeatingAction: Bool = false) {
        let startedAt = KeyboardPerformance.start()
        swipe.reset()
        if !isHighlighted { resolvedRepeatOccurred = false }
        isHighlighted = true
        pressDown(deferred: deferRepeatingAction)
        KeyboardPerformance.record(.touchDownToVisual, since: startedAt)
    }

    func presentResolvedPress(alternate: Bool) {
        if alternate { showPreview(alternateTitle ?? hint ?? "", alternate: true) }
        else if showsPreview { showPreview(title(for: .normal) ?? "", alternate: false) }
        else { preview?.removeFromSuperview(); preview = nil }
    }

    private func updateFlickLabels() {
        flickLabels.forEach { $0.removeFromSuperview() }
        flickLabels = (showsFlickHints ? flickOutputs ?? [] : []).dropFirst().map { text in
            let label = UILabel()
            label.text = text
            label.textAlignment = .center
            label.isUserInteractionEnabled = false
            label.isAccessibilityElement = false
            addSubview(label)
            return label
        }
        setNeedsLayout()
    }

    /// The four direction hints around the center title.
    private func layoutFlickLabels() {
        guard flickLabels.count == 4 else { return }
        let size = max(8, min(11, bounds.height * 0.24))
        let box = CGSize(width: size + 4, height: size + 2)
        for (index, label) in flickLabels.enumerated() {
            label.font = .systemFont(ofSize: size)
            label.textColor = KeyboardPalette.text.withAlphaComponent(traitCollection.accessibilityContrast == .high ? 0.75 : 0.45)
            label.isHidden = hasSkinArtwork
            let center = switch KeyFlick.directions[index] {
            case .left: CGPoint(x: 3 + box.width / 2, y: bounds.midY)
            case .up: CGPoint(x: bounds.midX, y: 2 + box.height / 2)
            case .right: CGPoint(x: bounds.maxX - 3 - box.width / 2, y: bounds.midY)
            default: CGPoint(x: bounds.midX, y: bounds.maxY - 2 - box.height / 2)
            }
            label.frame = CGRect(x: center.x - box.width / 2, y: center.y - box.height / 2, width: box.width, height: box.height)
        }
    }

    /// Previews the character the current direction would enter.
    func presentFlick(_ flick: KeyFlick) {
        guard let outputs = flickOutputs, outputs.indices.contains(flick.rawValue),
              !outputs[flick.rawValue].isEmpty, flick != .center || showsPreview else {
            preview?.removeFromSuperview(); preview = nil; return
        }
        showPreview(outputs[flick.rawValue], alternate: flick != .center)
    }

    /// Presents or hides the 2-option square swipe popup above the key.
    func presentSwipeOptions(selectedIndex: Int?) {
        guard let options = swipeOptions, options.count == 2, let selectedIndex, options.indices.contains(selectedIndex) else {
            swipeOptionPopup?.removeFromSuperview()
            swipeOptionPopup = nil
            swipeOptionLabels = []
            selectedSwipeOptionIndex = nil
            return
        }
        let changed = selectedSwipeOptionIndex != selectedIndex
        selectedSwipeOptionIndex = selectedIndex
        previewHideWork?.cancel(); previewHideWork = nil
        preview?.removeFromSuperview(); preview = nil

        let container = previewContainer ?? superview?.superview ?? self
        let popupSize = CGSize(width: 84, height: 76)
        var rect = convert(CGRect(x: (bounds.width - popupSize.width) / 2, y: -popupSize.height - 8,
                                  width: popupSize.width, height: popupSize.height), to: container)
        rect.origin.y = max(container.bounds.minY + 2, rect.minY)
        rect.origin.x = min(max(container.bounds.minX + 4, rect.minX), max(container.bounds.minX + 4, container.bounds.maxX - rect.width - 4))

        let popup: UIView
        if let existing = swipeOptionPopup {
            popup = existing
        } else {
            let box = UIView()
            box.isUserInteractionEnabled = false
            box.accessibilityIdentifier = "vime.language.swipePopup"
            box.layer.cornerRadius = 12
            box.layer.cornerCurve = .continuous
            box.layer.shadowColor = UIColor.black.cgColor
            box.layer.shadowOpacity = Float(skin?.document.style.shadowOpacity ?? 0.30)
            box.layer.shadowOffset = CGSize(width: 0, height: 3)
            box.layer.shadowRadius = 6
            var labels: [UILabel] = []
            for idx in 0..<2 {
                let lbl = UILabel()
                lbl.textAlignment = .center
                lbl.font = .systemFont(ofSize: 22, weight: .semibold)
                lbl.layer.cornerRadius = 8
                lbl.layer.cornerCurve = .continuous
                lbl.layer.masksToBounds = true
                lbl.accessibilityIdentifier = "vime.language.swipeOption.\(idx)"
                box.addSubview(lbl)
                labels.append(lbl)
            }
            swipeOptionPopup = box
            swipeOptionLabels = labels
            popup = box
        }

        popup.frame = rect
        popup.backgroundColor = KeyboardPalette.key.withAlphaComponent(1).resolvedColor(with: traitCollection)
        let pad: CGFloat = 5
        let gap: CGFloat = 4
        let cellW = (rect.width - pad * 2 - gap) / 2
        let cellH = rect.height - pad * 2
        for (idx, lbl) in swipeOptionLabels.enumerated() {
            lbl.frame = CGRect(x: pad + CGFloat(idx) * (cellW + gap), y: pad, width: cellW, height: cellH)
            lbl.text = options[idx].title
            let active = idx == selectedIndex
            lbl.backgroundColor = active ? KeyboardPalette.accent : .clear
            lbl.textColor = active ? .white : KeyboardPalette.text.withAlphaComponent(0.65)
        }
        if popup.superview !== container { container.addSubview(popup) }
        container.bringSubviewToFront(popup)
        if changed { onAlternateActivate?() }
    }

    func finishResolvedPress(cancelled: Bool, alternate: Bool, stillPressed: Bool, deferredRepeat: Bool = false,
                             flick: KeyFlick = .center, swipeOptionIndex: Int? = nil) {
        KeyboardTouchDiagnostics.record("KeyboardKey.resolvedRelease", view: self,
            detail: "cancelled=\(cancelled) alternate=\(alternate) stillPressed=\(stillPressed)")
        let holdChoice = cancelled ? nil : holdOptionsPopup?.selectedOption
        dismissHoldOptions()
        if !stillPressed {
            isHighlighted = false
            stopTracking(holdingPreview: !cancelled)
        }
        // The surface owns selection per finger; UIButton's shared swipe/up
        // state must not decide another simultaneous finger's character.
        if !cancelled && !repeats && !holdFired {
            if let swipeOptionIndex, let options = swipeOptions, options.indices.contains(swipeOptionIndex) {
                options[swipeOptionIndex].action()
            } else if let flickAction { flickAction(flick) }
            else if alternate { alternateAction?() }
            else { action?() }
        }
        if !cancelled && repeats && deferredRepeat && !resolvedRepeatOccurred { action?() }
        if let holdChoice { holdOptionAction?(holdChoice) }
    }

    /// Flick directions and the swipe-up symbol need a gesture VoiceOver users
    /// can't make, so they are offered as actions (VoiceOver: swipe up or down).
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            var actions: [UIAccessibilityCustomAction] = []
            if let outputs = flickOutputs, flickAction != nil {
                for flick in KeyFlick.directions where outputs.indices.contains(flick.rawValue) && !outputs[flick.rawValue].isEmpty {
                    actions.append(UIAccessibilityCustomAction(name: outputs[flick.rawValue]) { [weak self] _ in
                        guard let self, let flickAction = self.flickAction else { return false }
                        self.feedback?()
                        flickAction(flick)
                        return true
                    })
                }
            } else if let options = swipeOptions, !options.isEmpty {
                for option in options {
                    actions.append(UIAccessibilityCustomAction(name: option.accessibilityName) { [weak self] _ in
                        guard let self else { return false }
                        self.feedback?()
                        option.action()
                        return true
                    })
                }
            } else if let name = alternateAccessibilityName ?? alternateTitle, alternateAction != nil {
                actions.append(UIAccessibilityCustomAction(name: name) { [weak self] _ in
                    guard let self, let alternateAction = self.alternateAction else { return false }
                    self.feedback?()
                    alternateAction()
                    return true
                })
            }
            for option in holdOptions?() ?? [] where holdOptionAction != nil {
                actions.append(UIAccessibilityCustomAction(name: option) { [weak self] _ in
                    guard let self, let holdOptionAction = self.holdOptionAction else { return false }
                    self.feedback?()
                    holdOptionAction(option)
                    return true
                })
            }
            if let name = holdAccessibilityName, holdAction != nil {
                actions.append(UIAccessibilityCustomAction(name: name) { [weak self] _ in
                    guard let self, self.holdAction?() == true else { return false }
                    self.feedback?()
                    return true
                })
            }
            return actions.isEmpty ? nil : actions
        }
        set {}
    }

    /// Bold Text and Increase Contrast. The system font and symbols already
    /// follow Bold Text, but a skin's own font does not. Fills come from the
    /// theme or skin, whose keys are told apart mostly by a faint shadow.
    private var boldTitleFont: (regular: UIFont, bold: UIFont)?
    private func applyAccessibilityAppearance() {
        let bold = traitCollection.legibilityWeight == .bold
        if let font = titleLabel?.font {
            // System font names start with a period, such as ".SFUI-Regular".
            if bold, !font.fontName.hasPrefix("."), !font.fontDescriptor.symbolicTraits.contains(.traitBold),
               let descriptor = font.fontDescriptor.withSymbolicTraits(.traitBold) {
                let heavier = UIFont(descriptor: descriptor, size: font.pointSize)
                boldTitleFont = (font, heavier)
                titleLabel?.font = heavier
            } else if !bold, let boldTitleFont, font == boldTitleFont.bold {
                titleLabel?.font = boldTitleFont.regular
                self.boldTitleFont = nil
            }
        }
        let contrast = traitCollection.accessibilityContrast == .high
        layer.borderWidth = contrast ? 1 : 0
        layer.borderColor = contrast ? KeyboardPalette.text.withAlphaComponent(0.5).resolvedColor(with: traitCollection).cgColor : nil
        hintLabel.textColor = contrast ? KeyboardPalette.text.withAlphaComponent(0.75) : UIColor(white: 0.63, alpha: 1)
        footnoteLabel.textColor = contrast ? KeyboardPalette.text.withAlphaComponent(0.8) : KeyboardPalette.accent
    }

    override func accessibilityActivate() -> Bool {
        feedback?()
        action?()
        return true
    }

    func finishSwipe(cancelled: Bool) {
        usedAlternate = cancelled || swipe.alternate
        if !cancelled && swipe.alternate { alternateAction?() }
        swipe.reset()
        stopTracking()
    }

    private func showPreview(_ text: String, alternate: Bool) {
        previewHideWork?.cancel(); previewHideWork = nil
        let becameAlternate = alternate && !previewWasAlternate
        previewWasAlternate = alternate
        let bubble = preview ?? UILabel()
        let container = previewContainer ?? superview?.superview ?? self
        var rect = convert(CGRect(x: -8, y: -48, width: bounds.width + 16, height: 44), to: container)
        // Compact keyboards can have less than 48 pt above the first row.
        // Keep the preview within our own input view rather than its clipped edge.
        rect.origin.y = max(container.bounds.minY, rect.minY)
        rect.origin.x = min(max(container.bounds.minX, rect.minX), max(container.bounds.minX, container.bounds.maxX - rect.width))
        bubble.frame = rect
        bubble.text = text
        bubble.font = .systemFont(ofSize: alternate ? 27 : 30, weight: alternate ? .medium : .regular)
        bubble.textAlignment = .center
        bubble.textColor = alternate ? KeyboardPalette.accent : KeyboardPalette.text
        bubble.alpha = 1
        bubble.backgroundColor = .clear
        bubble.layer.backgroundColor = KeyboardPalette.key.withAlphaComponent(1).resolvedColor(with: traitCollection).cgColor
        bubble.isOpaque = false
        bubble.layer.cornerRadius = 8
        bubble.layer.masksToBounds = false
        bubble.layer.shadowColor = UIColor.black.cgColor
        bubble.layer.shadowOpacity = Float(skin?.document.style.shadowOpacity ?? 0.30)
        bubble.layer.shadowOffset = CGSize(width: 0, height: 2)
        bubble.layer.shadowRadius = 4
        if previewShadowBounds != bubble.bounds {
            previewShadowBounds = bubble.bounds
            let radius = min(8, bubble.bounds.width / 2, bubble.bounds.height / 2)
            bubble.layer.shadowPath = CGPath(roundedRect: bubble.bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        bubble.isUserInteractionEnabled = false
        bubble.accessibilityIdentifier = "vime.swipe.preview"
        if bubble.superview !== container { container.addSubview(bubble) }
        preview = bubble
        container.bringSubviewToFront(bubble)
        if becameAlternate {
            onAlternateActivate?()
            if !UIAccessibility.isReduceMotionEnabled {
                bubble.transform = .identity
                UIView.animateKeyframes(withDuration: 0.08, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                    UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.45) {
                        bubble.transform = CGAffineTransform(scaleX: 1.08, y: 1.08)
                    }
                    UIView.addKeyframe(withRelativeStartTime: 0.45, relativeDuration: 0.55) {
                        bubble.transform = .identity
                    }
                }
            }
        }
    }

    override var isHighlighted: Bool { didSet { updateAppearance() } }

    private func updateAppearance() {
        backgroundColor = isHighlighted ? KeyboardPalette.pressed : fillColor; artwork.alpha = isHighlighted ? 0.75 : 1
        updateShadowPath()
    }

    @objc private func down() {
        pressDown(deferred: false)
    }

    private func pressDown(deferred: Bool) {
        KeyboardTouchDiagnostics.record("KeyboardKey.touchDown", view: self)
        usedAlternate = false
        previewWasAlternate = false
        // Every press answers once, even a delete with nothing to delete;
        // only its repeats wait for something to remove. That one delete
        // still reaches the app: QQ removes a quoted reply on it.
        feedback?()
        if repeats && !repeatIsAllowed {
            if !deferred { action?() }
            return
        }
        holdFired = false
        if holdAction != nil || holdOptions?().isEmpty == false, !repeats, holdTimer == nil {
            let timer = Timer(timeInterval: Self.holdDelay, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.holdTimer = nil
                guard self.isHighlighted || self.isTracking, !self.usedAlternate, !self.swipe.alternate else { return }
                if let options = self.holdOptions?(), !options.isEmpty {
                    self.presentHoldOptions(options)
                } else if self.holdAction?() != true {
                    return
                }
                self.holdFired = true
                self.feedback?()
                self.preview?.removeFromSuperview(); self.preview = nil
            }
            holdTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        if repeats {
            if !deferred { action?() }
            // Two fingers can own this key. Keep one repeat stream and don't
            // overwrite an active timer, which would leave it uncancellable.
            guard isHighlighted || isTracking, delayTimer == nil, repeatTimer == nil else { return }
            let delay = Timer(timeInterval: 0.42, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.delayTimer = nil
                guard self.repeatIsAllowed else { self.resolvedRepeatOccurred = true; self.stopTracking(); return }
                if deferred { self.resolvedRepeatOccurred = true; self.action?() }
                guard self.isHighlighted || self.isTracking else { return }
                self.startRepeatTimer(interval: Self.repeatStage1Interval, useWordAction: false)
                let accel = Timer(timeInterval: Self.repeatAccelerateDelay, repeats: false) { [weak self] _ in
                    guard let self else { return }
                    self.accelerateTimer = nil
                    guard self.isHighlighted || self.isTracking, self.repeatIsAllowed else { return }
                    let useWord = self.wordRepeatAction != nil
                    let interval = useWord ? Self.repeatStage2WordInterval : Self.repeatStage2CharInterval
                    self.startRepeatTimer(interval: interval, useWordAction: useWord)
                }
                self.accelerateTimer = accel
                RunLoop.main.add(accel, forMode: .common)
            }
            delayTimer = delay
            RunLoop.main.add(delay, forMode: .common)
        } else if showsPreview, let title = title(for: .normal), title.count == 1 {
            showPreview(title, alternate: false)
        }
    }

    /// Shows the hold row at once for a press the surface hands over: hit
    /// correction chose a neighbour, but a hold is aimed at the key under
    /// the finger. False when this key offers nothing.
    func beginHeldPress() -> Bool {
        guard let options = holdOptions?(), !options.isEmpty else { return false }
        usedAlternate = false
        isHighlighted = true
        holdFired = true
        presentHoldOptions(options)
        feedback?()
        return true
    }

    /// A press that moved into a swipe or glide no longer becomes a hold.
    func cancelHold() {
        holdTimer?.invalidate()
        holdTimer = nil
    }

    private func presentHoldOptions(_ options: [String]) {
        let container = previewContainer ?? superview?.superview ?? self
        let popup = KeyHoldOptionsPopup(options: options, key: convert(bounds, to: container), in: container.bounds)
        container.addSubview(popup)
        holdOptionsPopup = popup
        onAlternateActivate?()
    }

    /// Follows the finger along the row; `point` is in `view`'s coordinates.
    func moveHoldSelection(to point: CGPoint, in view: UIView) {
        guard let popup = holdOptionsPopup, let container = popup.superview else { return }
        let before = popup.selectedIndex
        popup.select(atX: view.convert(point, to: container).x)
        if popup.selectedIndex != before { onAlternateActivate?() }
    }

    private func dismissHoldOptions() {
        holdOptionsPopup?.removeFromSuperview()
        holdOptionsPopup = nil
    }

    private func startRepeatTimer(interval: TimeInterval, useWordAction: Bool) {
        repeatTimer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard self.repeatIsAllowed else { self.stopTracking(); return }
            self.resolvedRepeatOccurred = true
            (self.repeatFeedback ?? self.feedback)?()
            if useWordAction, let wordAction = self.wordRepeatAction {
                wordAction()
            } else {
                self.action?()
            }
        }
        repeatTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private var repeatIsAllowed: Bool { canRepeat?() ?? true }

    @objc private func up() {
        KeyboardTouchDiagnostics.record("KeyboardKey.touchUpInside", view: self)
        let holdChoice = holdOptionsPopup?.selectedOption
        stopTracking(holdingPreview: true)
        if let holdChoice { holdOptionAction?(holdChoice) }
        else if !repeats && !usedAlternate && !holdFired { action?() }
    }

    @objc private func cancel() {
        KeyboardTouchDiagnostics.record("KeyboardKey.touchCancel", view: self)
        stopTracking()
    }
    @objc private func upOutside() {
        KeyboardTouchDiagnostics.record("KeyboardKey.touchUpOutside", view: self)
        stopTracking()
    }
    @objc private func reenter() { if repeats { down() } }

    /// `holdingPreview`: a released key keeps its preview for `previewHold`
    /// seconds, so a quick tap is still readable. A cancel hides it at once.
    func stopTracking(holdingPreview: Bool = false) {
        holdTimer?.invalidate()
        holdTimer = nil
        delayTimer?.invalidate()
        repeatTimer?.invalidate()
        accelerateTimer?.invalidate()
        delayTimer = nil
        repeatTimer = nil
        accelerateTimer = nil
        previewWasAlternate = false
        swipeOptionPopup?.removeFromSuperview()
        swipeOptionPopup = nil
        swipeOptionLabels = []
        selectedSwipeOptionIndex = nil
        dismissHoldOptions()
        previewHideWork?.cancel(); previewHideWork = nil
        guard holdingPreview, previewHold > 0, let bubble = preview else {
            preview?.removeFromSuperview()
            preview = nil
            previewShadowBounds = nil
            return
        }
        let work = DispatchWorkItem { [weak self, weak bubble] in
            bubble?.removeFromSuperview()
            if let self, self.preview === bubble { self.preview = nil; self.previewShadowBounds = nil; self.previewHideWork = nil }
        }
        previewHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + previewHold, execute: work)
    }

    /// Whether a released key's preview is still showing.
    var isHoldingPreview: Bool { previewHideWork != nil }

    override func didMoveToWindow() { if window == nil { stopTracking() } }
    deinit { delayTimer?.invalidate(); repeatTimer?.invalidate(); accelerateTimer?.invalidate(); holdTimer?.invalidate() }
}

/// A flick key's selection. Raw values index KeyboardKey.flickOutputs.
nonisolated enum KeyFlick: Int, Sendable {
    case center, left, up, right, down
    static let directions: [KeyFlick] = [.left, .up, .right, .down]
    /// Scaled points; a tap may drift this far and still enter the center.
    static let activationDistance = 20.0
    /// Direction of a drag from touch-down; reversible until release.
    static func resolve(x: Double, y: Double, scale: Double = 1) -> KeyFlick {
        guard (x * x + y * y).squareRoot() / max(0.01, scale) >= activationDistance else { return .center }
        if abs(x) > abs(y) { return x < 0 ? .left : .right }
        return y < 0 ? .up : .down
    }
}

/// The same UIKit keyboard is used by the extension and the containing app's sandbox.
