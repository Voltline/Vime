import VimeCore
import UIKit

/// The key-press haptic.
///
/// UIKit plays each impact on a Core Haptics player channel owned by the
/// generator. Calling `prepare()` right after an impact leaks that channel;
/// after about 250 presses without the keyboard hiding, every later impact
/// fails ("Unable to add an additional player channel") and key haptics stop
/// until the generator is released. So a generator that has played is never
/// prepared: all generators share one bounded rotation counter that frees any
/// channel the system kept, and the fresh ones are warmed right away, after
/// the press that filled the counter, so the next press is not late.
@MainActor
final class KeyboardHaptics {
    enum Style: Equatable, Sendable {
        case letter
        case utility
        case repeatDelete
        case tick
        case cursorTick
    }

    @MainActor protocol Generator: AnyObject {
        func prepare()
        func impactOccurred(intensity: CGFloat)
    }

    @MainActor protocol SelectionGenerator: AnyObject {
        func prepare()
        func selectionChanged()
    }

    typealias ImpactStyle = UIImpactFeedbackGenerator.FeedbackStyle

    /// One impact of a press: a generator style, its strength relative to the
    /// slider, and how long after the touch it plays.
    struct Layer: Equatable, Sendable {
        let style: ImpactStyle
        let scale: Double
        var delay: TimeInterval = 0
    }

    /// The layers a preset plays for a letter, a utility key and a repeat delete.
    struct Recipe: Equatable, Sendable {
        let letter: [Layer]
        let utility: [Layer]
        let repeatDelete: [Layer]
    }

    /// Feedback events played across generators before they are rotated.
    static let impactsPerGenerator = 128
    static let repeatDeleteInterval: TimeInterval = 0.085
    static let cursorTickInterval: TimeInterval = 0.050
    /// Heavy layer under the rigid snap, relative to the press intensity.
    static let letterBodyScale = 0.55
    static let utilityBodyScale = 0.90

    static func recipe(_ preset: HapticPreset) -> Recipe {
        switch preset {
        case .standard:
            // Rigid alone is crisp but thin; a softer heavy layer gives it body.
            Recipe(letter: [Layer(style: .rigid, scale: 1), Layer(style: .heavy, scale: letterBodyScale)],
                   utility: [Layer(style: .rigid, scale: 1), Layer(style: .heavy, scale: utilityBodyScale)],
                   repeatDelete: [Layer(style: .rigid, scale: 0.40)])
        case .crisp:
            // A sharp edge with only a light tail: a click, no thud.
            Recipe(letter: [Layer(style: .rigid, scale: 1), Layer(style: .light, scale: 0.45)],
                   utility: [Layer(style: .rigid, scale: 1), Layer(style: .medium, scale: 0.50)],
                   repeatDelete: [Layer(style: .rigid, scale: 0.35)])
        case .soft:
            Recipe(letter: [Layer(style: .soft, scale: 0.85)],
                   utility: [Layer(style: .soft, scale: 1), Layer(style: .medium, scale: 0.45)],
                   repeatDelete: [Layer(style: .soft, scale: 0.45)])
        case .heavy:
            Recipe(letter: [Layer(style: .heavy, scale: 1), Layer(style: .medium, scale: 0.60)],
                   utility: [Layer(style: .heavy, scale: 1), Layer(style: .rigid, scale: 0.70)],
                   repeatDelete: [Layer(style: .heavy, scale: 0.45)])
        case .light:
            Recipe(letter: [Layer(style: .light, scale: 0.65)],
                   utility: [Layer(style: .light, scale: 1)],
                   repeatDelete: [Layer(style: .light, scale: 0.35)])
        case .double:
            // Bottom-out, then a lighter release a beat later.
            Recipe(letter: [Layer(style: .rigid, scale: 0.90), Layer(style: .light, scale: 0.70, delay: 0.045)],
                   utility: [Layer(style: .rigid, scale: 1), Layer(style: .heavy, scale: 0.60),
                             Layer(style: .rigid, scale: 0.75, delay: 0.055)],
                   repeatDelete: [Layer(style: .rigid, scale: 0.40)])
        }
    }

    /// The preset in use; changing it lets the old generators go.
    var preset: HapticPreset = .standard {
        didSet { if preset != oldValue { release() } }
    }

    private let makeImpact: @MainActor (ImpactStyle) -> Generator
    private let makeSelectionGenerator: @MainActor () -> SelectionGenerator
    private let now: () -> TimeInterval
    private let schedule: (TimeInterval, @escaping @MainActor () -> Void) -> Void

    private var impactGenerators: [ImpactStyle: Generator] = [:]
    private var selectionGenerator: SelectionGenerator?
    private var impacts = 0
    /// Bumped on release so a delayed layer from before never plays.
    private var epoch = 0
    private var lastRepeatDeleteAt: TimeInterval = -.infinity
    private var lastCursorTickAt: TimeInterval = -.infinity

    init(
        makeImpact: @escaping @MainActor (ImpactStyle) -> Generator = { UIImpactFeedbackGenerator(style: $0) },
        makeSelectionGenerator: @escaping @MainActor () -> SelectionGenerator = { UISelectionFeedbackGenerator() },
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        schedule: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(work) }
        }
    ) {
        self.makeImpact = makeImpact
        self.makeSelectionGenerator = makeSelectionGenerator
        self.now = now
        self.schedule = schedule
    }

    /// Warms the Taptic Engine before typing starts. Never called after an impact.
    func prepare() {
        var warmed = Set<ImpactStyle>()
        for layer in Self.recipe(preset).letter where warmed.insert(layer.style).inserted {
            generator(layer.style).prepare()
        }
    }

    /// One press at `intensity` (0...1); nothing when it is zero.
    /// Returns whether the event passed throttling (even when `intensity == 0`, so repeat audio can share the throttle).
    @discardableResult
    func play(intensity: Double, style: Style = .letter) -> Bool {
        let timestamp = now()
        let clamped = min(1, max(0, intensity))
        switch style {
        case .repeatDelete:
            guard timestamp - lastRepeatDeleteAt >= Self.repeatDeleteInterval else { return false }
            lastRepeatDeleteAt = timestamp
            guard clamped > 0 else { return true }
            play(Self.recipe(preset).repeatDelete, intensity: clamped)
            return true
        case .cursorTick:
            guard timestamp - lastCursorTickAt >= Self.cursorTickInterval else { return false }
            lastCursorTickAt = timestamp
            guard clamped > 0 else { return true }
            rotateIfNeeded()
            currentSelection().selectionChanged()
            impacts += 1
            rotateWhenFull(after: 0)
            return true
        case .tick:
            guard clamped > 0 else { return true }
            rotateIfNeeded()
            currentSelection().selectionChanged()
            impacts += 1
            rotateWhenFull(after: 0)
            return true
        case .utility:
            guard clamped > 0 else { return true }
            play(Self.recipe(preset).utility, intensity: clamped)
            return true
        case .letter:
            guard clamped > 0 else { return true }
            play(Self.recipe(preset).letter, intensity: clamped)
            return true
        }
    }

    private func play(_ layers: [Layer], intensity: Double) {
        rotateIfNeeded()
        for layer in layers {
            let strength = CGFloat(min(1, intensity * layer.scale))
            if layer.delay <= 0 {
                generator(layer.style).impactOccurred(intensity: strength)
                impacts += 1
            } else {
                let started = epoch
                schedule(layer.delay) { [weak self] in
                    guard let self, self.epoch == started else { return }
                    self.generator(layer.style).impactOccurred(intensity: strength)
                    self.impacts += 1
                }
            }
        }
        let delayed = layers.filter { $0.delay > 0 }
        rotateWhenFull(after: delayed.map(\.delay).max() ?? 0, pending: delayed.count)
    }

    /// Once this press has filled the counter (its delayed layers included),
    /// swaps in fresh generators and warms them while nothing is playing.
    /// They have played nothing yet, so preparing them leaks no channel.
    private func rotateWhenFull(after delay: TimeInterval, pending: Int = 0) {
        guard impacts + pending >= Self.impactsPerGenerator else { return }
        guard delay > 0 else { return rotate() }
        let started = epoch
        schedule(delay) { [weak self] in
            guard let self, self.epoch == started, self.impacts >= Self.impactsPerGenerator else { return }
            self.rotate()
        }
    }

    private func rotate() {
        release()
        prepare()
    }

    /// Lets all generators and their channels go; the next event makes fresh ones.
    func release() {
        impactGenerators = [:]
        selectionGenerator = nil
        impacts = 0
        epoch += 1
    }

    /// A fallback for a press that comes before a delayed rotation ran.
    private func rotateIfNeeded() {
        if impacts >= Self.impactsPerGenerator {
            release()
        }
    }

    private func generator(_ style: ImpactStyle) -> Generator {
        if let made = impactGenerators[style] { return made }
        let made = makeImpact(style)
        impactGenerators[style] = made
        return made
    }

    private func currentSelection() -> SelectionGenerator {
        if let selectionGenerator { return selectionGenerator }
        let made = makeSelectionGenerator()
        selectionGenerator = made
        return made
    }
}

extension UIImpactFeedbackGenerator: KeyboardHaptics.Generator {}
extension UISelectionFeedbackGenerator: KeyboardHaptics.SelectionGenerator {}
