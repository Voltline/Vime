import VimeCore
import SwiftUI
import UniformTypeIdentifiers

/// 学到的词: what each language learned, a swipe apart like the user
/// dictionary. Every page is a short overview (all words ›, import/export,
/// clear); the long, searchable word list sits one level down.
struct KeyboardLearnedWordsView: View {
    enum Language: Hashable { case japanese, chinese, korean }
    @State private var language: Language
    @State private var progress: CGFloat = 0
    /// A language while it is on or still holds what it learned; Japanese when none is.
    private let pages: [Language]

    init(start: Language? = nil) {
        let preferences = KeyboardPreferences()
        let pages = Self.pages(japanese: preferences.japaneseInputEnabled, japaneseRecords: JapaneseLearnedWordsList.hasRecords,
                               chinese: preferences.chineseInputEnabled, chineseRecords: ChineseLearnedWords.shared().hasStoredRecords,
                               korean: preferences.koreanInputEnabled, koreanRecords: KoreanPersonalLearningStore.shared.hasStoredRecords,
                               start: start)
        self.pages = pages
        _language = State(initialValue: start ?? pages[0])
    }

    static func pages(japanese: Bool, japaneseRecords: @autoclosure () -> Bool,
                      chinese: Bool, chineseRecords: @autoclosure () -> Bool,
                      korean: Bool, koreanRecords: @autoclosure () -> Bool, start: Language? = nil) -> [Language] {
        var pages: [Language] = []
        if japanese || japaneseRecords() { pages.append(.japanese) }
        if chinese || chineseRecords() { pages.append(.chinese) }
        if korean || koreanRecords() { pages.append(.korean) }
        if pages.isEmpty { pages = [.japanese] }
        if let start, !pages.contains(start) { pages.append(start) }
        return pages
    }

    private static func title(_ page: Language) -> LocalizedStringKey {
        switch page {
        case .japanese: "日语"
        case .chinese: "中文"
        case .korean: "韩语"
        }
    }

    var body: some View {
        Group {
            if pages.count > 1 {
                VimePager(pages: pages, selection: $language, progress: $progress) { page in
                    list(page)
                }
            } else {
                list(language)
            }
        }
        .navigationTitle("学到的词").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if pages.count > 1 {
                ToolbarItem(placement: .principal) {
                    VimePageSlider(pages: pages.map { ($0, Self.title($0)) },
                                   selection: $language, position: progress, identifier: "vime.learned.language")
                }
            }
        }
    }

    @ViewBuilder private func list(_ page: Language) -> some View {
        switch page {
        case .japanese: JapaneseLearnedWordsList()
        case .chinese: ChineseLearnedWordsList()
        case .korean: KoreanLearnedWordsList()
        }
    }
}

/// The 全部词语 row of a language page: the count, and the way into the list.
/// The footer says why it is empty or waiting.
struct LearnedWordsEntry<Destination: View>: View {
    let count: Int
    let loading: Bool
    let note: LocalizedStringKey?
    let identifier: String
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        Section {
            NavigationLink(destination: destination) {
                LabeledContent {
                    if loading { ProgressView() } else { Text(count, format: .number) }
                } label: {
                    Label("全部词语", systemImage: "list.bullet")
                }
            }
            .disabled(loading || count == 0)
            .accessibilityIdentifier(identifier)
        } footer: {
            if let note { Text(note) }
        }
    }
}

/// The full list of one language's learned words: searchable, swipe to delete.
/// Deletions write through `words`, so the page behind it keeps its count.
struct LearnedWordsBrowser<Word: Identifiable, Row: View>: View {
    @Binding var words: [Word]
    let prompt: LocalizedStringKey
    let hint: LocalizedStringKey
    /// Builds the filter for one query, so per-query work happens once.
    let matcher: (String) -> (Word) -> Bool
    let delete: ([Word]) throws -> Void
    let footer: (Int) -> Text
    @ViewBuilder let row: (Word) -> Row
    @State private var search = ""
    @State private var errorMessage: String?

    private var visibleWords: [Word] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return words }
        let matches = matcher(query)
        return words.filter(matches)
    }

    var body: some View {
        let visible = visibleWords
        List {
            Section {
                if visible.isEmpty {
                    ContentUnavailableView(words.isEmpty ? "还没有学到的词" : "没有匹配的词语", systemImage: "brain",
                                           description: words.isEmpty ? nil : Text(hint))
                        .listRowBackground(Color.clear)
                }
                ForEach(visible) { row($0) }
                    .onDelete { offsets in
                        let removed = offsets.map { visible[$0] }
                        do {
                            try delete(removed)
                            let ids = Set(removed.map(\.id))
                            words.removeAll { ids.contains($0.id) }
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
            } footer: {
                if !words.isEmpty { footer(words.count) }
            }
        }
        .listStyle(.insetGrouped)
        .appReadableList()
        .navigationTitle("全部词语").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: prompt)
        .alert("操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }
}

/// A failure whose message is already written for the user.
struct LearnedWordsError: LocalizedError {
    let errorDescription: String?
}

/// Conversions Japanese input learned (Vime's preference memory). Deleting
/// removes a word from that memory at once and queues it for azooKey's own
/// memory, which only the keyboard can change.
struct JapaneseLearnedWordsList: View {
    @Environment(\.scenePhase) private var scenePhase
    typealias Word = CandidatePreferenceMemory.LearnedConversion
    @State private var words: [Word] = []
    @State private var loading = true
    @State private var confirmClear = false
    @State private var exporting = false
    @State private var exportDocument = UserDictionaryDocument()
    @State private var errorMessage: String?

    static var hasRecords: Bool {
        CandidatePreferenceMemory.sharedDirectory.map { CandidatePreferenceMemory(directory: $0).learnedConversionCount > 0 } ?? false
    }
    private var requests: KeyboardLearningResetRequests { KeyboardPreferences().learningResetRequests }
    private var resetPending: Bool { requests.isPending || requests.japanese.isPending }

    private static func hiragana(_ text: String) -> String {
        text.applyingTransform(.hiraganaToKatakana, reverse: true) ?? text
    }

    private var note: LocalizedStringKey? {
        if resetPending { return "下次打开键盘时清空日语学习记录。" }
        return !loading && words.isEmpty ? "用日语输入选过的候选会出现在这里。" : nil
    }

    var body: some View {
        List {
            LearnedWordsEntry(count: words.count, loading: loading, note: note, identifier: "vime.learned.allJapanese") {
                LearnedWordsBrowser(words: $words, prompt: "搜索词语或读音", hint: "试试其他词语或读音。",
                                    matcher: { query in
                                        let kana = Self.hiragana(query)
                                        return { $0.surface.localizedCaseInsensitiveContains(query) || Self.hiragana($0.reading).contains(kana) }
                                    },
                                    delete: delete,
                                    footer: { Text("共 \($0) 个。删除后键盘会在下次输入时同步更新。") }) { word in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(word.surface)
                        Text(Self.hiragana(word.reading) + String(localized: " · 选过 \(word.count) 次"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Button("导出为文本", systemImage: "square.and.arrow.up") {
                    let lines = words.map { "\($0.surface)\t\(Self.hiragana($0.reading))\t\($0.count)\n" }
                    exportDocument = UserDictionaryDocument(data: Data(lines.joined().utf8))
                    exporting = true
                }
                .disabled(words.isEmpty)
                .accessibilityIdentifier("vime.learned.exportJapanese")
            } footer: {
                Text("文本每行为“词语 + Tab + 读音 + Tab + 次数”，只保存在本机。")
            }
            Section {
                Button("清空日语学习记录", systemImage: "trash", role: .destructive) { confirmClear = true }
                    .disabled(resetPending || (words.isEmpty && !loading))
                    .accessibilityIdentifier("vime.learned.clearJapanese")
            }
        }
        .listStyle(.insetGrouped)
        .appReadableList()
        .task { await reload() }
        // The keyboard keeps learning in other apps; coming back shows it.
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await reload() } } }
        .confirmationDialog("清空日语学习记录？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空日语学习记录", role: .destructive) { requests.japanese.request(); words = [] }
            Button("取消", role: .cancel) {}
        } message: {
            Text("下次打开键盘时清空日语的转换学习和候选偏好，此操作无法撤销。中文和韩语学习、用户词典、剪贴板历史和皮肤不会删除。")
        }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .plainText,
                      defaultFilename: "VimeJapaneseLearnedWords") { result in
            if case .failure(let error) = result { errorMessage = error.localizedDescription }
        }
        .alert("操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private func delete(_ removed: [Word]) throws {
        guard let directory = CandidatePreferenceMemory.sharedDirectory else { return }
        let pairs = removed.map { (reading: $0.reading, surface: $0.surface) }
        let memory = CandidatePreferenceMemory(directory: directory)
        memory.forget(pairs)
        if memory.persistenceError != nil {
            throw LearnedWordsError(errorDescription: String(localized: "无法保存学习记录，请稍后再试。"))
        }
        requests.queueJapaneseForgets(pairs)
    }

    private func reload() async {
        if resetPending { words = []; loading = false; return }
        words = await Task.detached(priority: .userInitiated) {
            CandidatePreferenceMemory.sharedDirectory.map { CandidatePreferenceMemory(directory: $0).learnedConversions } ?? []
        }.value
        loading = false
    }
}
