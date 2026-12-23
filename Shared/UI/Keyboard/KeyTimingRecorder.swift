import UIKit
import VimeCore

/// Per-key, end-to-end timing in the real keyboard, for dev builds installed
/// by Scripts/install_device.sh. On only while a replay runs. Each key that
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
    /// App Group defaults key `KeyTimingReplayHost` sets for a replay.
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

    /// Called as the keyboard appears: follows the replay's setting.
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
        let taken = spans.take(from: lastKeyAt > 0 ? min(lastKeyAt, typedAt - 0.25) : typedAt - 0.25, to: now)
        let previousKeyAt = lastKeyAt
        // Earlier keys that never became current: one line each, with why.
        let superseded: [KeyboardPerformance.Stage: String] = [.chineseSupersededAwaitingRime: "awaitingRime",
            .chineseSupersededAwaitingModel: "awaitingModel", .chineseSupersededOther: "other"]
        for span in taken where superseded[span.stage] != nil && span.end <= typedAt + 0.001 && span.end > lastKeyAt {
            skipped(typedAt: span.start, reason: superseded[span.stage]!, waitedMs: (span.end - span.start) * 1000)
        }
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
        // Chinese: rime_ms split into the key's own command on Rime's serial
        // queue (waiting, running), the hop back to main, and main-thread work
        // before ranking; plus what held the queue while the key waited.
        if let ranking = last(.chineseRankingWait),
           let wait = taken.first(where: { $0.stage == .rimeQueueWait && $0.start >= typedAt - 0.001 }) {
            fields["rime_queue_ms"] = ms(wait.end - wait.start)
            func overlap(_ stage: KeyboardPerformance.Stage) -> Double {
                ms(taken.filter { $0.stage == stage }.reduce(0) {
                    $0 + max(0, min($1.end, wait.end) - max($1.start, wait.start))
                })
            }
            fields["queue_lookup_ms"] = overlap(.rimeLookupStep)
            fields["queue_continuation_ms"] = overlap(.rimeContinuations)
            fields["queue_command_ms"] = overlap(.rimeCommand)
            fields["queue_schema_switch_ms"] = overlap(.rimeLookupSchemaSwitch)
            let blocking = taken.filter { $0.stage == .rimeLookupStep && $0.end > wait.start && $0.start < wait.end }
            fields["queue_lookup_steps"] = blocking.count
            fields["longest_lookup_step_ms"] = ms(blocking.map { $0.end - $0.start }.max() ?? 0)
            if let run = taken.first(where: { $0.stage == .rimeCommand && $0.start >= wait.end - 0.0005 }) {
                fields["rime_run_ms"] = ms(run.end - run.start)
                if let hop = taken.first(where: { $0.stage == .rimeMainHop && $0.start >= run.end - 0.0005 }) {
                    fields["rime_hop_ms"] = ms(hop.end - hop.start)
                    fields["rime_main_ms"] = ms(ranking.start - hop.end)
                }
            }
            for (stage, key) in [(KeyboardPerformance.Stage.chineseReceive, "receive_ms"),
                                 (.chineseSuggestionRequest, "suggestion_request_ms"),
                                 (.chineseRoundPreparation, "round_preparation_ms")] {
                if let span = taken.last(where: { $0.stage == stage && $0.end <= ranking.start + 0.0005 && $0.start >= wait.end }) {
                    fields[key] = ms(span.end - span.start)
                }
            }
        }
        // Chinese: what the previous key's sentence generation came to before this key.
        if previousKeyAt > 0 {
            let between = taken.filter { $0.end > previousKeyAt && $0.end <= typedAt }
            fields["prev_generation_runs"] = between.filter { $0.stage == .chineseModelGeneration }.count
            fields["prev_generation"] = between.contains { $0.stage == .chineseGenerationLeads } ? "leads"
                : between.contains { $0.stage == .chineseGenerationShown } ? "shown" : "none"
        }
        // Chinese: why the list showed without the model, if it did.
        let skips: [KeyboardPerformance.Stage: String] = [
            .chineseModelSkipSameList: "sameList", .chineseModelSkipRadical: "radical",
            .chineseModelSkipCaret: "caret", .chineseModelSkipCold: "cold",
            .chineseModelSkipNoSentence: "noSentence", .chineseModelSkipFirstUserPhrase: "firstUserPhrase",
            .chineseModelSkipFirstPartial: "firstPartial", .chineseModelSkipFirstOther: "firstOther",
            .chineseModelSkipFewCandidates: "fewCandidates", .chineseModelSkipMixedOnly: "mixedOnly"]
        if let skip = taken.last(where: { skips[$0.stage] != nil && $0.start >= typedAt - 0.001 }) {
            fields["model_skip"] = skips[skip.stage]
        }
        // Chinese: what shared the model window with this key's scoring.
        if let ranking = last(.chineseRankingWait) {
            if let wait = taken.first(where: { $0.stage == .chineseScoringQueueWait && $0.start >= ranking.start - 0.001 }) {
                fields["scoring_queue_ms"] = ms(wait.end - wait.start)
            }
            func during(_ stage: KeyboardPerformance.Stage) -> Double {
                ms(taken.filter { $0.stage == stage }.reduce(0) {
                    $0 + max(0, min($1.end, ranking.end) - max($1.start, ranking.start))
                })
            }
            fields["model_generation_ms"] = during(.chineseModelGeneration)
            fields["model_correction_ms"] = during(.chineseModelCorrection)
            fields["rime_lookup_parallel_ms"] = during(.rimeLookupStep)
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

    /// A key whose candidates were published but not measured, and why.
    func skipped(typedAt: TimeInterval, reason: String, waitedMs: Double? = nil) {
        guard isRecording else { return }
        var fields: [String: Any] = ["skipped": reason, "since_last_key_ms": -1,
                                     "input_length": 0, "t": Int(Date().timeIntervalSince1970)]
        if let waitedMs { fields["waited_ms"] = (waitedMs * 10).rounded() / 10 }
        if let replay { fields["run_id"] = replay.runID; fields["cadence_ms"] = replay.cadenceMs }
        if let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) { lines.append(data) }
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
