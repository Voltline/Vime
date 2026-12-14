#if canImport(VimeNative)
import Foundation
import XCTest
@testable import VimeCore

/// Types the same keys into the old engines and the native one and reports
/// every step where what the user would see differs: the text written, the
/// marked text, and the first candidates.
///
/// Needs VIME_TEST_PACK (the native dictionary) and VIME_RIME_DATA (the
/// client's RimeData.bundle). Set VIME_PARITY_STRICT=1 to fail on a difference.
@MainActor
final class NativeParityTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("native-parity-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    /// One step: a token of the script and what each engine shows after it.
    /// Equal when the text written, the marked text and the first candidate
    /// agree; the rest of the list is shown for context only.
    struct Seen: Equatable, CustomStringConvertible {
        var written: String
        var marked: String
        var candidates: [String]
        var description: String { "wrote «\(written)» marked «\(marked)» \(candidates)" }
        static func == (a: Seen, b: Seen) -> Bool {
            a.written == b.written && a.marked == b.marked && a.candidates.first == b.candidates.first
        }
    }

    /// Keys: letters type one by one; ␣ space, ⏎ return, ⌫ delete, ✓ confirm,
    /// #n choose the n-th candidate, ⇧ toggle English, | separates nothing.
    /// With a model, each key waits this long for a late reorder.
    nonisolated(unsafe) static var settle: TimeInterval = 0.01

    static func run(_ script: String, on session: any KeyboardInputSession) -> [(String, Seen)] {
        var steps: [(String, Seen)] = []
        var tokens: [String] = []
        var index = script.startIndex
        while index < script.endIndex {
            let c = script[index]
            if c == "#" {
                let digits = script[script.index(after: index)...].prefix { $0.isNumber }
                tokens.append("#" + digits)
                index = script.index(index, offsetBy: 1 + digits.count)
                continue
            }
            if c != " " { tokens.append(String(c)) }
            index = script.index(after: index)
        }
        var delivered: [KeyboardEdit] = []
        session.onCommittedEdits = { delivered += $0.edits }
        for token in tokens {
            var edits: [KeyboardEdit]
            switch token {
            case "␣": edits = session.space()
            case "⏎": edits = session.enter()
            case "⌫": edits = session.backspace()
            case "✓": edits = session.confirm()
            case "⇧": edits = session.toggleEnglish()
            default:
                if token.hasPrefix("#"), let n = Int(token.dropFirst()) {
                    let list = session.stripPresentations
                    edits = n < list.count ? list[n].selectionToken.map(session.chooseCandidate) ?? [] : []
                } else if token.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) || $0 == "'" || $0 == "-" })
                            || session.acceptsCompositionSymbol(token) {
                    edits = session.type(token)
                } else {
                    // Punctuation and digits the composition does not take,
                    // as KeyboardView.insertSymbol sends them.
                    edits = session.insertLiteral(token)
                }
            }
            session.didApplyEdits(edits)
            // The old Chinese engine publishes its candidates a moment later.
            let deadline = Date().addingTimeInterval(3)
            while !session.candidatesAreCurrent, Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
            RunLoop.main.run(until: Date().addingTimeInterval(settle))
            edits += delivered
            delivered = []
            var written = ""
            for edit in edits {
                switch edit {
                case .insert(let text): written += text
                case .deleteBackward: written += "⌫"
                case .returnKey: written += "⏎"
                default: written += "·"
                }
            }
            let marked = (session.markedText?.text ?? "").replacingOccurrences(of: "\u{2006}", with: " ")
            steps.append((token, Seen(written: written, marked: marked,
                                      candidates: Array(session.stripPresentations.prefix(5).map(\.text)))))
        }
        return steps
    }

    private func compare(_ name: String, _ scripts: [String], old: () -> any KeyboardInputSession,
                         new: () -> any KeyboardInputSession) {
        var differences = 0
        var report = ""
        for script in scripts {
            let before = Self.run(script, on: old())
            let after = Self.run(script, on: new())
            var differs = false
            for (step, (a, b)) in zip(before, after).enumerated() where a.1 != b.1 {
                differs = true
                report += "\n[\(name)] \(script) step \(step + 1) «\(a.0)»\n    old: \(a.1)\n    new: \(b.1)"
            }
            let wroteOld = before.map(\.1.written).joined(), wroteNew = after.map(\.1.written).joined()
            if wroteOld != wroteNew { report += "\n[\(name)] \(script) WROTE old «\(wroteOld)» new «\(wroteNew)»" }
            if differs { differences += 1 }
        }
        let text = "PARITY \(name): \(differences) of \(scripts.count) scripts differ" + report + "\n"
        // Other libraries log to stdout too; a file keeps the report whole.
        if let path = ProcessInfo.processInfo.environment["VIME_PARITY_REPORT"] {
            try? text.write(toFile: path + "." + name + ".txt", atomically: true, encoding: .utf8)
        } else {
            print(text)
        }
        if ProcessInfo.processInfo.environment["VIME_PARITY_STRICT"] == "1" { XCTAssertEqual(differences, 0, report) }
    }

    private func native(_ language: KeyboardInputLanguage) throws -> () -> any KeyboardInputSession {
        guard let path = ProcessInfo.processInfo.environment["VIME_TEST_PACK"] else {
            throw XCTSkip("Set VIME_TEST_PACK to a compiled all-language dictionary")
        }
        let engine = try NativeEngine(dictionary: URL(fileURLWithPath: path), privateCache: folder, eventIDs: { 1 })
        return {
            let session = NativeInputSession(language: language, engine: engine)
            session.reset(preservingContext: false)
            session.updateIntelligence(ranking: .engine, suggestionsEnabled: true)
            return session
        }
    }

    /// The same scripts with smart ranking on both sides. Needs
    /// VIME_MODEL_BUNDLE: a built VimeKeyboard.appex with the models.
    func testChineseWithModel() throws {
        guard let bundle = ProcessInfo.processInfo.environment["VIME_MODEL_BUNDLE"].flatMap(Bundle.init(path:)) else {
            throw XCTSkip("Set VIME_MODEL_BUNDLE to a built VimeKeyboard.appex")
        }
        JapaneseCandidateWorker.LanguageModelStorage.testBundle = bundle
        JapaneseCandidateWorker.modelQueue.sync { _ = JapaneseCandidateWorker.LanguageModelStorage.shared.chineseModel }
        Self.settle = 0.4
        defer { Self.settle = 0.01 }
        try chinese(name: "zh-model", model: true)
    }

    func testChineseFullPinyin() throws { try chinese(name: "zh", model: false) }

    private func chinese(name: String, model: Bool) throws {
        guard let data = ProcessInfo.processInfo.environment["VIME_RIME_DATA"] else {
            throw XCTSkip("Set VIME_RIME_DATA to the client's RimeData.bundle")
        }
        let newSession = try native(.chinese)
        let new = { () -> any KeyboardInputSession in
            let session = newSession()
            session.setChineseLanguageModel(model)
            return session
        }
        let users = folder!
        compare(name, [
            "nihao #0", "shi #0", "shi #3", "nihaoshijie ␣", "zhongguo ⏎", "zhongguo ✓", "woaini ⌫ ⌫ #0",
            "xian #0", "xi'an #0", "nh #0", "zhangsan #0", "jintiantianqibucuo ␣", "beijing #1",
            "a #0", "o ␣", "ni #0 hao #0", "lv #0", "nv'er #0", "zhuangtai ⌫ #0", "ceshi ␣ ceshi ␣",
        ], old: {
            let session = ChineseInputSession(engine: RimeEngine(
                data: URL(fileURLWithPath: data), userDirectory: users.appendingPathComponent(UUID().uuidString)))
            session.updateIntelligence(ranking: .engine, suggestionsEnabled: true)
            session.setChineseLanguageModel(model)
            return session
        }, new: new)
    }

    func testJapaneseRomaji() throws {
        let new = try native(.japanese)
        let users = folder!
        compare("ja", [
            "kana ⏎", "kyou ⏎", "kyou ␣ ⏎", "kyou ␣ ␣ ⏎", "ka ⌫", "sya ⌫", "nihongo ␣ ⏎", "toukyou #0",
            "konnnichiha ⏎", "kanji ✓", "a ⌫", "watashi ␣ ✓", "arigatou #0", "n ⏎", "kann ␣ ⏎",
            "sakura #1", "tte ⏎", "kyouhaiitenkidesu ␣ ⏎", "ko-hi- ⏎", "12 ⏎",
        ], old: {
            let session = KeyboardSession(asynchronousCandidates: false,
                                          memoryDirectoryURL: users.appendingPathComponent(UUID().uuidString),
                                          permitsLearning: false)
            session.updateIntelligence(ranking: .engine, suggestionsEnabled: true)
            return session
        }, new: new)
    }
}
#endif
