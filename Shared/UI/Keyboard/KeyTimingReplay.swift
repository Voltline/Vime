import UIKit
import VimeCore

/// Dev builds only: the keyboard types a fixed script into the host field by
/// running its own keys' actions at a set cadence, so `KeyTimingRecorder`
/// measures the real pipeline (session, Rime, model, candidates, drawing)
/// without anyone typing. Only finding the key under a finger is skipped.
///
/// Scripts/key_timing.py writes the request into the App Group and launches
/// the app's replay host (`--key-timing-replay`); the keyboard starts when it
/// appears there and writes a done file when it is through.
enum KeyTimingReplay {
    struct Request: Codable {
        let runID: String
        /// "fullPinyin", "nineKey" or "romaji" (Japanese); the sentences are
        /// already in that layout's keys.
        let layout: String
        let cadenceMs: Int
        /// Wait after a sentence's last key before space commits it.
        let pauseMs: Int
        let sentences: [String]
        /// Text already in the host field, for keys typed after some.
        var context: String?

        enum CodingKeys: String, CodingKey {
            case runID = "run_id", layout, cadenceMs = "cadence_ms", pauseMs = "pause_ms", sentences, context
        }
    }

    static var requestURL: URL? { KeyTimingRecorder.directory?.appendingPathComponent("replay-request.json") }
    static func doneURL(runID: String) -> URL? {
        KeyTimingRecorder.directory?.appendingPathComponent("replay-done-\(runID).json")
    }

    /// The layout name for Japanese romaji runs.
    static let romaji = "romaji"

    static func pendingRequest() -> Request? {
        guard KeyTimingRecorder.available, let url = requestURL, let data = try? Data(contentsOf: url),
              let request = try? JSONDecoder().decode(Request.self, from: data),
              let done = doneURL(runID: request.runID), !FileManager.default.fileExists(atPath: done.path)
        else { return nil }
        return request
    }

    static func finish(_ request: Request, typed: Int, missing: Int, lateP50: Double = 0, lateP99: Double = 0,
                       error: String? = nil) {
        guard let url = doneURL(runID: request.runID) else { return }
        var result: [String: Any] = ["run_id": request.runID, "typed": typed, "missing_keys": missing,
                                     "late_p50_ms": (lateP50 * 10).rounded() / 10, "late_p99_ms": (lateP99 * 10).rounded() / 10]
        if let error { result["error"] = error }
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
        if let request = requestURL { try? FileManager.default.removeItem(at: request) }
    }
}

@MainActor
private final class ReplayCounts {
    var typed = 0
    var missing = 0
    /// How late each key fired against its schedule, ms.
    var late: [Double] = []
    var index = 0
}

extension KeyboardView {
    /// Starts a pending replay once the keyboard has settled in the host.
    func startKeyTimingReplayIfRequested() {
        guard let request = KeyTimingReplay.pendingRequest(), !KeyTimingRecorder.shared.isReplaying else { return }
        KeyTimingRecorder.shared.isReplaying = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            let expected: KeyboardInputLanguage = request.layout == KeyTimingReplay.romaji ? .japanese : .chinese
            guard self.session.inputTraits.language == expected else {
                KeyTimingRecorder.shared.isReplaying = false
                KeyTimingReplay.finish(request, typed: 0, missing: 0, error: "the keyboard is not typing \(expected.rawValue)")
                return
            }
            KeyTimingRecorder.shared.beginReplay(runID: request.runID, cadenceMs: request.cadenceMs)
            self.replay(request)
        }
    }

    private enum ReplayStep: Sendable { case key(String), space }

    private func replay(_ request: KeyTimingReplay.Request) {
        // Every key at its own time from the start, as a steady typist would:
        // a busy main thread delays the next key as it would a touch.
        var plan: [(at: TimeInterval, step: ReplayStep)] = []
        var at: TimeInterval = 0
        let cadence = Double(request.cadenceMs) / 1000
        for sentence in request.sentences {
            for character in sentence {
                plan.append((at, .key(String(character))))
                at += cadence
            }
            at += Double(request.pauseMs) / 1000
            plan.append((at, .space))
            at += 0.6
        }
        // One strict timer, set for the next key each time: timers set far
        // ahead get coalesced and fire keys in bursts.
        let steps = plan
        let start = DispatchTime.now().uptimeNanoseconds
        let counts = ReplayCounts()
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        @Sendable func schedule(_ index: Int) {
            timer.schedule(deadline: DispatchTime(uptimeNanoseconds: start + UInt64(steps[index].at * 1e9)),
                           leeway: .nanoseconds(0))
        }
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.window != nil else { timer.cancel(); return }
                let index = counts.index
                let entry = steps[index]
                let lateMs = (Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 - entry.at) * 1000
                counts.late.append(lateMs)
                switch entry.step {
                case .key(let value):
                    let identifier = request.layout == "nineKey" ? "vime.nineKey.\(value)" : "vime.key.\(value)"
                    if let key = self.replayKey(identifier) { key.action?(); counts.typed += 1 } else { counts.missing += 1 }
                case .space:
                    // Clears the sentence instead of committing it: a commit
                    // teaches Rime and the personal ranking the corpus, so
                    // later runs would differ from earlier ones.
                    self.session.invalidateLearningFeedback()
                    self.session.reset(preservingContext: false)
                    self.apply([.insert("")])
                    counts.typed += 1
                }
                counts.index += 1
                if counts.index < steps.count { schedule(counts.index); return }
                timer.cancel()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    KeyTimingRecorder.shared.endReplay()
                    let late = counts.late.sorted()
                    KeyTimingReplay.finish(request, typed: counts.typed, missing: counts.missing,
                                           lateP50: late[late.count / 2], lateP99: late[Int(Double(late.count - 1) * 0.99)])
                }
            }
        }
        schedule(0)
        timer.resume()
    }

    private func replayKey(_ identifier: String) -> KeyboardKey? {
        var stack: [UIView] = [self]
        while let view = stack.popLast() {
            if let key = view as? KeyboardKey, key.accessibilityIdentifier == identifier, !key.isHidden { return key }
            stack.append(contentsOf: view.subviews)
        }
        return nil
    }
}
