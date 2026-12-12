#if os(Android)
import Foundation

/// iOS's letter hit correction and per-key touch calibration
/// (KeyboardTouchSurface.resolvedRegion / correctedKey and
/// KeyboardView+HitCorrection), with the keys' bodies passed in from Kotlin.
extension EngineHost {
    struct PendingTap {
        let letter: Character
        let rawLetter: Character
        let wasReassigned: Bool
        let point: CGPoint
        let body: CGRect
        let bucket: KeyHitCalibration.LayoutBucket
        let prolongedRow: Bool
        let korean: Bool
        let timestamp: TimeInterval
    }

    final class HitTracker {
        var pendingTaps: [PendingTap] = []
        var deletedStack: [(tap: PendingTap, deletedAt: TimeInterval)] = []
        static let neighborFixWindow: TimeInterval = 1.8
        static let maxDeletedStack = 3
    }

    nonisolated(unsafe) static let hitTracker = HitTracker()
    var hitCalibration: KeyHitCalibration { KeyHitCalibration.shared }

    private struct LetterBody { let letter: Character; let body: CGRect }

    /// `{"x","y","touched","iki","prior","landscape","prolonged","keys":[{"l","x","y","w","h"}]}`
    /// → `{"letter","raw","calibrated","corrected","body":[x,y,w,h]}`.
    public func resolveLetterTap(_ json: String) -> String {
        guard let data = json.data(using: .utf8),
              let input = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let touchedText = input["touched"] as? String, let touched = touchedText.first,
              let keyList = input["keys"] as? [[String: Any]] else { return "{}" }
        let point = CGPoint(x: Self.number(input["x"]), y: Self.number(input["y"]))
        let keys: [LetterBody] = keyList.compactMap { item in
            guard let letter = (item["l"] as? String)?.first else { return nil }
            return LetterBody(letter: letter, body: CGRect(x: Self.number(item["x"]), y: Self.number(item["y"]),
                                                           width: Self.number(item["w"]), height: Self.number(item["h"])))
        }
        guard let raw = keys.first(where: { $0.letter == touched }) else { return "{}" }
        let bucket: KeyHitCalibration.LayoutBucket = (input["landscape"] as? Bool) == true ? .landscape : .portrait
        let prolonged = (input["prolonged"] as? Bool) == true
        let korean = session.inputTraits.language == .korean
        let model: (Character) -> KeyHitCalibration.EffectiveModel = { letter in
            self.hitCalibration.effectiveModel(for: letter, in: bucket, prolongedRow: prolonged, korean: korean)
        }

        // resolvedRegion: the calibrated key under the touch.
        var chosen = raw
        var calibrated = false
        if !KeyHitCalibration.isInRawKeyAnchorZone(point: point, body: raw.body) {
            var anyCalibrated = false
            var best = raw
            var bestSpatial = -Double.infinity
            var rawSpatial = -Double.infinity
            for candidate in keys where candidate.body.width > 0 && candidate.body.height > 0
                && abs(point.x - candidate.body.midX) <= candidate.body.width * 1.15
                && abs(point.y - candidate.body.midY) <= candidate.body.height * 1.15 {
                let m = model(candidate.letter)
                if m.weight > 0 { anyCalibrated = true }
                let spatial = KeyHitCalibration.spatialLogLikelihood(point: point, body: candidate.body, model: m)
                if candidate.letter == raw.letter { rawSpatial = spatial }
                if spatial > bestSpatial { bestSpatial = spatial; best = candidate }
            }
            if anyCalibrated, !(best.letter != raw.letter && raw.body.contains(point)
                                 && bestSpatial < rawSpatial + KeyHitCalibration.bodySwitchMargin) {
                chosen = best
                calibrated = best.letter != raw.letter
            }
        }

        // correctedKey: a neighbour that continues the input better.
        var corrected = false
        if (input["prior"] as? Bool) == true, !KeyHitCalibration.isInRawKeyAnchorZone(point: point, body: chosen.body) {
            let iki = Self.number(input["iki"])
            let adjusted: (LetterBody) -> CGRect = { key in
                let m = model(key.letter)
                guard m.weight > 0 else { return key.body }
                return key.body.offsetBy(dx: CGFloat(m.dx) * key.body.width, dy: CGFloat(m.dy) * key.body.height)
            }
            let neighbours = keys.filter { $0.letter != chosen.letter }
            let choice = KeyHitCorrection.replacement(
                at: point,
                touched: .init(letter: chosen.letter, body: adjusted(chosen)),
                neighbours: neighbours.map { .init(letter: $0.letter, body: adjusted($0)) },
                interKeyInterval: iki > 0 ? iki / 1000 : nil
            ) { self.letterPrior(held: input["held"] as? String ?? "") }
            if let choice, let next = neighbours.first(where: { $0.letter == choice }) {
                chosen = next
                corrected = true
            }
        }
        let b = chosen.body
        return Self.json([
            "letter": String(chosen.letter), "raw": String(raw.letter),
            "calibrated": calibrated, "corrected": corrected,
            "body": [Double(b.minX), Double(b.minY), Double(b.width), Double(b.height)],
        ])
    }

    // Sorted once on the dictionary warm-up queue. Prefix tests on the
    // touch path use a binary search, not a scan of 40,000 words.
    nonisolated static let englishKeys: [String] = {
        var words: [String] = []
        for first in 0..<26 {
            for last in 0..<26 {
                words += glideLexicon.words(first: first, last: last).map { $0.text.lowercased() }
            }
        }
        return words.sorted()
    }()

    nonisolated static func beginsEnglishWord(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        if text.count == 1 { return true }
        let target = text.lowercased()
        var low = 0, high = englishKeys.count
        while low < high {
            let middle = (low + high) / 2
            if englishKeys[middle] < target { low = middle + 1 } else { high = middle }
        }
        return low < englishKeys.count && englishKeys[low].hasPrefix(target)
    }

    private func letterPrior(held: String) -> KeyHitCorrection.Prior? {
        guard !privateInput else { return nil }
        switch session.inputTraits.language {
        case .japanese: return KeyHitCorrection.romajiPrior(after: session.raw + held)
        case .chinese:
            let raw = session.raw + held
            guard chineseLayout == .fullPinyin, let pinyin = KeyHitCorrection.pinyinPrior(after: raw) else { return nil }
            if !raw.allSatisfy({ $0.isASCII && $0.isLetter }) { return pinyin }
            return { letter in
                let value = pinyin(letter)
                return value < KeyHitCorrection.implausible && Self.beginsEnglishWord(raw + String(letter)) ? 1 : value
            }
        case .english:
            let word = String(leftContext.reversed().prefix { $0.isLetter || $0 == "'" }.reversed()) + held
            guard word.allSatisfy({ $0.isASCII && $0.isLetter }), Self.beginsEnglishWord(word) else { return nil }
            return { Self.beginsEnglishWord(word + String($0)) ? 1 : 0 }
        case .korean:
            guard let korean = session as? KoreanInputSession else { return nil }
            guard let prior = KoreanKeyPrior.prior(afterJamos: HangulComposer.decomposeToJamo(korean.composition)
                + held.compactMap { KoreanLayout.jamo(forQWERTY: $0, shifted: false) },
                                                   activeState: korean.activeSyllableState) else { return nil }
            // Compose sends QWERTY key identities. The Hangul prior scores jamo.
            // Shifted taps bypass the prior in KeyboardController.resolveLetter.
            return { letter in
                guard let jamo = KoreanLayout.jamo(forQWERTY: letter, shifted: false) else { return 0 }
                return prior(jamo)
            }
        }
    }

    /// recordCalibratedLetterTap: `{"letter","raw","x","y","body":[..],"calibrated","corrected","landscape","prolonged"}`.
    public func letterTapDone(_ json: String) {
        guard let data = json.data(using: .utf8),
              let input = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let letter = (input["letter"] as? String)?.first, let rawLetter = (input["raw"] as? String)?.first,
              let rect = input["body"] as? [Any], rect.count == 4 else { return }
        let body = CGRect(x: Self.number(rect[0]), y: Self.number(rect[1]), width: Self.number(rect[2]), height: Self.number(rect[3]))
        let point = CGPoint(x: Self.number(input["x"]), y: Self.number(input["y"]))
        let calibrated = (input["calibrated"] as? Bool) == true
        let corrected = (input["corrected"] as? Bool) == true
        let bucket: KeyHitCalibration.LayoutBucket = (input["landscape"] as? Bool) == true ? .landscape : .portrait
        let prolonged = (input["prolonged"] as? Bool) == true
        let korean = session.inputTraits.language == .korean
        let now = Date().timeIntervalSince1970
        let tracker = Self.hitTracker

        // A tap that fixes the key just backspaced: a 1–3 key roll-back.
        if let entry = tracker.deletedStack.last,
           now - entry.deletedAt <= HitTracker.neighborFixWindow,
           entry.tap.bucket == bucket, entry.tap.prolongedRow == prolonged, entry.tap.korean == korean,
           entry.tap.letter != letter, body.width > 0, body.height > 0,
           abs(entry.tap.body.midX - body.midX) <= body.width * 1.6,
           abs(entry.tap.body.midY - body.midY) <= body.height * 1.4 {
            hitCalibration.learnNeighborCorrection(
                intendedLetter: letter, mistypedLetter: entry.tap.letter, mistypedPoint: entry.tap.point,
                intendedBody: body, bucket: bucket, prolongedRow: prolonged, korean: korean, timestamp: now)
        }
        tracker.deletedStack.removeAll(keepingCapacity: true)
        hitCalibration.recordTapOutcome(calibrationSwitched: calibrated, languageCorrected: corrected)
        tracker.pendingTaps.append(PendingTap(
            letter: letter, rawLetter: rawLetter, wasReassigned: calibrated || corrected || rawLetter != letter,
            point: point, body: body, bucket: bucket, prolongedRow: prolonged, korean: korean, timestamp: now))
        if tracker.pendingTaps.count > 64 { tracker.pendingTaps.removeFirst(tracker.pendingTaps.count - 64) }
    }

    /// recordCalibrationBackspace.
    public func calibrationBackspace(bulk: Bool) {
        let tracker = Self.hitTracker
        if bulk { tracker.pendingTaps.removeAll(); tracker.deletedStack.removeAll(); return }
        if let popped = tracker.pendingTaps.popLast() {
            tracker.deletedStack.append((popped, Date().timeIntervalSince1970))
            if tracker.deletedStack.count > HitTracker.maxDeletedStack { tracker.deletedStack.removeAll() }
        } else {
            tracker.deletedStack.removeAll()
        }
    }

    /// recordCalibrationEdits: taps of a committed word or phrase teach their keys.
    func recordCalibrationEdits(_ edits: [KeyboardEdit]) {
        let tracker = Self.hitTracker
        guard !tracker.pendingTaps.isEmpty else { return }
        let committed = edits.contains { edit in
            switch edit {
            case .insert(let text):
                if text.count == 1, let ch = text.first, ch.isASCII, ch.isLetter { return false }
                return !text.isEmpty
            case .insertPair: return true
            default: return false
            }
        }
        guard committed else { return }
        let taps = tracker.pendingTaps
        tracker.pendingTaps.removeAll(keepingCapacity: true)
        tracker.deletedStack.removeAll(keepingCapacity: true)
        for tap in taps where !tap.wasReassigned && tap.rawLetter == tap.letter {
            hitCalibration.learnCommittedTap(letter: tap.letter, point: tap.point, body: tap.body, bucket: tap.bucket,
                                             prolongedRow: tap.prolongedRow, korean: tap.korean, timestamp: tap.timestamp)
        }
    }

    /// releaseInactiveResources: the keyboard went away.
    public func flushCalibration() {
        Self.hitTracker.pendingTaps.removeAll()
        Self.hitTracker.deletedStack.removeAll()
        hitCalibration.flushAsync()
    }

    static func number(_ value: Any?) -> CGFloat {
        if let n = value as? NSNumber { return CGFloat(n.doubleValue) }
        if let d = value as? Double { return CGFloat(d) }
        if let i = value as? Int { return CGFloat(i) }
        return 0
    }
}
#endif
