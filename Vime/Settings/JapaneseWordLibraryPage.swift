import VimeCore
import SwiftUI
import UniformTypeIdentifiers

/// The Japanese page of 词库: the user's own words, and what conversion learned.
struct JapaneseWordLibraryPage: View {
    typealias Learned = CandidatePreferenceMemory.LearnedConversion
    @Environment(\.scenePhase) private var scenePhase
    private let store = JapaneseUserDictionaryStore()
    @State private var added: [JapaneseUserDictionaryEntry] = []
    @State private var learned: [Learned] = []
    @State private var loading = true
    @State private var pendingRead: UUID?
    @State private var adding: JapaneseUserDictionaryEntry?
    @State private var importing = false
    @State private var exporting = false
    @State private var file = WordLibraryExport()
    @State private var confirmClear = false
    @State private var importSummary: String?
    @State private var errorMessage: String?

    static var hasLearnedWords: Bool {
        (learnedCount(requests: KeyboardPreferences().learningResetRequests) ?? 0) > 0
    }

    nonisolated static func learnedCount(requests: KeyboardLearningResetRequests) -> Int? {
        guard !requests.isPending, !requests.japanese.isPending else { return 0 }
        guard let directory = CandidatePreferenceMemory.sharedDirectory else { return nil }
        let memory = CandidatePreferenceMemory(directory: directory)
        return memory.persistenceError == nil ? memory.learnedConversionCount : nil
    }
    private var requests: KeyboardLearningResetRequests { KeyboardPreferences().learningResetRequests }
    private var resetPending: Bool { requests.isPending || requests.japanese.isPending }

    var body: some View {
        List {
            WordLibraryHeader()
            Section {
                Button("添加词条", systemImage: "plus") { adding = .init(reading: "", surface: "") }
                Button("导入词典", systemImage: "square.and.arrow.down") { importing = true }
                    .accessibilityIdentifier("vime.library.importJapanese")
            } footer: {
                Text("可导入 Vime JSON、Google 日本語入力 / Microsoft IME / ATOK 导出的文本和 macOS 用户词典。")
            }
            Section {
                WordLibraryRow(title: "我添加的", symbol: "person", count: added.count, identifier: "vime.library.japanese.added") {
                    JapaneseAddedWords(entries: $added)
                }
                WordLibraryRow(title: "学到的", symbol: "brain", count: learned.count, loading: loading,
                               identifier: "vime.library.japanese.learned") { learnedList }
            } footer: {
                if resetPending { Text("学到的词会在下次打开键盘时清空。") }
            }
            Section {
                Menu("导出", systemImage: "square.and.arrow.up") {
                    Button("我添加的（Vime JSON）") { export(.json, "VimeUserDictionary") { try store.exportData() } }
                        .disabled(added.isEmpty)
                    Button("我添加的（Google 日本語入力 文本）") {
                        export(.plainText, "VimeUserDictionary") { JapaneseUserDictionaryInterchange.mozcText(try store.entries()) }
                    }.disabled(added.isEmpty)
                    Button("学到的（文本）") {
                        export(.plainText, "VimeJapaneseLearnedWords") {
                            Data(learned.map { "\($0.surface)\t\(Self.hiragana($0.reading))\t\($0.count)\n" }.joined().utf8)
                        }
                    }.disabled(learned.isEmpty)
                }
                .disabled(added.isEmpty && learned.isEmpty)
                .accessibilityIdentifier("vime.library.exportJapanese")
            }
            TextReplacementsSection()
            Section {
                DisclosureGroup("使用说明") {
                    Text("词语可参与分段转换和预测；短语仅在完整读音匹配时出现。\n\n读音支持假名或完整罗马字。开启键盘完全访问后，词典会共享到其他 App；重新打开键盘或继续输入即可读取更新。\n\n导出为 Vime JSON 可完整还原；导出的文本可导入 Google 日本語入力。最多保留 1,024 条。")
                        .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 8)
                }
            }
            Section {
                Button("清空学到的词", systemImage: "trash", role: .destructive) { confirmClear = true }
                    .disabled(resetPending || learned.isEmpty)
                    .accessibilityIdentifier("vime.library.clearJapaneseLearned")
            }
        }
        .listStyle(.insetGrouped)
        .appReadableList()
        .task { await reload() }
        // The keyboard keeps learning in other apps, and a Shortcuts action
        // may add words; coming back shows both.
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await reload() } } }
        .sheet(item: $adding) { entry in
            JapaneseEntryEditor(entry: entry) { added = try Self.save($0, in: store) }
        }
        .confirmationDialog("清空日语学到的词？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空学到的词", role: .destructive) { requests.japanese.request(); pendingRead = nil; loading = false; learned = [] }
            Button("取消", role: .cancel) {}
        } message: {
            Text("下次打开键盘时清空日语的转换学习和候选偏好，此操作无法撤销。你添加的词和其他语言不受影响。")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .text, .tabSeparatedText, .propertyList]) { result in
            perform {
                let data = try readImport(result, limit: JapaneseUserDictionaryInterchange.maximumBytes)
                let result = try store.importFile(data); added = try store.entries()
                importSummary = result.skipped == 0 ? String(localized: "已添加 \(result.added) 条。")
                    : String(localized: "已添加 \(result.added) 条，跳过 \(result.skipped) 条无法使用的词条。")
            }
        }
        .fileExporter(isPresented: $exporting, document: file.document, contentType: file.type, defaultFilename: file.name) { result in
            if case .failure(let error) = result { errorMessage = error.localizedDescription }
        }
        .wordLibraryAlerts(error: $errorMessage, summary: $importSummary)
    }

    /// Conversions Vime's preference memory learned. Deleting removes a word
    /// from that memory at once and queues it for azooKey's own memory, which
    /// only the keyboard can change.
    private var learnedList: some View {
        WordLibraryList(title: "学到的", words: $learned, prompt: "搜索词语或读音",
                        emptyNote: "用日语输入选过的候选会出现在这里。",
                        matcher: { query in
                            let kana = Self.hiragana(query)
                            return { $0.surface.localizedCaseInsensitiveContains(query) || Self.hiragana($0.reading).contains(kana) }
                        },
                        delete: forget,
                        footer: "删除后键盘会在下次输入时同步更新。") { word in
            WordLibraryLabel(text: word.surface, detail: Self.hiragana(word.reading) + String(localized: " · 选过 \(word.count) 次"))
        }
    }

    private static func hiragana(_ text: String) -> String {
        text.applyingTransform(.hiraganaToKatakana, reverse: true) ?? text
    }

    fileprivate static func save(_ value: JapaneseUserDictionaryEntry, original: JapaneseUserDictionaryEntry? = nil,
                                 in store: JapaneseUserDictionaryStore) throws -> [JapaneseUserDictionaryEntry] {
        // From the store, not the list: a Shortcuts action may have added words since.
        try store.save(WordLibraryEdit.saving(value, original: original, in: store.entries()))
        return try store.entries()
    }

    private func forget(_ removed: [Learned]) throws {
        guard let directory = CandidatePreferenceMemory.sharedDirectory else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let pairs = removed.map { (reading: $0.reading, surface: $0.surface) }
        let memory = CandidatePreferenceMemory(directory: directory)
        memory.forget(pairs)
        if memory.persistenceError != nil {
            throw LearnedWordsError(errorDescription: String(localized: "无法保存学习记录，请稍后再试。"))
        }
        requests.queueJapaneseForgets(pairs)
        pendingRead = nil
        loading = false
    }

    private func reload() async {
        let read = UUID()
        pendingRead = read
        perform { added = try store.entries() }
        if resetPending { pendingRead = nil; learned = []; loading = false; return }
        let result = await Task.detached(priority: .userInitiated) { () -> [Learned]? in
            guard let directory = CandidatePreferenceMemory.sharedDirectory else { return [] }
            let memory = CandidatePreferenceMemory(directory: directory)
            return memory.persistenceError == nil ? memory.learnedConversions : nil
        }.value
        guard pendingRead == read else { return }
        pendingRead = nil
        loading = false
        if resetPending { learned = [] }
        else if let result { learned = result }
        else { errorMessage = String(localized: "无法读取学习记录，请稍后再试。") }
    }

    private func export(_ type: UTType, _ name: String, _ data: () throws -> Data) {
        perform { file = WordLibraryExport(document: .init(data: try data()), type: type, name: name); exporting = true }
    }
    private func perform(_ operation: () throws -> Void) {
        do { try operation() } catch { errorMessage = error.localizedDescription }
    }
}

/// 我添加的 of Japanese: tap to edit, swipe to delete.
private struct JapaneseAddedWords: View {
    @Binding var entries: [JapaneseUserDictionaryEntry]
    private let store = JapaneseUserDictionaryStore()
    @State private var editing: JapaneseUserDictionaryEntry?

    var body: some View {
        WordLibraryList(title: "我添加的", words: $entries, prompt: "搜索词语或读音",
                        emptyNote: "添加词语和读音后，转换时就会出现在候选里。",
                        matcher: { query in
                            let reading = RomajiConverter.katakana(query)
                            return { $0.surface.localizedCaseInsensitiveContains(query) || $0.reading.localizedCaseInsensitiveContains(reading) }
                        },
                        delete: { removed in
                            try store.save(WordLibraryEdit.removing(removed, from: store.entries()))
                            entries = try store.entries()
                        }) { entry in
            Button { editing = entry } label: {
                WordLibraryLabel(text: entry.surface, detail: RomajiConverter.hiragana(entry.reading)
                    + (entry.kind == .shortcut ? String(localized: " · 短语快捷输入") : String(localized: " · 词语")))
            }
        }
        .toolbar {
            Button("添加词条", systemImage: "plus") { editing = .init(reading: "", surface: "") }
        }
        .sheet(item: $editing) { entry in
            JapaneseEntryEditor(entry: entry) { entries = try JapaneseWordLibraryPage.save($0, original: entry.reading.isEmpty ? nil : entry, in: store) }
        }
    }
}

private struct JapaneseEntryEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var entry: JapaneseUserDictionaryEntry
    let save: (JapaneseUserDictionaryEntry) throws -> Void
    @State private var errorMessage: String?
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("读音，例如 とうきょう / toukyou", text: $entry.reading)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("词语或短语", text: $entry.surface)
                    Picker("类型", selection: $entry.kind) {
                        Text("词语").tag(JapaneseUserDictionaryEntry.Kind.word)
                        Text("短语快捷输入").tag(JapaneseUserDictionaryEntry.Kind.shortcut)
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                        Text("短语里可以写 {date} 或 {time}，候选中会换成当天的日期和当前时间；也可以指定格式，例如 {date:M/d(E)}。")
                    }
                }
            }
            .navigationTitle("词条")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { do { try save(entry); dismiss() } catch { errorMessage = error.localizedDescription } }
                }
            }
        }
    }
}
