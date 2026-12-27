import XCTest
import UIKit

/// English glide typing: the classifier ported from FlorisBoard, its word
/// list, and what a glide does on the keyboard.
@MainActor
final class GlideTypingTests: XCTestCase {
    private var suites: [String] = []

    override func tearDown() {
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    // MARK: - Classifier

    /// An iPhone-sized QWERTY: 393 pt wide, rows offset by half a key.
    nonisolated private static let layout: GlideTypingClassifier.Layout = {
        let cell: CGFloat = 39.3, pitch: CGFloat = 54
        var centers: [Character: CGPoint] = [:]
        for (row, (letters, offset)) in [("qwertyuiop", 0.0), ("asdfghjkl", 0.5), ("zxcvbnm", 1.5)].enumerated() {
            for (index, letter) in letters.enumerated() {
                centers[letter] = CGPoint(x: (CGFloat(index) + offset + 0.5) * cell, y: (CGFloat(row) + 0.5) * pitch)
            }
        }
        return .init(centers: centers, keySize: CGSize(width: cell - 6, height: 42))
    }()

    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            var x = state
            x ^= x >> 33; x = x &* 0xff51afd7ed558ccd; x ^= x >> 33
            return x
        }
        mutating func gaussian() -> CGFloat {
            let u = max(1e-9, Double.random(in: 0..<1, using: &self)), v = Double.random(in: 0..<1, using: &self)
            return CGFloat(sqrt(-2 * log(u)) * cos(2 * .pi * v))
        }
    }

    /// A finger's glide over a word: each key aimed at with Gaussian error
    /// (`aim` × key size), corners rounded (Catmull–Rom), jitter, touch
    /// samples about 4 pt apart.
    private static func glide(_ word: String, aim: CGFloat, using generator: inout Generator,
                              layout: GlideTypingClassifier.Layout = layout) -> [CGPoint] {
        let size = layout.keySize
        let targets = GlideLexicon.letters(of: word).map { letter -> CGPoint in
            let center = layout.centers[Int(letter)]!
            return CGPoint(x: center.x + generator.gaussian() * aim * size.width,
                           y: center.y + generator.gaussian() * aim * size.height)
        }
        let padded = [targets[0]] + targets + [targets[targets.count - 1]]
        var points: [CGPoint] = []
        for index in 1..<(padded.count - 2) {
            let (p0, p1, p2, p3) = (padded[index - 1], padded[index], padded[index + 1], padded[index + 2])
            let steps = max(2, Int(hypot(p2.x - p1.x, p2.y - p1.y) / 4))
            for step in 0..<steps {
                let t = CGFloat(step) / CGFloat(steps), t2 = t * t, t3 = t2 * t
                func spline(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (3 * b - a - 3 * c + d) * t3)
                }
                points.append(CGPoint(x: spline(p0.x, p1.x, p2.x, p3.x) + generator.gaussian() * 0.8,
                                      y: spline(p0.y, p1.y, p2.y, p3.y) + generator.gaussian() * 0.8))
            }
        }
        points.append(targets[targets.count - 1])
        return points
    }

    func testBundledWordListHasCommonWordsInTheirSpelling() {
        let lexicon = GlideLexicon.shared
        XCTAssertGreaterThan(lexicon.count, 39_000)
        let index = { (word: String) in GlideLexicon.letters(of: word) }
        for word in ["the", "hello", "don't", "I'm", "Monday", "iPhone", "tomorrow"] {
            let letters = index(word)
            let bucket = lexicon.words(first: Int(letters[0]), last: Int(letters[letters.count - 1]))
            XCTAssertTrue(bucket.contains { $0.text == word }, word)
        }
    }

    func testResampleKeepsEndsAndCount() {
        let path = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 30)]
        let resampled = GlideTypingClassifier.resample(path, count: 200)
        XCTAssertEqual(resampled.count, 200)
        XCTAssertEqual(resampled.first, path.first)
        XCTAssertEqual(resampled.last!.x, 10, accuracy: 0.001)
        XCTAssertEqual(resampled.last!.y, 30, accuracy: 0.001)
        XCTAssertEqual(GlideTypingClassifier.length(resampled), 40, accuracy: 0.1, "The corner is cut by under a sample")
    }

    func testGlideAlternativesUseOneCurrentSnapshotAndRejectChangedSelection() throws {
        let (keyboard, _, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        text.text = "tea "
        text.selectedRange = NSRange(location: 4, length: 0)
        keyboard.glideCommit = GlideCommit(inserted: "tea ", alternatives: ["ten"])
        let context = try XCTUnwrap(keyboard.learningContextProvider)
        var reads = 0
        keyboard.learningContextProvider = { reads += 1; return context() }
        let candidate = try XCTUnwrap(keyboard.glideCandidateItems().first)
        XCTAssertEqual(reads, 1)
        text.selectedRange = NSRange(location: 0, length: 3)
        XCTAssertTrue(keyboard.glideCandidateItems().isEmpty)
        keyboard.selectQuickCandidate(candidate)
        XCTAssertEqual(text.text, "tea ")
    }

    func testShortcutIndexPreservesCaseInsensitiveOrderAndReloads() throws {
        let (keyboard, _, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        keyboard.systemTextReplacements = [("Tea", "teapot"), ("TEA", "teacup"), ("tea", "teapot")]
        text.text = "tea"
        text.selectedRange = NSRange(location: 3, length: 0)
        XCTAssertEqual(keyboard.englishWordItems().prefix(2).map(\.title), ["teapot", "teacup"])
        keyboard.systemTextReplacements = [("tea", "tea time")]
        XCTAssertEqual(keyboard.englishWordItems().first?.title, "tea time")
        keyboard.systemTextReplacements = []
        XCTAssertFalse(keyboard.englishWordItems().contains { $0.title == "tea time" })
    }

    func testIdealGlidesFindTheirWordFirst() {
        let classifier = GlideTypingClassifier(layout: Self.layout)
        var generator = Generator(state: 1)
        for word in ["hello", "world", "the", "thanks", "keyboard", "tomorrow", "people", "don't", "good", "looks",
                     "this", "glide", "typing", "has", "were", "been", "getting"] {
            let candidates = classifier.candidates(for: Self.glide(word, aim: 0, using: &generator)).map(\.text)
            XCTAssertEqual(candidates.first, word, "\(word): \(candidates)")
        }
    }

    /// Two-letter words are short glides between neighbors or across a row;
    /// each, and its neighbor ("is"/"us", "of"/"if", "an"/"am"), comes first.
    func testIdealGlidesOfTwoLetterWordsFindTheirWordFirst() {
        let classifier = GlideTypingClassifier(layout: Self.layout)
        var generator = Generator(state: 1)
        for word in ["is", "in", "it", "on", "at", "to", "of", "an", "as", "us", "if", "am", "be", "we", "my", "up", "or"] {
            let candidates = classifier.candidates(for: Self.glide(word, aim: 0, using: &generator)).map(\.text)
            XCTAssertEqual(candidates.first, word, "\(word): \(candidates)")
        }
    }

    /// A rare capitalized word is no alternative to a common word far ahead
    /// of it, but still the word when it is glided.
    func testAlternativesLeaveOutRareNamesUnlessGlided() {
        let classifier = GlideTypingClassifier(layout: Self.layout)
        var generator = Generator(state: 1)
        let keyboard = classifier.candidates(for: Self.glide("keyboard", aim: 0, using: &generator)).map(\.text)
        XCTAssertEqual(keyboard.first, "keyboard")
        XCTAssertFalse(keyboard.contains("Kierkegaard"), "\(keyboard)")
        let name = classifier.candidates(for: Self.glide("Kierkegaard", aim: 0, using: &generator)).map(\.text)
        XCTAssertEqual(name.first, "Kierkegaard", "\(name)")
        let ranked = [GlideTypingClassifier.Candidate(text: "keyboard", score: -3, logFrequency: -11),
                      .init(text: "Gallo", score: -4, logFrequency: -13),
                      .init(text: "keypad", score: -5, logFrequency: -12.8),
                      .init(text: "Kierkegaard", score: -6, logFrequency: -14.6),
                      .init(text: "Thames", score: -6.5, logFrequency: -11.5),
                      .init(text: "jailed", score: -9.5, logFrequency: -12)]
        XCTAssertEqual(classifier.filteredAlternatives(ranked).map(\.text), ["keyboard", "keypad", "Thames"],
                       "Rare names and words far behind are left out; a common name stays")
        XCTAssertEqual(classifier.filteredAlternatives(Array(ranked.dropFirst())).map(\.text), ["Gallo", "keypad", "Thames", "jailed"],
                       "A rare name scoring best stays first")
    }

    /// Words drawn by frequency from the 5,000 most common, glided with a
    /// quarter-key aiming error: the share with the word first and in the top three.
    func testNoisyGlidesOfCommonWordsRankInTopThree() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "EnglishGlideLexicon", withExtension: "txt"))
        let vocabulary = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").prefix(5000)
            .compactMap { line -> (String, Double)? in
                let parts = line.split(separator: "\t")
                guard parts.count == 2, GlideLexicon.letters(of: parts[0]).count >= 2, let cB = Double(parts[1]) else { return nil }
                return (String(parts[0]), pow(10, -cB / 100))
            }
        let total = vocabulary.reduce(0) { $0 + $1.1 }
        var generator = Generator(state: 42)
        let classifier = GlideTypingClassifier(layout: Self.layout)
        let trials = 400
        var first = 0, topThree = 0, misses: [String] = []
        let started = Date()
        for _ in 0..<trials {
            var pick = Double.random(in: 0..<total, using: &generator)
            let word = vocabulary.first { pick -= $0.1; return pick <= 0 }?.0 ?? vocabulary[0].0
            let candidates = classifier.candidates(for: Self.glide(word, aim: 0.25, using: &generator)).map(\.text)
            if candidates.first == word { first += 1 }
            if candidates.prefix(3).contains(word) { topThree += 1 } else { misses.append("\(word)→\(candidates.prefix(3))") }
        }
        let elapsed = Date().timeIntervalSince(started) / Double(trials) * 1000
        print(String(format: "Glide synthetic: top-1 %.1f%%, top-3 %.1f%% of %d; %.2f ms per glide",
                     Double(first) * 100 / Double(trials), Double(topThree) * 100 / Double(trials), trials, elapsed))
        if !misses.isEmpty { print("Glide misses: \(misses.prefix(10).joined(separator: ", "))") }
        XCTAssertGreaterThanOrEqual(Double(topThree) / Double(trials), 0.95)
        XCTAssertGreaterThanOrEqual(Double(first) / Double(trials), 0.85)
    }

    func testLeadingSpaceFollowsTheTextBefore() {
        XCTAssertFalse(KeyboardView.glideNeedsLeadingSpace(after: ""))
        XCTAssertFalse(KeyboardView.glideNeedsLeadingSpace(after: "Hi "))
        XCTAssertFalse(KeyboardView.glideNeedsLeadingSpace(after: "say \""))
        XCTAssertFalse(KeyboardView.glideNeedsLeadingSpace(after: "line\n"))
        XCTAssertTrue(KeyboardView.glideNeedsLeadingSpace(after: "Hi"))
        XCTAssertTrue(KeyboardView.glideNeedsLeadingSpace(after: "Hi,"))
        XCTAssertTrue(KeyboardView.glideNeedsLeadingSpace(after: "say \"hi\""), "A quote after a word closes it")
        XCTAssertFalse(KeyboardView.glideNeedsLeadingSpace(after: "\""))
        XCTAssertFalse(KeyboardView.glideNeedsLeadingSpace(after: "(\'"))
    }

    // MARK: - Keyboard

    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    private func fixture(glide: Bool = true) throws -> (KeyboardView, KeyboardTouchSurface, UITextView, UIWindow) {
        let suite = "VimeGlideTypingTests." + UUID().uuidString
        suites.append(suite)
        let preferences = KeyboardPreferences(defaults: UserDefaults(suiteName: suite)!)
        preferences.glideTyping = glide
        preferences.autoCapitalize = true
        preferences.phraseSuggestions = false
        let session = KeyboardSession()
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 240, width: 440, height: 350), session: session, preferences: preferences)
        keyboard.hasFullAccess = false
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIViewController()
        let text = UITextView(frame: CGRect(x: 0, y: 0, width: 440, height: 220))
        window.rootViewController?.view.addSubview(text)
        window.rootViewController?.view.addSubview(keyboard)
        window.isHidden = false
        var x: CGFloat?
        let anchor = {
            let value = text.text as NSString, range = text.selectedRange
            return KeyboardUndoAnchor(document: "fixture", before: value.substring(to: range.location),
                after: value.substring(from: NSMaxRange(range)), selection: value.substring(with: range))
        }
        let host = KeyboardHostConnection(setMarkedText: { text.setMarkedText($0, selectedRange: $1) },
            unmarkText: { text.unmarkText() }, insertText: { text.insertText($0) }, deleteBackward: { text.deleteBackward() },
            moveCursor: { KeyboardTextNavigation.move(in: text, horizontal: $0, vertical: $1, preferredX: &x) },
            deleteToLineStart: { KeyboardTextNavigation.deleteLinePrefix(in: text) },
            undoAnchor: anchor)
        keyboard.onEdit = { host.apply($0) }; keyboard.onPreeditChange = { host.updatePreedit($0) }
        keyboard.onReplaceText = { host.replaceText($0) }
        keyboard.deletionAvailabilityProvider = { text.selectedRange.length > 0 || text.selectedRange.location > 0 }
        keyboard.leftContextProvider = { anchor().before }
        keyboard.learningContextProvider = {
            let value = anchor()
            return KeyboardLearningContext(document: value.document, before: value.before, after: value.after,
                hasSelection: !(value.selection?.isEmpty ?? true))
        }
        keyboard.apply(session.activateEnglish())
        keyboard.layoutIfNeeded()
        keyboard.hostContextDidChange()
        XCTAssertTrue(session.inputTraits.isEnglish)
        return (keyboard, try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardTouchSurface }.first), text, window)
    }

    private func center(_ letter: Character, in surface: KeyboardTouchSurface) throws -> CGPoint {
        let region = try XCTUnwrap(surface.regions.first { $0.key.accessibilityIdentifier == "vime.key.\(letter)" }, "\(letter)")
        return CGPoint(x: region.body.midX, y: region.body.midY)
    }

    /// Drags through the word's key centers, a sample every 5 pt.
    private func glide(_ word: String, on surface: KeyboardTouchSurface, id: Int = 1) throws {
        let targets = try word.lowercased().filter(\.isLetter).map { try center($0, in: surface) }
        XCTAssertTrue(surface.beginPress(id: id, at: targets[0]))
        for (a, b) in zip(targets, targets.dropFirst()) {
            let steps = max(1, Int(hypot(b.x - a.x, b.y - a.y) / 5))
            for step in 1...steps {
                let t = CGFloat(step) / CGFloat(steps)
                surface.movePress(id: id, to: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        surface.endPress(id: id, at: targets[targets.count - 1])
    }

    private func press(_ id: String, on surface: KeyboardTouchSurface) throws {
        let region = try XCTUnwrap(surface.regions.first { $0.key.accessibilityIdentifier == id }, id)
        let point = CGPoint(x: region.body.midX, y: region.body.midY)
        let touch = UUID()
        XCTAssertTrue(surface.beginPress(id: touch, at: point))
        surface.endPress(id: touch, at: point)
    }

    func testGlideTypesWordWithSpaceAndSpaceAfterIsAbsorbed() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        try glide("hello", on: surface)
        XCTAssertEqual(text.text, "Hello ", "Sentence start capitalizes; the word gets its space")
        try press("vime.key.space", on: surface)
        XCTAssertEqual(text.text, "Hello ", "Space right after a glide is already there")
        try glide("world", on: surface)
        XCTAssertEqual(text.text, "Hello world ")
    }

    /// The walkthrough's sentence glided key center to key center: every
    /// word first, and no rare name among the alternatives.
    func testGlidedSentenceTypesEachWordFirst() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        let lexicon = GlideLexicon.shared
        for word in ["hello", "world", "this", "is", "glide", "typing", "keyboard", "thanks"] {
            let before = text.text!
            try glide(word, on: surface)
            let typed = String(text.text!.dropFirst(before.count)).trimmingCharacters(in: .whitespaces)
            XCTAssertEqual(typed.lowercased(), word)
            for title in keyboard.quickCandidateItems().map(\.title) where title.first?.isUppercase == true {
                let letters = GlideLexicon.letters(of: title)
                let entry = lexicon.words(first: Int(letters[0]), last: Int(letters[letters.count - 1])).first { $0.text == title }
                XCTAssertGreaterThan(entry?.logFrequency ?? 0, -12.6, "\(word): rare name \(title)")
            }
        }
        XCTAssertEqual(text.text, "Hello world this is glide typing keyboard thanks ")
    }

    func testAGlideBeforeASpaceAddsNoSecondSpace() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        text.text = "Hi there"
        text.selectedRange = NSRange(location: 2, length: 0)
        keyboard.hostContextDidChange()
        try glide("you", on: surface)
        XCTAssertEqual(text.text, "Hi you there", "The space after the caret serves as the word's")
        try press("vime.key.comma", on: surface)
        XCTAssertEqual(text.text, "Hi you. there", "Punctuation follows the word with no space to move")
    }

    func testAnAllCapitalsFieldGlidesUppercase() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        keyboard.autocapitalizationType = .allCharacters
        try glide("team", on: surface)
        XCTAssertEqual(text.text, "TEAM ")
    }

    func testAddressFieldsTypeLettersInsteadOfGliding() throws {
        let (keyboard, _, _, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        for type in [UIKeyboardType.emailAddress, .URL] {
            keyboard.keyboardType = type
            XCTAssertFalse(keyboard.glideTypingActive, "A glided word's spaces would break an address")
        }
        keyboard.keyboardType = .default
        keyboard.textContentType = .username
        XCTAssertFalse(keyboard.glideTypingActive, "A user name takes no spaces either")
        keyboard.textContentType = nil
        XCTAssertTrue(keyboard.glideTypingActive)
    }

    func testPinyinGlidesComposeAndUndoWithoutEnglishSpace() async throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        let input = try XCTUnwrap(ChineseInputSession.bundled())
        keyboard.switchSession(to: input)
        keyboard.layoutIfNeeded()
        XCTAssertTrue(keyboard.glideTypingActive)
        XCTAssertEqual(GlideLexicon.pinyin.count, 60_000)
        try glide("nihao", on: surface)
        for _ in 0..<200 where input.raw.isEmpty || !input.candidatesAreCurrent {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(input.raw, "nihao")
        XCTAssertTrue(input.isComposing)
        XCTAssertFalse(text.text.hasSuffix(" "))
        try glide("xiexie", on: surface)
        for _ in 0..<200 where !input.raw.contains("'") || !input.candidatesAreCurrent {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(input.raw, "nihao'xiexie")
        keyboard.apply(input.backspace())
        XCTAssertEqual(input.raw, "nihao")
        keyboard.apply(input.backspace())
        XCTAssertFalse(input.isComposing)
        XCTAssertEqual(text.text, "")
        for layout in [ChineseKeyboardLayout.nineKey, .shuangpin, .bopomofo, .cangjie, .quick, .wubi, .jyutping] {
            input.setChineseLayout(layout)
            XCTAssertFalse(keyboard.glideTypingActive)
        }
        input.setChineseLayout(.fullPinyin)
        XCTAssertTrue(keyboard.glideTypingActive)
    }

    func testGlideAddsSpaceAfterTypedWord() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        text.text = "say"; keyboard.hostContextDidChange()
        try glide("thanks", on: surface)
        XCTAssertEqual(text.text, "say thanks ")
    }

    func testDeleteAfterGlideRemovesWholeWord() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        text.text = "I said "; keyboard.hostContextDidChange()
        try glide("hello", on: surface)
        XCTAssertEqual(text.text, "I said hello ")
        try press("vime.key.delete", on: surface)
        XCTAssertEqual(text.text, "I said ")
        try press("vime.key.delete", on: surface)
        XCTAssertEqual(text.text, "I said", "A later delete removes one character")
    }

    func testPunctuationAfterGlideGoesBeforeTheSpace() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        text.text = "I said "; keyboard.hostContextDidChange()
        try glide("hello", on: surface)
        try press("vime.key.comma", on: surface)
        XCTAssertEqual(text.text, "I said hello. ")
        text.text = "(I said "; keyboard.hostContextDidChange()
        try glide("hello", on: surface)
        keyboard.insertSymbol(")")
        XCTAssertEqual(text.text, "(I said hello) ", "A closing bracket joins the word too")
    }

    func testAlternativeReplacesGlidedWord() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        text.text = "I said "; keyboard.hostContextDidChange()
        try glide("good", on: surface)
        let typed = text.text!
        let items = keyboard.quickCandidateItems()
        XCTAssertFalse(items.isEmpty, "The glide's other words are offered")
        let other = try XCTUnwrap(items.first)
        keyboard.selectQuickCandidate(other)
        XCTAssertEqual(text.text, "I said \(other.title) ")
        let back = try XCTUnwrap(keyboard.quickCandidateItems().first { "I said \($0.title) " == typed })
        keyboard.selectQuickCandidate(back)
        XCTAssertEqual(text.text, typed, "The replaced word stays offered")
    }

    func testCapsLockGlidesUppercase() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        text.text = "go "; keyboard.hostContextDidChange()
        keyboard.shifted = true; keyboard.capsLocked = true
        try glide("team", on: surface)
        XCTAssertEqual(text.text, "go TEAM ")
    }

    func testGlideReplacesLetterCaretSwipeButNotStraightSwipeUp() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        text.text = "abc"; keyboard.hostContextDidChange()
        // A sideways sweep from Q no longer moves the caret.
        let q = try center("q", in: surface)
        XCTAssertTrue(surface.beginPress(id: 1, at: q))
        for step in 1...20 { surface.movePress(id: 1, to: CGPoint(x: q.x + CGFloat(step) * 5, y: q.y)) }
        XCTAssertTrue(surface.regions.allSatisfy { $0.key.alpha == 1 }, "No caret gesture")
        surface.endPress(id: 1, at: CGPoint(x: q.x + 100, y: q.y))
        XCTAssertEqual(text.selectedRange.location, (text.text as NSString).length)
        // Straight up from S stays its swipe-up symbol, though it reaches the row above.
        let before = text.text!
        let s = try center("s", in: surface)
        XCTAssertTrue(surface.beginPress(id: 2, at: s))
        var up = s
        for _ in 0..<10 { up.y -= 5; surface.movePress(id: 2, to: up) }
        surface.endPress(id: 2, at: up)
        XCTAssertNotEqual(text.text, before)
        XCTAssertFalse(text.text.hasSuffix(" "), "A symbol, not a glided word: \(text.text!)")
    }

    func testCaretSwipeStaysWhenGlideIsOff() throws {
        let (keyboard, surface, text, window) = try fixture(glide: false)
        defer { keyboard.stopInteractions(); window.isHidden = true }
        text.text = "abcdef"; text.selectedRange = NSRange(location: 0, length: 0); keyboard.hostContextDidChange()
        let q = try center("q", in: surface)
        XCTAssertTrue(surface.beginPress(id: 1, at: q))
        surface.movePress(id: 1, to: CGPoint(x: q.x + 80, y: q.y))
        surface.movePress(id: 1, to: CGPoint(x: q.x + 104, y: q.y))
        surface.endPress(id: 1, at: CGPoint(x: q.x + 104, y: q.y))
        XCTAssertGreaterThan(text.selectedRange.location, 0)
        XCTAssertEqual(text.text, "abcdef")
    }

    /// The trail layer covers only its points, and still draws them where
    /// they are in the keyboard's coordinates.
    func testTrailDrawsOnlyAroundItsPoints() throws {
        let points = [CGPoint(x: 100, y: 200), CGPoint(x: 140, y: 210), CGPoint(x: 180, y: 190)]
        let box = GlideTrailLayer.box(around: points)
        XCTAssertEqual(box, CGRect(x: 94, y: 184, width: 92, height: 32))
        XCTAssertEqual(GlideTrailLayer.box(around: []), .zero)

        let host = CALayer()
        host.frame = CGRect(x: 0, y: 0, width: 300, height: 300)
        let trail = GlideTrailLayer()
        trail.frame = box
        trail.bounds = box
        trail.points = points
        trail.widths = [6, 6, 6]
        trail.color = UIColor.black.cgColor
        host.addSublayer(trail)
        trail.setNeedsDisplay()
        trail.displayIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: host.bounds.size, format: format).image { host.render(in: $0.cgContext) }
        let data = try XCTUnwrap(image.cgImage?.dataProvider?.data as Data?)
        let width = try XCTUnwrap(image.cgImage).bytesPerRow / 4
        func alpha(_ x: Int, _ y: Int) -> UInt8 { data[(y * width + x) * 4 + 3] }
        XCTAssertGreaterThan(alpha(140, 210), 0, "The line passes through its middle point")
        XCTAssertGreaterThan(alpha(180, 190), 0, "The head is drawn")
        XCTAssertEqual(alpha(140, 240), 0, "Nothing is drawn away from the line")
    }
}

extension GlideTypingTests {
    func testHostResetInvalidatesWholeWordDeletionEvenWithTheSameSuffix() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        try glide("hello", on: surface)
        XCTAssertNotNil(keyboard.activeGlideCommit)
        keyboard.resetComposition()
        XCTAssertNil(keyboard.activeGlideCommit)
        XCTAssertFalse(keyboard.deleteGlideWord())
        XCTAssertEqual(text.text, "Hello ")
    }
}

extension GlideTypingTests {
    func testPendingGlideKeepsBulkDeletesInsideComposition() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        let input = try XCTUnwrap(ChineseInputSession.bundled())
        keyboard.switchSession(to: input)
        keyboard.layoutIfNeeded()
        text.text = "tea"
        text.selectedRange = NSRange(location: 3, length: 0)
        for action in [ { surface.onDeleteLine?(); return () }, { keyboard.deleteWordBackward() }, {
            surface.onGestureChange?(.deleteSteps)
            surface.onDeleteStep?(-3)
            surface.onGestureChange?(nil)
        } ] {
            try glide("nihao", on: surface)
            XCTAssertTrue(input.hasPendingGlide)
            action()
            XCTAssertFalse(input.hasPendingGlide)
            XCTAssertEqual(text.text, "tea")
        }
    }

    func testWordDeleteRespectsSelectionAndMissingGlideAnchor() throws {
        let (keyboard, _, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        text.text = "breakfast tea"
        text.selectedRange = NSRange(location: 10, length: 3)
        keyboard.deleteWordBackward()
        XCTAssertEqual(text.text, "breakfast ")
        keyboard.glideCommit = GlideCommit(inserted: "breakfast ", alternatives: [])
        keyboard.learningContextProvider = { nil }
        XCTAssertFalse(keyboard.deleteGlideWord())
        XCTAssertEqual(text.text, "breakfast ")
    }

    func testSwipeDeletesAndRestoresOnePinyinGlide() async throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        let input = try XCTUnwrap(ChineseInputSession.bundled())
        keyboard.switchSession(to: input)
        keyboard.layoutIfNeeded()
        text.text = "tea"
        text.selectedRange = NSRange(location: 3, length: 0)
        try glide("nihao", on: surface)
        for _ in 0..<200 where input.raw.isEmpty || !input.candidatesAreCurrent {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(input.raw, "nihao")
        surface.onGestureChange?(.deleteSteps)
        surface.onDeleteStep?(-4)
        XCTAssertEqual(text.text, "tea")
        XCTAssertEqual(keyboard.deleteStepsTaken, [.keys("nihao")])
        surface.onDeleteStep?(1)
        XCTAssertEqual(input.raw, "nihao")
        surface.onGestureChange?(nil)
    }
}
