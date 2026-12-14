import XCTest
@testable import Vime

/// The old sessions' behaviour as a table the native engine is measured
/// against. Each scenario in Tests/UIKit/Resources/NativeParity/*.parity is
/// transcribed from an old session test and runs on both engines: the old
/// one must pass (else the transcription is wrong), and the native one's
/// result is reported, not asserted. Runs when named, or with --full.
///
/// Set TEST_RUNNER_VIME_PARITY_OUT to a file path for a Markdown table of
/// the results; TEST_RUNNER_VIME_PARITY_ONLY to a scenario id prefix to run
/// a subset.
///
/// Scenario syntax, one item per line (# starts a comment):
///
///     == id  title | old test it comes from
///     lang zh|ja|ko|en            layout <ChineseKeyboardLayout>[:<shuangpin>]
///     set <option>                options listed in apply(setting:)
///     skip old|native <why>       a side that cannot run this scenario
///     type <keys>                 one key per character
///     paste <text>                one type() call with the whole text
///     space | space2 | enter | confirm | confirmAll | variant | english
///     bs [n]                      backspace, n times
///     pick <text>                 choose the candidate shown with this text
///     pickat <n>                  choose the n-th candidate (0-based)
///     literal <text> | range <delta> | syllable <pinyin>
///     reconvertsel <text>         reconvert <text> as the host's selection
///     hostinsert <text>           the host's text changes behind the session
///     reconvert | dismiss         ↩ on the last conversion; close the suggestion row
///     waitsuggest                 up to 5 s for suggestions to show
///     waittop|waitprefix <text>   up to 5 s for the first candidate to be (start with) it
///     waitcorrection [text]       up to 5 s for a correction to show
///     wait [ms]                   let timers run (default 300 ms)
///     =wrote <text>               the document so far (marked text excluded)
///     =wroteSuffix <text>         the document ends with it
///     =wrotematch <regex>         the document matches
///     =hasmatch <regex> [n]       a candidate among the first n matches
///     pickmatch <regex> [n]       choose the first such candidate
///     =marked <text>              the marked text, syllable gaps as spaces
///     =raw <keys>                 the raw input (separators included)
///     =rawletters <keys>          the raw input without separators
///     =rail <syllable>            the 九宫格 syllable rail offers it (=norail: not)
///     =composing yes|no
///     =top <text>                 the first candidate
///     =first <a,b,…>              the first candidates, in order
///     =has <text> [n]             among the first n candidates (default 60)
///     =lacks <text> [n]
///     =annotated <text> <note>    the candidate's annotation contains note
///     =corrected <text>           shown as a typo correction (=notcorrected)
///     =empty                      no candidates shown
///     =at <text> <lo>-<hi>        its index among the candidates
///     =count <text> <n>           shown n times
///     =nocorrection               no typo correction shown
///     =composition <kana>         the editable reading under the preedit
///     =reconvertible <text>       what ↩ offers to take back (reconvert step does it)
///     =current <syllable>         the highlighted syllable; =railstart a b c: the rail starts so
///     =lang zh|en|ja|ko           the keys' language; =comma <mark>
///
/// Text may be quoted ("가 ") and use \u{…} escapes.
@MainActor
final class NativeParityScenarioTests: XCTestCase {
    struct Scenario {
        var id = "", title = "", source = "", file = ""
        var language = "zh", layout = "fullPinyin"
        var settings: [String] = []
        var skips: [String: String] = [:]
        var lines: [(line: Int, text: String)] = []
    }

    struct Outcome {
        var passed = true
        var skipped: String?
        var failures: [String] = []
    }

    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let environment = ProcessInfo.processInfo.environment
        if environment["VIME_PARITY_ONLY"] == nil { try skipSlowTestUnlessFullRun() }
        try XCTSkipIf(NativeEngine.bundledDictionary == nil, "No native dictionary (Scripts/build_native_dictionary.sh)")
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("parity-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        super.tearDown()
    }

    func testScenariosOnBothEngines() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/NativeParity")
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "parity" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let only = ProcessInfo.processInfo.environment["VIME_PARITY_ONLY"]
        var scenarios: [Scenario] = []
        for file in files { scenarios += try Self.parse(file) }
        if let only, !only.isEmpty, only != "*" {
            let prefixes = only.split(separator: ",").map(String.init)
            scenarios = scenarios.filter { scenario in prefixes.contains { scenario.id.hasPrefix($0) } }
        }
        XCTAssertFalse(scenarios.isEmpty)

        var rows: [(Scenario, Outcome, Outcome)] = []
        for scenario in scenarios {
            let old = run(scenario, native: false)
            let native = run(scenario, native: true)
            if !old.passed {
                XCTFail("[\(scenario.id)] old engine fails its own scenario: \(old.failures.joined(separator: "; "))")
            }
            rows.append((scenario, old, native))
            print("PARITY\t\(scenario.id)\t\(Self.mark(old))\t\(Self.mark(native))\t\(native.failures.first ?? "")")
        }
        let report = Self.report(rows)
        print(report)
        if let path = ProcessInfo.processInfo.environment["VIME_PARITY_OUT"], !path.isEmpty {
            try report.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    // MARK: Running

    private final class Document {
        var text = ""
        func apply(_ edits: [KeyboardEdit]) {
            for edit in edits {
                switch edit {
                case .insert(let s): text += s
                case .insertPair(let opening, let closing): text += opening + closing
                case .deleteBackward: if !text.isEmpty { text.removeLast() }
                case .returnKey: text += "\n"
                case .deleteToLineStart:
                    if let newline = text.lastIndex(of: "\n") { text = String(text[...newline]) } else { text = "" }
                case .moveCursor, .undoLineDeletion: break
                }
            }
        }
    }

    private func makeSession(_ scenario: Scenario, native: Bool) throws -> any KeyboardInputSession {
        let language: KeyboardInputLanguage = switch scenario.language {
        case "ja": .japanese
        case "ko": .korean
        case "en": .english
        default: .chinese
        }
        let user = folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
        if native {
            let engine = try NativeEngine(dictionary: XCTUnwrap(NativeEngine.bundledDictionary), privateCache: user)
            return NativeInputSession(language: language == .english ? .japanese : language, engine: engine)
        }
        switch language {
        case .chinese:
            let data = try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled")
            return ChineseInputSession(engine: RimeEngine(data: data, userDirectory: user))
        case .korean:
            return KoreanInputSession(lexicon: .shared, learning: KoreanPersonalLearningStore(directory: user),
                                      exclusions: LearningExclusionList(data: Data()), exclusionsApply: { false })
        case .japanese, .english:
            return KeyboardSession(asynchronousCandidates: scenario.settings.contains("async"), memoryDirectoryURL: user)
        }
    }

    private func settle(_ session: any KeyboardInputSession) {
        let deadline = Date().addingTimeInterval(10)
        while !session.candidatesAreCurrent && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }

    private func run(_ scenario: Scenario, native: Bool) -> Outcome {
        var outcome = Outcome()
        if let why = scenario.skips[native ? "native" : "old"] {
            outcome.skipped = why
            return outcome
        }
        let session: any KeyboardInputSession
        do { session = try makeSession(scenario, native: native) } catch {
            return Outcome(passed: false, failures: ["could not start: \(error)"])
        }
        let document = Document()
        session.onCommittedEdits = { document.apply($0.edits) }
        session.leftContextProvider = { document.text }
        session.updateIntelligence(ranking: .engine, suggestionsEnabled: scenario.settings.contains("suggestions"))
        session.setChineseLanguageModel(false)
        if scenario.language == "zh" {
            let parts = scenario.layout.split(separator: ":").map(String.init)
            let layout = ChineseKeyboardLayout(rawValue: parts[0]) ?? .fullPinyin
            let scheme = parts.count > 1 ? ShuangpinScheme(rawValue: parts[1]) ?? .flypy : .flypy
            session.setChineseLayout(layout, shuangpin: scheme)
        }
        for setting in scenario.settings { apply(setting: setting, to: session) }
        session.reset(preservingContext: false)
        settle(session)

        for (line, text) in scenario.lines {
            let (command, argument) = Self.split(text)
            if command.hasPrefix("=") {
                if let failure = check(command, argument, session: session, document: document) {
                    outcome.passed = false
                    outcome.failures.append("L\(line) \(text): \(failure)")
                }
                continue
            }
            var edits: [KeyboardEdit] = []
            switch command {
            case "type": for key in argument { edits += session.type(String(key)); settle(session) }
            case "paste": edits = session.type(argument)
            case "space": edits = session.space()
            case "space2": edits = session.space(alternateWidth: true)
            case "enter": edits = session.enter()
            case "confirm": edits = session.confirm()
            case "confirmAll": edits = session.confirmAll()
            case "variant": edits = session.togglePrimaryVariant()
            case "english": edits = session.toggleEnglish()
            case "reset": session.reset(preservingContext: false)
            case "reconvert": edits = session.reconvertCommit()
            case "reconvertsel":
                // The host's selection is reopened as a composition, as the toolbar's 重新转换 does.
                let selection = Self.unquote(argument)
                (session as? NativeInputSession)?.selectedTextProvider = { selection }
                let language: KeyboardInputLanguage = scenario.language == "ja" ? .japanese : .chinese
                guard let reading = KeyboardReconversion.reading(for: selection, language: language) else {
                    outcome.passed = false
                    outcome.failures.append("L\(line): no reading for \(selection)")
                    return outcome
                }
                let parts = scenario.layout.split(separator: ":").map(String.init)
                edits = session.reconvert(reading,
                    chineseLayout: ChineseKeyboardLayout(rawValue: parts.first ?? "") ?? .fullPinyin,
                    shuangpin: parts.count > 1 ? ShuangpinScheme(rawValue: parts[1]) ?? .flypy : .flypy)
            case "hostinsert": document.text += Self.unquote(argument)
            case "dismiss": session.dismissSuggestions()
            case "bs":
                for _ in 0..<(Int(argument) ?? 1) { edits += session.backspace(); settle(session) }
            case "literal": edits = session.insertLiteral(argument)
            case "waitsuggest":
                let deadline = Date().addingTimeInterval(5)
                while session.stripPresentations.isEmpty && Date() < deadline {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                }
            case "waittop", "waitprefix", "waitcorrection":
                let want = Self.unquote(argument)
                let deadline = Date().addingTimeInterval(5)
                func done() -> Bool {
                    let shown = session.candidatePresentations
                    switch command {
                    case "waittop": return shown.first?.text == want
                    case "waitprefix": return shown.first?.text.hasPrefix(want) == true
                    default: return shown.contains { $0.source == .typoCorrection && (want.isEmpty || $0.text == want) }
                    }
                }
                while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            case "wait": RunLoop.main.run(until: Date().addingTimeInterval((Double(argument) ?? 300) / 1000))
            case "range": session.adjustConversionRange(by: Int(argument) ?? -1)
            case "syllable": edits = session.chooseLeadingSyllable(argument)
            case "pickmatch":
                let (pattern, n) = Self.withinCount(argument)
                let shown = session.candidatePresentations
                guard let token = shown.prefix(n).first(where: { $0.text.range(of: pattern, options: .regularExpression) != nil })?.selectionToken else {
                    outcome.passed = false
                    outcome.failures.append("L\(line) \(text): no match in \(Self.list(shown, n))")
                    return outcome
                }
                edits = session.chooseCandidate(token)
            case "pick", "pickat":
                let shown = session.candidatePresentations.isEmpty ? session.stripPresentations : session.candidatePresentations
                let found = command == "pick" ? shown.first { $0.text == argument }
                                              : Int(argument).flatMap { shown.indices.contains($0) ? shown[$0] : nil }
                guard let token = found?.selectionToken else {
                    outcome.passed = false
                    outcome.failures.append("L\(line) \(text): not shown in \(Self.list(shown, 8))")
                    return outcome
                }
                edits = session.chooseCandidate(token)
            default:
                outcome.passed = false
                outcome.failures.append("L\(line): unknown step \(command)")
                return outcome
            }
            document.apply(edits)
            settle(session)
        }
        return outcome
    }

    private func apply(setting: String, to session: any KeyboardInputSession) {
        let (name, value) = Self.split(setting.replacingOccurrences(of: "=", with: " "))
        let on = value != "off"
        switch name {
        case "live": session.setLiveConversion(on)
        case "traditional": session.setTraditionalChinese(on)
        case "taiwan": session.setTaiwanTraditional(on)
        case "undo": session.setUndoesCommitOnBackspace(on)
        case "widespace": session.setFullWidthSpace(on)
        case "katakanaEnglish": session.setKatakanaEnglishEnabled(on)
        case "koreanEnglish": session.setKoreanEnglishEnabled(on)
        case "hints": session.setCorrectionSpellingHints(on)
        case "radical": session.setRadicalLookup(on)
        case "pinyinLookup": session.setPinyinLookupEnabled(on)
        case "punctuation":
            session.setJapanesePunctuation(JapanesePunctuationStyle.allCases.first { "\($0)" == value } ?? .touten)
        case "fuzzy":
            var groups: FuzzyPinyin = []
            if value.contains("retroflex") { groups.insert(.retroflex) }
            if value.contains("nasal") { groups.insert(.nasal) }
            if value.contains("initials") { groups.insert(.initials) }
            session.setFuzzyPinyin(groups)
        default: break // async, suggestions: read when the session starts
        }
    }

    private func check(_ command: String, _ argument: String, session: any KeyboardInputSession,
                       document: Document) -> String? {
        let shown = session.candidatePresentations.isEmpty && !session.isComposing
            ? session.stripPresentations : session.candidatePresentations
        let texts = shown.map(\.text)
        func split(_ line: String) -> (String, String) { Self.split(line) }
        func within(_ argument: String) -> (String, Int) {
            let parts = argument.split(separator: " ")
            if parts.count > 1, let n = Int(parts.last!) {
                return (Self.unquote(parts.dropLast().joined(separator: " ")), n)
            }
            return (Self.unquote(argument), 60)
        }
        switch command {
        case "=wrote":
            let want = Self.unquote(argument)
            return document.text == want ? nil : "wrote «\(document.text)»"
        case "=wrotematch":
            return document.text.range(of: Self.unquote(argument), options: .regularExpression) != nil
                ? nil : "wrote «\(document.text)»"
        case "=wroteSuffix":
            let want = Self.unquote(argument)
            return document.text.hasSuffix(want) ? nil : "wrote «\(document.text)»"
        case "=hasmatch":
            let (pattern, n) = within(argument)
            return texts.prefix(n).contains { $0.range(of: pattern, options: .regularExpression) != nil }
                ? nil : "no match in \(Self.list(shown, min(n, 10)))"
        case "=pickmatch":
            return "pickmatch is a step"
        case "=marked":
            let want = Self.unquote(argument)
            let got = (session.markedText?.text ?? "").replacingOccurrences(of: "\u{2006}", with: " ")
            return got == want ? nil : "marked «\(got)»"
        case "=raw":
            let want = Self.unquote(argument)
            return session.raw == want ? nil : "raw «\(session.raw)»"
        case "=rawletters":
            let want = Self.unquote(argument)
            let got = session.raw.filter { $0 != "'" }
            return got == want ? nil : "raw «\(session.raw)»"
        case "=rail":
            let want = Self.unquote(argument)
            return session.leadingSyllables.contains(want) ? nil : "rail \(session.leadingSyllables.prefix(8))"
        case "=markedmatch":
            let got = (session.markedText?.text ?? "").replacingOccurrences(of: "\u{2006}", with: " ")
            return got.range(of: Self.unquote(argument), options: .regularExpression) != nil ? nil : "marked «\(got)»"
        case "=characters":
            let parts = argument.split(separator: " ").map(String.init)
            guard let item = shown.first(where: { $0.text == parts.first }), let token = item.selectionToken
            else { return "missing in \(Self.list(shown, 10))" }
            let got = session.candidateCharacters(token)
            return got == Array(parts.dropFirst()) ? nil : "characters \(got ?? [])"
        case "=composition":
            return session.composition == Self.unquote(argument) ? nil : "composition «\(session.composition)»"
        case "=reconvertible":
            let got = session.reconvertibleCommit?.text ?? ""
            return got == Self.unquote(argument) ? nil : "reconvertible «\(got)»"
        case "=before":
            let (a, b) = split(argument)
            guard let i = texts.firstIndex(of: Self.unquote(a)), let j = texts.firstIndex(of: Self.unquote(b))
            else { return "missing in \(Self.list(shown, 10))" }
            return i < j ? nil : "\(a) at \(i), \(b) at \(j)"
        case "=current":
            let got = session.currentLeadingSyllable ?? ""
            return got == Self.unquote(argument) ? nil : "current «\(got)»"
        case "=railstart":
            let want = argument.split(separator: " ").map(String.init)
            let got = Array(session.leadingSyllables.prefix(want.count))
            return got == want ? nil : "rail \(session.leadingSyllables.prefix(8))"
        case "=railempty":
            return session.leadingSyllables.isEmpty ? nil : "rail \(session.leadingSyllables.prefix(8))"
        case "=norail":
            let want = Self.unquote(argument)
            return session.leadingSyllables.contains(want) ? "rail has \(want)" : nil
        case "=composing":
            return session.isComposing == (argument == "yes") ? nil : "composing \(session.isComposing)"
        case "=top":
            let want = Self.unquote(argument)
            return texts.first == want ? nil : "top \(Self.list(shown, 5))"
        case "=empty":
            return texts.isEmpty ? nil : "shown \(Self.list(shown, 5))"
        case "=first":
            let want = argument.split(separator: ",").map { Self.unquote(String($0).trimmingCharacters(in: .whitespaces)) }
            return Array(texts.prefix(want.count)) == want ? nil : "first \(Self.list(shown, want.count + 2))"
        case "=has":
            let (want, n) = within(argument)
            return texts.prefix(n).contains(want) ? nil : "missing in \(Self.list(shown, min(n, 10)))"
        case "=annotated":
            let (word, note) = split(argument)
            guard let item = shown.first(where: { $0.text == word }) else { return "missing in \(Self.list(shown, 10))" }
            let annotation = item.annotation ?? item.rubyReading ?? ""
            return annotation.contains(note) ? nil : "annotation «\(annotation)»"
        case "=corrected":
            let want = Self.unquote(argument)
            guard let item = shown.first(where: { $0.text == want }) else { return "missing in \(Self.list(shown, 10))" }
            return item.source == .typoCorrection ? nil : "not marked as a correction"
        case "=notcorrected":
            let want = Self.unquote(argument)
            return shown.contains { $0.text == want && $0.source == .typoCorrection } ? "marked as a correction" : nil
        case "=at":
            // =at <text> <lo>-<hi>: its index among the candidates
            let (word, bounds) = split(argument)
            let parts = bounds.split(separator: "-").compactMap { Int($0) }
            guard let index = texts.firstIndex(of: Self.unquote(word)) else { return "missing in \(Self.list(shown, 10))" }
            return parts.count == 2 && (parts[0]...parts[1]).contains(index) ? nil : "at \(index) in \(Self.list(shown, 6))"
        case "=count":
            let (word, n) = split(argument)
            let count = texts.filter { $0 == Self.unquote(word) }.count
            return count == Int(n) ? nil : "shown \(count) times"
        case "=nocorrection":
            return shown.contains { $0.source == .typoCorrection } ? "corrections \(shown.filter { $0.source == .typoCorrection }.map(\.text))" : nil
        case "=topmatch":
            return texts.first?.range(of: Self.unquote(argument), options: .regularExpression) != nil
                ? nil : "top \(Self.list(shown, 5))"
        case "=lacksmatch":
            let (pattern, n) = within(argument)
            return texts.prefix(n).first { $0.range(of: pattern, options: .regularExpression) != nil }
                .map { "shown \($0)" }
        case "=lang":
            let got = session.inputTraits.language.rawValue
            return got.hasPrefix(argument == "zh" ? "chinese" : argument == "en" ? "english" : argument == "ja" ? "japanese" : "korean")
                ? nil : "language \(got)"
        case "=comma":
            return session.inputTraits.comma == Self.unquote(argument) ? nil : "comma \(session.inputTraits.comma)"
        case "=lacks":
            let (want, n) = within(argument)
            return texts.prefix(n).contains(want) ? "present at \(texts.firstIndex(of: want)!)" : nil
        default:
            return "unknown check \(command)"
        }
    }

    // MARK: Parsing and reporting

    static func parse(_ file: URL) throws -> [Scenario] {
        var scenarios: [Scenario] = []
        var current: Scenario?
        for (index, raw) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("==") {
                if let current { scenarios.append(current) }
                var scenario = Scenario(file: file.lastPathComponent)
                let header = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
                let halves = header.components(separatedBy: "|")
                let (id, title) = split(halves[0].trimmingCharacters(in: .whitespaces))
                scenario.id = id
                scenario.title = title
                scenario.source = halves.count > 1 ? halves[1].trimmingCharacters(in: .whitespaces) : ""
                current = scenario
                continue
            }
            guard current != nil else { continue }
            let (command, argument) = split(line)
            switch command {
            case "lang": current!.language = argument
            case "layout": current!.layout = argument
            case "set": current!.settings.append(argument)
            case "skip":
                let (side, why) = split(argument)
                current!.skips[side] = why
            default: current!.lines.append((index + 1, line))
            }
        }
        if let current { scenarios.append(current) }
        return scenarios
    }

    static func withinCount(_ argument: String) -> (String, Int) {
        let parts = argument.split(separator: " ")
        if parts.count > 1, let n = Int(parts.last!) { return (unquote(parts.dropLast().joined(separator: " ")), n) }
        return (unquote(argument), 60)
    }

    static func split(_ line: String) -> (String, String) {
        guard let space = line.firstIndex(of: " ") else { return (line, "") }
        return (String(line[..<space]), String(line[line.index(after: space)...]))
    }

    static func unquote(_ text: String) -> String {
        var text = text
        if text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") { text = String(text.dropFirst().dropLast()) }
        while let range = text.range(of: #"\\u\{[0-9A-Fa-f]+\}"#, options: .regularExpression) {
            let hex = text[range].dropFirst(3).dropLast()
            text.replaceSubrange(range, with: UInt32(hex, radix: 16).flatMap(Unicode.Scalar.init).map(String.init) ?? "")
        }
        return text
    }

    static func list(_ shown: [CandidatePresentation], _ n: Int) -> String {
        "[" + shown.prefix(n).map(\.text).joined(separator: ", ") + "]"
    }

    static func mark(_ outcome: Outcome) -> String {
        outcome.skipped != nil ? "skip" : outcome.passed ? "ok" : "FAIL"
    }

    static func report(_ rows: [(Scenario, Outcome, Outcome)]) -> String {
        let counted = rows.filter { $0.1.skipped == nil && $0.2.skipped == nil && $0.1.passed }
        let passing = counted.filter { $0.2.passed }.count
        var lines = ["# Native engine parity", "",
                     "\(passing) of \(counted.count) scenarios the old engine passes also pass on the native engine.", "",
                     "| id | scenario | old | native | first native failure | from |", "|---|---|---|---|---|---|"]
        for (scenario, old, native) in rows {
            let detail = (native.skipped ?? native.failures.first ?? "").replacingOccurrences(of: "|", with: "\\|")
            lines.append("| \(scenario.id) | \(scenario.title) | \(mark(old)) | \(mark(native)) | \(detail) | \(scenario.source) |")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
