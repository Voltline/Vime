import VimeCore
import UIKit

/// The extension host can discard touches on fully transparent rendered pixels
/// before UIKit's hitTest is called. Keep a small nonzero backing on surfaces
/// that handle gaps; changing UIView.alpha would also fade every key/subview.
enum KeyboardTouchBacking {
    static let color = UIColor(white: 0.5, alpha: 0.01)
}

/// A single geometric resolver owns the key plane. UIKit's view order is not
/// used to choose between neighboring keys, and release need not hit a button.
final class KeyboardTouchSurface: UIView {
    nonisolated enum Gesture: Equatable, Sendable { case horizontalCursor, spaceCursor, deleteLine, deleteSteps, glide }
    nonisolated enum GlideEvent: Equatable, Sendable {
        /// The finger left its first letter key for another: the points so far.
        case began([CGPoint])
        case moved(CGPoint)
        /// Lifted: the whole path, from touch-down.
        case ended([CGPoint])
        case cancelled
    }
    var onGestureChange: ((Gesture?) -> Void)?
    var onCursorMove: ((Int, Int) -> Void)?
    /// Whether a drag across the letter keys types a word. It replaces the
    /// sideways caret swipe on letter keys while true.
    var allowsGlide: () -> Bool = { false }
    var onGlide: ((GlideEvent) -> Void)?
    /// Whether a sideways swipe on a key may move the caret; while input is
    /// composing it would end the composition, so a stray swipe types the key.
    var allowsSwipeCursor: () -> Bool = { true }
    var onDeleteLine: (() -> Void)?
    /// The delete key's swipes swapped: up steps, left clears.
    var deleteSwipeSwapped: () -> Bool = { false }
    /// A step of the delete swipe: negative deletes that many characters,
    /// positive gives back that many of the ones it deleted.
    var onDeleteStep: ((Int) -> Void)?
    /// How far left of where it went down the finger is, while stepping.
    var onDeleteStepsReach: ((CGFloat) -> Void)?
    var onDeletePressChange: ((Bool) -> Void)?
    var onDeleteArmedChange: ((Bool) -> Void)?
    /// Captures touch geometry & timing for taps on the guarded bottom-row keys
    /// (language and emoji) before the action fires, without altering the key
    /// resolution or calibration path.
    struct LanguageKeyTouchContext: Equatable, Sendable {
        let keyIdentifier: String
        let dx: Double
        let dy: Double
        let ikiSinceLastLetter: TimeInterval?
        let hasOtherHeldKey: Bool
        let timestamp: TimeInterval
    }
    var onLanguageKeyPressContext: ((LanguageKeyTouchContext) -> Void)?
    /// Keys whose taps the accidental-tap guard judges. Their X is measured
    /// toward the space bar: the language key's left edge, the emoji key's right
    /// (in the default bottom row; a rearranged row measures toward the space bar too).
    static let guardedKeyMirrorsX: [String: Bool] = ["vime.key.language": false, "vime.key.emoji": true, "vime.number.emoji": true]
    var onAnyNonLanguageKeyDown: ((TimeInterval) -> Void)?
    private var lastLetterTouchDownAt: TimeInterval?
    private var pendingLanguageContexts: [AnyHashable: LanguageKeyTouchContext] = [:]
    var languageGuardNow: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    struct Region {
        let key: KeyboardKey
        let body: CGRect
        let cell: CGRect
    }

    struct LetterTapOutcome {
        let letter: Character
        let rawLetter: Character
        let point: CGPoint
        let body: CGRect
        let calibrationSwitched: Bool
        let languageCorrected: Bool
    }

    private struct Press {
        var key: KeyboardKey
        /// The key under the finger when hit correction chose another.
        var touched: KeyboardKey?
        /// The uncalibrated geometric key before per-key calibration or language correction.
        var rawLetter: Character?
        var calibrationSwitched = false
        var languageCorrected = false
        var keyBody: CGRect = .zero
        let origin: CGPoint
        var swipe = KeySwipeSelection()
        var alternateLocked = false
        var swipeOptionIndex: Int?
        var flick = KeyFlick.center
        let sequence: Int
        /// The finger's path, kept while a letter press may become a glide.
        var glidePath: [CGPoint]?
    }

    var regions: [Region] = [] {
        didSet { interactionBounds = regions.reduce(CGRect.null) { $0.union($1.cell) } }
    }
    var scale: CGFloat = 1
    /// How plausible each letter is after the input so far plus the letters
    /// of keys still held down (passed in press order); nil: no correction.
    var letterPrior: ((String) -> KeyHitCorrection.Prior?)?
    /// Asked once `letterPrior` has moved a tap, with the keys as it saw them
    /// and the same letters held down: true types the touched key after all.
    var keepsTouched: ((_ touched: KeyHitCorrection.Key, _ neighbour: KeyHitCorrection.Key, _ point: CGPoint, _ held: String) -> Bool)?
    /// Per-key calibrated anisotropic 2D Gaussian model; nil keeps exact geometric centers.
    var letterModel: ((Character) -> KeyHitCalibration.EffectiveModel)?
    /// Reported when a non-cancelled, non-alternate letter tap completes.
    var onLetterTapComplete: ((LetterTapOutcome) -> Void)?
    var pressNow: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private var lastLetterDownAt: TimeInterval?
    private var interactionBounds = CGRect.null
    private var presses: [AnyHashable: Press] = [:]
    private var nextSequence = 0
    private var gesture: Gesture?
    private var gestureOwner: AnyHashable?
    private var cursorPoint = CGPoint.zero
    /// The iPad rows: a pull down on a key types its corner symbol too.
    var pullDownSymbols = false
    private var spaceTimer: Timer?
    /// Holds on presses that hit correction moved to a neighbour, by touch.
    private var correctedHoldTimers: [AnyHashable: Timer] = [:]
    private var deleteArmed = false
    /// The line-clearing swipe runs left (swapped), not up.
    private var deleteLineLeftward = false
    /// Width of one delete step, as one caret step.
    static let deleteStep: CGFloat = 8
    private(set) var releaseStartedAt: TimeInterval?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isOpaque = false
        backgroundColor = KeyboardTouchBacking.color
        accessibilityIdentifier = "vime.touch.surface"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func resolvedKey(at point: CGPoint) -> KeyboardKey? {
        resolvedRegion(at: point)?.key
    }

    func containsKey(at point: CGPoint) -> Bool { rawRegion(at: point) != nil }

    private func rawRegion(at point: CGPoint) -> Region? {
        // Visible key bodies are always anchored to their own key. Disjoint
        // cells split only the blank gaps at the adjacent edge midpoints.
        var bodyMatch: Region?
        var cellMatch: Region?
        for region in regions where region.key.isEnabled && !region.key.isHidden && region.key.isUserInteractionEnabled {
            if region.body.contains(point) {
                bodyMatch = region
                break
            }
            if cellMatch == nil, region.cell.contains(point) {
                cellMatch = region
            }
        }
        return bodyMatch ?? cellMatch
    }

    /// How much of the emoji key, from its top, types the letter above.
    static let emojiKeyLetterShare: CGFloat = 0.45

    /// The emoji key sits under Z and X, and a first letter often lands low.
    /// Its top 45%, like the gap above it, types the letter right above; the
    /// rest, a little more than half, opens emoji.
    private func letterAboveEmojiKey(_ raw: Region, at point: CGPoint) -> Region? {
        guard raw.key.accessibilityIdentifier == "vime.key.emoji",
              point.y < raw.body.minY + raw.body.height * Self.emojiKeyLetterShare else { return nil }
        let above = regions.filter {
            $0.key.correctionLetter != nil && $0.key.isEnabled && !$0.key.isHidden && $0.key.isUserInteractionEnabled
                && $0.body.maxY <= raw.body.minY + 1 && raw.body.minY - $0.body.maxY < raw.body.height
        }
        // The row right above, then the key nearest the finger in it.
        guard let rowBottom = above.map(\.body.maxY).max() else { return nil }
        return above.filter { abs($0.body.maxY - rowBottom) < 1 }
            .min { abs($0.body.midX - point.x) < abs($1.body.midX - point.x) }
    }

    private func resolvedRegion(
        at point: CGPoint
    ) -> (key: KeyboardKey, rawKey: KeyboardKey, body: CGRect, calibrated: Bool)? {
        guard let raw = rawRegion(at: point) else { return nil }
        if let letter = letterAboveEmojiKey(raw, at: point) { return (letter.key, letter.key, letter.body, false) }
        guard raw.key.correctionLetter != nil, let letterModel else {
            return (raw.key, raw.key, raw.body, false)
        }
        // Keep taps inside the inner anchor zone (±0.35) of the painted keycap anchored to raw.
        if KeyHitCalibration.isInRawKeyAnchorZone(point: point, body: raw.body) {
            return (raw.key, raw.key, raw.body, false)
        }

        var anyCalibrated = false
        var bestRegion: Region = raw
        var bestSpatial = -Double.infinity
        var rawSpatial = -Double.infinity
        for candidate in regions where candidate.key.isEnabled && !candidate.key.isHidden && candidate.key.isUserInteractionEnabled {
            guard let letter = candidate.key.correctionLetter,
                  candidate.body.width > 0, candidate.body.height > 0,
                  abs(point.x - candidate.body.midX) <= candidate.body.width * 1.15,
                  abs(point.y - candidate.body.midY) <= candidate.body.height * 1.15 else { continue }
            let model = letterModel(letter)
            if model.weight > 0 { anyCalibrated = true }
            let spatial = KeyHitCalibration.spatialLogLikelihood(point: point, body: candidate.body, model: model)
            if candidate.key === raw.key { rawSpatial = spatial }
            if spatial > bestSpatial {
                bestSpatial = spatial
                bestRegion = candidate
            }
        }
        guard anyCalibrated else { return (raw.key, raw.key, raw.body, false) }
        // On the painted keycap a neighbour must be clearly likelier. A wider,
        // shifted neighbour otherwise pulls the boundary inside the key, and
        // taps on the outer edge of i turn into o.
        if bestRegion.key !== raw.key, raw.body.contains(point),
           bestSpatial < rawSpatial + KeyHitCalibration.bodySwitchMargin {
            return (raw.key, raw.key, raw.body, false)
        }
        return (bestRegion.key, raw.key, bestRegion.body, bestRegion.key !== raw.key)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, alpha >= 0.01, bounds.contains(point) else {
            KeyboardTouchDiagnostics.record("container.hitTest", point: point, view: self, detail: "outside/hidden/disabled")
            return nil
        }
        // UIKit needs only membership here. Calibration can change the
        // letter but never whether this surface owns the touch.
        let key = KeyboardTouchDiagnostics.isRecording ? resolvedKey(at: point) : rawRegion(at: point)?.key
        KeyboardTouchDiagnostics.record("container.hitTest", point: point, view: self, result: key)
        return key == nil ? nil : self
    }

    // These are the actual native touch handlers' state transitions, exposed
    // internally so geometry/lifecycle tests do not synthesize private UITouch.
    @discardableResult
    func beginPress(id: AnyHashable, at point: CGPoint) -> Bool {
        guard gesture == nil, presses[id] == nil,
              let resolved = resolvedRegion(at: point) else {
            KeyboardTouchDiagnostics.record("surface.touchDown", point: point, view: self, detail: "duplicate/unresolved")
            return false
        }
        let touched = resolved.key
        let iki: TimeInterval?
        if touched.correctionLetter != nil {
            let downAt = pressNow()
            if let last = lastLetterDownAt, downAt - last > 0, downAt - last <= KeyHitCorrection.maxValidIKI {
                iki = downAt - last
            } else {
                iki = nil
            }
            lastLetterDownAt = downAt
        } else {
            iki = nil
            lastLetterDownAt = nil
        }
        let key = correctedKey(touched, body: resolved.body, at: point, interKeyInterval: iki)
        let langCorrected = key !== touched
        let finalBody = langCorrected ? (regions.first(where: { $0.key === key })?.body ?? resolved.body) : resolved.body
        KeyboardTouchDiagnostics.record("surface.touchDown", point: point, view: self, result: key,
            detail: key === resolved.rawKey ? "" : "corrected from \(resolved.rawKey.correctionLetter.map(String.init) ?? "?")")
        presses[id] = Press(
            key: key,
            touched: key === resolved.rawKey ? nil : resolved.rawKey,
            rawLetter: resolved.rawKey.correctionLetter,
            calibrationSwitched: resolved.calibrated,
            languageCorrected: langCorrected,
            keyBody: finalBody,
            origin: point,
            sequence: nextSequence,
            glidePath: presses.isEmpty && touched.correctionLetter != nil && allowsGlide() ? [point] : nil
        )
        nextSequence += 1
        key.beginResolvedPress(deferRepeatingAction: key.repeats)
        if key !== resolved.rawKey { scheduleCorrectedHold(id: id, corrected: key, touched: resolved.rawKey) }
        if key.isDelete { onDeleteArmedChange?(false) }
        spaceTimer?.invalidate(); spaceTimer = nil
        recordLanguageGuardTouchDown(id: id, key: key, at: point)
        if key.accessibilityIdentifier == "vime.key.space", presses.count == 1 {
            let timer = Timer(timeInterval: 0.35, repeats: false) { [weak self] _ in
                guard let self, self.presses.count == 1, self.gesture == nil,
                      let press = self.presses[id], !press.alternateLocked else { return }
                self.startGesture(.spaceCursor, owner: id, at: press.origin)
            }
            spaceTimer = timer; RunLoop.main.add(timer, forMode: .common)
        }
        return true
    }

    /// A letter tap near a neighbour that continues the input better.
    private func correctedKey(_ key: KeyboardKey, body: CGRect, at point: CGPoint, interKeyInterval: TimeInterval? = nil) -> KeyboardKey {
        guard let letter = key.correctionLetter, let letterPrior else { return key }
        // A tap well inside the painted keycap is what the user meant, whatever
        // the language prior says (e.g. "hi" typed in Chinese mode).
        if KeyHitCalibration.isInRawKeyAnchorZone(point: point, body: body) { return key }
        let adjustedBody: (Character, CGRect) -> CGRect = { ch, rect in
            guard let model = self.letterModel?(ch), model.weight > 0 else { return rect }
            return rect.offsetBy(dx: CGFloat(model.dx) * rect.width, dy: CGFloat(model.dy) * rect.height)
        }
        let touched = KeyHitCorrection.Key(letter: letter, body: adjustedBody(letter, body))
        var nearby: [KeyHitCorrection.Key] = []
        nearby.reserveCapacity(9)
        for region in regions {
            // A whole extra key on each side exceeds the largest calibrated
            // offset plus fast-tap reach (0.28 + 0.45 * 1.12 horizontally,
            // 0.22 + 0.35 * 1.12 vertically). Keep the engine's exact check.
            let rect = region.body
            guard abs(point.x - rect.midX) <= 1.5 * rect.width,
                  abs(point.y - rect.midY) <= 1.5 * rect.height else { continue }
            let other = region.key
            guard other !== key, let ch = other.correctionLetter, other.isEnabled, !other.isHidden else { continue }
            nearby.append(.init(letter: ch, body: adjustedBody(ch, region.body)))
        }
        var held = ""
        let choice = KeyHitCorrection.replacement(at: point, touched: touched, neighbours: nearby, interKeyInterval: interKeyInterval) {
            if !self.presses.isEmpty {
                held = String(self.presses.values.sorted { $0.sequence < $1.sequence }.compactMap(\.key.correctionLetter))
            }
            return letterPrior(held)
        }
        guard let choice, let replacement = nearby.first(where: { $0.letter == choice }),
              keepsTouched?(touched, replacement, point, held) != true else { return key }
        return regions.first { $0.key !== key && $0.key.correctionLetter == choice
            && $0.key.isEnabled && !$0.key.isHidden }?.key ?? key
    }

    func movePress(id: AnyHashable, to point: CGPoint) {
        updatePress(id: id, to: point, allowsActivation: true)
    }

    private func updatePress(id: AnyHashable, to point: CGPoint, allowsActivation: Bool) {
        guard var press = presses[id] else { return }
        if gestureOwner == id {
            if gesture == .glide {
                press.glidePath?.append(point)
                presses[id] = press
                onGlide?(.moved(point))
                return
            }
            if gesture == .deleteSteps {
                onDeleteStepsReach?(max(0, press.origin.x - point.x))
                let x = Int((point.x - cursorPoint.x) / (Self.deleteStep * scale))
                if x != 0 {
                    cursorPoint.x += CGFloat(x) * Self.deleteStep * scale
                    onDeleteStep?(x)
                }
                return
            }
            if gesture == .deleteLine {
                let armed = deleteLineLeftward
                    ? point.x <= press.origin.x - 18 * scale && abs(point.y - press.origin.y) < 80 * scale
                    : point.y <= press.origin.y - 18 * scale && abs(point.x - press.origin.x) < 80 * scale
                if armed != deleteArmed { deleteArmed = armed; onDeleteArmedChange?(armed) }
                return
            }
            let x = Int((point.x - cursorPoint.x) / (8 * scale))
            // Both caret gestures move up and down too, once started.
            let y = Int((point.y - cursorPoint.y) / (24 * scale))
            if x != 0 || y != 0 {
                cursorPoint.x += CGFloat(x) * 8 * scale
                cursorPoint.y += CGFloat(y) * 24 * scale
                onCursorMove?(x, y)
            }
            return
        }
        let delta = CGPoint(x: point.x - press.origin.x, y: point.y - press.origin.y)
        // A held key's row of letters owns the finger until release; a press
        // that moves first is a swipe or glide, not a hold.
        if press.key.showsHoldOptions {
            press.key.moveHoldSelection(to: point, in: self)
            press.alternateLocked = true
            press.glidePath = nil
            presses[id] = press
            return
        }
        if hypot(delta.x, delta.y) > 12 * scale {
            press.key.cancelHold()
            correctedHoldTimers.removeValue(forKey: id)?.invalidate()
        }
        // Flick keys own every direction: no cursor gesture, no alternate.
        if press.key.flickOutputs != nil {
            press.flick = KeyFlick.resolve(x: Double(delta.x), y: Double(delta.y), scale: Double(scale))
            presses[id] = press
            press.key.presentFlick(press.flick)
            return
        }
        if press.glidePath != nil {
            if presses.count == 1 {
                press.glidePath?.append(point)
                presses[id] = press
                if allowsActivation, startsGlide(press, at: point) {
                    startGesture(.glide, owner: id, at: point)
                    onGlide?(.began(press.glidePath ?? []))
                    return
                }
            } else {
                // A second finger makes this a tap.
                press.glidePath = nil
                presses[id] = press
            }
        }
        if allowsActivation, presses.count == 1 {
            // The delete key: one direction steps through characters, the
            // other clears the composition or the line.
            if press.key.isDelete, delta.y <= -30 * scale, abs(delta.x) < 30 * scale {
                let swapped = deleteSwipeSwapped()
                deleteLineLeftward = false
                startGesture(swapped ? .deleteSteps : .deleteLine, owner: id, at: point); return
            }
            if press.key.isDelete, delta.x <= -20 * scale, abs(delta.x) > abs(delta.y) * 1.2 {
                let swapped = deleteSwipeSwapped()
                deleteLineLeftward = swapped
                startGesture(swapped ? .deleteLine : .deleteSteps, owner: id, at: point)
                if !swapped { onDeleteStepsReach?(-delta.x); onDeleteStep?(-1) }
                return
            }
            if !press.key.repeats, !press.alternateLocked, press.glidePath == nil, press.key.swipeOptions == nil, abs(delta.x) >= 60 * scale,
               abs(delta.x) > abs(delta.y) * 1.6, allowsSwipeCursor() {
                startGesture(.horizontalCursor, owner: id, at: point)
                onCursorMove?(delta.x > 0 ? 1 : -1, 0)
                return
            }
            if hypot(delta.x, delta.y) > 12 * scale { spaceTimer?.invalidate(); spaceTimer = nil }
        }
        if let options = press.key.swipeOptions, options.count == 2 {
            let up = -Double(delta.y) / max(0.01, Double(scale))
            let sideways = abs(Double(delta.x)) / max(0.01, Double(scale))
            let aboveKey = point.y <= (press.touched ?? press.key).frame.minY - 2 * scale
            let active: Bool
            if press.swipeOptionIndex != nil {
                active = up >= KeySwipeSelection.Policy.retentionDistance
            } else {
                // Allow single-motion diagonal swipe up-left or up-right.
                active = allowsActivation && aboveKey
                    && up >= KeySwipeSelection.Policy.activationDistance
                    && up >= sideways * 0.55
            }
            if active {
                press.swipeOptionIndex = delta.x > 0 ? 1 : 0
                press.alternateLocked = true
            } else {
                press.swipeOptionIndex = nil
            }
            presses[id] = press
            press.key.presentSwipeOptions(selectedIndex: press.swipeOptionIndex)
            return
        }
        if press.key.alternateAction != nil {
            let wasUp = press.swipe.alternate && !press.swipe.downward
            if pullDownSymbols, !wasUp, press.swipe.downward || delta.y > 0 {
                press.swipe.movePullDown(x: Double(delta.x), y: Double(delta.y),
                    keyHeight: Double((press.touched ?? press.key).frame.height), allowActivation: allowsActivation)
            } else {
                press.swipe.move(x: Double(delta.x), y: Double(delta.y), scale: Double(scale),
                    allowActivation: allowsActivation && point.y <= (press.touched ?? press.key).frame.minY - 2 * scale)
            }
        }
        press.alternateLocked = press.alternateLocked || press.swipe.alternate
        // A swipe-up symbol is aimed at the key under the finger: undo the
        // hit correction so the preview and symbol come from that key.
        if press.swipe.alternate, let touched = press.touched {
            press.key.stopTracking()
            press.key.isHighlighted = false
            press.key = touched
            press.touched = nil
            touched.beginResolvedPress()
        }
        // Touch-down owns the key until release. Drift may activate an explicit
        // gesture, but must never select or preview a neighboring character.
        presses[id] = press
        press.key.presentResolvedPress(alternate: press.swipe.alternate)
    }

    func endPress(id: AnyHashable, at point: CGPoint, cancelled: Bool = false) {
        let releaseTime = KeyboardPerformance.start()
        // The final sample may retain/cancel a swipe, but cannot start one. Don't reinterpret
        // the lift-off/rolling motion as a deliberate move to another key.
        if !cancelled { updatePress(id: id, to: point, allowsActivation: false) }
        spaceTimer?.invalidate(); spaceTimer = nil
        if gestureOwner == id {
            // A language key dragged into a cursor gesture is not a tap; touch
            // identities are addresses and get reused, so drop its context.
            pendingLanguageContexts.removeValue(forKey: id)
            let press = presses.removeValue(forKey: id)
            if let press { finish(press, cancelled: true) }
            let ended = gesture
            let delete = ended == .deleteLine && deleteArmed && !cancelled
            gesture = nil; gestureOwner = nil; onGestureChange?(nil)
            deleteArmed = false; onDeletePressChange?(false)
            if delete { onDeleteLine?() }
            if ended == .glide { onGlide?(cancelled ? .cancelled : .ended(press?.glidePath ?? [])) }
            return
        }
        correctedHoldTimers.removeValue(forKey: id)?.invalidate()
        guard let press = presses.removeValue(forKey: id) else { return }
        if press.key.isDelete { onDeletePressChange?(presses.values.contains { $0.key.isDelete }) }
        // Remove ownership before invoking an action: switching layouts may
        // cancel the remaining touches and remove these same key objects.
        let draggedAway = !press.alternateLocked && press.flick == .center
            && !interactionBounds.insetBy(dx: -12 * scale, dy: -12 * scale).contains(point)
        KeyboardTouchDiagnostics.record("surface.touchUp", point: point, view: self, result: press.key,
            detail: "cancelled=\(cancelled) draggedAway=\(draggedAway) alternate=\(press.swipe.alternate)")
        releaseStartedAt = releaseTime
        let langContext = pendingLanguageContexts.removeValue(forKey: id)
        if !cancelled && !draggedAway, let langContext {
            onLanguageKeyPressContext?(langContext)
        }
        finish(press, cancelled: cancelled || draggedAway)
        releaseStartedAt = nil
    }

    private func finish(_ press: Press, cancelled: Bool) {
        if !cancelled, !press.swipe.alternate, press.flick == .center, !press.key.showsHoldOptions,
           let letter = press.key.correctionLetter, let rawLetter = press.rawLetter {
            onLetterTapComplete?(LetterTapOutcome(
                letter: letter,
                rawLetter: rawLetter,
                point: press.origin,
                body: press.keyBody,
                calibrationSwitched: press.calibrationSwitched,
                languageCorrected: press.languageCorrected
            ))
        }
        let stillPressed = presses.values.contains { $0.key === press.key }
        press.key.finishResolvedPress(cancelled: cancelled, alternate: press.swipe.alternate,
            stillPressed: stillPressed, deferredRepeat: press.key.repeats, flick: press.flick,
            swipeOptionIndex: press.swipeOptionIndex)
        // Actions can rebuild the layout/cancel every other touch. Re-read the
        // owners after the action before restoring a held finger's preview.
        if let remaining = presses.values.filter({ $0.key === press.key }).max(by: { $0.sequence < $1.sequence }) {
            if press.key.flickOutputs != nil { press.key.presentFlick(remaining.flick) }
            else { press.key.presentResolvedPress(alternate: remaining.swipe.alternate) }
        }
    }

    /// A hold is aimed at the key under the finger, not the neighbour hit
    /// correction chose for a tap: the corrected key's own hold waits, and
    /// once the finger has stayed put the touched key takes the press if it
    /// offers a row. Otherwise the release stays the corrected tap.
    private func scheduleCorrectedHold(id: AnyHashable, corrected: KeyboardKey, touched: KeyboardKey) {
        corrected.cancelHold()
        let timer = Timer(timeInterval: KeyboardKey.holdDelay, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.correctedHoldTimers[id] = nil
            guard var press = self.presses[id], press.key === corrected, !press.alternateLocked, self.gesture == nil,
                  touched.holdOptions?().isEmpty == false else { return }
            corrected.stopTracking()
            corrected.isHighlighted = false
            guard touched.beginHeldPress() else { return }
            press.key = touched
            press.touched = nil
            press.glidePath = nil
            press.alternateLocked = true
            self.presses[id] = press
        }
        correctedHoldTimers[id] = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func cancelAllPresses() {
        KeyboardTouchDiagnostics.record("surface.cancelAll", view: self, detail: "active=\(presses.count)")
        let active = Array(presses.values)
        presses.removeAll()
        correctedHoldTimers.values.forEach { $0.invalidate() }
        correctedHoldTimers.removeAll()
        pendingLanguageContexts.removeAll()
        spaceTimer?.invalidate(); spaceTimer = nil
        deleteArmed = false; onDeletePressChange?(false)
        let ended = gesture
        if gesture != nil { gesture = nil; gestureOwner = nil; onGestureChange?(nil) }
        for press in active { finish(press, cancelled: true) }
        if ended == .glide { onGlide?(.cancelled) }
    }

    private func recordLanguageGuardTouchDown(id: AnyHashable, key: KeyboardKey, at point: CGPoint) {
        let ts = languageGuardNow()
        if let identifier = key.accessibilityIdentifier, var mirrors = Self.guardedKeyMirrorsX[identifier] {
            let body = regions.first(where: { $0.key === key })?.body ?? key.frame
            // A rearranged bottom row can put either key on the other side of the space bar.
            if identifier.hasPrefix("vime.key."),
               let space = regions.first(where: { $0.key.accessibilityIdentifier == "vime.key.space" })?.body,
               abs(space.midY - body.midY) < body.height / 2 {
                mirrors = body.midX < space.midX
            }
            let w = max(1, Double(body.width))
            let h = max(1, Double(body.height))
            let dx = (Double(point.x) - Double(body.midX)) / w * (mirrors ? -1 : 1)
            let dy = (Double(point.y) - Double(body.midY)) / h
            let iki = lastLetterTouchDownAt.flatMap { prev -> TimeInterval? in
                let dt = ts - prev
                return (dt >= 0 && dt <= 2.0) ? dt : nil
            }
            let hasOtherHeldKey = presses.count > 1
            pendingLanguageContexts[id] = LanguageKeyTouchContext(
                keyIdentifier: identifier, dx: dx, dy: dy, ikiSinceLastLetter: iki, hasOtherHeldKey: hasOtherHeldKey, timestamp: ts
            )
        } else {
            if key.correctionLetter != nil || key.flickOutputs != nil {
                lastLetterTouchDownAt = ts
            } else {
                lastLetterTouchDownAt = nil
            }
            onAnyNonLanguageKeyDown?(ts)
        }
    }

    /// A letter press becomes a glide once the finger is on another letter
    /// key. A move straight up stays the key's swipe-up symbol, though it may
    /// reach the key above; a glide to that key leans sideways, as each row
    /// is offset by half a key.
    private func startsGlide(_ press: Press, at point: CGPoint) -> Bool {
        let body = press.keyBody
        guard !body.isEmpty, !body.insetBy(dx: -2 * scale, dy: -2 * scale).contains(point),
              let target = regions.first(where: { $0.body.contains(point) })?.key,
              target !== press.key, target !== press.touched, target.correctionLetter != nil else { return false }
        let dx = point.x - press.origin.x, dy = point.y - press.origin.y
        if dy < 0, abs(dx) < body.width * 0.35 { return false }
        return true
    }

    private func startGesture(_ value: Gesture, owner: AnyHashable, at point: CGPoint) {
        guard let press = presses[owner] else { return }
        spaceTimer?.invalidate(); spaceTimer = nil
        press.key.stopTracking()
        press.key.isHighlighted = false
        gesture = value; gestureOwner = owner; cursorPoint = point
        if value == .deleteLine {
            deleteArmed = true; onDeleteArmedChange?(true); onDeletePressChange?(true)
        }
        onGestureChange?(value)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { beginPress(id: ObjectIdentifier(touch), at: touch.location(in: self)) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { movePress(id: ObjectIdentifier(touch), to: touch.location(in: self)) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { endPress(id: ObjectIdentifier(touch), at: touch.location(in: self)) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { endPress(id: ObjectIdentifier(touch), at: .zero, cancelled: true) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelAllPresses() }
    }
}
