import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// The diagnostic log testers export and share by hand: one JSON Lines file
/// per process in the App Group, recording what the keyboard did and what it
/// cost (timings, memory, CPU, engine commands, errors), never what was
/// typed. Callers pass fixed names and numbers only: no text, no candidates,
/// no field contents. Nothing leaves the device unless the user shares it.
///
/// Off unless `vime.diagnosticLog` is on (KeyboardPreferences.diagnosticLog).
/// Lines are buffered in memory and appended off the main thread.
public nonisolated final class KeyboardDiagnosticLog: @unchecked Sendable {
    public enum Process: String, Sendable { case keyboard, app }

    /// Closed set, so nothing typed can become an event name.
    public enum Event: String, Sendable {
        case processStarted = "process_started"
        case viewDidLoad = "view_did_load", viewWillAppear = "view_will_appear"
        case viewDidAppear = "view_did_appear", viewWillDisappear = "view_will_disappear"
        case viewDidDisappear = "view_did_disappear"
        case memoryWarning = "memory_warning", memoryPressureHandled = "memory_pressure_handled"
        case previousProcessEndedWhileVisible = "previous_process_ended_while_visible"
        case engineOpened = "engine_opened", engineOpenFailed = "engine_open_failed"
        case engineFallback = "engine_fallback"
        case legacyLearningImported = "legacy_learning_imported"
        case sessionCreated = "session_created", sessionSwitched = "session_switched"
        case languageSwitched = "language_switched", layoutChanged = "layout_changed"
        case nativeCommandFailed = "native_command_failed"
        case modelLoaded = "model_loaded", modelReleased = "model_released"
        case fullAccessChanged = "full_access_changed"
        case logStarted = "log_started"
    }

    /// Where every process writes; the app exports the whole folder.
    public static var directory: URL? {
        if let directoryOverride { return directoryOverride }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup)?
            .appendingPathComponent("Vime/Diagnostics", isDirectory: true)
    }

    /// Tests write elsewhere.
    nonisolated(unsafe) static var directoryOverride: URL?

    /// Kept across all files: the oldest go first.
    static let totalLimit = 64 * 1_048_576
    /// A file this large is closed and a new part begins.
    static let fileLimit = 4 * 1_048_576

    // MARK: Entry points (no-ops while the log is off)

    /// Starts the log for this process if the setting is on. Safe to call
    /// more than once.
    public static func start(_ process: Process, header: [String: Any] = [:]) {
        lock.lock(); defer { lock.unlock() }
        guard shared == nil else { return }
        let store = KeyboardPreferences.sharedStore() ?? .standard
        guard store.object(forKey: "vime.diagnosticLog") as? Bool ?? true,
              let directory else { return }
        shared = KeyboardDiagnosticLog(process: process, directory: directory, header: header)
    }

    /// Stops the log at once (the setting was turned off).
    public static func stop() {
        lock.lock(); let log = shared; shared = nil; lock.unlock()
        log?.close()
    }

    public static var isActive: Bool { lock.lock(); defer { lock.unlock() }; return shared != nil }

    public static func record(_ event: Event, _ fields: [String: Double] = [:], tags: [String: String] = [:]) {
        current?.append(["t": "event", "name": event.rawValue], fields: fields, tags: tags)
    }

    /// Counts an occurrence under a fixed name (e.g. "select.index.0"),
    /// summed per window. Never pass text the user typed or chose.
    public static func count(_ name: String, by value: Int = 1) {
        current?.add(counter: name, value)
    }

    /// The keyboard became visible or hidden: samples run faster while shown.
    public static func setVisible(_ visible: Bool) { current?.updateVisibility(visible) }

    /// One native host command and how long it took; `status` is the host's
    /// non-zero status when it failed.
    /// The command is the host's command name, never its text argument.
    public static func nativeCommand(_ name: String, milliseconds: Double, status: Int32? = nil,
                                     candidates: Int? = nil) {
        guard let log = current else { return }
        log.addCommand(name, milliseconds, failed: status != nil, candidates: candidates)
        if let status {
            log.append(["t": "event", "name": Event.nativeCommandFailed.rawValue],
                       fields: ["status": Double(status)], tags: ["command": name])
        }
    }

    /// Writes what is buffered now (the keyboard is going away).
    public static func flush() {
        guard let log = current else { return }
        log.queue.sync { log.sampleAndFlush(final: false) }
    }

    // MARK: Files for export

    /// Every log file, oldest first, with the newest buffered lines written.
    public static func files() -> [URL] {
        flush()
        guard let directory,
              let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return [] }
        return urls.filter { $0.pathExtension == "jsonl" || $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    public static func totalSize() -> Int {
        files().reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// Deletes every file but the one this process is writing, which restarts.
    public static func clear() {
        let active = current?.file
        for url in files() where url != active { try? FileManager.default.removeItem(at: url) }
        current?.truncate()
    }

    // MARK: Implementation

    private static let lock = NSLock()
    nonisolated(unsafe) private static var shared: KeyboardDiagnosticLog?
    private static var current: KeyboardDiagnosticLog? { lock.lock(); defer { lock.unlock() }; return shared }

    private struct Stat {
        var count = 0, failures = 0, sum = 0.0, maximum = 0.0, candidates = 0
        var tail: [Double] = []
        mutating func add(_ value: Double) {
            count += 1; sum += value; maximum = max(maximum, value)
            if tail.count == 512 { tail.removeFirst() }
            tail.append(value)
        }
        var summary: [String: Double] {
            let sorted = tail.sorted()
            func percentile(_ p: Double) -> Double { sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))] }
            return ["count": Double(count), "failures": Double(failures), "meanMs": count == 0 ? 0 : sum / Double(count),
                    "p50Ms": percentile(0.5), "p95Ms": percentile(0.95), "p99Ms": percentile(0.99), "maxMs": maximum,
                    "meanCandidates": count == 0 ? 0 : Double(candidates) / Double(count)]
        }
    }

    let process: Process
    private let directory: URL
    private let queue = DispatchQueue(label: "com.Voltline.Vime.diagnosticLog", qos: .utility)
    private let state = NSLock()
    private let started = ProcessInfo.processInfo.systemUptime
    private let startedDate = Date()
    private let pid = getpid()
    private var part = 0
    private(set) var file: URL
    private var handle: FileHandle?
    private var written = 0
    private var buffer: [Data] = []
    private var counters: [String: Int] = [:]
    private var commands: [String: Stat] = [:]
    private var visible = false
    private var lastFlush = 0.0
    private var lastSample = 0.0
    private var lastCPU: (user: Double, system: Double)?
    private var timer: DispatchSourceTimer?
    private var marker: URL { directory.appendingPathComponent("visible-\(process.rawValue).json") }

    private init(process: Process, directory: URL, header: [String: Any]) {
        self.process = process
        self.directory = directory
        file = directory.appendingPathComponent(Self.fileName(process, startedDate, pid, part: 0))
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Self.trim(directory)
        KeyboardPerformance.configure(enabled: true, reset: true)
        var first = Self.environment(process)
        first.merge(header) { $1 }
        first["t"] = "header"
        append(first)
        // The last process left the keyboard visible: the system ended it
        // (most often for memory) without a disappear.
        if let data = try? Data(contentsOf: marker),
           let last = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           (last["pid"] as? Int).map({ $0 != Int(pid) }) ?? true {
            var fields: [String: Double] = [:]
            for (key, value) in last { if let number = value as? Double { fields[key] = number } }
            append(["t": "event", "name": Event.previousProcessEndedWhileVisible.rawValue], fields: fields)
            try? FileManager.default.removeItem(at: marker)
        }
        append(["t": "event", "name": Event.logStarted.rawValue])
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: .seconds(1), leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private static func fileName(_ process: Process, _ date: Date, _ pid: Int32, part: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(formatter.string(from: date))-\(process.rawValue)-\(pid)-\(part).jsonl"
    }

    /// Device and build facts, and the settings that change how typing works.
    private static func environment(_ process: Process) -> [String: Any] {
        var machine = [CChar](repeating: 0, count: 64)
        var size = machine.count
        sysctlbyname("hw.machine", &machine, &size, nil, 0)
        let info = Bundle.main.infoDictionary ?? [:]
        #if targetEnvironment(simulator)
        let environment = "simulator"
        #else
        let environment = "device"
        #endif
        let preferences = KeyboardPreferences(defaults: KeyboardPreferences.sharedStore() ?? .standard)
        let settings: [String: Any] = [
            "nativeEngine": preferences.nativeEngine, "inputLanguage": preferences.inputLanguage.rawValue,
            "japanese": preferences.japaneseInputEnabled, "chinese": preferences.chineseInputEnabled,
            "korean": preferences.koreanInputEnabled, "chineseLayout": preferences.chineseLayout.rawValue,
            "shuangpinScheme": preferences.shuangpinScheme.rawValue, "kanaLayout": preferences.kanaLayout,
            "koreanTenKey": preferences.koreanTenKey, "candidateRanking": preferences.candidateRanking.rawValue,
            "phraseSuggestions": preferences.phraseSuggestions, "chineseLanguageModel": preferences.chineseLanguageModel,
            "traditionalChinese": preferences.traditionalChinese, "liveConversion": preferences.liveConversion,
            "glideTyping": preferences.glideTyping, "englishCompletion": preferences.englishCompletion,
            "textReplacements": preferences.textReplacements, "heightFactor": preferences.heightFactor,
        ]
        let memory = ProcessInfo.processInfo.physicalMemory
        return ["format": "vime_diagnostic_log", "schema": 1, "process": process.rawValue,
                "bundle": Bundle.main.bundleIdentifier ?? "", "version": info["CFBundleShortVersionString"] as? String ?? "",
                "build": info["CFBundleVersion"] as? String ?? "", "os": ProcessInfo.processInfo.operatingSystemVersionString,
                "machine": String(cString: machine), "environment": environment,
                "deviceMemoryMiB": Double(memory) / 1_048_576, "cores": ProcessInfo.processInfo.activeProcessorCount,
                "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled,
                "thermal": ProcessInfo.processInfo.thermalState.rawValue,
                "startedUTC": ISO8601DateFormatter().string(from: Date()), "settings": settings]
    }

    /// Keeps the folder under the total limit, oldest files first.
    private static func trim(_ directory: URL) {
        let keys: [URLResourceKey] = [.fileSizeKey]
        guard var urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)
        else { return }
        urls = urls.filter { $0.pathExtension == "jsonl" || $0.pathExtension == "json" }
            .filter { !$0.lastPathComponent.hasPrefix("visible-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var total = urls.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: Set(keys)).fileSize) ?? 0) }
        for url in urls where total > totalLimit - fileLimit {
            total -= (try? url.resourceValues(forKeys: Set(keys)).fileSize) ?? 0
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func seconds() -> Double { ProcessInfo.processInfo.systemUptime - started }

    private func append(_ object: [String: Any], fields: [String: Double] = [:], tags: [String: String] = [:]) {
        var line = object
        line["s"] = (seconds() * 1000).rounded() / 1000
        for (key, value) in fields { line[key] = value }
        for (key, value) in tags { line[key] = value }
        guard JSONSerialization.isValidJSONObject(line),
              var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        state.lock(); buffer.append(data); state.unlock()
    }

    private func add(counter: String, _ value: Int) {
        state.lock(); counters[counter, default: 0] += value; state.unlock()
    }

    private func addCommand(_ name: String, _ milliseconds: Double, failed: Bool, candidates: Int?) {
        state.lock()
        commands[name, default: Stat()].add(milliseconds)
        if failed { commands[name]?.failures += 1 }
        if let candidates { commands[name]?.candidates += candidates }
        state.unlock()
    }

    private func updateVisibility(_ shown: Bool) {
        state.lock(); let changed = visible != shown; visible = shown; state.unlock()
        guard changed else { return }
        if shown {
            writeMarker()
        } else {
            try? FileManager.default.removeItem(at: marker)
            queue.async { [weak self] in self?.sampleAndFlush(final: false) }
        }
    }

    /// Every second while visible, every fifteen while hidden: a memory and
    /// CPU sample; every ten seconds (or on hiding) the timing window.
    private func tick() {
        state.lock(); let shown = visible; state.unlock()
        let now = seconds()
        guard now - lastSample >= (shown ? 1 : 15) else { return }
        sample(visible: shown)
        if shown { writeMarker() }
        if now - lastFlush >= 10 { sampleAndFlush(final: false, sampled: true) }
    }

    private func sample(visible shown: Bool) {
        lastSample = seconds()
        var fields = Self.memory()
        if let cpu = Self.cpu() {
            fields["cpuUser"] = cpu.user
            fields["cpuSystem"] = cpu.system
            if let lastCPU {
                fields["cpuDelta"] = (cpu.user - lastCPU.user) + (cpu.system - lastCPU.system)
            }
            lastCPU = cpu
        }
        fields["visible"] = shown ? 1 : 0
        fields["thermal"] = Double(ProcessInfo.processInfo.thermalState.rawValue)
        append(["t": "sample"], fields: fields)
    }

    fileprivate func sampleAndFlush(final: Bool, sampled: Bool = false) {
        if !sampled { state.lock(); let shown = visible; state.unlock(); sample(visible: shown) }
        let timing = KeyboardPerformance.takeWindowReport()
        state.lock()
        let window = commands.mapValues(\.summary)
        let counted = counters
        commands = [:]
        counters = [:]
        state.unlock()
        if !timing.isEmpty || !window.isEmpty || !counted.isEmpty {
            var line: [String: Any] = ["t": "timing", "from": lastFlush, "stages": timing, "native": window]
            line["counters"] = counted
            append(line)
        }
        lastFlush = seconds()
        write()
    }

    private func write() {
        state.lock(); let lines = buffer; buffer = []; state.unlock()
        guard !lines.isEmpty else { return }
        for data in lines {
            if written + data.count > Self.fileLimit { roll() }
            if handle == nil {
                if !FileManager.default.fileExists(atPath: file.path) {
                    FileManager.default.createFile(atPath: file.path, contents: nil)
                }
                handle = try? FileHandle(forWritingTo: file)
                _ = try? handle?.seekToEnd()
            }
            guard let handle else { return }
            do { try handle.write(contentsOf: data); written += data.count } catch { return }
        }
    }

    private func roll() {
        try? handle?.close()
        handle = nil
        part += 1
        written = 0
        file = directory.appendingPathComponent(Self.fileName(process, startedDate, pid, part: part))
        Self.trim(directory)
    }

    fileprivate func truncate() {
        queue.sync {
            try? handle?.close()
            handle = nil
            written = 0
            try? FileManager.default.removeItem(at: file)
            append(Self.environment(process).merging(["t": "header"]) { $1 })
        }
    }

    fileprivate func close() {
        timer?.cancel()
        queue.sync { sampleAndFlush(final: true) }
        try? handle?.close()
        try? FileManager.default.removeItem(at: marker)
    }

    private func writeMarker() {
        var last = Self.memory()
        last["pid"] = Double(pid)
        last["visibleAt"] = seconds()
        if let data = try? JSONSerialization.data(withJSONObject: last) { try? data.write(to: marker, options: .atomic) }
    }

    /// Footprint as the system's memory limit counts it, its peak, and what
    /// is left before that limit.
    public static func memory() -> [String: Double] {
        var result: [String: Double] = [:]
        #if canImport(Darwin) && !os(Android)
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let capacity = Int(count)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if status == KERN_SUCCESS {
            result["footprintMiB"] = Double(info.phys_footprint) / 1_048_576
            result["peakMiB"] = Double(info.ledger_phys_footprint_peak) / 1_048_576
            result["residentMiB"] = Double(info.resident_size) / 1_048_576
            result["compressedMiB"] = Double(info.compressed) / 1_048_576
        }
        #endif
        let available = ProcessMemory.available()
        if available != Int.max { result["availableMiB"] = Double(available) / 1_048_576 }
        return result
    }

    private static func cpu() -> (user: Double, system: Double)? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        return (Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000,
                Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000)
    }
}
