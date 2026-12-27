@testable import VimeCore
import UIKit
import XCTest

/// Initials typed in full pinyin are not rewritten into syllables: a tap that
/// hit correction would move stays on its key when the input, the touch and
/// English together say it was meant.
@MainActor final class PinyinInitialsProtectionTests: XCTestCase {
    private var suites: [String] = [], folders: [URL] = []

    override func tearDown() {
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        suites = []; folders = []
        super.tearDown()
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PinyinInitialsProtectionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        folders.append(url)
        return url
    }

    @MainActor private final class Rig {
        let keyboard: KeyboardView, surface: KeyboardTouchSurface, session: any KeyboardInputSession, suite: String
        private(set) var edits: [KeyboardEdit] = []
        init(_ keyboard: KeyboardView, _ surface: KeyboardTouchSurface, _ session: any KeyboardInputSession, _ suite: String) {
            self.keyboard = keyboard; self.surface = surface; self.session = session; self.suite = suite
            keyboard.onEdit = { [weak self] in self?.edits += $0 }
        }
        func body(_ letter: Character) -> CGRect { surface.regions.first { $0.key.correctionLetter == letter }!.body }
        func tap(_ p: CGPoint) { let id = UUID(); surface.beginPress(id: id, at: p); surface.endPress(id: id, at: p) }
        func type(_ letters: String) { for c in letters { let b = body(c); tap(CGPoint(x: b.midX, y: b.midY)) } }
        /// Inside `letter`'s painted key, by the edge that faces `other`.
        func edge(_ letter: Character, toward other: Character) -> CGPoint {
            let a = body(letter), b = body(other)
            if abs(a.midY - b.midY) < 1 { return CGPoint(x: b.midX < a.midX ? a.minX + 1 : a.maxX - 1, y: a.midY) }
            return CGPoint(x: a.midX + (b.midX < a.midX ? -0.3 : 0.3) * a.width, y: b.midY < a.midY ? a.minY + 4 : a.maxY - 4)
        }
        /// The painted key's corner nearest `other`, where the touch says little.
        func corner(_ letter: Character, toward other: Character) -> CGPoint {
            let a = body(letter), b = body(other)
            return CGPoint(x: min(max(b.midX, a.minX + 2), a.maxX - 2), y: b.midY < a.midY ? a.minY + 1 : a.maxY - 1)
        }
        func press(_ id: String) {
            let k = keyboard.rows.joined().map(\.0).first { $0.accessibilityIdentifier == id }!
            tap(CGPoint(x: k.frame.midX, y: k.frame.midY))
        }
        func delete() { press("vime.key.delete") }
        func settle() {
            let end = Date().addingTimeInterval(5)
            while !session.candidatesAreCurrent, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.003)) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        func clear() { keyboard.resetComposition(); settle() }
    }

    private func rig(_ layout: ChineseKeyboardLayout = .fullPinyin, protected: Bool = true, session given: (any KeyboardInputSession)? = nil) throws -> Rig {
        let suite = "PinyinInitialsProtectionTests." + UUID().uuidString
        suites.append(suite)
        let preferences = KeyboardPreferences(defaults: UserDefaults(suiteName: suite)!)
        preferences.phraseSuggestions = false
        preferences.chineseLanguageModel = false
        preferences.chineseLayout = layout
        let session: any KeyboardInputSession
        if let given { session = given } else {
            session = ChineseInputSession(engine: RimeEngine(data: try XCTUnwrap(RimeEngine.bundledData), userDirectory: try folder()))
        }
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: session, preferences: preferences)
        keyboard.hitCalibration = KeyHitCalibration(directory: nil)
        keyboard.frame.size.height = keyboard.preferredHeight(for: 440)
        keyboard.layoutIfNeeded()
        let surface = try XCTUnwrap(keyboard.subviews.compactMap { $0 as? KeyboardTouchSurface }.first)
        if !protected { surface.keepsTouched = nil }
        return Rig(keyboard, surface, session, suite)
    }

    // MARK: - Typing

    func testInitialsKeepTheirKeys() throws {
        let today = try rig(protected: false), now = try rig()
        var protected = 0, corrected = 0
        for before in ["x", "b", "d", "g", "l", "n", "wmx", "xhx"] {
            for r in [today, now] { r.type(before); r.tap(r.edge("h", toward: "u")); r.settle() }
            XCTAssertTrue([before + "h", before + "u"].contains(now.session.raw), now.session.raw)
            if today.session.raw == before + "u" { corrected += 1; if now.session.raw == before + "h" { protected += 1 } }
            else { XCTAssertEqual(now.session.raw, today.session.raw, "nothing was corrected") }
            today.clear(); now.clear()
        }
        XCTAssertGreaterThan(corrected, 3); XCTAssertGreaterThan(protected, corrected / 2)
        now.type("x"); now.tap(now.edge("h", toward: "u")); now.settle()
        XCTAssertEqual(now.session.raw, "xh")
        today.type("x"); today.tap(today.edge("h", toward: "u")); today.settle()
        XCTAssertEqual(today.session.raw, "xu", "the case this protects against")
    }

    func testAnUnclearTouchFollowsTheOldDecision() throws {
        let today = try rig(protected: false), now = try rig()
        for r in [today, now] { r.type("x"); r.tap(r.corner("h", toward: "u")); r.settle() }
        XCTAssertEqual(today.session.raw, "xu")
        XCTAssertEqual(now.session.raw, "xu")
    }

    func testSlipsInFullPinyinAreStillCorrected() throws {
        let today = try rig(protected: false), now = try rig()
        var corrected = 0
        for (before, hit, meant) in [("womenx", "y", "u"), ("zhongg", "i", "u"), ("nih", "s", "a"), ("womenq", "o", "i")] as [(String, Character, Character)] {
            for r in [today, now] { r.type(before); r.tap(r.edge(hit, toward: meant)); r.settle() }
            XCTAssertEqual(now.session.raw, today.session.raw)
            if today.session.raw == before + String(meant) { corrected += 1 }
            today.clear(); now.clear()
        }
        XCTAssertGreaterThan(corrected, 1, "the rule does act on these")
    }

    func testContinuousInitialsAndMixedInput() throws {
        let r = try rig()
        for _ in 0..<12 {
            r.type("x"); r.tap(r.edge("h", toward: "u")); r.settle()
            XCTAssertEqual(r.session.raw, "xh")
            r.press("vime.key.space"); r.settle()
            r.type("women"); r.settle()
            XCTAssertEqual(r.session.raw, "women")
            r.press("vime.key.space"); r.settle()
        }
        r.type("hello"); r.settle()
        XCTAssertEqual(r.session.raw, "hello", "English in Chinese mode")
    }

    func testDeletingAndTypingAgain() throws {
        let r = try rig()
        // At once: the session has not taken the delete when the next key lands.
        for count in 1...3 {
            let word = String("xhx".prefix(count + 1))
            r.type(word); r.settle()
            for _ in 0..<count { r.delete() }
            r.tap(r.edge("h", toward: "u")); r.settle()
            XCTAssertEqual(r.session.raw, String(word.dropLast(count)) + "h", "\(count) quick deletes")
            r.clear()
        }
        // After it has.
        r.type("xh"); r.settle(); r.delete(); r.settle()
        r.tap(r.edge("h", toward: "u")); r.settle()
        XCTAssertEqual(r.session.raw, "xh")
    }

    /// Between two real touches the main thread takes in the commit, and the
    /// new input is judged alone.
    func testTheNextInputAfterACommit() throws {
        let r = try rig()
        for _ in 0..<6 {
            r.type("women"); r.settle()
            r.press("vime.key.space"); r.type("x")
            let end = Date().addingTimeInterval(2)
            while r.session.raw != "x", Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
            r.tap(r.edge("h", toward: "u")); r.settle()
            XCTAssertEqual(r.session.raw, "xh")
            r.clear()
        }
    }

    /// Keys that land before the commit does: the prior still reads the old
    /// letters, so does the protection, and typing is as it was without it.
    func testKeysAheadOfTheCommitAreNoWorse() throws {
        let today = try rig(protected: false), now = try rig()
        for r in [today, now] {
            r.type("women"); r.settle()
            r.press("vime.key.space"); r.type("x"); r.tap(r.edge("h", toward: "u")); r.settle()
        }
        XCTAssertEqual(today.session.raw, "xu")
        XCTAssertTrue(["xu", "xh"].contains(now.session.raw), now.session.raw)
    }

    func testLettersStillHeldCount() throws {
        let r = try rig(), x = r.body("x"), h = r.edge("h", toward: "u")
        r.surface.beginPress(id: 1, at: CGPoint(x: x.midX, y: x.midY)); r.surface.beginPress(id: 2, at: h)
        r.surface.endPress(id: 1, at: CGPoint(x: x.midX, y: x.midY)); r.surface.endPress(id: 2, at: h)
        r.settle()
        XCTAssertEqual(r.session.raw, "xh")
    }

    /// Without waiting for the session: the protection is asked at most once a
    /// tap, only about a correction, on the letters the prior read, and its
    /// answer is one of the two keys.
    func testAsksOnceOnTheSameInput() throws {
        let r = try rig()
        let prior = try XCTUnwrap(r.surface.letterPrior), keeps = try XCTUnwrap(r.surface.keepsTouched)
        var priorRead: [String] = [], keepsRead: [String] = [], answer: (Character, Character, Bool)?, kept = 0, moved = 0
        r.surface.letterPrior = { priorRead.append(r.session.raw + $0); return prior($0) }
        r.surface.keepsTouched = { a, b, p, held in
            let yes = keeps(a, b, p, held)
            keepsRead.append(r.session.raw + held); answer = (a.letter, b.letter, yes)
            return yes
        }
        r.surface.onLetterTapComplete = { outcome in
            XCTAssertLessThanOrEqual(priorRead.count, 1); XCTAssertLessThanOrEqual(keepsRead.count, 1)
            if let answer {
                XCTAssertEqual(keepsRead, priorRead)
                XCTAssertEqual(outcome.letter, answer.2 ? answer.0 : answer.1)
                XCTAssertEqual(outcome.languageCorrected, !answer.2)
                if answer.2 { kept += 1 } else { moved += 1 }
            } else { XCTAssertFalse(outcome.languageCorrected) }
        }
        var random = Random(state: 9)
        let letters = r.surface.regions.filter { $0.key.correctionLetter != nil }.map(\.body)
        for i in 0..<1500 {
            priorRead = []; keepsRead = []; answer = nil
            switch Int.random(in: 0..<12, using: &random) {
            case 0: r.delete()
            case 1 where i % 5 == 0: r.press("vime.key.space")
            default:
                let b = letters.randomElement(using: &random)!
                r.tap(CGPoint(x: b.midX + b.width * .random(in: -0.55...0.55, using: &random), y: b.midY + b.height * .random(in: -0.55...0.55, using: &random)))
            }
            if r.session.raw.count > 12 { r.clear() }
        }
        XCTAssertGreaterThan(kept, 5); XCTAssertGreaterThan(moved, 5)
    }

    // MARK: - Everywhere else

    func testOtherLayoutsAndLanguagesTypeAsBefore() throws {
        var cases: [(String, () throws -> (Rig, Rig))] = [
            ("japanese", { (try self.rig(protected: false, session: KeyboardSession()), try self.rig(session: KeyboardSession())) }),
            ("korean", { (try self.rig(protected: false, session: KoreanInputSession(learning: KoreanPersonalLearningStore(directory: nil))),
                          try self.rig(session: KoreanInputSession(learning: KoreanPersonalLearningStore(directory: nil)))) }),
        ]
        for layout in [ChineseKeyboardLayout.nineKey, .shuangpin, .jyutping, .wubi, .cangjie, .bopomofo] {
            cases.append(("\(layout)", { (try self.rig(layout, protected: false), try self.rig(layout)) }))
        }
        for (name, make) in cases {
            let (a, b) = try make()
            let u = KeyHitCorrection.Key(letter: "u", body: CGRect(x: 268, y: 0, width: 37, height: 46)), h = KeyHitCorrection.Key(letter: "h", body: CGRect(x: 246, y: 56, width: 37, height: 46))
            XCTAssertFalse(b.keyboard.keepsPinyinKey(h, over: u, at: CGPoint(x: 265, y: 79), held: "x"), name)
            var random = Random(state: 31)
            let bodies = a.surface.regions.filter { $0.key.correctionLetter != nil }.map(\.body)
            guard !bodies.isEmpty else { continue }
            for _ in 0..<40 {
                let body = bodies.randomElement(using: &random)!
                let p = CGPoint(x: body.midX + body.width * .random(in: -0.55...0.55, using: &random), y: body.midY + body.height * .random(in: -0.55...0.55, using: &random))
                a.tap(p); b.tap(p); a.settle(); b.settle()
                XCTAssertEqual(a.session.raw, b.session.raw, name)
                if a.session.raw.count > 8 { a.clear(); b.clear() }
            }
            XCTAssertEqual(a.keyboard.hitCalibration.currentSnapshot().buckets, b.keyboard.hitCalibration.currentSnapshot().buckets, name)
        }
    }

    func testSwitchingLayoutsAndBack() throws {
        let r = try rig()
        for layout in [ChineseKeyboardLayout.nineKey, .shuangpin, .wubi] {
            r.keyboard.preferences.chineseLayout = layout
            r.keyboard.reloadPreferences(); r.keyboard.refresh(); r.keyboard.layoutIfNeeded(); r.settle()
            let h = KeyHitCorrection.Key(letter: "h", body: CGRect(x: 246, y: 56, width: 37, height: 46)), u = KeyHitCorrection.Key(letter: "u", body: CGRect(x: 268, y: 0, width: 37, height: 46))
            XCTAssertFalse(r.keyboard.keepsPinyinKey(h, over: u, at: CGPoint(x: 265, y: 79), held: "x"), "\(layout)")
            r.keyboard.preferences.chineseLayout = .fullPinyin
            r.keyboard.reloadPreferences(); r.keyboard.refresh(); r.keyboard.layoutIfNeeded(); r.settle()
            r.type("x"); r.tap(r.edge("h", toward: "u")); r.settle()
            XCTAssertEqual(r.session.raw, "xh", "back from \(layout)")
            r.clear()
        }
    }

    // MARK: - Learned data

    /// The learning rule is unchanged: a committed tap typed as touched teaches
    /// its key, a corrected one teaches nothing.
    func testAKeptTapLearnsLikeAnyOther() throws {
        let today = try rig(protected: false), now = try rig()
        for r in [today, now] { r.type("x"); r.tap(r.edge("h", toward: "u")); r.settle(); r.press("vime.key.space"); r.settle() }
        func count(_ r: Rig, _ letter: String) -> Int {
            r.keyboard.hitCalibration.currentSnapshot().buckets[r.keyboard.hitCalibrationBucket.storageKey(prolongedRow: false)]?[letter]?.count ?? 0
        }
        XCTAssertEqual([count(today, "x"), count(today, "h"), count(today, "u")], [1, 0, 0])
        XCTAssertEqual([count(now, "x"), count(now, "h"), count(now, "u")], [1, 1, 0])
    }

    func testSavedLearningAndSettingsAreKept() throws {
        let directory = try folder(), old = KeyHitCalibration(directory: directory), b = CGRect(x: 0, y: 0, width: 37, height: 46)
        for letter in "abcxhu" { for _ in 0..<40 { old.learnCommittedTap(letter: letter, point: CGPoint(x: b.midX + 4, y: b.midY + 5), body: b, bucket: .portrait) } }
        old.flushSync()
        let before = old.currentSnapshot(), r = try rig()
        r.keyboard.hitCalibration = KeyHitCalibration(directory: directory)
        XCTAssertEqual(r.keyboard.hitCalibration.currentSnapshot().buckets, before.buckets, "read as saved")
        let settings = UserDefaults.standard.persistentDomain(forName: r.suite).map { Set($0.keys) }
        for _ in 0..<5 { r.type("x"); r.tap(r.edge("h", toward: "u")); r.settle(); r.press("vime.key.space"); r.settle() }
        r.keyboard.hitCalibration.flushSync()
        let after = KeyHitCalibration(directory: directory).currentSnapshot()
        XCTAssertEqual(after.version, before.version)
        for letter in ["a", "b", "c", "u"] { XCTAssertEqual(after.buckets["portrait"]?[letter], before.buckets["portrait"]?[letter], "untyped keys keep their statistics") }
        XCTAssertGreaterThanOrEqual(after.buckets["portrait"]?["h"]?.count ?? 0, 40)
        // The lock beside the file coordinates writers across processes.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { !$0.hasSuffix(".lock") },
                       ["state.json"], "no new file")
        XCTAssertEqual(UserDefaults.standard.persistentDomain(forName: r.suite).map { Set($0.keys) }, settings, "no new setting")
    }
}

private struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
