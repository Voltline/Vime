import SwiftUI
import UniformTypeIdentifiers

struct UserDictionaryDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .plainText] }
    var data: Data
    init(data: Data = Data()) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

/// Japanese and Chinese keep separate dictionaries, a swipe apart; the page
/// always opens on the first one, Japanese.
struct KeyboardUserDictionaryView: View {
    enum Language: Hashable { case japanese, chinese, korean }
    @State private var language: Language = .japanese
    @State private var progress: CGFloat = 0
    @State private var search = ""
    @State private var addRequests: [Language: Int] = [:]
    /// Japanese always; Chinese and Korean while they are on, or Korean while
    /// it still holds learned words.
    private let pages: [Language]

    init() {
        let preferences = KeyboardPreferences()
        var pages: [Language] = [.japanese]
        if preferences.chineseInputEnabled { pages.append(.chinese) }
        if preferences.koreanInputEnabled || KoreanPersonalLearningStore.shared.hasStoredRecords { pages.append(.korean) }
        self.pages = pages
    }

    private static func title(_ page: Language) -> LocalizedStringKey {
        switch page {
        case .japanese: "日语"
        case .chinese: "中文"
        case .korean: "韩语"
        }
    }

    private var searchPrompt: LocalizedStringKey {
        switch language {
        case .japanese: "搜索词语或读音"
        case .chinese: "搜索词语或拼音"
        case .korean: "搜索韩语词语"
        }
    }

    var body: some View {
        Group {
            if pages.count > 1 {
                VimePager(pages: pages, selection: $language, progress: $progress) { page in
                    list(page)
                }
            } else {
                list(.japanese)
            }
        }
        .navigationTitle("用户词典").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: searchPrompt)
        .toolbar {
            if pages.count > 1 {
                ToolbarItem(placement: .principal) {
                    VimePageSlider(pages: pages.map { ($0, Self.title($0)) },
                                   selection: $language, position: progress, identifier: "vime.dictionary.language")
                }
            }
            // Korean keeps only what it learned; there is nothing to add.
            if language != .korean {
                ToolbarItem(placement: .primaryAction) {
                    Button { addRequests[language, default: 0] += 1 } label: { Image(systemName: "plus") }
                        .accessibilityLabel("添加词条")
                }
            }
        }
    }

    @ViewBuilder private func list(_ page: Language) -> some View {
        switch page {
        case .japanese: JapaneseUserDictionaryList(search: search, addRequest: addRequests[.japanese, default: 0])
        case .chinese: ChineseUserDictionaryList(search: search, addRequest: addRequests[.chinese, default: 0])
        case .korean: KoreanLearnedWordsList(search: search)
        }
    }
}

private struct JapaneseUserDictionaryList: View {
    private let store = JapaneseUserDictionaryStore()
    @State private var entries: [JapaneseUserDictionaryEntry] = []
    let search: String
    let addRequest: Int
    @State private var editing: JapaneseUserDictionaryEntry?
    @State private var importing = false
    @State private var exporting = false
    @State private var exportDocument = UserDictionaryDocument()
    @State private var exportType = UTType.json
    @State private var importSummary: String?
    @State private var errorMessage: String?
    @AppStorage private var textReplacements: Bool

    init(search: String, addRequest: Int) {
        self.search = search; self.addRequest = addRequest
        let preferences = KeyboardPreferences()
        _textReplacements = AppStorage(wrappedValue: preferences.textReplacements, "vime.textReplacements", store: preferences.store)
    }
    private var visibleEntries: [JapaneseUserDictionaryEntry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let readingQuery = RomajiConverter.katakana(query)
        return entries.filter { query.isEmpty || $0.surface.localizedCaseInsensitiveContains(query)
            || $0.reading.localizedCaseInsensitiveContains(readingQuery) }
    }

    var body: some View {
        List {
            Section {
                if visibleEntries.isEmpty {
                    ContentUnavailableView(entries.isEmpty ? "添加日语常用词" : "没有匹配的词条",
                        systemImage: "character.book.closed.ja",
                        description: Text(entries.isEmpty ? "点右上角 +，填写词语和读音，转换时就会出现在候选里。" : "试试其他词语或读音。"))
                        .listRowBackground(Color.clear)
                }
                ForEach(visibleEntries) { entry in
                    Button { editing = entry } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.surface).foregroundStyle(.primary)
                            Text(RomajiConverter.hiragana(entry.reading)
                                + (entry.kind == .shortcut ? String(localized: " · 短语快捷输入") : String(localized: " · 词语")))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.onDelete { offsets in
                    let ids = Set(offsets.map { visibleEntries[$0].id })
                    let values = entries.filter { !ids.contains($0.id) }
                    perform { try store.save(values); entries = values }
                }
            }
            Section {
                Button("导入词典", systemImage: "square.and.arrow.down") { importing = true }
                Menu("导出词典", systemImage: "square.and.arrow.up") {
                    Button("导出为 Vime JSON") { export(.json) { try store.exportData() } }
                    Button("导出为 Google 日本語入力 文本") {
                        export(.plainText) { JapaneseUserDictionaryInterchange.mozcText(try store.entries()) }
                    }
                }
            } footer: { Text("词典只保存在本机。导入会与已有词条合并，可读取 Vime JSON、Google 日本語入力 / Microsoft IME / ATOK 导出的文本和 macOS 用户词典。") }
            Section {
                Toggle("使用 iOS 文本替换", isOn: $textReplacements).accessibilityIdentifier("vime.settings.textReplacements")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("在“设置 > 通用 > 键盘 > 文本替换”中添加的短语会出现在候选中：假名输入码在日语转换时出现，英文输入码在英文输入时出现。系统短语只在键盘中读取，不会保存到 Vime 词典。")
                    Text("读取系统文本替换和通讯录姓名，只在本机使用。")
                }
            }
            Section {
                DisclosureGroup("词典使用说明") {
                    Text("词语可参与分段转换和预测；短语仅在完整读音匹配时出现。\n\n读音支持假名或完整罗马字。开启键盘完全访问后，词典会共享到其他 App；重新打开键盘或继续输入即可读取更新。\n\n导出为 Vime JSON 可完整还原；导出的文本可导入 Google 日本語入力。最多保留 1,024 条。")
                        .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 8)
                }
            }
        }
        .listStyle(.insetGrouped)
        .appReadableList()
        .onChange(of: addRequest) { editing = .init(reading: "", surface: "") }
        .onAppear { perform { entries = try store.entries() } }
        .sheet(item: $editing) { entry in
            UserDictionaryEntryEditor(entry: entry) { value in
                var values = entries
                if let index = values.firstIndex(where: { $0.id == value.id }) { values[index] = value }
                else { values.append(value) }
                try store.save(values); entries = try store.entries()
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .text, .tabSeparatedText, .propertyList]) { result in
            perform {
                let data = try readImport(result, limit: JapaneseUserDictionaryInterchange.maximumBytes)
                let result = try store.importFile(data); entries = try store.entries()
                importSummary = result.skipped == 0 ? String(localized: "已添加 \(result.added) 条。")
                    : String(localized: "已添加 \(result.added) 条，跳过 \(result.skipped) 条无法使用的词条。")
            }
        }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: exportType, defaultFilename: "VimeUserDictionary") { result in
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
    private func perform(_ operation: () throws -> Void) {
        do { try operation() } catch { errorMessage = error.localizedDescription }
    }
}

private struct UserDictionaryEntryEditor: View {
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
                    if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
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
