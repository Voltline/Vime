import VimeCore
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
/// opens on the first one. Korean has no dictionary: what it learned is on 学到的词.
struct KeyboardUserDictionaryView: View {
    enum Language: Hashable { case japanese, chinese }
    @State private var language: Language
    @State private var progress: CGFloat = 0
    @State private var search = ""
    /// A language while it is on or still holds entries; Japanese when none is.
    private let pages: [Language]

    init() {
        let preferences = KeyboardPreferences()
        let pages = Self.pages(japanese: preferences.japaneseInputEnabled,
                               japaneseEntries: (try? JapaneseUserDictionaryStore().entries().isEmpty) == false,
                               chinese: preferences.chineseInputEnabled,
                               chineseEntries: (try? ChineseUserDictionaryStore().entries().isEmpty) == false)
        self.pages = pages
        _language = State(initialValue: pages[0])
    }

    static func pages(japanese: Bool, japaneseEntries: @autoclosure () -> Bool,
                      chinese: Bool, chineseEntries: @autoclosure () -> Bool) -> [Language] {
        var pages: [Language] = []
        if japanese || japaneseEntries() { pages.append(.japanese) }
        if chinese || chineseEntries() { pages.append(.chinese) }
        return pages.isEmpty ? [.japanese] : pages
    }

    private static func title(_ page: Language) -> LocalizedStringKey {
        switch page {
        case .japanese: "日语"
        case .chinese: "中文"
        }
    }

    private var searchPrompt: LocalizedStringKey {
        switch language {
        case .japanese: "搜索词语或读音"
        case .chinese: "搜索词语或拼音"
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
        .navigationTitle("用户词典").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: searchPrompt)
        .toolbar {
            if pages.count > 1 {
                ToolbarItem(placement: .principal) {
                    VimePageSlider(pages: pages.map { ($0, Self.title($0)) },
                                   selection: $language, position: progress, identifier: "vime.dictionary.language")
                }
            }
        }
    }

    @ViewBuilder private func list(_ page: Language) -> some View {
        switch page {
        case .japanese: JapaneseUserDictionaryList(search: search)
        case .chinese: ChineseUserDictionaryList(search: search)
        }
    }
}

private struct JapaneseUserDictionaryList: View {
    private let store = JapaneseUserDictionaryStore()
    @State private var entries: [JapaneseUserDictionaryEntry] = []
    @Environment(\.scenePhase) private var scenePhase
    let search: String
    @State private var editing: JapaneseUserDictionaryEntry?
    @State private var importing = false
    @State private var exporting = false
    @State private var exportDocument = UserDictionaryDocument()
    @State private var exportType = UTType.json
    @State private var importSummary: String?
    @State private var errorMessage: String?
    @AppStorage private var textReplacements: Bool

    init(search: String) {
        self.search = search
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
            // Adding comes first, with import and export; the entries follow
            // right under them, and settings and notes after the list.
            Section {
                Button("添加词条", systemImage: "plus") { editing = .init(reading: "", surface: "") }
                Button("导入词典", systemImage: "square.and.arrow.down") { importing = true }
                Menu("导出词典", systemImage: "square.and.arrow.up") {
                    Button("导出为 Vime JSON") { export(.json) { try store.exportData() } }
                    Button("导出为 Google 日本語入力 文本") {
                        export(.plainText) { JapaneseUserDictionaryInterchange.mozcText(try store.entries()) }
                    }
                }
            } footer: { Text("词典只保存在本机。导入会与已有词条合并，可读取 Vime JSON、Google 日本語入力 / Microsoft IME / ATOK 导出的文本和 macOS 用户词典。") }
            Section {
                if visibleEntries.isEmpty {
                    Text(entries.isEmpty ? "还没有词条。添加词语和读音后，转换时就会出现在候选里。" : "没有匹配的词条")
                        .font(.subheadline).foregroundStyle(.secondary)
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
                    // From the store, not the list: a Shortcuts action may have added words since.
                    perform { let values = try store.entries().filter { !ids.contains($0.id) }; try store.save(values); entries = values }
                }
            } header: { Text("词条") }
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
        .onAppear { perform { entries = try store.entries() } }
        // A Shortcuts action may add words while the app is in the background.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { perform { entries = try store.entries() } }
        }
        .sheet(item: $editing) { entry in
            UserDictionaryEntryEditor(entry: entry) { value in
                var values = try store.entries()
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
