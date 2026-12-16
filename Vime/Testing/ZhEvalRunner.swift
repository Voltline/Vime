#if VIME_EVAL
import SwiftUI
import UIKit

/// The on-device Chinese eval client. Compiled only into builds made by
/// Scripts/eval.sh, which add the VIME_EVAL condition; App Store and
/// TestFlight archives refuse that condition (the Validate Release Model
/// build phase and Scripts/validate_app_resources.py), so none of this ships.
///
/// Everything travels over the local network. eval.sh serves the run from the
/// Mac (Scripts/eval_client.py) and launches the app with the server's address;
/// the app fetches its shard, types each case through the real
/// `ChineseInputSession` key by key, records what the keyboard shows and what
/// `ChineseSentenceGeneration` alone produces, and posts one JSON line per case
/// and variant back as soon as it is done. The lines hold corpus sentences;
/// they live only in the run folder on the Mac.
///
/// The point is to build and install as rarely as possible, so nearly
/// everything is set by the job, not the build:
///
/// - **Variants.** Each variant sets any of the groups below by field name.
///   Every case runs once per variant, the order alternating between cases.
///   A group starts from the shipped values for every variant, so variants
///   never leak into each other. An unknown field fails the run.
///   - `generation`: ChineseSentenceGeneration.Tuning, every field;
///   - `correction`: ChineseSentenceCorrection.Tuning (penalties by edit);
///   - `search`: ChineseConstrainedGeneration.Parameters (beam, count, ...);
///   - `spelling`: `sentenceInsertions`, the letters a slip may insert;
///   - `session`: window, languageModel, traditional, fuzzy (FuzzyPinyin raw
///     value), spellingHints, radicalLookup;
///   - `knobs`: EvalKnobs values, for new code paths.
///   A field added to one of those structs, or a knob read in new code, is
///   settable from the next build on with no change here. The client posts
///   the shipped values of every group first, and every knob read at the
///   end; eval_client.py writes them to the run's knobs.json.
/// - **Cases.** `layout` (a ChineseKeyboardLayout raw value, or
///   nineKeySentence), `scheme` and `fuzzy` are set per case. A case with `typed` is
///   typed exactly as given, with `pinyin` (default: typed) for generation
///   alone, so new kinds of cases need only the Mac side; the older fields
///   (syllables, tail, slip) are still derived here.
/// - **Record.** `top` keyboard candidates kept (default 8), `generated`
///   (default 5), and `pool` (default true) for the last unified pool.
///
/// Launch environment: VIMEEVAL_SERVER (http://host:port), VIMEEVAL_SHARD,
/// VIMEEVAL_TOKEN.
@MainActor
enum ZhEvalRunner {
    static let prefix = "VIMEEVAL "

    static var isRequested: Bool { ProcessInfo.processInfo.environment["VIMEEVAL_SERVER"] != nil }

    enum Failure: Error, CustomStringConvertible {
        case setup(String), field(String)
        var description: String {
            switch self {
            case .setup(let text): text
            case .field(let text): text
            }
        }
    }

    // MARK: Settable groups

    /// A group of settings read and written as a JSON object.
    struct Group {
        let read: () throws -> [String: Any]
        let write: ([String: Any]) throws -> Void
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return decoder
    }

    /// A group for a Codable struct: every stored field, by name.
    static func codable<T: Codable>(_ get: @escaping () -> T, _ set: @escaping (T) -> Void) -> Group {
        Group(read: {
            try JSONSerialization.jsonObject(with: encoder().encode(get())) as? [String: Any] ?? [:]
        }, write: { object in
            set(try decoder().decode(T.self, from: JSONSerialization.data(withJSONObject: object)))
        })
    }

    private static func isBool(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    /// `base` with `patch` laid over it. Every patched field must exist in
    /// `base`; numbers given for a true/false field count as nonzero.
    static func merge(_ base: [String: Any], _ patch: [String: Any], path: String) throws -> [String: Any] {
        var out = base
        for (key, value) in patch {
            guard let old = base[key] else {
                throw Failure.field("unknown field \(path).\(key); known: \(base.keys.sorted().joined(separator: ", "))")
            }
            if let oldObject = old as? [String: Any], let newObject = value as? [String: Any] {
                out[key] = try merge(oldObject, newObject, path: "\(path).\(key)")
            } else if isBool(old), let number = value as? NSNumber {
                out[key] = number.doubleValue != 0
            } else {
                out[key] = value
            }
        }
        return out
    }

    static func emit(_ text: String) {
        FileHandle.standardOutput.write(Data((prefix + text + "\n").utf8))
    }

    /// What the screen says; the run reports to the Mac, so this stays plain.
    @Observable final class Status { var text = "Vime eval: connecting to the Mac" }
    static let status = Status()

    /// Runs once the status view is on screen, then exits the app. It starts
    /// from a run-loop timer, not a main-queue block: the run spins the run
    /// loop while it waits for the session, and work the session puts on the
    /// main queue cannot run inside another main-queue block. The screen
    /// stays on so the phone does not lock mid-run.
    private static var started = false
    static func start() {
        guard !started else { return }
        started = true
        UIApplication.shared.isIdleTimerDisabled = true
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: false) { _ in
            MainActor.assumeIsolated { runAndExit() }
        }
    }

    private static func runAndExit() {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["VIMEEVAL_SERVER"].flatMap(URL.init(string:)) else { exit(2) }
        let link = Link(server: server, shard: env["VIMEEVAL_SHARD"] ?? "0", token: env["VIMEEVAL_TOKEN"] ?? "")
        do {
            try run(link)
            link.finish(["finished": true, "knobs": EvalKnobs.seen])
            exit(0)
        } catch {
            emit("{\"error\":\(String(reflecting: String(describing: error)))}")
            link.finish(["error": String(describing: error)])
            exit(1)
        }
    }

    /// The connection to eval_client.py on the Mac.
    final class Link: @unchecked Sendable {
        let server: URL, shard: String, token: String
        private let queue = DispatchQueue(label: "vime.eval.post")
        private let session: URLSession = {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            return URLSession(configuration: configuration)
        }()
        private(set) var failed: String?

        init(server: URL, shard: String, token: String) { (self.server, self.shard, self.token) = (server, shard, token) }

        private func request(_ path: String, body: Data? = nil) -> URLRequest {
            var components = URLComponents(url: server.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
            components.queryItems = [URLQueryItem(name: "shard", value: shard), URLQueryItem(name: "token", value: token)]
            var request = URLRequest(url: components.url!)
            if let body { request.httpMethod = "POST"; request.httpBody = body }
            return request
        }

        /// One request, waited for on the calling thread (never the URL session's).
        private func send(_ request: URLRequest) -> Data? {
            let done = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var result: Data?
            session.dataTask(with: request) { data, response, _ in
                if (response as? HTTPURLResponse)?.statusCode == 200 { result = data ?? Data() }
                done.signal()
            }.resume()
            done.wait()
            return result
        }

        /// The job, retried for up to three minutes: the first request on a
        /// phone waits for the local network permission.
        @MainActor func job() throws -> [String: Any] {
            let deadline = Date().addingTimeInterval(180)
            while Date() < deadline {
                if let data = send(request("job")), let job = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    return job
                }
                ZhEvalRunner.status.text = "Vime eval: waiting for \(server.host() ?? "the Mac"); allow local network access"
                RunLoop.main.run(until: Date().addingTimeInterval(2))
            }
            throw Failure.setup("no job from \(server)")
        }

        /// Posts a result line in order, off the main thread, retrying for a
        /// minute before giving up on the run.
        func post(_ line: Data) {
            queue.async { [self] in
                guard failed == nil else { return }
                for attempt in 0..<12 {
                    if send(request("result", body: line)) != nil { return }
                    Thread.sleep(forTimeInterval: attempt < 3 ? 1 : 5)
                }
                failed = "could not post results to \(server)"
            }
        }

        /// Posts an event (the defaults at the start), waiting for it.
        func event(_ event: [String: Any]) {
            if let body = try? JSONSerialization.data(withJSONObject: event) { _ = send(request("event", body: body)) }
        }

        /// Waits for the posts, then reports how the run ended.
        func finish(_ event: [String: Any]) {
            queue.sync {}
            var event = event
            if let failed { event = ["error": failed] }
            if let body = try? JSONSerialization.data(withJSONObject: event) { _ = send(request("event", body: body)) }
        }
    }

    // MARK: Run

    // swiftlint:disable:next function_body_length cyclomatic_complexity
    static func run(_ link: Link) throws {
        let job = try link.job()
        guard let shard = job["cases"] as? [[String: Any]] else { throw Failure.setup("the job has no cases") }
        let variants = job["variants"] as? [[String: Any]] ?? [["name": "default"]]
        let done = Set(job["done"] as? [String] ?? [])
        let record = job["record"] as? [String: Any] ?? [:]
        let topCount = record["top"] as? Int ?? 8
        let generatedCount = record["generated"] as? Int ?? 5
        let recordsPool = record["pool"] as? Bool ?? true
        func write(_ line: [String: Any]) throws {
            if let failed = link.failed { throw Failure.setup(failed) }
            let data = try JSONSerialization.data(withJSONObject: line)
            link.post(data)
            emit(String(decoding: data, as: UTF8.self))
        }

        guard let data = RimeEngine.bundledData else { throw Failure.setup("no Rime data") }
        let user = FileManager.default.temporaryDirectory.appendingPathComponent("ZhEval-\(UUID().uuidString)")
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: user))
        // Each case sets the text before the caret (cases.json "context", empty by default).
        var leftContext = ""
        session.leftContextProvider = { leftContext }
        // A context starting "\0SENT" (local_zh_eval.py --context sent): an
        // empty field right after sending that message.
        var sentMessage: String?
        session.sentMessageProvider = { sentMessage }
        let model = try ChineseLanguageModel(bundle: .keyboardResources, version: .v2, preload: true)
        guard let generator = ChineseSentenceGeneration.Storage.generator(for: model) else { throw Failure.setup("no generator") }
        func inject() {
            JapaneseCandidateWorker.modelQueue.sync { JapaneseCandidateWorker.LanguageModelStorage.shared.useChinese(model) }
        }
        inject()

        // The settable groups, and their shipped values.
        var sessionState: [String: Any] = ["window": job["window"] as? Double ?? ChineseCandidateRanking.lateWindow,
            "languageModel": true, "traditional": false, "fuzzy": 0, "spellingHints": false, "radicalLookup": true]
        let groups: [String: Group] = [
            "generation": codable({ ChineseSentenceGeneration.tuning }, { ChineseSentenceGeneration.tuning = $0 }),
            "correction": codable({ ChineseSentenceCorrection.tuning }, { ChineseSentenceCorrection.tuning = $0 }),
            "search": codable({ ChineseSentenceGeneration.parameters }, { ChineseSentenceGeneration.parameters = $0 }),
            "spelling": Group(read: { ["sentenceInsertions": String(PinyinSpellingCorrection.sentenceInsertions)] },
                              write: { PinyinSpellingCorrection.sentenceInsertions = Array($0["sentenceInsertions"] as? String ?? "") }),
            "session": Group(read: { sessionState }, write: { values in
                sessionState = values
                session.generationWindow = (values["window"] as? NSNumber)?.doubleValue ?? ChineseCandidateRanking.lateWindow
                session.setChineseLanguageModel(values["languageModel"] as? Bool ?? true)
                session.setTraditionalChinese(values["traditional"] as? Bool ?? false)
                session.setFuzzyPinyin(FuzzyPinyin(rawValue: (values["fuzzy"] as? NSNumber)?.intValue ?? 0))
                session.setCorrectionSpellingHints(values["spellingHints"] as? Bool ?? false)
                session.setRadicalLookup(values["radicalLookup"] as? Bool ?? true)
            }),
        ]
        var shipped: [String: [String: Any]] = [:]
        for (name, group) in groups { shipped[name] = try group.read() }
        // Check every variant before the first case, so a typo fails at once.
        var resolved: [(name: String, groups: [String: [String: Any]], knobs: [String: Double])] = []
        for variant in variants {
            guard let name = variant["name"] as? String, !name.isEmpty else { throw Failure.field("a variant has no name") }
            var values: [String: [String: Any]] = [:]
            for (key, patch) in variant where key != "name" && key != "knobs" {
                guard let base = shipped[key] else {
                    throw Failure.field("unknown group \(key) in \(name); known: \(groups.keys.sorted().joined(separator: ", ")), knobs")
                }
                guard let patch = patch as? [String: Any] else { throw Failure.field("\(name).\(key) is not an object") }
                values[key] = try merge(base, patch, path: "\(name).\(key)")
            }
            let knobs = (variant["knobs"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.doubleValue }
            resolved.append((name, values, knobs))
        }
        link.event(["defaults": shipped])
        func apply(_ variant: (name: String, groups: [String: [String: Any]], knobs: [String: Double])) throws {
            for (name, group) in groups { try group.write(variant.groups[name] ?? shipped[name]!) }
            EvalKnobs.values = variant.knobs
        }

        var reinjected = 0
        func settle(_ seconds: Double) {
            let deadline = Date().addingTimeInterval(10)
            while !session.candidatesAreCurrent && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }

        // The last unified pool weighed for the case, for offline sweeps.
        let poolLock = NSLock()
        var lastPool: [[String: Any]] = []
        if recordsPool {
            ChineseSentenceGeneration.poolObserver = { pool, lead, protected in
                let rows: [[String: Any]] = pool.map {
                    ["t": $0.text, "task": $0.task, "lm": $0.model, "n": $0.tokens, "r": $0.rimeRank ?? -1, "g": $0.generated,
                     "lead": $0.text == lead, "prot": protected]
                }
                poolLock.lock(); lastPool = rows; poolLock.unlock()
            }
        }
        defer { ChineseSentenceGeneration.poolObserver = nil }

        var currentLayout: (ChineseKeyboardLayout, ShuangpinScheme)?
        let total = shard.count * resolved.count - done.count
        var finished = 0
        for (index, c) in shard.enumerated() {
            guard let id = c["id"], let caseKind = c["kind"], let text = c["text"] else {
                throw Failure.setup("case \(index) lacks id, kind or text")
            }
            // The layout, set per case: a ChineseKeyboardLayout raw value, or
            // nineKeySentence (nine keys, whole sentences); scheme for 双拼.
            let layoutName = c["layout"] as? String ?? "fullPinyin"
            let nineKeyWords = layoutName == "nineKey"
            let layout = layoutName == "nineKeySentence" ? .nineKey : ChineseKeyboardLayout(rawValue: layoutName) ?? .fullPinyin
            let scheme = ShuangpinScheme(rawValue: c["scheme"] as? String ?? "") ?? .flypy
            if currentLayout.map({ $0 != layout || $1 != scheme }) ?? true {
                session.setChineseLayout(layout, shuangpin: scheme)
                currentLayout = (layout, scheme)
            }
            var keys = c["typed"] as? String ?? c["keys"] as? String ?? ""
            var pinyinKeys = c["pinyin"] as? String ?? keys
            var unslipped = false
            if c["typed"] == nil {
                (keys, pinyinKeys, unslipped) = derivedKeys(c, keys: keys, scheme: scheme)
            }
            leftContext = c["context"] as? String ?? ""
            sentMessage = nil
            if leftContext.hasPrefix("\u{0}SENT") {
                sentMessage = String(leftContext.dropFirst(5))
                leftContext = ""
            }
            // Alternate the variants' order from case to case.
            let order = resolved.indices.map { resolved[($0 + index) % resolved.count] }
            for variant in order where !done.contains("\(id)|\(variant.name)") {
                finished += 1
                status.text = "Vime eval: \(finished) of \(total)"
                try apply(variant)
                // A case may turn fuzzy groups on itself (the fuzzy preset).
                if let fuzzy = (c["fuzzy"] as? NSNumber)?.intValue { session.setFuzzyPinyin(FuzzyPinyin(rawValue: fuzzy)) }
                poolLock.lock(); lastPool = []; poolLock.unlock()
                session.reset()
                // A slow phone or simulator makes the model miss its window
                // and fall back to v1; put v2 back so every case runs on it.
                if !JapaneseCandidateWorker.LanguageModelStorage.shared.isReady(for: .chinese) { reinjected += 1; inject() }
                if nineKeyWords {
                    // Nine-key words: each key timed (sync: the type call;
                    // ready: until the list is current). No generation; genMs
                    // holds the slowest key's ready time.
                    var syncMs: [Double] = [], readyMs: [Double] = []
                    for digit in NineKeyPinyin.digits(for: keys) {
                        let k0 = ProcessInfo.processInfo.systemUptime
                        _ = session.type(String(digit))
                        syncMs.append((ProcessInfo.processInfo.systemUptime - k0) * 1000)
                        let deadline = Date().addingTimeInterval(10)
                        while !session.candidatesAreCurrent && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.001)) }
                        readyMs.append((ProcessInfo.processInfo.systemUptime - k0) * 1000)
                    }
                    settle(1.0)
                    try write(["id": id, "kind": caseKind, "text": text, "variant": variant.name,
                               "prod": Array(session.candidatePresentations.map(\.text).prefix(topCount)), "gen": [String](),
                               "genMs": readyMs.max() ?? 0, "syncMs": syncMs, "readyMs": readyMs, "reinjected": reinjected])
                    continue
                }
                for letter in keys { _ = session.type(String(letter)); settle(0.0) }
                settle(1.0)
                let shown = Array(session.candidatePresentations.map(\.text).prefix(topCount))
                let t0 = ProcessInfo.processInfo.systemUptime
                let generated = JapaneseCandidateWorker.modelQueue.sync {
                    (ChineseSentenceGeneration.candidates(keys: pinyinKeys, leftContext: leftContext, generator: generator,
                        scorer: model, allows: { _ in true }, cancelled: { false }) ?? []).prefix(generatedCount).map(\.text)
                }
                let genMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000
                var line: [String: Any] = ["id": id, "kind": unslipped ? "\(caseKind)-none" : caseKind, "text": text,
                    "variant": variant.name, "prod": shown, "gen": Array(generated), "genMs": genMs, "reinjected": reinjected]
                if recordsPool { line["pool"] = { poolLock.lock(); defer { poolLock.unlock() }; return lastPool }() }
                try write(line)
            }
        }
        session.reset()
        emit("{\"finished\":true,\"reinjected\":\(reinjected)}")
    }

    /// The keys of the older case forms: 双拼 and 注音 syllables, nine-key
    /// sentences, with their slips. Returns the keys to type, the pinyin
    /// for generation alone, and whether a requested slip could not apply.
    static func derivedKeys(_ c: [String: Any], keys: String, scheme: ShuangpinScheme) -> (String, String, Bool) {
        var keys = keys, pinyinKeys = keys, unslipped = false
        if c["layout"] as? String == "shuangpin", let syllables = (c["syllables"] as? String)?.split(separator: " ").map(String.init) {
            // "tail": the last syllable its initial key alone; "semi": the
            // first l or ; slips onto the other (微软/搜狗 put ; beside l).
            var codes = syllables.map { scheme.code(for: $0) ?? "??" }
            pinyinKeys = syllables.joined()
            if c["tail"] as? Bool == true, let last = syllables.last {
                codes[codes.count - 1] = String(codes[codes.count - 1].prefix(1))
                let initial = ["zh", "ch", "sh"].first { last.hasPrefix($0) } ?? String(last.prefix(1))
                pinyinKeys = syllables.dropLast().joined() + initial
            }
            var typed = Array(codes.joined())
            if c["slip"] as? String == "semi" {
                if let i = typed.firstIndex(where: { $0 == "l" || $0 == ";" }) { typed[i] = typed[i] == "l" ? ";" : "l" } else { unslipped = true }
            }
            keys = String(typed)
        } else if c["layout"] as? String == "nineKeySentence", let syllables = (c["syllables"] as? String)?.split(separator: " ") {
            // "swap": two different neighbouring digits swapped at or after slipAt.
            pinyinKeys = syllables.joined()
            var typed = Array(NineKeyPinyin.digits(for: pinyinKeys))
            if c["slip"] as? String == "swap", let at = c["slipAt"] as? Double {
                let from = min(Int(at * Double(typed.count)), typed.count - 2)
                if let i = (from..<typed.count - 1).first(where: { typed[$0] != typed[$0 + 1] })
                    ?? (0..<typed.count - 1).first(where: { typed[$0] != typed[$0 + 1] }) {
                    typed.swapAt(i, i + 1)
                } else { unslipped = true }
            }
            keys = String(typed)
        } else if let syllables = (c["syllables"] as? String)?.split(separator: " ").map(String.init) {
            // 注音: the syllables as 大千 keys, toneless; "tail": the last one
            // as its initial alone. Generation alone reads the pinyin.
            var codes = syllables.map { Bopomofo.code(of: $0) ?? "?" }
            pinyinKeys = syllables.joined()
            if c["tail"] as? Bool == true, let last = syllables.last, let initial = last.first, let code = Bopomofo.code(of: last) {
                codes[codes.count - 1] = String(code.prefix(1))
                pinyinKeys = syllables.dropLast().joined() + String(initial)
            }
            keys = codes.joined()
            // A slip that changes the keys: a neighbour that differs, or two
            // different keys swapped, at or after slipAt.
            if let slip = c["slip"] as? String, let at = c["slipAt"] as? Double {
                var typed = Array(keys)
                let from = min(Int(at * Double(typed.count)), typed.count - 2)
                if slip == "swap", let i = (from..<typed.count - 1).first(where: { typed[$0] != typed[$0 + 1] }) {
                    typed.swapAt(i, i + 1)
                } else if slip == "neighbour", let near = bopomofoNeighbour(of: typed[from]) {
                    typed[from] = near
                }
                keys = String(typed)
            }
            // The 注音 keys type their symbols, as the keyboard does.
            keys = Bopomofo.display(keys)
        }
        return (keys, pinyinKeys, unslipped)
    }

    /// The 大千 key beside `code` the slip cases use: the next one in its row,
    /// else the one before.
    static func bopomofoNeighbour(of code: Character) -> Character? {
        let codes = Bopomofo.codes, tones = Bopomofo.toneCodes
        let byCharacter = Dictionary(uniqueKeysWithValues: Array(zip(Array(Bopomofo.symbols), Array(codes)))
            + Array(zip(Array(Bopomofo.tones), Array(tones))))
        for row in Bopomofo.rows.map({ $0.compactMap { byCharacter[$0] } }) {
            guard let i = row.firstIndex(of: code) else { continue }
            return i + 1 < row.count ? row[i + 1] : (i > 0 ? row[i - 1] : nil)
        }
        return nil
    }
}

/// What the screen shows while the runner works.
struct ZhEvalStatusView: View {
    var body: some View {
        Text(verbatim: ZhEvalRunner.status.text).font(.headline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .padding().onAppear { ZhEvalRunner.start() }
    }
}
#endif
