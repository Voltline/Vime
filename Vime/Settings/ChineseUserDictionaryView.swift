import VimeCore
import SwiftUI
import UniformTypeIdentifiers

/// The user's own pinyin phrases, and a way to what pinyin input learned.
struct ChineseUserDictionaryList: View {
    private let store = ChineseUserDictionaryStore()
    @State private var entries: [ChineseUserPhrase] = []
    @Environment(\.scenePhase) private var scenePhase
    let search: String
    @State private var editing: ChineseUserPhrase?
    @State private var importing = false
    /// The picker is open for a .scel cell dictionary rather than a Vime dictionary.
    @State private var importingCells = false
    @State private var exporting = false
    @State private var exportDocument = UserDictionaryDocument()
    @State private var exportType = UTType.json
    private static let scel = UTType(filenameExtension: ScelDictionary.fileExtension, conformingTo: .data) ?? .data
    @State private var importSummary: String?
    @State private var errorMessage: String?
    @State private var importingCellWords = false

    private var visibleEntries: [ChineseUserPhrase] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let letters = query.lowercased().filter { ("a"..."z").contains($0) }
        return entries.filter { query.isEmpty || $0.text.localizedCaseInsensitiveContains(query)
            || (!letters.isEmpty && $0.pinyin.replacingOccurrences(of: " ", with: "").contains(letters)) }
    }

    var body: some View {
        List {
            // Adding comes first, with import and export; the entries follow
            // right under them, and what pinyin learned and notes after the list.
            Section {
                Button("添加词条", systemImage: "plus") { editing = .init(pinyin: "", text: "") }
                Button("导入词典", systemImage: "square.and.arrow.down") { importingCells = false; importing = true }
                Button("导入细胞词库（.scel）", systemImage: "books.vertical") { importingCells = true; importing = true }
                    .disabled(importingCellWords)
                    .accessibilityIdentifier("vime.dictionary.importScel")
                if importingCellWords { ProgressView("正在导入") }
                Menu("导出词典", systemImage: "square.and.arrow.up") {
                    Button("导出为 Vime JSON") { export(.json) { try store.exportData() } }
                    Button("导出为文本（词语 + Tab + 拼音）") { export(.plainText) { try store.exportText() } }
                }
            } footer: {
                Text("词典只保存在本机。导入会与已有词条合并，可读取 Vime JSON 和每行“词语 + Tab + 拼音”的文本。细胞词库的词语加入“学到的词”，每个文件最多 50,000 个，下次打开键盘时生效。")
            }
            Section {
                if visibleEntries.isEmpty {
                    Text(entries.isEmpty ? "还没有词条。添加词语和拼音后，打拼音时就会出现在候选里。" : "没有匹配的词条")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(visibleEntries) { entry in
                    Button { editing = entry } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.text).foregroundStyle(.primary)
                            Text(entry.pinyin).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.onDelete { offsets in
                    let ids = Set(offsets.map { visibleEntries[$0].id })
                    // From the store, not the list: a Shortcuts action may have added words since.
                    perform { let values = try store.entries().filter { !ids.contains($0.id) }; try store.save(values); entries = values }
                }
            } header: { Text("词条") }
            Section {
                NavigationLink { KeyboardLearnedWordsView(start: .chinese) } label: {
                    Label("学到的词", systemImage: "brain")
                }.accessibilityIdentifier("vime.dictionary.learned")
            } footer: { Text("拼音输入从你的选择中学到的词语，可以逐条删除，或导出、导入 Rime 用户词典文本。") }
            Section {
                DisclosureGroup("词典使用说明") {
                    Text("整段拼音与词条的完整拼音，或两个以上音节的首字母一致时，词条排在候选第一位，例如 weimai 或 wm。\n\n开启键盘完全访问后，词典会共享到其他 App；重新打开键盘或继续输入即可读取更新。最多保留 1,024 条。")
                        .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 8)
                }
            }
        }
        .listStyle(.insetGrouped)
        .appReadableList()
        .onAppear { perform { entries = try store.entries() } }
        // A Shortcuts action may add words while the app is in the background.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { perform { entries = try store.entries() } }
        }
        .sheet(item: $editing) { entry in
            ChinesePhraseEditor(entry: entry) { value in
                var values = try store.entries()
                if let index = values.firstIndex(where: { $0.id == value.id }) { values[index] = value }
                else { values.append(value) }
                try store.save(values); entries = try store.entries()
            }
        }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: importingCells ? [Self.scel] : [.json, .text, .tabSeparatedText]) { result in
            if importingCells { importCellDictionary(result); return }
            perform {
                let data = try readImport(result, limit: ChineseUserDictionaryStore.maximumImportBytes)
                let result = try store.importFile(data); entries = try store.entries()
                importSummary = result.skipped == 0 ? String(localized: "已添加 \(result.added) 条。")
                    : String(localized: "已添加 \(result.added) 条，跳过 \(result.skipped) 条无法使用的词条。")
            }
        }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: exportType, defaultFilename: "VimeChineseDictionary") { result in
            if case .failure(let error) = result { errorMessage = error.localizedDescription }
        }
        .alert("词典操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
        .alert("导入完成", isPresented: Binding(get: { importSummary != nil }, set: { if !$0 { importSummary = nil } })) {
            Button("好", role: .cancel) { importSummary = nil }
        } message: { Text(importSummary ?? "") }
    }

    private func export(_ type: UTType, _ data: () throws -> Data) {
        perform { exportDocument = UserDictionaryDocument(data: try data()); exportType = type; exporting = true }
    }

    /// A cell dictionary goes to what pinyin learned (Rime's user dictionary),
    /// which holds far more words than this list.
    /// Checking 50,000 words takes about a second, so it runs off the main thread.
    private func importCellDictionary(_ result: Result<URL, Error>) {
        let learned = ChineseLearnedWords.shared()
        importingCellWords = true
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                Result { try learned.importCellDictionary(readImport(result, limit: ChineseLearnedWords.maximumCellDictionaryBytes)) }
            }.value
            importingCellWords = false
            perform {
                let imported = try outcome.get()
                let name = imported.name.isEmpty ? String(localized: "细胞词库") : imported.name
                importSummary = imported.skipped == 0
                    ? String(localized: "已从“\(name)”导入 \(imported.added) 个词，下次打开键盘时生效。")
                    : String(localized: "已从“\(name)”导入 \(imported.added) 个词，跳过 \(imported.skipped) 个无法使用的词。下次打开键盘时生效。")
            }
        }
    }
    private func perform(_ operation: () throws -> Void) {
        do { try operation() } catch { errorMessage = error.localizedDescription }
    }
}

/// Reads a picked file, one byte past `limit` at most so the caller can refuse it.
func readImport(_ result: Result<URL, Error>, limit: Int) throws -> Data {
    let url = try result.get(); let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
    return try handle.read(upToCount: limit + 1) ?? Data()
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

/// What pinyin input learned. Deleting and importing take effect the next
/// time the keyboard opens, which is when it merges the changes.
/// What pinyin input learned: the Chinese page of 学到的词.
struct ChineseLearnedWordsList: View {
    @Environment(\.scenePhase) private var scenePhase
    private let learned = ChineseLearnedWords.shared()
    @State private var words: [ChineseLearnedWord] = []
    @State private var loading = true
    @State private var confirmClear = false
    @State private var importing = false
    @State private var exporting = false
    @State private var exportDocument = UserDictionaryDocument()
    @State private var importSummary: String?
    @State private var errorMessage: String?
    @State private var importingWords = false
    private var resetPending: Bool {
        let requests = KeyboardPreferences().learningResetRequests
        return requests.chinese.isPending || requests.isPending
    }

    private var note: LocalizedStringKey? {
        if resetPending { return "下次打开键盘时清空中文学习记录。" }
        return !loading && words.isEmpty ? "用全拼、双拼、注音或九宫格选过的词语会出现在这里；仓颉、速成和粤拼不在此列。" : nil
    }

    var body: some View {
        List {
            LearnedWordsEntry(count: words.count, loading: loading, note: note, identifier: "vime.learned.allChinese") {
                LearnedWordsBrowser(words: $words, prompt: "搜索词语或拼音", hint: "试试其他词语或拼音。",
                                    matcher: { query in
                                        let letters = query.lowercased().filter { ("a"..."z").contains($0) }
                                        return { $0.text.localizedCaseInsensitiveContains(query)
                                            || (!letters.isEmpty && $0.pinyin.replacingOccurrences(of: " ", with: "").contains(letters)) }
                                    },
                                    delete: { try learned.delete($0) },
                                    footer: { Text("共 \($0) 个。删除和导入会在下次打开键盘时生效。") }) { word in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(word.text)
                        Text(word.pinyin + String(localized: " · 选过 \(word.commits) 次")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Button("导入 Rime 用户词典", systemImage: "square.and.arrow.down") { importing = true }
                    .disabled(importingWords)
                if importingWords { ProgressView("正在导入") }
                Button("导出 Rime 用户词典", systemImage: "square.and.arrow.up") {
                    exportDocument = UserDictionaryDocument(data: ChineseLearnedWords.exportText(words)); exporting = true
                }.disabled(words.isEmpty)
            } footer: { Text("文本每行为“词语 + Tab + 拼音 + Tab + 次数”，与 Rime 的用户词典导出格式相同，可用于备份或在其他 Rime 输入法之间迁移。") }
            Section {
                Button("清空中文学习记录", systemImage: "trash", role: .destructive) { confirmClear = true }
                    .disabled(resetPending || (words.isEmpty && !loading))
                    .accessibilityIdentifier("vime.learned.clearChinese")
            }
        }
        .listStyle(.insetGrouped)
        .appReadableList()
        .confirmationDialog("清空中文学习记录？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空中文学习记录", role: .destructive) {
                learned.discardPending(); KeyboardPreferences().learningResetRequests.chinese.request(); words = []
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("下次打开键盘时清空拼音输入学到的词语偏好，导入的细胞词库和 Rime 词典也会一起清空，此操作无法撤销。日语学习、用户词典、剪贴板历史和皮肤不会删除。")
        }
        .task { await reload() }
        // The keyboard keeps learning in other apps; coming back shows it.
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await reload() } } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.text, .tabSeparatedText]) { result in
            // A 4 MB export is tens of thousands of lines to check: off the main thread.
            let learned = learned
            importingWords = true
            Task {
                let outcome = await Task.detached(priority: .userInitiated) {
                    Result { try learned.importFile(readImport(result, limit: ChineseLearnedWords.maximumImportBytes)) }
                }.value
                importingWords = false
                perform {
                    let result = try outcome.get()
                    importSummary = result.skipped == 0 ? String(localized: "已导入 \(result.added) 个词，下次打开键盘时生效。")
                        : String(localized: "已导入 \(result.added) 个词，跳过 \(result.skipped) 行无法使用的内容。下次打开键盘时生效。")
                }
                await reload()
            }
        }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .plainText, defaultFilename: "VimeLearnedWords") { result in
            if case .failure(let error) = result { errorMessage = error.localizedDescription }
        }
        .alert("词典操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
        .alert("导入完成", isPresented: Binding(get: { importSummary != nil }, set: { if !$0 { importSummary = nil } })) {
            Button("好", role: .cancel) { importSummary = nil }
        } message: { Text(importSummary ?? "") }
    }

    private func reload() async {
        if resetPending { words = []; loading = false; return }
        let learned = learned
        let result = await Task.detached(priority: .userInitiated) { Result { try learned.words() } }.value
        loading = false
        switch result {
        case .success(let values): words = values
        case .failure(let error): errorMessage = error.localizedDescription
        }
    }

    private func perform(_ operation: () throws -> Void) {
        do { try operation() } catch { errorMessage = error.localizedDescription }
    }
}
