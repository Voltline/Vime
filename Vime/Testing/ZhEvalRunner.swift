#if VIME_EVAL
import VimeCore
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

    enum Failure: Error { case setup(String) }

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
            let knobs = try ChineseEvaluation.run(job: link.job(), event: link.event, post: { data in
                if let failed = link.failed { throw Failure.setup(failed) }
                link.post(data)
            }, progress: { finished, total in
                status.text = "Vime eval: \(finished) of \(total)"
            }, emit: emit)
            link.finish(["finished": true, "knobs": knobs])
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

}

/// What the screen shows while the runner works.
struct ZhEvalStatusView: View {
    var body: some View {
        Text(verbatim: ZhEvalRunner.status.text).font(.headline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .padding().onAppear { ZhEvalRunner.start() }
    }
}
#endif
