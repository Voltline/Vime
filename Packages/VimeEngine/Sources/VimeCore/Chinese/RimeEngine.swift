import CRime
import Foundation
import Synchronization

public nonisolated struct RimeCandidate: Sendable, Equatable {
    public let text: String
    let comment: String?
    /// The text before the simplifier: simplified even while traditional
    /// characters show.
    var genuine: String
    /// Converts the whole input, not only its first syllables.
    var coversInput = true
    /// Learned from earlier input.
    var userPhrase = false
    /// Several dictionary words joined, not one entry.
    var sentence = false
    /// Rime's ranking score; higher is likelier.
    var quality = 0.0
    /// A nine-key word typed by its initials, shown at a fixed place.
    var initials = false

    init(text: String, comment: String?, genuine: String? = nil, coversInput: Bool = true, userPhrase: Bool = false,
         sentence: Bool = false, quality: Double = 0) {
        self.text = text
        self.comment = comment
        self.genuine = genuine ?? text
        self.coversInput = coversInput
        self.userPhrase = userPhrase
        self.sentence = sentence
        self.quality = quality
    }
}

/// A dictionary word that the text so far begins: `text` is what follows.
nonisolated struct RimeContinuation: Sendable, Equatable {
    let text: String
    /// Simplified, as the dictionary has it.
    let genuine: String
    /// Rime's syllable code for `genuine`, to continue from it in turn.
    let code: String
}

/// What the engine shows after a command. `commit` is text for the host; the
/// engine hands it out once.
public nonisolated struct RimeState: Sendable, Equatable {
    var input = ""
    public var preedit = ""
    public var commit: String?
    /// The last dictionary word of `commit` (simplified) and its syllable
    /// code, when the commit ended with one.
    var commitWord: String?
    var commitCode: String?
    public var candidates: [RimeCandidate] = []
    /// Where the caret stands in `input`, nil at its end (as it is unless
    /// moved by `setCaret`). The candidates then cover the input before it.
    var caret: Int?
    /// Time the engine spent on the command, including a cold start.
    public var duration: Duration = .zero

    public var isComposing: Bool { !input.isEmpty }

    public init() {}

    init(input: String = "", preedit: String = "", commit: String? = nil, commitWord: String? = nil,
         commitCode: String? = nil, candidates: [RimeCandidate] = [], caret: Int? = nil, duration: Duration = .zero) {
        self.input = input
        self.preedit = preedit
        self.commit = commit
        self.commitWord = commitWord
        self.commitCode = commitCode
        self.candidates = candidates
        self.caret = caret
        self.duration = duration
    }
}

/// librime for Chinese input. Rime keeps state, so every command runs on one
/// serial queue in the order it was sent; none is skipped for a newer one.
/// One engine owns one Rime session; Rime itself starts once per process.
public nonisolated final class RimeEngine: @unchecked Sendable {
    public enum Command: Sendable, Equatable {
        /// A key the user pressed, which only a showing keyboard sends.
        var isKeystroke: Bool {
            switch self {
            case .type, .backspace, .select, .space, .commitInput, .commitComposition, .setCaret: true
            default: false
            }
        }
        /// Letters, an apostrophe as a syllable break.
        case type(String)
        case backspace
        /// Index into the whole candidate list.
        case select(Int)
        /// Selects the highlighted candidate, as Space does.
        case space
        /// Commits the raw input, as Return does.
        case commitInput
        /// Commits the whole composition with its current selections.
        case commitComposition
        case setInput(String)
        /// Moves the caret to this offset in the input; the input's length
        /// or more puts it back at the end. Keys and BackSpace then act there.
        case setCaret(Int)
        case clear
        /// Ends Rime's learning transaction, so it is written now and a later
        /// BackSpace cannot take it back.
        case finishLearning
        /// How many candidates later states carry.
        case setCandidateLimit(Int)
        /// Traditional characters through the schema's simplifier; an open
        /// composition is looked up again so its candidates follow.
        case setTraditional(Bool)
        /// Taiwan forms and words for traditional (`taiwanForms`).
        case setTaiwanForms(Bool)
        /// Fuzzy pinyin, through the schema built for these groups; an open
        /// composition is looked up again.
        case setFuzzy(FuzzyPinyin)
        /// A schema for another layout in place of pinyin (nine-key, 双拼),
        /// or nil for pinyin; fuzzy pinyin then does not apply. An open
        /// composition is dropped.
        case setLayoutSchema(String?)
        /// Replaces the input with `input` and selects its candidate whose
        /// simplified text is `text`; nothing changes when there is none.
        case selectSpelling(input: String, text: String)
    }

    static let candidateLimit = 60
    static let nineKeySchema = "vime_t9"
    public static var bundledData: URL? { Bundle.keyboardResources.url(forResource: "RimeData", withExtension: "bundle") }

    private static let startLock = NSLock()
    /// Whether Rime may learn a commit. Tests put their own list in its place.
    nonisolated(unsafe) static var allowsLearning: (String) -> Bool = {
        LearningExclusionPolicy.allowsLearning($0, active: LearningExclusionPolicy.isActive())
    }
    nonisolated(unsafe) private static var startedUserDirectory: URL?
    /// The learned-word changes this process merged last.
    nonisolated(unsafe) private static var appliedLearnedWords: String??
    /// Bumped when Rime restarts or its sessions close, which ends every session.
    nonisolated(unsafe) private static var startCount = 0
    /// Engines alive in this process, so their sessions close together.
    /// Touched only on `queue`.
    nonisolated(unsafe) private static let engines = NSHashTable<RimeEngine>.weakObjects()

    /// Shared by every engine: Rime's sessions live in one process-wide table,
    /// so an old engine destroying its session must not race a new one.
    private static let queue = DispatchQueue(label: "com.Voltline.Vime.Rime", qos: .userInitiated)
    /// Keys sent and not yet run: merging the app's changes before a start
    /// stops when one is waiting, so the key is not held up.
    private static let keystrokesWaiting = Atomic<Int>(0)
    private var queue: DispatchQueue { Self.queue }
    private let data: URL
    let permitsLearning: Bool
    private let userDirectory: URL
    private let resetRequests: KeyboardLearningResetRequests
    /// Changes the app left for the learned words, merged before Rime opens them.
    private let learnedWords: ChineseLearnedWords?
    // Touched only on `queue`.
    private var session: VimeRimeSession = 0
    private var sessionStart = 0
    private var limit = RimeEngine.candidateLimit
    /// Set again on every new session, which starts with options off.
    private var traditional = false
    /// Traditional in Taiwan forms and words (s2twp) where the schema has
    /// them (its `taiwan` simplifier); set again like `traditional`.
    private var taiwanForms = false
    /// Selected again on every new session, which starts with vime_pinyin.
    private var fuzzy = FuzzyPinyin()
    /// Selected again on every new session in place of the pinyin schema.
    private var layoutSchema: String?
    /// Active schema's `simplifier/opencc_config` (e.g. "s2t.json"), or its
    /// `taiwan/opencc_config` ("s2twp.json") in the Taiwan style, updated on
    /// `queue` whenever a schema or the style changes; readable from any thread.
    private let openCCConfigLock = NSLock()
    private var cachedOpenCCConfig: String?
    var activeOpenCCConfig: String? {
        openCCConfigLock.lock(); defer { openCCConfigLock.unlock() }
        return cachedOpenCCConfig
    }
    /// The config continuations turn traditional by: the schema's own when it
    /// turns simplified text traditional, else s2t (仓颉 and 速成 tables).
    private var continuationOpenCCConfig: String? {
        guard traditional else { return nil }
        if let config = activeOpenCCConfig, config.hasPrefix("s2") { return config }
        return "s2t.json"
    }
    /// Converts `text` using the given OpenCC config under the bundled data's
    /// `opencc/` directory, with or without a running engine (the editing
    /// panel converts in any language); nil if conversion fails. Safe off `queue`.
    public static func convertOpenCC(_ text: String, config: String) -> String? {
        _ = openCCData
        guard let raw = vime_rime_opencc_convert(config, text) else { return nil }
        defer { vime_rime_string_free(raw) }
        return String(cString: raw)
    }
    private static let openCCData: Void = bundledData.map { vime_rime_opencc_set_shared_data($0.path) } ?? ()
    /// Rime's index for each candidate the last state shows; a negative
    /// entry, -1 - k, is the k-th of `abbreviations` instead.
    private var shown: [Int] = []
    /// Nine-key words typed by their initials (`NineKeyPinyin.abbreviationSpelling`):
    /// the spelling that finds them and their texts, shown among Rime's own.
    private var abbreviations: (spelling: String, texts: [String])?
    /// Initial-typed words shown at most, and the place the first takes.
    static let abbreviationLimit = 5
    static let abbreviationPlace = 1
    /// The earliest place of an English word whose keys are 双拼 syllables.
    static let shuangpinEnglishPlace = 3
    /// The split spelling of a lone vowel-led syllable (PinyinVowelSplit)
    /// and the candidates it added after Rime's own, by their text.
    private var split: (spelling: String, texts: [String])?
    /// A second session for looking up other spellings, so the one being
    /// typed keeps its composition and selections.
    private var lookupSession: VimeRimeSession = 0
    private var lookupStart = 0
    /// The lookup session's schema and simplifier option, set when they change.
    private var lookupOptions: (schema: String, traditional: Bool, taiwan: Bool)?
    /// Set when `closeUserDictionaries` ended this engine's session, with the
    /// composition then, which the next session takes up.
    private var reopens = false
    /// Set when the user dictionaries close for the background and cleared
    /// when the keyboard shows again. Meanwhile only a key the user pressed
    /// opens them: a late command (a clear, a setting) must not, or the
    /// suspended extension holds the LevelDB lock and iOS kills it.
    /// Touched only on `queue`.
    nonisolated(unsafe) private static var heldClosed = false
    /// A merge stopped for a key: the rest waits until the keyboard has
    /// hidden, so Rime does not restart between keys.
    nonisolated(unsafe) private static var learnedWordsWaitForHide = false
    private var closedInput: String?

    /// `userDirectory` holds the user dictionary. The first engine in a
    /// process decides it; Rime cannot switch directories while running.
    /// A pending request in `resetRequests`, or in its `chinese` requests,
    /// deletes what was learned there.
    public convenience init(data: URL, userDirectory: URL) {
        self.init(data: data, userDirectory: userDirectory, resetRequests: KeyboardLearningResetRequests())
    }

    init(data: URL, userDirectory: URL, resetRequests: KeyboardLearningResetRequests = KeyboardLearningResetRequests(),
         learnedWords: ChineseLearnedWords? = nil, permitsLearning: Bool = true) {
        self.permitsLearning = permitsLearning
        self.learnedWords = learnedWords
        self.data = data
        self.userDirectory = userDirectory
        self.resetRequests = resetRequests
        Self.queue.async { [weak self] in
            if let self { Self.engines.add(self) }
        }
    }

    deinit {
        let primary = session, primaryStart = sessionStart
        let lookup = lookupSession, secondaryStart = lookupStart
        // Sessions of an earlier start are gone, and a new one may reuse their ids.
        if primary != 0 || lookup != 0 {
            queue.async {
                if primary != 0, primaryStart == Self.currentStart { vime_rime_destroy_session(primary) }
                if lookup != 0, lookup != primary, secondaryStart == Self.currentStart { vime_rime_destroy_session(lookup) }
            }
        }
    }

    /// Ends every session in the process, so Rime writes what it learned and
    /// closes the user dictionaries. Their LevelDB locks sit in the App Group,
    /// and iOS kills a suspended extension holding one (0xdead10cc). The next
    /// command opens them again, typing an open composition back in. Waits for
    /// the commands sent before; call it off the engine's queue.
    public static func closeUserDictionaries() {
        queue.sync {
            startLock.lock(); defer { startLock.unlock() }
            guard startedUserDirectory != nil else { return }
            for engine in engines.allObjects { engine.sessionsWillClose(start: startCount) }
            vime_rime_destroy_all_sessions()
            startCount += 1
            heldClosed = true
            learnedWordsWaitForHide = false
        }
    }

    /// Opens the sessions closed by `closeUserDictionaries` again ahead of
    /// the next key.
    public static func reopenUserDictionaries() {
        queue.async {
            heldClosed = false
            for engine in engines.allObjects where engine.reopens { _ = engine.prepare(checkingReset: false) }
        }
    }

    /// Whether Rime has a user dictionary open, as far as this process can
    /// tell: opening the database a second time fails while it is open.
    static func userDictionaryIsOpen(_ name: String = ChineseLearnedWords.dictionary) -> Bool {
        queue.sync {
            guard let directory = startedUserDirectory else { return false }
            return isOpen(name, in: directory)
        }
    }

    /// The user directory of the running Rime, which the first engine decided.
    static var runningUserDirectory: URL? { queue.sync { startedUserDirectory } }

    private static func isOpen(_ name: String, in directory: URL) -> Bool {
        let database = directory.appendingPathComponent(name + ".userdb", isDirectory: true)
        guard FileManager.default.fileExists(atPath: database.path) else { return false }
        let text = FileManager.default.temporaryDirectory.appendingPathComponent("RimeOpenCheck-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: text) }
        return vime_rime_userdb_export(database.path, name, text.path) < 0
    }

    private func sessionsWillClose(start: Int) {
        guard session != 0, sessionStart == start else { return }
        reopens = true
        closedInput = currentInput()
        session = 0
        lookupSession = 0
        lookupOptions = nil
    }

    /// Runs `command` after every command sent before it and reports the
    /// state on the main queue.
    public func send(_ command: Command, completion: @escaping @Sendable (RimeState) -> Void) {
        Self.willSend(command)
        queue.async { [self] in
            Self.willRun(command)
            let state = run(command)
            DispatchQueue.main.async { completion(state) }
        }
    }

    /// Runs `command` after every command sent before it and hands the state
    /// to `deliver` on the engine's queue, in command order.
    func submit(_ command: Command, deliver: @escaping @Sendable (RimeState) -> Void) {
        Self.willSend(command)
        queue.async { [self] in
            Self.willRun(command)
            deliver(run(command))
        }
    }

    /// Runs `command` after every command sent before it and waits.
    func sendAndWait(_ command: Command) -> RimeState {
        Self.willSend(command)
        return queue.sync {
            Self.willRun(command)
            return run(command)
        }
    }

    private static func willSend(_ command: Command) {
        if command.isKeystroke { keystrokesWaiting.add(1, ordering: .relaxed) }
    }

    private static func willRun(_ command: Command) {
        if command.isKeystroke { keystrokesWaiting.subtract(1, ordering: .relaxed) }
    }

    /// Dictionary words beginning with `word` read as `code` (from a state or
    /// an earlier continuation), likeliest first; handed to `deliver` on the
    /// main queue after every command sent before.
    func continuations(of word: String, code: String, limit: Int,
                       deliver: @escaping @Sendable ([RimeContinuation]) -> Void) {
        queue.async { [self] in
            let found = continuations(word, code: code, limit: limit)
            DispatchQueue.main.async { deliver(found) }
        }
    }

    func continuationsAndWait(of word: String, code: String, limit: Int) -> [RimeContinuation] {
        queue.sync { continuations(word, code: code, limit: limit) }
    }

    private func continuations(_ word: String, code: String, limit: Int) -> [RimeContinuation] {
        // Arriving after the dictionaries closed for the background, it must not open them.
        guard !reopens, !(Self.heldClosed && session == 0), prepare(checkingReset: false) else { return [] }
        // The 粤拼 table is traditional already: its text turns Hong Kong or
        // simplified here, as the schema's filters turn its candidates.
        let traditionalTable = layoutSchema == Jyutping.shared.schema
        var raw = vime_rime_continuations(session, word, code, Int32(limit), traditionalTable ? nil : continuationOpenCCConfig)
        defer { vime_rime_continuations_free(&raw) }
        let config = traditional ? "t2hk.json" : "t2s.json"
        return (0..<Int(raw.count)).map { index in
            let item = raw.items[index]
            var text = String(cString: item.text)
            if traditionalTable { text = Self.convertOpenCC(text, config: config) ?? text }
            return RimeContinuation(text: text, genuine: String(cString: item.genuine),
                                    code: String(cString: item.code))
        }
    }

    /// Looks each spelling up in a second session and hands its candidates to
    /// `deliver` on the main queue. One spelling runs per turn on the queue,
    /// so keys sent meanwhile wait for at most one lookup; once `isCancelled`
    /// returns true the rest are skipped and nothing is delivered.
    func lookUp(_ spellings: [String], limit: Int, nineKey: Bool = false, isCancelled: @escaping @Sendable () -> Bool,
                deliver: @escaping @Sendable ([(spelling: String, candidates: [RimeCandidate])]) -> Void) {
        @Sendable func step(_ index: Int, _ found: [(spelling: String, candidates: [RimeCandidate])]) {
            queue.async { [self] in
                guard !isCancelled() else { return }
                guard index < spellings.count else {
                    if lookupSession != 0 { vime_rime_clear(lookupSession) }
                    DispatchQueue.main.async { deliver(found) }
                    return
                }
                step(index + 1, found + [(spellings[index], lookUp(spellings[index], limit: limit, nineKey: nineKey))])
            }
        }
        step(0, [])
    }

    /// The second session, on the pinyin schema whatever the typing session's
    /// is (nine-key digits: on the nine-key one), with its options; false
    /// when it cannot be made.
    private func prepareLookupSession(nineKey: Bool = false) -> Bool {
        guard !reopens, !(Self.heldClosed && session == 0), prepare(checkingReset: false) else { return false }
        if lookupSession == 0 || lookupStart != sessionStart {
            lookupSession = vime_rime_create_session()
            lookupStart = sessionStart
            lookupOptions = nil
            guard lookupSession != 0 else { return false }
        }
        // Follows the typing session's schema and options.
        let schema = nineKey ? Self.nineKeySchema : fuzzy.schema
        if lookupOptions?.schema != schema || lookupOptions?.traditional != traditional || lookupOptions?.taiwan != taiwanForms {
            if !vime_rime_select_schema(lookupSession, schema) {
                guard !nineKey else { lookupOptions = nil; return false }
                _ = vime_rime_select_schema(lookupSession, "vime_pinyin")
            }
            setScriptOptions(lookupSession)
            lookupOptions = (schema, traditional, taiwanForms)
        }
        return true
    }

    /// Phrases continuing `word` in the pinyin dictionary, found from its
    /// characters' readings: for words typed by 仓颉, 速成 or 五笔, whose codes
    /// are no pinyin. The word is simplified first (仓颉 and 速成 tables are
    /// traditional, and 五笔 shows traditional while it is on); text turns
    /// traditional while `traditional` is on.
    func textContinuations(of word: String, limit: Int,
                           deliver: @escaping @Sendable ([RimeContinuation]) -> Void) {
        queue.async { [self] in
            var found: [RimeContinuation] = []
            if prepareLookupSession() {
                let word = Self.convertOpenCC(word, config: "t2s.json") ?? word
                let taiwan = taiwanForms ? Self.openCCConfig(lookupSession, nameSpace: "taiwan") : nil
                let config = traditional ? taiwan ?? "s2t.json" : nil
                var raw = vime_rime_text_continuations(lookupSession, word, Int32(limit), config)
                found = (0..<Int(raw.count)).map { index in
                    let item = raw.items[index]
                    return RimeContinuation(text: String(cString: item.text), genuine: String(cString: item.genuine),
                                            code: String(cString: item.code))
                }
                vime_rime_continuations_free(&raw)
            }
            DispatchQueue.main.async { deliver(found) }
        }
    }

    private func lookUp(_ spelling: String, limit: Int, nineKey: Bool = false) -> [RimeCandidate] {
        guard prepareLookupSession(nineKey: nineKey) else { return [] }
        _ = vime_rime_set_input(lookupSession, spelling)
        let (state, _) = Self.snapshot(lookupSession, limit: limit)
        return state.candidates
    }

    private func run(_ command: Command) -> RimeState {
        let clock = ContinuousClock()
        let start = clock.now
        if Self.heldClosed, session == 0 || sessionStart != Self.currentStart, !command.isKeystroke {
            holdWhileClosed(command)
            return RimeState(duration: clock.now - start)
        }
        // The keyboard clears on every show, a cheap moment to look for a reset.
        guard prepare(checkingReset: command == .clear) else { return RimeState(duration: clock.now - start) }
        // The filter is process-wide, but Rime executes these commands on one
        // serial queue. Scope it to this session's command, including queued
        // commits that arrive after the user has already changed fields.
        if !permitsLearning { vime_rime_set_learning_filter { _ in false } }
        defer { if !permitsLearning { Self.installLearningFilter() } }
        switch command {
        case .type(let text):
            let wubi = layoutSchema == ChineseShapeLayout.wubiSchema
            for scalar in text.unicodeScalars where scalar.isASCII {
                // 五笔 has four codes at most: the next letter commits the first
                // candidate of a full code (顶字), then starts the next character.
                if wubi, ("a"..."z").contains(scalar) {
                    _ = vime_rime_commit_full_code(session, 4, "abcdefghijklmnopqrstuvwxy")
                }
                _ = vime_rime_process_key(session, Int32(scalar.value), 0)
            }
        case .backspace: _ = vime_rime_process_key(session, 0xFF08, 0)
        case .select(let index):
            if shown.indices.contains(index) { select(shown: shown[index]) }
            else if index >= shown.count { selectSplit(index - shown.count) }
        case .space:
            // A hidden first candidate is not what Space should take.
            if let first = shown.first, first != 0, vime_rime_is_composing(session) {
                select(shown: first)
            } else {
                _ = vime_rime_process_key(session, 0x20, 0)
            }
        case .commitInput: _ = vime_rime_process_key(session, 0xFF0D, 0)
        case .commitComposition: _ = vime_rime_commit_composition(session)
        case .setInput(let input): _ = vime_rime_set_input(session, input)
        case .setCaret(let position): vime_rime_set_caret(session, max(0, position))
        case .clear: vime_rime_clear(session)
        case .finishLearning:
            // Escape outside a composition is unhandled, which closes the transaction.
            if !vime_rime_is_composing(session) { _ = vime_rime_process_key(session, 0xFF1B, 0) }
        case .setCandidateLimit(let value): limit = max(1, value)
        case .setTraditional(let value):
            traditional = value
            setScriptOptions(session)
            lookUpAgain(currentInput())
        case .setTaiwanForms(let value):
            taiwanForms = value
            setScriptOptions(session)
            refreshActiveOpenCCConfig()
            lookUpAgain(currentInput())
        case .selectSpelling(let input, let text):
            let original = currentInput()
            _ = vime_rime_set_input(session, input)
            let found = snapshot().candidates.firstIndex { $0.genuine == text && $0.coversInput }
            if let found { _ = vime_rime_select_candidate(session, shown[found]) }
            else if let original { _ = vime_rime_set_input(session, original) }
        case .setFuzzy(let value):
            guard value != fuzzy else { break }
            let input = currentInput()
            fuzzy = value
            // A new schema starts with options off and nothing typed.
            selectSchema()
            lookUpAgain(input)
        case .setLayoutSchema(let value):
            guard value != layoutSchema else { break }
            layoutSchema = value
            selectSchema()
        }
        var state = snapshot()
        state.duration = clock.now - start
        return state
    }

    private func prepare(checkingReset: Bool) -> Bool {
        if session != 0, !checkingReset, sessionStart == Self.currentStart { return true }
        let checking = session == 0 || checkingReset
        guard let started = Self.start(data: data, userDirectory: userDirectory,
                                       resetRequests: checking ? resetRequests : nil,
                                       learnedWords: checking ? learnedWords : nil) else { return false }
        if session != 0, sessionStart == started { return true }
        session = vime_rime_create_session()
        sessionStart = started
        if lookupStart != started {
            lookupSession = 0
            lookupOptions = nil
        }
        guard session != 0 else { return false }
        selectSchema()
        if let input = closedInput { _ = vime_rime_set_input(session, input) }
        reopens = false
        closedInput = nil
        return true
    }

    /// What a command that may not open the dictionaries leaves for the
    /// session that opens them next.
    private func holdWhileClosed(_ command: Command) {
        switch command {
        case .clear: closedInput = nil
        case .setInput(let input): closedInput = input.isEmpty ? nil : input
        case .setCandidateLimit(let value): limit = max(1, value)
        case .setTraditional(let value): traditional = value
        case .setTaiwanForms(let value): taiwanForms = value
        case .setFuzzy(let value): fuzzy = value
        case .setLayoutSchema(let value):
            if value != layoutSchema { layoutSchema = value; closedInput = nil }
        case .type, .backspace, .select, .space, .commitInput, .commitComposition, .finishLearning, .selectSpelling, .setCaret: break
        }
    }

    private func selectSchema() {
        // A missing layout schema (older data) leaves pinyin.
        if let layoutSchema, !vime_rime_select_schema(session, layoutSchema) { self.layoutSchema = nil }
        if layoutSchema != nil {
            setScriptOptions(session)
            refreshActiveOpenCCConfig()
            return
        }
        // A missing fuzzy schema (older data) leaves the plain one.
        if !fuzzy.isEmpty, !vime_rime_select_schema(session, fuzzy.schema) { fuzzy = [] }
        if fuzzy.isEmpty { _ = vime_rime_select_schema(session, FuzzyPinyin().schema) }
        setScriptOptions(session)
        refreshActiveOpenCCConfig()
    }

    private func refreshActiveOpenCCConfig() {
        let taiwan = taiwanForms ? Self.openCCConfig(session, nameSpace: "taiwan") : nil
        let config = taiwan ?? Self.openCCConfig(session, nameSpace: "simplifier")
        openCCConfigLock.lock()
        cachedOpenCCConfig = config
        openCCConfigLock.unlock()
    }

    /// The schema's `<nameSpace>/opencc_config`, or nil.
    private static func openCCConfig(_ session: VimeRimeSession, nameSpace: String) -> String? {
        guard let raw = vime_rime_schema_opencc_config(session, nameSpace) else { return nil }
        defer { vime_rime_string_free(raw) }
        return String(cString: raw)
    }

    /// Simplified schemas turn traditional through `traditionalization`, or
    /// `traditionalization_tw` in the Taiwan style where they have it; the
    /// traditional 仓颉 and 速成 tables turn simplified through `simplification`.
    private func setScriptOptions(_ session: VimeRimeSession) {
        let taiwan = taiwanForms && Self.openCCConfig(session, nameSpace: "taiwan") != nil
        vime_rime_set_option(session, "traditionalization", traditional && !taiwan)
        vime_rime_set_option(session, "traditionalization_tw", traditional && taiwan)
        vime_rime_set_option(session, "simplification", !traditional)
    }

    private func currentInput() -> String? {
        guard vime_rime_is_composing(session) else { return nil }
        var raw = vime_rime_snapshot(session, 0)
        defer { vime_rime_snapshot_free(&raw) }
        return raw.input.map { String(cString: $0) }
    }

    private func lookUpAgain(_ input: String?) {
        guard let input else { return }
        let caret = Self.snapshot(session, limit: 0).0.caret
        _ = vime_rime_set_input(session, input)
        if let caret { vime_rime_set_caret(session, caret) }
    }

    private static var currentStart: Int {
        startLock.lock(); defer { startLock.unlock() }
        return startCount
    }

    /// Starts Rime unless it runs, first carrying out a pending reset of the
    /// user dictionary. Returns the start the sessions belong to.
    private static func start(data: URL, userDirectory: URL, resetRequests: KeyboardLearningResetRequests?,
                              learnedWords: ChineseLearnedWords? = nil) -> Int? {
        startLock.lock(); defer { startLock.unlock() }
        let store = "rime." + userDirectory.lastPathComponent
        // A reset of every language or of Chinese alone.
        let resets = [resetRequests, resetRequests?.chinese].compactMap { requests in
            requests.flatMap { requests in requests.pendingID(for: store).map { (requests, $0) } }
        }
        let revision = learnedWords?.revision
        let changes = learnedWords != nil && revision != appliedLearnedWords && !learnedWordsWaitForHide
        if startedUserDirectory != nil, resets.isEmpty, !changes { return startCount }
        if startedUserDirectory != nil {
            vime_rime_stop()
            startedUserDirectory = nil
        }
        if !resets.isEmpty {
            // A failed deletion leaves the requests for a later try.
            if deleteUserDictionaries(in: userDirectory) {
                for (requests, id) in resets { requests.complete(id, for: store) }
            }
        }
        if let learnedWords, changes {
            // A large import merges over several starts if keys keep coming.
            if learnedWords.applyPending(shouldStop: { keystrokesWaiting.load(ordering: .relaxed) > 0 }) {
                appliedLearnedWords = revision
            } else {
                learnedWordsWaitForHide = true
            }
        }
        try? FileManager.default.createDirectory(at: userDirectory, withIntermediateDirectories: true)
        guard vime_rime_start(data.path, userDirectory.path) else { return nil }
        installLearningFilter()
        startedUserDirectory = userDirectory
        startCount += 1
        return startCount
    }

    private static func installLearningFilter() {
        vime_rime_set_learning_filter { text in
            guard let text else { return true }
            return RimeEngine.allowsLearning(String(cString: text))
        }
    }

    private static func deleteUserDictionaries(in directory: URL) -> Bool {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: directory.path) else { return true }
        var deleted = true
        for name in names where name.hasSuffix(".userdb") || name.hasSuffix(".userdb.txt") {
            do { try files.removeItem(at: directory.appendingPathComponent(name)) } catch { deleted = false }
        }
        return deleted
    }

    private func snapshot() -> RimeState {
        var (state, shown) = Self.snapshot(session, limit: limit)
        self.shown = shown
        split = nil
        abbreviations = nil
        // With the caret inside the input the candidates are Rime's own for
        // the part before it; the extras read the whole input.
        guard state.caret == nil else { return state }
        addAbbreviations(to: &state)
        placeShuangpinEnglish(in: &state)
        // Rime drops a split that leaves letters no syllable starts (e + i)
        // or reads more weakly (e + n), so ei or en alone list only their
        // few own characters; what the shorter syllable starts follows them.
        if layoutSchema == nil, state.candidates.count < limit, state.preedit == state.input,
           let spelling = PinyinVowelSplit.spelling(for: state.input) {
            var seen = Set(state.candidates.map(\.text))
            let extra = lookUp(spelling, limit: limit - state.candidates.count).filter { seen.insert($0.text).inserted }
            if !extra.isEmpty {
                split = (spelling, extra.map(\.genuine))
                state.candidates += extra.map { var candidate = $0; candidate.coversInput = false; return candidate }
            }
        }
        return state
    }

    /// Chooses a `shown` entry: Rime's own candidate, or an initial-typed
    /// word, chosen under the spelling that found it.
    private func select(shown entry: Int) {
        guard entry < 0 else { _ = vime_rime_select_candidate(session, entry); return }
        guard let abbreviations, abbreviations.texts.indices.contains(-1 - entry) else { return }
        let text = abbreviations.texts[-1 - entry]
        let original = currentInput()
        _ = vime_rime_set_input(session, abbreviations.spelling)
        let (state, found) = Self.snapshot(session, limit: limit)
        if let index = state.candidates.firstIndex(where: { $0.genuine == text && $0.coversInput }) {
            _ = vime_rime_select_candidate(session, found[index])
        } else if let original {
            _ = vime_rime_set_input(session, original)
        }
    }

    /// Nine-key words typed by their initials, put after Rime's first
    /// candidate. They keep that place: the model reorders the rest around
    /// them, so the whole-syllable readings rank as they would without them.
    private func addAbbreviations(to state: inout RimeState) {
        guard layoutSchema == Self.nineKeySchema,
              let spelling = NineKeyPinyin.abbreviationSpelling(of: state.input),
              let original = currentInput() else { return }
        _ = vime_rime_set_input(session, spelling)
        let (found, _) = Self.snapshot(session, limit: 12)
        _ = vime_rime_set_input(session, original)
        let place = min(Self.abbreviationPlace, state.candidates.count)
        var seen = Set(state.candidates.prefix(place).map(\.genuine))
        let words = found.candidates.filter {
            $0.coversInput && $0.genuine.unicodeScalars.filter(\.properties.isIdeographic).count == state.input.count
                && seen.insert($0.genuine).inserted
        }.prefix(Self.abbreviationLimit)
        guard !words.isEmpty else { return }
        var texts: [String] = []
        var moved: [(RimeCandidate, Int)] = []
        for word in words {
            // One Rime already lists further down moves up with its own index.
            var word = word
            word.initials = true
            if let index = state.candidates.indices.dropFirst(place).first(where: { state.candidates[$0].genuine == word.genuine }) {
                state.candidates.remove(at: index)
                moved.append((word, shown.remove(at: index)))
            } else {
                moved.append((word, -1 - texts.count))
                texts.append(word.genuine)
            }
        }
        if !texts.isEmpty { abbreviations = (spelling, texts) }
        state.candidates.insert(contentsOf: moved.map(\.0), at: place)
        shown.insert(contentsOf: moved.map(\.1), at: place)
    }

    /// English words in 双拼, ranked by weights set for full pinyin: almost
    /// every key pair is a 双拼 syllable, so they lead only when the keys
    /// spell none (github), and otherwise come no earlier than
    /// `shuangpinEnglishPlace`, after the Chinese the keys spell.
    private func placeShuangpinEnglish(in state: inout RimeState) {
        guard let layoutSchema, let scheme = ShuangpinScheme.allCases.first(where: { $0.schema == layoutSchema }) else { return }
        let english = state.candidates.indices.filter { index in
            let candidate = state.candidates[index]
            return candidate.coversInput && !candidate.genuine.isEmpty
                && candidate.genuine.unicodeScalars.allSatisfy { $0.isASCII && !$0.properties.isWhitespace }
        }
        guard !english.isEmpty else { return }
        let keys = state.input.filter { $0 != "'" }.lowercased()
        let place = scheme.syllables(ofKeys: keys) == nil ? 0 : Self.shuangpinEnglishPlace
        guard english.contains(where: { $0 < place }) || place == 0 else { return }
        let moved = english.map { (state.candidates[$0], shown[$0]) }
        for index in english.reversed() {
            state.candidates.remove(at: index)
            shown.remove(at: index)
        }
        let at = min(place, state.candidates.count)
        state.candidates.insert(contentsOf: moved.map(\.0), at: at)
        shown.insert(contentsOf: moved.map(\.1), at: at)
    }

    /// Spells the input as `split` and chooses its candidate `text` there.
    private func selectSplit(_ index: Int) {
        guard let split, split.texts.indices.contains(index) else { return }
        let original = currentInput()
        _ = vime_rime_set_input(session, split.spelling)
        let (state, shown) = Self.snapshot(session, limit: limit)
        if let found = state.candidates.firstIndex(where: { $0.genuine == split.texts[index] }) {
            _ = vime_rime_select_candidate(session, shown[found])
        } else if let original {
            _ = vime_rime_set_input(session, original)
        }
    }

    /// The session's state and Rime's index for each candidate it shows.
    private static func snapshot(_ session: VimeRimeSession, limit: Int) -> (RimeState, [Int]) {
        var raw = vime_rime_snapshot(session, Int32(limit))
        defer { vime_rime_snapshot_free(&raw) }
        func string(_ pointer: UnsafeMutablePointer<CChar>?) -> String? { pointer.map { String(cString: $0) } }
        let preedit = string(raw.preedit) ?? ""
        let syllables = syllableCount(preedit)
        var shown: [Int] = []
        var candidates: [RimeCandidate] = []
        for index in 0..<Int(raw.candidateCount) {
            let candidate = raw.candidates[index]
            let text = string(candidate.text) ?? ""
            if candidate.completion, !completionFits(text, syllables: syllables) { continue }
            shown.append(index)
            candidates.append(RimeCandidate(text: text, comment: string(candidate.comment), genuine: string(candidate.genuine),
                                            coversInput: candidate.coversInput, userPhrase: candidate.userPhrase,
                                            sentence: candidate.sentence, quality: candidate.quality))
        }
        return (RimeState(input: string(raw.input) ?? "", preedit: preedit, commit: string(raw.commit),
                          commitWord: string(raw.commitWord), commitCode: string(raw.commitCode),
                          candidates: candidates, caret: caret(raw)), shown)
    }

    /// The caret's offset in the input when it is not at the end. The input is
    /// ASCII keys, so Rime's byte offset is a character offset.
    private static func caret(_ raw: VimeRimeSnapshot) -> Int? {
        guard let input = raw.input else { return nil }
        let length = strlen(input)
        return raw.inputCaret >= 0 && Int(raw.inputCaret) < length ? Int(raw.inputCaret) : nil
    }

    /// Syllables still being typed: Rime separates them with spaces, and text
    /// already chosen has no letters.
    static func syllableCount(_ preedit: String) -> Int {
        preedit.split(whereSeparator: { $0 == " " || $0 == "'" })
            .filter { $0.unicodeScalars.contains { ("a"..."z").contains($0) || ("A"..."Z").contains($0) } }.count
    }

    /// Completion may add up to two characters to the syllables typed. Longer
    /// phrases sharing only the first letters are seldom what was meant.
    static func completionFits(_ text: String, syllables: Int) -> Bool {
        guard syllables > 0 else { return true }
        let hanzi = text.unicodeScalars.filter { $0.properties.isIdeographic }.count
        return hanzi <= syllables + 2
    }
}
