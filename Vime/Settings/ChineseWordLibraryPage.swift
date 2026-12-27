import VimeCore
import SwiftUI
import UniformTypeIdentifiers

/// The Chinese page of 词库. Three kinds of words, from two stores:
/// 我添加的 is the user's own phrases (`ChineseUserDictionaryStore`); 导入的 and
/// 学到的 are both in Rime's user dictionary (`ChineseLearnedWords`), told apart
/// by whether a word was ever chosen. Changes to the last two take effect the
/// next time the keyboard opens, which is when it merges them.
struct ChineseWordLibraryPage: View {
    @Environment(\.scenePhase) private var scenePhase
    private let store = ChineseUserDictionaryStore()
    private let shared = ChineseLearnedWords.shared()
    @State private var added: [ChineseUserPhrase] = []
    @State private var imported: [ChineseLearnedWord] = []
    @State private var learned: [ChineseLearnedWord] = []
    @State private var loading = true
    @State private var pendingRead: UUID?
    /// Reading a dictionary or clearing a list, off the main thread.
    @State private var working: LocalizedStringKey?
    @State private var adding: ChineseUserPhrase?
    @State private var importing = false
    @State private var exporting = false
    @State private var file = WordLibraryExport()
    @State private var confirmClearImported = false
    @State private var confirmClearLearned = false
    @State private var importSummary: String?
    @State private var errorMessage: String?
    private static let scel = UTType(filenameExtension: ScelDictionary.fileExtension, conformingTo: .data) ?? .data

    private var resetPending: Bool { Self.resetPending }
    nonisolated private static var resetPending: Bool {
        ChineseLearnedWords.shared().isResetPending(KeyboardPreferences().learningResetRequests)
    }

    var body: some View {
        List {
            WordLibraryHeader()
            Section {
                Button("添加词条", systemImage: "plus") { adding = .init(pinyin: "", text: "") }
                Button("导入词典", systemImage: "square.and.arrow.down") { importing = true }
                    .disabled(working != nil)
                    .accessibilityIdentifier("vime.library.importChinese")
                if let working { ProgressView(working) }
            } footer: {
                Text("支持细胞词库（.scel）、Rime 词典文本和 Vime JSON")
            }
            Section {
                WordLibraryRow(title: "我添加的", symbol: "person", count: added.count, identifier: "vime.library.chinese.added") {
                    ChineseAddedWords(entries: $added)
                }
                WordLibraryRow(title: "导入的", symbol: "books.vertical", count: imported.count, loading: loading,
                               identifier: "vime.library.chinese.imported") {
                    list("导入的", $imported, emptyNote: "从词典文件导入的词会出现在这里。") { $0.pinyin }
                }
                WordLibraryRow(title: "学到的", symbol: "brain", count: learned.count, loading: loading,
                               identifier: "vime.library.chinese.learned") {
                    list("学到的", $learned, emptyNote: "用全拼、双拼、注音或九宫格选过的词语会出现在这里；仓颉、速成和粤拼不在此列。") {
                        $0.pinyin + String(localized: " · 选过 \($0.commits) 次")
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("我添加的词排在候选第一位。导入的词选过一次后，会移到“学到的”，按使用习惯排序。")
                    if resetPending { Text("学到的词会在下次打开键盘时清空。") }
                }
            }
            Section {
                Menu("导出", systemImage: "square.and.arrow.up") {
                    Button("我添加的（Vime JSON）") { export(.json, "VimeChineseDictionary") { try store.exportData() } }
                        .disabled(added.isEmpty)
                    Button("我添加的（文本）") { export(.plainText, "VimeChineseDictionary") { try store.exportText() } }
                        .disabled(added.isEmpty)
                    Button("导入的和学到的（Rime 文本）") {
                        export(.plainText, "VimeLearnedWords") { ChineseLearnedWords.exportText(learned + imported) }
                    }.disabled(learned.isEmpty && imported.isEmpty)
                }
                .disabled(added.isEmpty && learned.isEmpty && imported.isEmpty)
                .accessibilityIdentifier("vime.library.exportChinese")
            }
            TextReplacementsSection()
            Section {
                DisclosureGroup("使用说明") {
                    Text("“我添加的”最多 1,024 条，在全拼、双拼和注音键盘上生效：整段拼音与词条的完整拼音，或两个以上音节的首字母一致时，词条排在候选第一位，例如 weimai 或 wm。\n\n每个细胞词库最多导入 50,000 个词，下次打开键盘时生效。\n\n开启键盘完全访问后，词库会共享到其他 App。")
                        .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 8)
                }
            }
            Section {
                Button("清空导入的词", systemImage: "trash", role: .destructive) { confirmClearImported = true }
                    .disabled(working != nil || imported.isEmpty)
                    .accessibilityIdentifier("vime.library.clearChineseImported")
                    .confirmationDialog("清空中文导入的词？", isPresented: $confirmClearImported, titleVisibility: .visible) {
                        Button("清空导入的词", role: .destructive) {
                            clear { try $0.clearImported(resetPending: Self.resetPending) }
                        }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("移除所有导入后还没选过的词，此操作无法撤销。你添加的词和学到的词会保留。")
                    }
                Button("清空学到的词", systemImage: "trash", role: .destructive) { confirmClearLearned = true }
                    .disabled(working != nil || resetPending || learned.isEmpty)
                    .accessibilityIdentifier("vime.library.clearChineseLearned")
                    .confirmationDialog("清空中文学到的词？", isPresented: $confirmClearLearned, titleVisibility: .visible) {
                        Button("清空学到的词", role: .destructive) {
                            clear { try $0.clearLearned(requests: KeyboardPreferences().learningResetRequests) }
                        }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("下次打开键盘时清空中文学到的词和候选偏好，包括导入后选过的词，此操作无法撤销。你添加的词、还没选过的导入词和其他语言会保留。")
                    }
            }
        }
        .disabled(working != nil)
        .listStyle(.insetGrouped)
        .appReadableList()
        .task { await reload() }
        // The keyboard keeps learning in other apps, and a Shortcuts action
        // may add words; coming back shows both.
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await reload() } } }
        .sheet(item: $adding) { entry in
            ChinesePhraseEditor(entry: entry) { added = try Self.save($0, in: store) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [Self.scel, .json, .text, .tabSeparatedText]) { importFile($0) }
        .fileExporter(isPresented: $exporting, document: file.document, contentType: file.type, defaultFilename: file.name) { result in
            if case .failure(let error) = result { errorMessage = error.localizedDescription }
        }
        .wordLibraryAlerts(error: $errorMessage, summary: $importSummary)
    }

    private func list(_ title: LocalizedStringKey, _ words: Binding<[ChineseLearnedWord]>, emptyNote: LocalizedStringKey,
                      detail: @escaping (ChineseLearnedWord) -> String) -> some View {
        WordLibraryList(title: title, words: words, prompt: "搜索词语或拼音", emptyNote: emptyNote,
                        matcher: { query in
                            let letters = query.lowercased().filter { ("a"..."z").contains($0) }
                            return { $0.text.localizedCaseInsensitiveContains(query)
                                || (!letters.isEmpty && $0.pinyin.replacingOccurrences(of: " ", with: "").contains(letters)) }
                        },
                        delete: {
                            try shared.delete($0)
                            pendingRead = nil
                            loading = false
                        },
                        footer: "删除和导入会在下次打开键盘时生效。") { word in
            WordLibraryLabel(text: word.text, detail: detail(word))
        }
    }

    fileprivate static func save(_ value: ChineseUserPhrase, original: ChineseUserPhrase? = nil, in store: ChineseUserDictionaryStore) throws -> [ChineseUserPhrase] {
        // From the store, not the list: a Shortcuts action may have added words since.
        try store.save(WordLibraryEdit.saving(value, original: original, in: store.entries()))
        return try store.entries()
    }

    /// Vime's own JSON goes back to 我添加的. Everything else goes to 导入的,
    /// which holds far more words.
    nonisolated static func isVimeDictionary(_ data: Data) -> Bool {
        let text = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
        return text.first { ![0x20, 0x09, 0x0A, 0x0D].contains($0) } == UInt8(ascii: "{")
    }

    /// Checking 50,000 words takes about a second, so it runs off the main thread.
    private func importFile(_ picked: Result<URL, Error>) {
        let shared = shared
        pendingRead = nil
        working = "正在导入"
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                Result { () throws -> (own: Bool, name: String, added: Int, skipped: Int) in
                    let data = try readImport(picked, limit: ChineseLearnedWords.maximumCellDictionaryBytes)
                    if Self.isVimeDictionary(data) {
                        let result = try ChineseUserDictionaryStore().importFile(data)
                        return (true, "", result.added, result.skipped)
                    }
                    let result = try shared.importDictionary(data)
                    return (false, result.name, result.added, result.skipped)
                }
            }.value
            working = nil
            perform {
                let result = try outcome.get()
                importSummary = switch (result.own, result.name.isEmpty, result.skipped) {
                case (true, _, 0): String(localized: "已添加 \(result.added) 条。")
                case (true, _, _): String(localized: "已添加 \(result.added) 条，跳过 \(result.skipped) 条无法使用的词条。")
                case (_, true, 0): String(localized: "已导入 \(result.added) 个词，下次打开键盘时生效。")
                case (_, true, _): String(localized: "已导入 \(result.added) 个词，跳过 \(result.skipped) 行无法使用的内容。下次打开键盘时生效。")
                case (_, _, 0): String(localized: "已从“\(result.name)”导入 \(result.added) 个词，下次打开键盘时生效。")
                default: String(localized: "已从“\(result.name)”导入 \(result.added) 个词，跳过 \(result.skipped) 个无法使用的词。下次打开键盘时生效。")
                }
            }
            await reload()
        }
    }

    /// Both clears read the whole dictionary first.
    private func clear(_ action: @escaping @Sendable (ChineseLearnedWords) throws -> Void) {
        let shared = shared
        pendingRead = nil
        working = "正在清空"
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { Result { try action(shared) } }.value
            working = nil
            perform { try outcome.get() }
            await reload()
        }
    }

    private func reload() async {
        guard working == nil else { return }
        let read = UUID()
        pendingRead = read
        perform { added = try store.entries() }
        let shared = shared
        let result = await Task.detached(priority: .userInitiated) {
            Result { () throws -> (learned: [ChineseLearnedWord], imported: [ChineseLearnedWord]) in
                let words = try shared.words(resetPending: Self.resetPending)
                return (words.filter(\.wasLearned), words.filter { !$0.wasLearned })
            }
        }.value
        guard pendingRead == read else { return }
        pendingRead = nil
        loading = false
        perform { (learned, imported) = try result.get() }
    }

    private func export(_ type: UTType, _ name: String, _ data: () throws -> Data) {
        perform { file = WordLibraryExport(document: .init(data: try data()), type: type, name: name); exporting = true }
    }
    private func perform(_ operation: () throws -> Void) {
        do { try operation() } catch { errorMessage = error.localizedDescription }
    }
}

/// 我添加的 of Chinese: tap to edit, swipe to delete.
private struct ChineseAddedWords: View {
    @Binding var entries: [ChineseUserPhrase]
    private let store = ChineseUserDictionaryStore()
    @State private var editing: ChineseUserPhrase?

    var body: some View {
        WordLibraryList(title: "我添加的", words: $entries, prompt: "搜索词语或拼音",
                        emptyNote: "添加词语和拼音后，打拼音时就会出现在候选里。",
                        matcher: { query in
                            let letters = query.lowercased().filter { ("a"..."z").contains($0) }
                            return { $0.text.localizedCaseInsensitiveContains(query)
                                || (!letters.isEmpty && $0.pinyin.replacingOccurrences(of: " ", with: "").contains(letters)) }
                        },
                        delete: { removed in
                            try store.save(WordLibraryEdit.removing(removed, from: store.entries()))
                            entries = try store.entries()
                        }) { entry in
            Button { editing = entry } label: { WordLibraryLabel(text: entry.text, detail: entry.pinyin) }
        }
        .toolbar {
            Button("添加词条", systemImage: "plus") { editing = .init(pinyin: "", text: "") }
        }
        .sheet(item: $editing) { entry in
            ChinesePhraseEditor(entry: entry) { entries = try ChineseWordLibraryPage.save($0, original: entry.pinyin.isEmpty ? nil : entry, in: store) }
        }
    }
}

private struct ChinesePhraseEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var entry: ChineseUserPhrase
    let save: (ChineseUserPhrase) throws -> Void
    @State private var errorMessage: String?
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("拼音，例如 wei mai / weimai", text: $entry.pinyin)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("词语或短语", text: $entry.text)
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                        Text("短语里可以写 {date} 或 {time}，候选中会换成当天的日期和当前时间；也可以指定格式，例如 {date:M月d日 EEEE}。")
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
