import VimeCore
import UIKit

/// A word typed by gliding over the letters, or chosen from the English
/// suggestions, still last before the caret with its automatic space.
struct GlideCommit: Equatable {
    /// The word as inserted, followed by its automatic space unless a space
    /// already followed the caret.
    let inserted: String
    /// The other words the glide could mean, best first.
    let alternatives: [String]
    /// False for a chosen suggestion: its space takes punctuation and a
    /// following Space the same way, but Delete removes only the space.
    var glided = true
}

// Glide typing: drag across letters, lift to insert English or compose pinyin.
extension KeyboardView {
    /// Glides type on English and full-pinyin letter keys while the setting is on; the
    /// sideways caret swipe on those keys is off then. Not in email, web
    /// address or user name fields: a glided word brings its own spaces,
    /// which break an address ("john @", "apple. ") or a name.
    var glideTypingActive: Bool {
        (appliedPreferences?.glideTyping ?? preferences.glideTyping) && !usesCustomKeyboard
            && (session.inputTraits.isEnglish || (session as? ChineseInputSession)?.acceptsPinyinGlide == true)
            && latinField != .email && latinField != .url && textContentType != .username
            && page == .letters && panel == .keyboard && !flickGridActive && !chineseNineKeyActive
            && !cangjieActive && !koreanLayoutActive
    }

    func handleGlide(_ event: KeyboardTouchSurface.GlideEvent) {
        switch event {
        case .began(let points):
            // Read the word list while the finger is still moving.
            let lexicon = session.inputTraits.isEnglish ? GlideLexicon.shared : GlideLexicon.pinyin
            DispatchQueue.global(qos: .userInitiated).async { _ = lexicon.count }
            let now = CACurrentMediaTime()
            glideTrailPoints = points.map { (keysContainer.convert($0, to: self), now) }
            startGlideTrail()
        case .moved(let point):
            glideTrailPoints.append((keysContainer.convert(point, to: self), CACurrentMediaTime()))
            startGlideTrail()
        case .ended(let points):
            startGlideTrail()
            finishGlide(points)
        case .cancelled:
            startGlideTrail()
        }
    }

    /// The letter keys' centers and size, in the touch surface's coordinates.
    func glideLayout() -> GlideTypingClassifier.Layout? {
        var centers: [Character: CGPoint] = [:]
        var widths: [CGFloat] = [], heights: [CGFloat] = []
        for region in keysContainer.regions {
            guard let letter = region.key.correctionLetter, letter.isASCII, letter.isLetter,
                  !region.key.isHidden else { continue }
            centers[Character(letter.lowercased())] = CGPoint(x: region.body.midX, y: region.body.midY)
            widths.append(region.body.width); heights.append(region.body.height)
        }
        guard centers.count >= 26 else { return nil }
        widths.sort(); heights.sort()
        return .init(centers: centers, keySize: CGSize(width: widths[widths.count / 2], height: heights[heights.count / 2]))
    }

    private func finishGlide(_ points: [CGPoint]) {
        guard glideTypingActive, let layout = glideLayout() else { return }
        if !session.inputTraits.isEnglish, let chinese = session as? ChineseInputSession {
            chinese.glidePinyin(points, layout: layout)
            return
        }
        let started = KeyboardPerformance.start()
        let words = GlideTypingClassifier(layout: layout).candidates(for: points, limit: 5).map(\.text)
        KeyboardPerformance.record(.glideRecognition, since: started)
        guard let best = words.first else { return }
        // A field that capitalizes every letter keeps Shift on after each one,
        // so a glided word comes out the way tapped letters would.
        let allCapitals = shifted && autocapitalizationType == .allCharacters && appliedPreferences?.autoCapitalize == true
        let upper = (capsLocked || allCapitals) && shiftTypesCapitals
        let capitalize = shifted && shiftTypesCapitals
        let shape: (String) -> String = { word in
            if upper { return word.uppercased() }
            if capitalize, let first = word.first { return first.uppercased() + word.dropFirst() }
            return word
        }
        if shifted && !capsLocked { shifted = false; updateKeyLabels() }
        let before = leftContextProvider?() ?? ""
        let space = Self.glideNeedsLeadingSpace(after: before) ? " " : ""
        let word = shape(best)
        let trailing = Self.autoSpace(before: learningContextProvider?()?.after?.first)
        let commit = GlideCommit(inserted: word + trailing, alternatives: words.dropFirst().map(shape))
        playFeedback()
        session.invalidateLearningFeedback()
        glideCommit = commit
        applyingGlide = true
        apply(session.perform(.literal(space + commit.inserted)))
        applyingGlide = false
    }

    /// A glided word after a word or punctuation gets a space first; one
    /// after a space, an opening bracket or quote, or at the start does not.
    static func glideNeedsLeadingSpace(after text: String) -> Bool {
        guard let last = text.last else { return false }
        // A straight quote opens after a space or at the start and closes
        // after a word: "|word but "hi" |word.
        if last == "\"" || last == "'" {
            let previous = text.dropLast().last
            return previous.map { !$0.isWhitespace && !"([{".contains($0) } ?? false
        }
        return !last.isWhitespace && !"([{<“‘«¿¡/@#-–—_".contains(last)
    }

    /// The glided word still last before the caret, with its space.
    var activeGlideCommit: GlideCommit? {
        guard let glideCommit, !session.isComposing else { return nil }
        let before: String?
        if let provider = learningContextProvider {
            guard let anchor = provider(), !anchor.hasSelection else { return nil }
            before = anchor.before
        } else {
            guard selectedTextProvider?()?.isEmpty != false else { return nil }
            before = leftContextProvider?()
        }
        return before?.hasSuffix(glideCommit.inserted) == true ? glideCommit : nil
    }

    /// The glide's other words for the candidate bar; each replaces the word.
    func glideCandidateItems() -> [KeyboardQuickCandidate] {
        guard glideTypingActive, onReplaceText != nil, !session.isComposing,
              let commit = glideCommit, !commit.alternatives.isEmpty,
              let anchor = learningContextProvider?(), !anchor.hasSelection,
              anchor.before?.hasSuffix(commit.inserted) == true else { return [] }
        let space = commit.inserted.hasSuffix(" ") ? " " : ""
        return commit.alternatives.map {
            .init(title: $0, action: .replacement(KeyboardTextReplacement(anchor: anchor, markedText: nil,
                committedSuffix: commit.inserted, text: $0 + space, kind: .word)))
        }
    }

    /// After a candidate replaced the glided word, the replaced word becomes
    /// an alternative, so the choice can be undone from the bar.
    func didReplaceGlideWord(_ replacement: KeyboardTextReplacement) {
        guard replacement.kind == .word else { return }
        guard let commit = glideCommit, replacement.committedSuffix == commit.inserted else {
            // A chosen suggestion's space works like a glided word's.
            glideCommit = replacement.text.hasSuffix(" ")
                ? GlideCommit(inserted: replacement.text, alternatives: [], glided: false) : nil
            return
        }
        let old = commit.inserted.trimmingCharacters(in: .whitespaces)
        let chosen = replacement.text.trimmingCharacters(in: .whitespaces)
        glideCommit = GlideCommit(inserted: replacement.text,
            alternatives: [old] + commit.alternatives.filter { $0 != chosen }, glided: commit.glided)
    }

    /// Space right after a glide: the word already has its space.
    func consumeSpaceAfterGlide() -> Bool {
        guard activeGlideCommit?.inserted.hasSuffix(" ") == true else { glideCommit = nil; return false }
        glideCommit = nil
        playFeedback()
        refresh()
        return true
    }

    /// Delete right after a glide removes the whole word and its space.
    func deleteGlideWord() -> Bool {
        guard let commit = activeGlideCommit, commit.glided else { glideCommit = nil; return false }
        glideCommit = nil
        session.noteDeletedBackward(count: commit.inserted.count)
        session.invalidateLearningFeedback()
        session.dismissSuggestions()
        apply(Array(repeating: .deleteBackward, count: commit.inserted.count))
        return true
    }

    /// Punctuation or a closing bracket typed right after a glide goes before
    /// its space: "word, ", "(word) ".
    func glidePunctuationEdits(_ edits: [KeyboardEdit]) -> [KeyboardEdit] {
        guard edits.count == 1, case .insert(let text) = edits[0], text.count == 1,
              ".,!?;:)]}”’»".contains(text), activeGlideCommit?.inserted.hasSuffix(" ") == true else { return edits }
        return [.deleteBackward, .insert(text + " ")]
    }

    // MARK: - Trail

    /// How long a point of the trail stays on screen: the trail is a short
    /// tail behind the finger that also shrinks away once it stops or lifts.
    static let glideTrailLifetime: CFTimeInterval = 0.2

    private func startGlideTrail() {
        if glideTrailLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(glideTrailTick))
            link.add(to: .main, forMode: .common)
            glideTrailLink = link
        }
        drawGlideTrail()
    }

    @objc private func glideTrailTick() {
        drawGlideTrail()
    }

    private func drawGlideTrail() {
        let now = CACurrentMediaTime()
        let lifetime = Self.glideTrailLifetime
        if let firstAlive = glideTrailPoints.firstIndex(where: { now - $0.time < lifetime }) {
            // Keep one older point so the tail ends at the cut-off, not short of it.
            glideTrailPoints.removeFirst(max(0, firstAlive - 1))
        } else {
            glideTrailPoints.removeAll()
        }
        let trail: GlideTrailLayer
        if let glideTrail { trail = glideTrail } else {
            trail = GlideTrailLayer()
            trail.zPosition = 2
            trail.contentsScale = traitCollection.displayScale
            // Faded as a whole, so the round caps where segments meet do not darken.
            trail.opacity = 0.75
            layer.addSublayer(trail)
            glideTrail = trail
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Only the trail's own box is drawn, not the whole keyboard, at every frame.
        let points = glideTrailPoints.map(\.point)
        let box = GlideTrailLayer.box(around: points)
        trail.frame = box
        trail.bounds = box
        trail.color = KeyboardPalette.accent.resolvedColor(with: traitCollection).cgColor
        trail.points = points
        trail.widths = glideTrailPoints.map { GlideTrailLayer.maximumWidth * max(0, 1 - CGFloat((now - $0.time) / lifetime)) }
        trail.setNeedsDisplay()
        CATransaction.commit()
        if glideTrailPoints.isEmpty {
            glideTrailLink?.invalidate()
            glideTrailLink = nil
        }
    }
}

/// The glide trail: a line through the points, `widths[i]` wide at each,
/// so it thins to nothing toward its old end.
final class GlideTrailLayer: CALayer {
    var points: [CGPoint] = []
    var widths: [CGFloat] = []
    var color: CGColor?
    /// The widest a point is drawn: its line and the dot at the head.
    static let maximumWidth: CGFloat = 6

    /// What the layer covers for `points`, in its superlayer's coordinates
    /// (the layer's bounds share them); empty without points.
    static func box(around points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var box = CGRect(origin: first, size: .zero)
        for point in points.dropFirst() { box = box.union(CGRect(origin: point, size: .zero)) }
        return box.insetBy(dx: -maximumWidth, dy: -maximumWidth).integral
    }

    override func draw(in ctx: CGContext) {
        guard let color, points.count == widths.count, let head = points.last, let headWidth = widths.last else { return }
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineCap(.round)
        for index in points.indices.dropFirst() {
            let width = (widths[index - 1] + widths[index]) / 2
            guard width > 0.1 else { continue }
            ctx.setLineWidth(width)
            ctx.move(to: points[index - 1])
            ctx.addLine(to: points[index])
            ctx.strokePath()
        }
        if headWidth > 0 {
            ctx.fillEllipse(in: CGRect(x: head.x - headWidth / 2, y: head.y - headWidth / 2, width: headWidth, height: headWidth))
        }
    }
}
