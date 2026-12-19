import UIKit
import VimeCore

/// Per-key, end-to-end timing in the real keyboard, for dev builds installed
/// by Scripts/install_device.sh. Off until turned on in About. Each key that
/// ends with candidates on screen becomes one JSON line: how long each stage
/// took, the layout, counts and how warm the process was. Never what is
/// typed. Scripts/key_timing.py pulls and summarises the lines.
///
/// Stage times come from the engine's `KeyboardPerformance` spans, matched
/// to the key by time: from the key's input (`typedAt`) to its candidates
/// becoming choosable, plus the next frame for when they reach the screen.
@MainActor
final class KeyTimingRecorder {
    static let shared = KeyTimingRecorder()
    /// App Group defaults key the About page toggles.
    nonisolated static let enabledKey = "vime.diagnostics.keyTiming"
    nonisolated static let directoryName = "KeyTiming"

    nonisolated static var available: Bool {
        #if VIME_DEVICE_BUILD
        true
        #else
        false
        #endif
    }

    /// The App Group folder the lines go to; Library/Caches so the device
    /// tools can copy it off the phone.
    nonisolated static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup)?
            .appendingPathComponent("Library/Caches/\(directoryName)", isDirectory: true)
    }

    /// Spans from any thread, kept briefly until a key claims them.
    private final class Spans: @unchecked Sendable {
        struct Span { let stage: KeyboardPerformance.Stage; let start: TimeInterval; let end: TimeInterval }
        private let lock = NSLock()
        private var values: [Span] = []
        func append(_ stage: KeyboardPerformance.Stage, _ start: TimeInterval, _ end: TimeInterval) {
            lock.lock(); defer { lock.unlock() }
            if values.count >= 1_024 { values.removeFirst(512) }
            values.append(Span(stage: stage, start: start, end: end))
        }
        /// Spans that ended in `from...to`, and drops everything that ended before `to`.
        func take(from: TimeInterval, to: TimeInterval) -> [Span] {
            lock.lock(); defer { lock.unlock() }
            let taken = values.filter { $0.end >= from && $0.end <= to }
            values.removeAll { $0.end <= to }
            return taken
        }
    }

    private let spans = Spans()
    private(set) var isRecording = false
    /// Set while `KeyTimingReplay` types; its keys carry the run's id and cadence.
    var isReplaying = false
    private var replay: (runID: String, cadenceMs: Int)?
    private var showingStartedAt: TimeInterval = 0
    private var keysInShowing = 0
    private var lastKeyAt: TimeInterval = 0
    private var pending: [(fields: [String: Any], typedAt: TimeInterval)] = []
    private var displayLink: CADisplayLink?
    private var lines: [Data] = []
    private var lastFlushAt: TimeInterval = 0
    private let started = Date()

    /// Called as the keyboard appears: follows the About toggle.
    func beginShowing() {
        let wanted = Self.available && (KeyboardPreferences.sharedStore()?.bool(forKey: Self.enabledKey) ?? false)
        if wanted != isRecording {
            isRecording = wanted
            if wanted {
                let spans = self.spans
                KeyboardPerformance.setSpanSink { stage, start, end in spans.append(stage, start, end) }
                KeyboardPerformance.configure(enabled: true, reset: true)
            } else {
                KeyboardPerformance.configure(enabled: false, reset: true)
                KeyboardPerformance.setSpanSink(nil)
            }
        }
        showingStartedAt = ProcessInfo.processInfo.systemUptime
        keysInShowing = 0
        lastKeyAt = 0
    }

    func beginReplay(runID: String, cadenceMs: Int) {
        replay = (runID, cadenceMs)
        if !isRecording {
            isRecording = true
            let spans = self.spans
            KeyboardPerformance.setSpanSink { stage, start, end in spans.append(stage, start, end) }
            KeyboardPerformance.configure(enabled: true, reset: true)
        }
    }

    func endReplay() {
        replay = nil
        isReplaying = false
        flush()
    }

    func endShowing() {
        guard isRecording else { return }
        flush()
    }

    /// The candidates of the key typed at `typedAt` can now be chosen.
    func candidatesInteractive(typedAt: TimeInterval, keyboard: KeyboardView) {
        guard isRecording else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // A key's spans start at most a touch before its input.
        let taken = spans.take(from: typedAt - 0.25, to: now)
        func ms(_ seconds: TimeInterval) -> Double { (seconds * 10_000).rounded() / 10 }
        func last(_ stage: KeyboardPerformance.Stage) -> Spans.Span? {
            taken.last { $0.stage == stage && $0.start >= typedAt - 0.001 }
        }

        keysInShowing += 1
        var fields: [String: Any] = [
            "interactive_ms": ms(now - typedAt),
            "key_in_showing": keysInShowing,
            "since_showing_s": ms(typedAt - showingStartedAt) / 1000,
            "since_last_key_ms": lastKeyAt > 0 ? ms(typedAt - lastKeyAt) : -1,
            "language": "\(keyboard.session.inputTraits.language)",
            "layout": layoutName(keyboard),
            "input_length": keyboard.session.raw.count,
            "candidates": keyboard.stripButtons.count,
        ]
        lastKeyAt = typedAt
        if let replay {
            fields["run_id"] = replay.runID
            fields["cadence_ms"] = replay.cadenceMs
        }
        if let age = KeyboardHostPadding.currentProcessAge() { fields["process_age_s"] = (age * 10).rounded() / 10 }
        // Finger lifted to the key reaching the session.
        if let touch = taken.last(where: { $0.stage == .touchUpToType && abs($0.end - typedAt) < 0.05 }) {
            fields["touch_to_input_ms"] = ms(max(0, typedAt - touch.start))
        }
        if let marked = last(.typeToMarked) { fields["input_to_marked_ms"] = ms(marked.end - typedAt) }
        // Chinese: Rime's list arrives when the model wait starts.
        if let ranking = last(.chineseRankingWait) {
            fields["rime_ms"] = ms(ranking.start - typedAt)
            fields["model_wait_ms"] = ms(ranking.end - ranking.start)
        }
        // Japanese: the converter and its queues.
        if let compute = last(.candidateCompute) { fields["convert_ms"] = ms(compute.end - compute.start) }
        if let wait = last(.candidateQueueWait) { fields["convert_queue_ms"] = ms(wait.end - wait.start) }
        if let scoring = last(.lmCandidateScoring) { fields["model_score_ms"] = ms(scoring.end - scoring.start) }
        if let wait = last(.modelQueueWait) { fields["model_queue_ms"] = ms(wait.end - wait.start) }
        if let publish = last(.candidatePublication) { fields["publish_ms"] = ms(publish.end - publish.start) }
        if let ui = last(.candidateUIUpdate) { fields["ui_update_ms"] = ms(ui.end - ui.start) }
        fields["model_used"] = taken.contains { $0.stage == .candidateModelUsed && $0.start >= typedAt }
        fields["model_reordered"] = taken.contains { $0.stage == .candidateModelOrderChanged && $0.start >= typedAt }
        fields["cancelled_before"] = taken.filter { $0.stage == .candidateRequestCancelled }.count

        pending.append((fields, typedAt))
        if displayLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(frameShown(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    /// The first frame after the candidates' layout: when they reach the screen.
    @objc private func frameShown(_ link: CADisplayLink) {
        link.invalidate()
        displayLink = nil
        // The link's times are on the media clock; convert them to systemUptime,
        // which typedAt uses. The callback runs once the frame with the
        // candidates is committed; targetTimestamp is when that frame shows.
        let uptime = ProcessInfo.processInfo.systemUptime
        let shownAt = link.targetTimestamp - CACurrentMediaTime() + uptime
        for var entry in pending {
            entry.fields["frame_callback_ms"] = ((uptime - entry.typedAt) * 10_000).rounded() / 10
            entry.fields["on_screen_ms"] = ((shownAt - entry.typedAt) * 10_000).rounded() / 10
            entry.fields["t"] = Int(Date().timeIntervalSince1970)
            if let data = try? JSONSerialization.data(withJSONObject: entry.fields, options: [.sortedKeys]) {
                lines.append(data)
            }
        }
        pending.removeAll()
        let now = ProcessInfo.processInfo.systemUptime
        if lines.count >= 50 || now - lastFlushAt > 10 { flush() }
    }

    private func layoutName(_ keyboard: KeyboardView) -> String {
        switch keyboard.session.inputTraits.language {
        case .chinese: keyboard.usesChineseNineKey ? "nineKey" : "\(keyboard.preferences.chineseLayout)"
        case .japanese: keyboard.usesKanaLayout ? "kana" : "romaji"
        default: "default"
        }
    }

    /// Appends the lines to today's file for this process.
    private func flush() {
        lastFlushAt = ProcessInfo.processInfo.systemUptime
        guard !lines.isEmpty, let directory = Self.directory else { return }
        let batch = lines
        lines.removeAll()
        let day = ISO8601DateFormatter.string(from: started, timeZone: .current, formatOptions: [.withFullDate])
        let file = directory.appendingPathComponent("keys-\(day)-\(getpid()).jsonl")
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var data = Data()
            for line in batch { data.append(line); data.append(0x0A) }
            if let handle = try? FileHandle(forWritingTo: file) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: file)
            }
        }
    }
}
