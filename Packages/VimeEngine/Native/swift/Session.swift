import Foundation
import CVimeHost

public enum NativeShuangpin: String, CaseIterable, Sendable {
    case flypy, ziranma, mspy, sogou, abc, pyjj
}

public enum NativeDateFormat: String, Sendable { case chinese, hyphen, slash }
public enum NativeTimeFormat: String, Sendable { case colon, chinese }

public struct NativePreferences: OptionSet, Sendable {
    public let rawValue: Int32
    public init(rawValue: Int32) { self.rawValue = rawValue }

    public static let regionCN = Self(rawValue: Int32(VIME_PREF_REGION_CN))
    public static let asciiChineseSymbols = Self(rawValue: Int32(VIME_PREF_ASCII_CHINESE))
    public static let asciiJapaneseSymbols = Self(rawValue: Int32(VIME_PREF_ASCII_JAPANESE))
    public static let japaneseComma = Self(rawValue: Int32(VIME_PREF_JA_COMMA))
    public static let japanesePeriod = Self(rawValue: Int32(VIME_PREF_JA_PERIOD))
    public static let liveConversion = Self(rawValue: Int32(VIME_PREF_LIVE))
    public static let fullWidthSpace = Self(rawValue: Int32(VIME_PREF_WIDE_SPACE))
    public static let traditionalChinese = Self(rawValue: Int32(VIME_PREF_TRADITIONAL))
    public static let traditionalLayouts = Self(rawValue: Int32(VIME_PREF_TRADITIONAL_LAYOUTS))
    public static let taiwanTraditional = Self(rawValue: Int32(VIME_PREF_TAIWAN))
    public static let fuzzyRetroflex = Self(rawValue: Int32(VIME_PREF_RETROFLEX))
    public static let fuzzyNasal = Self(rawValue: Int32(VIME_PREF_NASAL))
    public static let fuzzyInitials = Self(rawValue: Int32(VIME_PREF_INITIALS))
    public static let spellingHints = Self(rawValue: Int32(VIME_PREF_SPELLING))
    public static let pinyinLookup = Self(rawValue: Int32(VIME_PREF_PINYIN_KANJI))
    public static let katakanaEnglish = Self(rawValue: Int32(VIME_PREF_KATAKANA))
    public static let koreanOnly = Self(rawValue: Int32(VIME_PREF_KOREAN_ONLY))
    public static let undoConversion = Self(rawValue: Int32(VIME_PREF_UNDO_CONVERSION))
    public static let phraseSuggestions = Self(rawValue: Int32(VIME_PREF_SUGGESTIONS))
    public static let disableJapaneseNumberForms = Self(rawValue: Int32(VIME_PREF_NO_JA_NUMBERS))
    public static let disableChineseRadicalLookup = Self(rawValue: Int32(VIME_PREF_NO_RADICAL))
}

/// Immutable copies for an off-session scorer. Costs are signed deltas in
/// candidate order. Only the owner may publish a result or freeze the list.
public struct NativeRanking: Sendable {
    public let language: String
    public let reading: String
    public let candidates: [String]
    public let mixedCorrections: UInt32
    public let revision: UInt64
}

public struct NativeFrame: Decodable, Sendable {
    public struct Edit: Decodable, Sendable {
        public let insert: String?
        public let delete: Int?
        public let `return`: Bool?
        public let move: Int?
    }

    public struct Candidate: Decodable, Sendable {
        public let text: String
        public let reading: String
        public let consumed: Int
        public let flags: UInt32
        public let selected: Bool?
        public let correction: Bool?
        public let suggestion: Bool?
        public let emoji: Bool?
        public let special: Bool?
        public let note: String?
        public let ruby: String?
        public let hint: String?
        public let originalReading: String?
        public let suggestedReading: String?
        public let correctionKind: String?
        public let correctedRoman: String?
        public let correctionOffset: Int?
        public let correctionLength: Int?
        public let correctionRomanUnit: Bool?
        public let correctionCost: Double?
        public let genuine: String?
        public let sentence: Bool?
        public let userPhrase: Bool?
        /// A Japanese suggestion that replaces this committed tail.
        public let replace: String?
        /// A sentence the client's model generated under the typed keys.
        public let generated: Bool?
        public let canSplit: Bool?
        public let forgetText: String?
    }

    public struct SpellingLookup: Decodable, Sendable {
        public struct Item: Decodable, Sendable {
            public let text: String
            public let genuine: String
            public let reading: String
            public let coversInput: Bool
            public let userPhrase: Bool
            public let sentence: Bool
        }
        public let spelling: String
        public let candidates: [Item]
    }

    public struct Catalogs: Decodable, Sendable {
        public struct Group: Decodable, Sendable {
            public let name: String
            public let items: [String]
        }
        public let symbols: [Group]
        public let kaomoji: [Group]
        public let emoji: [Group]
        public let tones: [String: [String]]
        public let symbolVariants: [String: [String]]
    }
    public let catalogs: Catalogs?
    public struct Keys: Decodable, Sendable {
        public let hints: [String: String]?
        public let semicolon: Bool?
        public let roots: [String: String]?
        public let bopomofo: [[String]]?
        public let korean: [String: [String]]?
    }
    public let keys: Keys?
    public let swipes: [String: String]?
    public let holds: [String: [String]]?
    public let comma: String?
    public let period: String?
    public let deleteTaken: String?
    public let expression: String?
    public let result: String?
    public let equation: String?
    public let status: Int32
    public let edits: [Edit]
    public let language: String
    public let chineseLayout: String
    public let traditional: Bool
    public let strip: Bool
    public let mode: String?
    public let space: String?
    public let enter: String?
    public let prolonged: String?
    public let compositionSymbols: [String]?
    public let composing: Bool
    public let preedit: String
    public let composition: String?
    public let raw: String?
    public let openRaw: String?
    public let chosen: String?
    public let caret: Int
    public let revision: UInt64
    public let candidates: [Candidate]
    public let spellings: [SpellingLookup]?
    public let syllables: [String]
    public let correctedSyllables: [String]?
    public let syllable: String?
    public let lockedSyllables: String?
    public let range: String?
    public let convertsNumbers: Bool?
    public let numberForms: [String]?
    public let characters: [String]?
    public let reading: String?
    public let results: [String]?
    public let completions: [String]?
    public let emoji: [String]?
    public let contraction: String?
    public let rankCount: Int?
    /// Decoder order for rankFinish. The displayed list can include extra rows.
    public let rankCandidates: [String]?
    public let rankReading: String?
    public let rankMixedCorrections: UInt32?
    public let learningRevision: UInt64?
    public let forget: String?
    public let reconvert: String?
    public let suppressEnglish: Bool?
    public let imported: Int?
    public let skipped: Int?
    /// nextWordScores: Japanese words the user chose after this sentence, and
    /// the user's evidence for listed and remembered words, in score units.
    public struct NextWordScore: Decodable, Sendable {
        public let text: String
        public let score: Double
    }
    public let remembered: [String]?
    public let scores: [NextWordScore]?
    public var selectedRange: NSRange { NSRange(location: caret, length: 0) }
}

/// Keep a session on one serial executor. All returned values own their text.
/// Apply edits in order, then replace the marked text and its selected range.
public final class NativeSession {
    public enum Failure: Error { case dictionary, request, invalidText, stale, engine(Int32) }
    private let host: OpaquePointer

    public init(dictionary: URL, privateCache: URL? = nil, personalStore: URL? = nil) throws {
        guard dictionary.isFileURL, privateCache?.isFileURL != false, personalStore?.isFileURL != false,
              let handle = vime_host_open_with_store(dictionary.path, privateCache?.path, personalStore?.path) else {
            throw Failure.dictionary
        }
        host = handle
    }

    deinit { vime_host_close(host) }

    public func send(_ command: String, value: Int32 = 0, extra: Int32 = 0,
                     text: String = "", revision: UInt64 = 0) throws -> NativeFrame {
        guard !command.utf8.contains(0), !text.utf8.contains(0) else { throw Failure.invalidText }
        guard let json = vime_host_send(host, command, value, extra, text, revision) else {
            throw Failure.request
        }
        let frame = try JSONDecoder().decode(NativeFrame.self, from: Data(bytes: json, count: strlen(json)))
        if frame.status == 5 { throw Failure.stale }
        guard frame.status == 0 else { throw Failure.engine(frame.status) }
        return frame
    }

    public func configure(_ preferences: NativePreferences) throws -> NativeFrame {
        try send("configure", value: preferences.rawValue)
    }

    /// A nil offset follows the system time zone, including daylight saving changes.
    public func setCalendarFormat(date: NativeDateFormat, time: NativeTimeFormat,
                                  offsetSeconds: Int32? = nil) throws -> NativeFrame {
        try send("calendarFormat", value: offsetSeconds ?? 0, extra: offsetSeconds == nil ? 0 : 1,
                 text: date.rawValue + "/" + time.rawValue)
    }

    public func setShuangpin(_ scheme: NativeShuangpin?) throws -> NativeFrame {
        try send("shuangpinScheme", text: scheme?.rawValue ?? "")
    }

    /// Each field starts private. Opt in only after examining its input traits.
    public func startInput(allowLearning: Bool = false) throws -> NativeFrame {
        let frame = try send("startInput")
        return allowLearning ? try send("privateInput", value: 0) : frame
    }

    /// Acknowledge an applied selection once, with a persistent unique event ID.
    public func acknowledge(_ frame: NativeFrame, eventID: UInt64) throws -> NativeFrame {
        guard let revision = frame.learningRevision else { throw Failure.stale }
        return try send("acknowledge", text: String(eventID), revision: revision)
    }

    /// Report the editor's result once. A failed or stale acknowledgement
    /// concerns learning only and must not cause a retry of the text edit.
    public func didApply(_ frame: NativeFrame, accepted: Bool,
                         eventID: @autoclosure () -> UInt64) throws {
        guard !frame.edits.isEmpty, let revision = frame.learningRevision else { return }
        if accepted {
            _ = try acknowledge(frame, eventID: eventID())
        } else {
            _ = try send("rejectLearning", revision: revision)
        }
    }

    /// No work is submitted for a private field, unsupported layout, or
    /// a caret inside the composition. A stale frame never starts a batch.
    public func beginRanking(_ frame: NativeFrame, budgetMicroseconds: Int32) throws -> NativeRanking? {
        guard frame.revision != 0 else { return nil }
        do {
            let current = try send("rankBegin", value: budgetMicroseconds, revision: frame.revision)
            guard let count = current.rankCount, (2...8).contains(count),
                  let words = current.rankCandidates, words.count == count else { throw Failure.request }
            return NativeRanking(language: current.language, reading: current.rankReading ?? "",
                                 candidates: words, mixedCorrections: current.rankMixedCorrections ?? 0,
                                 revision: current.revision)
        } catch Failure.engine(4), Failure.engine(7) {
            return nil
        } catch Failure.stale {
            return nil
        }
    }

    public func finishRanking(_ batch: NativeRanking, costs: [Int32]) throws -> NativeFrame? {
        guard costs.count == batch.candidates.count else { throw Failure.request }
        do {
            return try send("rankFinish", text: costs.map(String.init).joined(separator: ","),
                            revision: batch.revision)
        } catch Failure.stale {
            return nil
        }
    }

    public func freezeRanking(_ frame: NativeFrame) throws {
        if frame.revision != 0 { _ = try send("rankFreeze", revision: frame.revision) }
    }

    /// For hosts whose serial owner is the main actor. A model with mutable
    /// state should serialize score calls on its own actor.
    @MainActor
    public func rerank(_ frame: NativeFrame, budgetMicroseconds: Int32,
                       score: @escaping @Sendable (NativeRanking) async throws -> [Int32]) async throws -> NativeFrame? {
        try Task.checkCancellation()
        guard let job = try beginRanking(frame, budgetMicroseconds: budgetMicroseconds) else { return nil }
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try await score(job)
        }
        let costs = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
        try Task.checkCancellation()
        return try finishRanking(job, costs: costs)
    }

    public func select(_ index: Int, in frame: NativeFrame) throws -> NativeFrame {
        guard frame.candidates.indices.contains(index), frame.revision != 0 else { throw Failure.stale }
        return try send("select", value: Int32(index), revision: frame.revision)
    }

    public func moveCaret(toPreeditOffset offset: Int) throws -> NativeFrame {
        try send("moveCaret", value: Int32(clamping: offset))
    }
}
