import VimeCore
import AppIntents

/// Which user dictionary a Shortcuts action writes to.
enum DictionaryIntentLanguage: String, AppEnum {
    case japanese, chinese

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "用户词典"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .japanese: "日语",
        .chinese: "中文",
    ]
}

/// A Shortcuts action that adds a word to the Japanese or Chinese user
/// dictionary without opening the app. The keyboard picks it up through the
/// dictionary's shared revision, as it does for words added in the app.
struct AddDictionaryWordIntent: AppIntent {
    static let title: LocalizedStringResource = "添加到 Vime 用户词典"
    static let description = IntentDescription("把一个词语和它的读音加入 Vime 的日语或中文用户词典。日语读音填假名或罗马字，中文填拼音。")
    static let openAppWhenRun = false

    @Parameter(title: "词典", default: .japanese)
    var language: DictionaryIntentLanguage

    @Parameter(title: "词语")
    var word: String

    @Parameter(title: "读音")
    var reading: String

    static var parameterSummary: some ParameterSummary {
        Summary("把 \(\.$word)（\(\.$reading)）加入 \(\.$language)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let added = try DictionaryIntentWriter().add(word: word, reading: reading, language: language)
        return .result(dialog: added ? "已添加「\(word)」。" : "「\(word)」已经在词典里了。")
    }
}

/// The write itself, kept apart from AppIntents so tests can run it on any store.
struct DictionaryIntentWriter {
    var japanese = JapaneseUserDictionaryStore()
    var chinese = ChineseUserDictionaryStore()

    /// Returns false when the same word and reading are already there. Throws
    /// the store's own errors (bad reading, too long, dictionary full).
    func add(word: String, reading: String, language: DictionaryIntentLanguage) throws -> Bool {
        switch language {
        case .japanese:
            let entry = try JapaneseUserDictionaryStore.normalized(.init(reading: reading, surface: word))
            let entries = try japanese.entries()
            guard !entries.contains(where: { $0.reading == entry.reading && $0.surface == entry.surface }) else { return false }
            try japanese.save(entries + [entry])
        case .chinese:
            let entry = try ChineseUserDictionaryStore.normalized(.init(pinyin: reading, text: word))
            let entries = try chinese.entries()
            guard !entries.contains(where: { $0.pinyin == entry.pinyin && $0.text == entry.text }) else { return false }
            try chinese.save(entries + [entry])
        }
        return true
    }
}
