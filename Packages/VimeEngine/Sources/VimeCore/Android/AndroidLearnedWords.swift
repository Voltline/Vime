#if os(Android)
import Foundation

/// These operations run on the App's serial I/O dispatcher, not on the IME
/// thread. Use the same stores and pending-change protocol as Settings on iOS.
public nonisolated enum AndroidLearnedWords {
    private struct Row {
        let text: String
        let reading: String
        let count: Int
        var json: [String: Any] { ["text": text, "reading": reading, "count": count] }
    }
    private enum Failure: Error { case badRequest, unavailable, changed }

    private static func japaneseMemory() throws -> CandidatePreferenceMemory {
        guard let directory = CandidatePreferenceMemory.sharedDirectory else { throw Failure.unavailable }
        let memory = CandidatePreferenceMemory(directory: directory)
        guard memory.persistenceError == nil else { throw Failure.unavailable }
        return memory
    }

    // A pending reset hides the old database, but imports made after the reset
    // are already visible. Rime consumes those files after deleting the old DB.
    private static func chineseWords() -> ChineseLearnedWords {
        let words = ChineseLearnedWords.shared()
        guard KeyboardLearningResetRequests().chinese.isPending else { return words }
        return ChineseLearnedWords(userDirectory: words.pendingDirectory,
                                   pendingDirectory: words.pendingDirectory, defaults: words.defaults)
    }

    private static func rows(_ language: String) throws -> [Row] {
        switch language {
        case "zh":
            return try chineseWords().words().map { Row(text: $0.text, reading: $0.pinyin, count: $0.commits) }
        case "ja":
            guard !KeyboardLearningResetRequests().japanese.isPending else { return [] }
            return try japaneseMemory().learnedConversions.map { Row(text: $0.surface, reading: $0.reading, count: $0.count) }
        case "ko":
            return KoreanPersonalLearningStore.shared.allWords().map { Row(text: $0.surface, reading: "", count: $0.count) }
        default: throw Failure.badRequest
        }
    }

    private static func forget(_ language: String, text: String, reading: String) throws {
        guard !text.isEmpty, try rows(language).contains(where: { $0.text == text && $0.reading == reading }) else {
            throw Failure.changed
        }
        switch language {
        case "zh":
            try ChineseLearnedWords.shared().delete([ChineseLearnedWord(text: text, pinyin: reading, commits: 1)])
        case "ja":
            let pairs = [(reading: reading, surface: text)]
            let memory = try japaneseMemory()
            memory.forget(pairs)
            guard memory.persistenceError == nil else { throw Failure.unavailable }
            KeyboardLearningResetRequests().queueJapaneseForgets(pairs)
        case "ko":
            KoreanPersonalLearningStore.shared.forgetAndPersist(word: text)
        default: throw Failure.badRequest
        }
    }

    private static func clear(_ language: String) throws {
        let requests = KeyboardLearningResetRequests()
        switch language {
        case "zh":
            let words = ChineseLearnedWords.shared()
            words.discardPending()
            requests.chinese.request()
            ChinesePersonalRankingCache.shared.clear(resetID: requests.chinese.requestID)
        case "ja":
            requests.japanese.request()
        case "ko":
            KoreanPersonalLearningStore.shared.clearAllAndPersist()
        case "all":
            for code in ["zh", "ja", "ko"] { try clear(code) }
            KeyHitCalibration.shared.reset()
        default: throw Failure.badRequest
        }
    }

    public static func call(_ request: String) -> String {
        do {
            guard let input = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
                  let op = input["op"] as? String, let language = input["lang"] as? String else { throw Failure.badRequest }
            let response: [String: Any]
            switch op {
            case "summary" where language == "all":
                // Return counts only. No list of learned text crosses the bridge.
                var counts: [String: Any] = [:]
                if let ja = try? JapaneseUserDictionaryStore().entries().count,
                   let zh = try? ChineseUserDictionaryStore().entries().count {
                    counts["dictionary"] = ja + zh
                }
                let requests = KeyboardLearningResetRequests()
                let ja = requests.japanese.isPending ? 0 : (try? japaneseMemory().learnedConversionCount)
                if let ja, let zh = try? chineseWords().words().count {
                    counts["learned"] = ja + zh + KoreanPersonalLearningStore.shared.allWords().count
                }
                let models = JapaneseCandidateWorker.LanguageModelStorage.shared
                counts["paused"] = models.isSuspended
                counts["ja"] = models.isReady(for: .japanese)
                counts["zh"] = models.isReady(for: .chinese)
                response = counts
            case "list":
                response = ["entries": try rows(language).map(\.json)]
            case "forget":
                guard let text = input["text"] as? String, let reading = input["reading"] as? String else { throw Failure.badRequest }
                try forget(language, text: text, reading: reading)
                response = ["ok": true]
            case "clear":
                try clear(language)
                response = ["ok": true]
            case "import" where language == "zh":
                guard let encoded = input["data"] as? String, let file = Data(base64Encoded: encoded) else { throw Failure.badRequest }
                let result = try ChineseLearnedWords.shared().importFile(file)
                response = ["added": result.added, "skipped": result.skipped]
            case "export":
                let data: Data
                switch language {
                case "zh": data = try chineseWords().exportText()
                case "ko": data = KoreanPersonalLearningStore.shared.exportText()
                case "ja":
                    let lines = try rows("ja").map { "\($0.text)\t\(RomajiConverter.hiragana($0.reading))\t\($0.count)\n" }
                    data = Data(lines.joined().utf8)
                default: throw Failure.badRequest
                }
                response = ["data": data.base64EncodedString()]
            default: throw Failure.badRequest
            }
            return String(decoding: try JSONSerialization.data(withJSONObject: response), as: UTF8.self)
        } catch {
            return #"{"error":"learningStore"}"#
        }
    }
}
#endif
