import UIKit

/// The actual input view must enable Apple's standard input clicks, rather than
/// only a descendant view.
final class KeyboardInputView: UIView, UIInputViewAudioFeedback {
    // UIInputView's system content views retained retired roots during native
    // host reconnects. Use an ordinary root; Vime draws its own background.
    // The subview hierarchy owns the keyboard only while it is attached.
    private(set) weak var keyboard: KeyboardView?
    // Sizing belongs to the root for its entire lifetime, including periods
    // without content or a controller. UIKit can measure a retained root via
    // its own wrapper rather than calling our fitting override directly.
    private var sizing: KeyboardMetrics
    private var heightConstraint: NSLayoutConstraint?
    var enableInputClicksWhenVisible: Bool { keyboard?.enableInputClicksWhenVisible ?? false }

    init(keyboard: KeyboardView) {
        sizing = KeyboardMetrics(width: keyboard.bounds.width > 0 ? keyboard.bounds.width : 440,
            compact: keyboard.compact, showsFooter: keyboard.showsFooter, heightFactor: keyboard.heightFactor,
            hostTopPadding: keyboard.hostTopPadding, pad: keyboard.pad, padLarge: keyboard.padLarge)
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: sizing.width, height: sizing.height)))
        let height = heightAnchor.constraint(equalToConstant: sizing.height)
        height.identifier = "vime.keyboard.height"
        height.priority = .init(999)
        height.isActive = true
        heightConstraint = height
        attachKeyboard(keyboard)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func attachKeyboard(_ keyboard: KeyboardView) {
        if let previous = self.keyboard, previous !== keyboard {
            previous.onHeightChange = nil
            previous.removeFromSuperview()
        }
        self.keyboard = keyboard
        keyboard.translatesAutoresizingMaskIntoConstraints = false
        keyboard.onHeightChange = { [weak self] in self?.refreshSizing() }
        if keyboard.superview !== self {
            addSubview(keyboard)
            NSLayoutConstraint.activate([
                keyboard.leadingAnchor.constraint(equalTo: leadingAnchor),
                keyboard.trailingAnchor.constraint(equalTo: trailingAnchor),
                keyboard.topAnchor.constraint(equalTo: topAnchor),
                keyboard.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        }
        refreshSizing()
        setNeedsLayout()
    }

    func detachKeyboard() {
        refreshSizing()
        keyboard?.onHeightChange = nil
        keyboard?.removeFromSuperview()
        keyboard = nil
        // Keep the root's explicit height and scalar sizing state. Releasing
        // the expensive content must not opt back into the system's old height.
    }

    func refreshSizing() {
        sizing = metrics(for: bounds.width)
        if hostShown, bounds.width > 0 { Self.recordAsked(sizing) }
        guard heightConstraint?.constant != sizing.height else { return }
        heightConstraint?.constant = sizing.height
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    private func metrics(for proposedWidth: CGFloat, hostTopPadding: CGFloat? = nil) -> KeyboardMetrics {
        let width = proposedWidth.isFinite && proposedWidth > 0 ? proposedWidth : sizing.width
        return KeyboardMetrics(width: width, compact: keyboard?.compact ?? sizing.compact,
            showsFooter: keyboard?.showsFooter ?? sizing.showsFooter,
            heightFactor: keyboard?.heightFactor ?? sizing.heightFactor,
            hostTopPadding: hostTopPadding ?? keyboard?.hostTopPadding ?? sizing.hostTopPadding,
            pad: keyboard?.pad ?? sizing.pad, padLarge: keyboard?.padLarge ?? sizing.padLarge)
    }

    // MARK: Host top padding

    /// One extension process serves every host, so the judgement is shared;
    /// the last document and the host's default heights outlive the process.
    private static var hostPadding = KeyboardHostPadding(
        lastDocument: UserDefaults.standard.string(forKey: documentKey).flatMap(UUID.init(uuidString:)),
        defaultHeights: (UserDefaults.standard.dictionary(forKey: defaultHeightsKey) as? [String: Double] ?? [:])
            .reduce(into: [:]) { result, entry in if let width = Int(entry.key) { result[width] = CGFloat(entry.value) } },
        asked: (UserDefaults.standard.array(forKey: askedKey) as? [[Double]] ?? []).compactMap { entry in
            guard entry.count >= 2 else { return nil }
            return KeyboardHostPadding.Asked(height: CGFloat(entry[0]), padding: CGFloat(entry[1]),
                                             width: entry.count > 2 ? Int(entry[2]) : nil)
        })
    private static let documentKey = "vime.hostPadding.lastDocument"
    private static let defaultHeightsKey = "vime.hostPadding.defaultHeights"
    private static let askedKey = "vime.hostPadding.askedHeights"

    /// Only a root its controller showed reads the host's frames.
    private var hostShown = false

    /// Only iOS releases known to leave the padding are compensated.
    private static let compensates = KeyboardHostPadding.compensates(on: ProcessInfo.processInfo.operatingSystemVersion)

    func hostWillAppear(document: UUID?, switched: KeyboardHostPadding.Switch?, reactivated: Bool = false) {
        guard Self.compensates else {
            keyboard?.hostTopPadding = 0
            return
        }
        hostShown = true
        let before = Self.hostPadding
        Self.hostPadding.appear(document: document, switched: switched,
                                reactivated: reactivated && KeyboardHostPadding.exactGuesses)
        if Self.hostPadding.lastDocument != before.lastDocument {
            UserDefaults.standard.set(Self.hostPadding.lastDocument?.uuidString, forKey: Self.documentKey)
        }
        keyboard?.hostTopPadding = Self.hostPadding.givenBack
    }

    /// Remembers the height a shown root asks the host for, which the host
    /// may hand back from its cache on a later showing.
    private static func recordAsked(_ metrics: KeyboardMetrics) {
        let before = hostPadding.asked
        hostPadding.ask(metrics.height, givenBack: metrics.hostPaddingReturned, width: metrics.width)
        guard hostPadding.asked != before else { return }
        UserDefaults.standard.set(hostPadding.asked.map { entry in
            [Double(entry.height), Double(entry.padding)] + (entry.width.map { [Double($0)] } ?? [])
        }, forKey: askedKey)
    }

    override var frame: CGRect {
        didSet {
            guard hostShown, frame.size != oldValue.size, frame.origin == .zero else { return }
            let before = Self.hostPadding
            let full = metrics(for: frame.width, hostTopPadding: 0)
            Self.hostPadding.resized(from: oldValue.height, to: frame.height, width: frame.width,
                                     fullHeight: full.height, givesBack: !full.alignsToolbarToKeys)
            guard Self.hostPadding != before else { return }
            if Self.hostPadding.defaultHeights != before.defaultHeights {
                let stored = Self.hostPadding.defaultHeights.reduce(into: [String: Double]()) { $0[String($1.key)] = Double($1.value) }
                UserDefaults.standard.set(stored, forKey: Self.defaultHeightsKey)
            }
            keyboard?.hostTopPadding = Self.hostPadding.givenBack
        }
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: metrics(for: bounds.width).height)
    }

    // Fitting, intrinsic size and Auto Layout share the same height policy.
    // The host supplies width; its previous keyboard height is not an input.
    override func systemLayoutSizeFitting(_ targetSize: CGSize) -> CGSize {
        let width = targetSize.width.isFinite && targetSize.width > 0 ? targetSize.width : bounds.width
        let metrics = metrics(for: width)
        return CGSize(width: metrics.width, height: metrics.height)
    }
    override func systemLayoutSizeFitting(_ targetSize: CGSize,
        withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority,
        verticalFittingPriority: UILayoutPriority) -> CGSize {
        let width = horizontalFittingPriority == .required && targetSize.width > 0
            ? targetSize.width : bounds.width
        return systemLayoutSizeFitting(CGSize(width: width, height: targetSize.height))
    }
    override func layoutSubviews() {
        refreshSizing()
        super.layoutSubviews()
    }
}
