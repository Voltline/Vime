import VimeCore
import UIKit

// Hit correction: which letters can continue the input, per language.
extension KeyboardView {
    func hitCorrectionPrior(held: String) -> KeyHitCorrection.Prior? {
        guard panel == .keyboard, page == .letters, !flickGridActive, !chineseNineKeyActive, !capsLocked,
              !(shifted && shiftTypesCapitals) else { return nil }
        switch session.inputTraits.language {
        case .japanese: return KeyHitCorrection.romajiPrior(after: session.raw + held)
        case .chinese: return chinesePrior(after: session.raw + held)
        case .korean:
            guard let koreanSession = session as? KoreanInputSession else { return nil }
            let jamos = HangulComposer.decomposeToJamo(koreanSession.composition) + Array(held)
            return KoreanKeyPrior.prior(afterJamos: jamos, activeState: koreanSession.activeSyllableState)
        case .english:
            // An address, a user name or a field with autocorrection off
            // takes letters as tapped, not nudged toward English words.
            guard latinField == nil, autocorrectionType != .no else { return nil }
            let word = Self.trailingWord(in: session.leftContextProvider?() ?? "") + held
            return englishPrior(after: word)
        }
    }

    /// Pinyin continuations, plus any letter that keeps an English word going:
    /// English is typed in Chinese mode too ("hi", "ok"), so such a letter is
    /// never treated as a slip. Only full pinyin spells pinyin syllables:
    /// 双拼, 粤拼 and shape codes type other letter sequences, which the
    /// pinyin prior would call slips and move to a neighbouring key.
    func chinesePrior(after raw: String) -> KeyHitCorrection.Prior? {
        guard typesFullPinyin else { return nil }
        guard let pinyin = KeyHitCorrection.pinyinPrior(after: raw) else { return nil }
        guard raw.allSatisfy({ $0.isASCII && $0.isLetter }) else { return pinyin }
        return { [weak self] letter in
            let value = pinyin(letter)
            guard value < KeyHitCorrection.implausible, let self else { return value }
            return self.beginsEnglishWord(raw + String(letter)) ? 1 : value
        }
    }

    private var typesFullPinyin: Bool {
        preferences.chineseLayout == .fullPinyin && !cangjieActive && shuangpinActive == nil
    }

    /// Fixed weights: it learns nothing from what is typed.
    private static let pinyinIntent = PinyinTypingIntent()

    /// Whether a tap the pinyin prior has moved to `neighbour` was meant for
    /// the touched key: initials (xh for 学会) never continue full pinyin, so
    /// the prior alone reads them as slips. The input is the one the prior
    /// just read, in the same call. A Chinese delete or commit reaches it a
    /// moment later, and then both judge the same earlier letters.
    func keepsPinyinKey(_ touched: KeyHitCorrection.Key, over neighbour: KeyHitCorrection.Key, at point: CGPoint, held: String) -> Bool {
        guard session.inputTraits.language == .chinese, typesFullPinyin else { return false }
        return Self.pinyinIntent.keeps(touched, over: neighbour, at: point, after: session.raw + held) { self.beginsEnglishWord($0) }
    }

    /// Trial: the touch of a full-pinyin letter, for spelling correction.
    /// For every letter key, how much likelier the touch was meant for it
    /// than for the letter typed, by the same per-letter touch models hit
    /// correction uses. The Chinese session takes it with the next letter.
    func notePinyinTouch(_ outcome: KeyboardTouchSurface.LetterTapOutcome) {
        guard session.inputTraits.language == .chinese, typesFullPinyin,
              let chinese = session as? ChineseInputSession else { return }
        let typed = outcome.letter
        let own = KeyHitCalibration.spatialLogLikelihood(point: outcome.point, body: outcome.body,
                                                          model: hitCalibrationModel(for: typed))
        var odds: [Character: Double] = [:]
        for region in keysContainer.regions {
            guard let letter = region.key.correctionLetter, letter != typed, region.body.width > 0,
                  abs(region.body.midX - outcome.body.midX) <= region.body.width * 1.6,
                  abs(region.body.midY - outcome.body.midY) <= region.body.height * 1.6 else { continue }
            odds[letter] = KeyHitCalibration.spatialLogLikelihood(point: outcome.point, body: region.body,
                                                                   model: hitCalibrationModel(for: letter)) - own
        }
        chinese.pendingTouch = (typed, odds)
    }

    /// Letters that keep the word a prefix of some English word. Only when the
    /// word so far is one, so names and slang are left alone.
    func englishPrior(after word: String) -> KeyHitCorrection.Prior? {
        guard !word.isEmpty, word.allSatisfy({ $0.isASCII && $0.isLetter }), beginsEnglishWord(word) else { return nil }
        return { [weak self] letter in
            guard let self else { return 1 }
            return self.beginsEnglishWord(word + String(letter)) ? 1 : 0
        }
    }

    /// False while UITextChecker's English data is unavailable: it then flags
    /// nothing as misspelled, so every letter string would pass as a word.
    var englishCheckerWorks: Bool {
        if englishCheckerReady { return true }
        let probe = "qzxvj"
        englishCheckerReady = sharedTextChecker().rangeOfMisspelledWord(in: probe, range: NSRange(location: 0, length: probe.utf16.count),
                                                                        startingAt: 0, wrap: false, language: "en_US").location != NSNotFound
        return englishCheckerReady
    }

    private func beginsEnglishWord(_ text: String) -> Bool {
        if let cached = englishPrefixCache[text] { return cached }
        // Without English data nothing is known to be a word; nothing is cached
        // either, so the answers are right once the data loads.
        guard englishCheckerWorks else { return false }
        let checker = sharedTextChecker()
        let range = NSRange(location: 0, length: text.utf16.count)
        let result = text.count < 2
            || checker.rangeOfMisspelledWord(in: text, range: range, startingAt: 0, wrap: false, language: "en_US").location == NSNotFound
            || !(checker.completions(forPartialWordRange: range, in: text, language: "en_US") ?? []).isEmpty
        if englishPrefixCache.count > 512 { englishPrefixCache.removeAll() }
        englishPrefixCache[text] = result
        return result
    }

    // MARK: - Per-Key Independent Anisotropic 2D Gaussian Hit Calibration

    struct HitCalibrationTracker {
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
        var pendingTaps: [PendingTap] = []
        /// Up to 3 recently backspaced taps (newest last), allowing capture of 1–2 key roll-back fixes.
        var deletedStack: [(tap: PendingTap, deletedAt: TimeInterval)] = []
        static let neighborFixWindow: TimeInterval = 1.8
        static let maxDeletedStack = 3
    }

    var hitCalibrationBucket: KeyHitCalibration.LayoutBucket {
        // A floating iPad keyboard has the phone's keys, and learns as one.
        switch padPlan?.style {
        case .standard: return .pad
        case .full: return .padLarge
        case nil: break
        }
        switch activeOneHandedSide {
        case .left: return .oneHandedLeft
        case .right: return .oneHandedRight
        case .off: return compact ? .landscape : .portrait
        }
    }

    /// The pads (Chinese nine-key, kana, 천지인) learn in the same buckets as
    /// the letter rows: their keys are named by digits, kana and Korean
    /// strokes, which no letter key uses. 천지인 stays out of the 2-beolsik
    /// bucket, whose jamo keys share some of its characters.
    private var hitCalibrationPad: Bool { flickGridActive || chineseNineKeyActive }
    private var hitCalibrationProlongedRow: Bool { !hitCalibrationPad && lettersRowHasProlongedKey }
    private var hitCalibrationKorean: Bool { !hitCalibrationPad && koreanLayoutActive }

    func hitCalibrationModel(for letter: Character) -> KeyHitCalibration.EffectiveModel {
        guard panel == .keyboard, page == .letters, !bopomofoActive else {
            return .init(dx: 0, dy: 0, varX: KeyHitCalibration.defaultVarX, varY: KeyHitCalibration.defaultVarY, weight: 0, count: 0)
        }
        return hitCalibration.effectiveModel(for: letter, in: hitCalibrationBucket,
                                             prolongedRow: hitCalibrationProlongedRow,
                                             korean: hitCalibrationKorean,
                                             pad: hitCalibrationPad)
    }

    func recordCalibratedLetterTap(_ outcome: KeyboardTouchSurface.LetterTapOutcome) {
        guard panel == .keyboard, page == .letters, !bopomofoActive else { return }
        let now = Date().timeIntervalSince1970
        let bucket = hitCalibrationBucket
        let prolongedRow = hitCalibrationProlongedRow
        let korean = hitCalibrationKorean

        // Check if this tap corrects the earliest backspaced key in a 1–3 key rollback.
        if let entry = hitCalibrationTracker.deletedStack.last,
           now - entry.deletedAt <= HitCalibrationTracker.neighborFixWindow,
           entry.tap.bucket == bucket,
           entry.tap.prolongedRow == prolongedRow,
           entry.tap.korean == korean,
           entry.tap.letter != outcome.letter,
           outcome.body.width > 0, outcome.body.height > 0,
           abs(entry.tap.body.midX - outcome.body.midX) <= outcome.body.width * 1.6,
           abs(entry.tap.body.midY - outcome.body.midY) <= outcome.body.height * 1.4 {
            hitCalibration.learnNeighborCorrection(
                intendedLetter: outcome.letter,
                mistypedLetter: entry.tap.letter,
                mistypedPoint: entry.tap.point,
                intendedBody: outcome.body,
                bucket: bucket,
                prolongedRow: prolongedRow,
                korean: korean,
                timestamp: now
            )
        }
        hitCalibrationTracker.deletedStack.removeAll(keepingCapacity: true)

        hitCalibration.recordTapOutcome(calibrationSwitched: outcome.calibrationSwitched,
                                        languageCorrected: outcome.languageCorrected)

        let reassigned = outcome.calibrationSwitched || outcome.languageCorrected || outcome.rawLetter != outcome.letter
        hitCalibrationTracker.pendingTaps.append(.init(
            letter: outcome.letter,
            rawLetter: outcome.rawLetter,
            wasReassigned: reassigned,
            point: outcome.point,
            body: outcome.body,
            bucket: bucket,
            prolongedRow: prolongedRow,
            korean: korean,
            timestamp: now
        ))
        if hitCalibrationTracker.pendingTaps.count > 64 {
            hitCalibrationTracker.pendingTaps.removeFirst(hitCalibrationTracker.pendingTaps.count - 64)
        }
    }

    func recordCalibrationBackspace(bulk: Bool = false) {
        if bulk {
            hitCalibrationTracker.pendingTaps.removeAll()
            hitCalibrationTracker.deletedStack.removeAll()
            return
        }
        if let popped = hitCalibrationTracker.pendingTaps.popLast() {
            let now = Date().timeIntervalSince1970
            hitCalibrationTracker.deletedStack.append((popped, now))
            if hitCalibrationTracker.deletedStack.count > HitCalibrationTracker.maxDeletedStack {
                hitCalibrationTracker.deletedStack.removeAll()
            }
        } else {
            hitCalibrationTracker.deletedStack.removeAll()
        }
    }

    func recordCalibrationEdits(_ edits: [KeyboardEdit]) {
        guard !hitCalibrationTracker.pendingTaps.isEmpty else { return }
        let committedWordOrPhrase = edits.contains { edit in
            switch edit {
            case .insert(let text):
                // Single ASCII letters in English mode stay pending until space/punctuation/commit.
                if text.count == 1, let ch = text.first, ch.isASCII, ch.isLetter { return false }
                return !text.isEmpty
            case .insertPair:
                return true
            default:
                return false
            }
        }
        guard committedWordOrPhrase else { return }
        let taps = hitCalibrationTracker.pendingTaps
        hitCalibrationTracker.pendingTaps.removeAll(keepingCapacity: true)
        hitCalibrationTracker.deletedStack.removeAll(keepingCapacity: true)
        for tap in taps where !tap.wasReassigned && tap.rawLetter == tap.letter {
            hitCalibration.learnCommittedTap(
                letter: tap.letter,
                point: tap.point,
                body: tap.body,
                bucket: tap.bucket,
                prolongedRow: tap.prolongedRow,
                korean: tap.korean,
                timestamp: tap.timestamp
            )
        }
    }
}
