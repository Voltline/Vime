import UIKit

/// A word typed by gliding over the letters, still last before the caret.
struct GlideCommit: Equatable {
    /// The word as inserted, followed by its automatic space.
    let inserted: String
    /// The other words the glide could mean, best first.
    let alternatives: [String]
}

// Glide typing: drag across the English letters, lift to type a word.
extension KeyboardView {
    /// Glides type on the English letter keys while the setting is on; the
    /// sideways caret swipe on those keys is off then.
    var glideTypingActive: Bool {
        (appliedPreferences?.glideTyping ?? preferences.glideTyping) && session.inputTraits.isEnglish
            && page == .letters && panel == .keyboard && !kanaLayoutActive && !chineseNineKeyActive
            && !cangjieActive && !koreanLayoutActive
    }

    func handleGlide(_ event: KeyboardTouchSurface.GlideEvent) {
        switch event {
        case .began(let points):
            // Read the word list while the finger is still moving.
            let lexicon = GlideLexicon.shared
            if !lexicon.isLoaded { DispatchQueue.global(qos: .userInitiated).async { _ = lexicon.count } }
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
        let started = KeyboardPerformance.start()
        let words = GlideTypingClassifier(layout: layout).candidates(for: points, limit: 5).map(\.text)
        KeyboardPerformance.record(.glideRecognition, since: started)
        guard let best = words.first else { return }
        let upper = capsLocked && shiftTypesCapitals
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
        let commit = GlideCommit(inserted: word + " ", alternatives: words.dropFirst().map(shape))
        playFeedback()
        session.invalidateLearningFeedback()
        glideCommit = commit
        applyingGlide = true
        apply(session.insertLiteral(space + commit.inserted))
        applyingGlide = false
    }

    /// A glided word after a word or punctuation gets a space first; one
    /// after a space, an opening bracket or quote, or at the start does not.
    static func glideNeedsLeadingSpace(after text: String) -> Bool {
        guard let last = text.last else { return false }
        return !last.isWhitespace && !"([{<\"'“‘«¿¡/@#-–—_".contains(last)
    }

    /// The glided word still last before the caret, with its space.
    var activeGlideCommit: GlideCommit? {
        guard let glideCommit, !session.isComposing else { return nil }
        let before: String?
        if let anchor = learningContextProvider?() {
            guard !anchor.hasSelection else { return nil }
            before = anchor.before
        } else {
            before = leftContextProvider?()
        }
        return before?.hasSuffix(glideCommit.inserted) == true ? glideCommit : nil
    }

    /// The glide's other words for the candidate bar; each replaces the word.
    func glideCandidateItems() -> [KeyboardQuickCandidate] {
        guard glideTypingActive, onReplaceText != nil, let commit = activeGlideCommit,
              let anchor = learningContextProvider?() else { return [] }
        return commit.alternatives.map {
            .init(title: $0, action: .replacement(KeyboardTextReplacement(anchor: anchor, markedText: nil,
                committedSuffix: commit.inserted, text: $0 + " ", kind: .word)))
        }
    }

    /// After a candidate replaced the glided word, the replaced word becomes
    /// an alternative, so the choice can be undone from the bar.
    func didReplaceGlideWord(_ replacement: KeyboardTextReplacement) {
        guard let commit = glideCommit, replacement.committedSuffix == commit.inserted else { return }
        let old = String(commit.inserted.dropLast())
        let chosen = String(replacement.text.dropLast())
        glideCommit = GlideCommit(inserted: replacement.text,
            alternatives: [old] + commit.alternatives.filter { $0 != chosen })
    }

    /// Space right after a glide: the word already has its space.
    func consumeSpaceAfterGlide() -> Bool {
        guard activeGlideCommit != nil else { glideCommit = nil; return false }
        glideCommit = nil
        playFeedback()
        refresh()
        return true
    }

    /// Delete right after a glide removes the whole word and its space.
    func deleteGlideWord() -> Bool {
        guard let commit = activeGlideCommit else { glideCommit = nil; return false }
        glideCommit = nil
        session.noteDeletedBackward(count: commit.inserted.count)
        session.invalidateLearningFeedback()
        session.dismissSuggestions()
        apply(Array(repeating: .deleteBackward, count: commit.inserted.count))
        return true
    }

    /// Punctuation typed right after a glide goes before its space: "word, ".
    func glidePunctuationEdits(_ edits: [KeyboardEdit]) -> [KeyboardEdit] {
        guard edits.count == 1, case .insert(let text) = edits[0], text.count == 1,
              ".,!?;:".contains(text), activeGlideCommit != nil else { return edits }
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
        trail.frame = bounds
        trail.color = KeyboardPalette.accent.resolvedColor(with: traitCollection).cgColor
        trail.points = glideTrailPoints.map(\.point)
        trail.widths = glideTrailPoints.map { 6 * max(0, 1 - CGFloat((now - $0.time) / lifetime)) }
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
