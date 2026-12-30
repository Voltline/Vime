import VimeCore
import SwiftUI
import UniformTypeIdentifiers

/// 词库: every word Vime keeps for the user, one page per language, a swipe
/// apart. A page is an overview: add and import, its lists with their counts
/// (added, imported, learned), export and clear. The long, searchable lists
/// sit one level down.
struct KeyboardWordLibraryView: View {
    enum Language: Hashable { case japanese, chinese, korean }
    /// What the page was opened for: it starts on the first language that has it.
    enum Focus { case added, learned }
    @State private var language: Language
    @State private var progress: CGFloat = 0
    /// A language while it is on or still holds words; Japanese when none is.
    private let pages: [Language]

    init(showing focus: Focus = .added) {
        let preferences = KeyboardPreferences()
        let japaneseAdded = (try? JapaneseUserDictionaryStore().entries().isEmpty) == false
        let chineseAdded = (try? ChineseUserDictionaryStore().entries().isEmpty) == false
        let japaneseLearned = JapaneseWordLibraryPage.hasLearnedWords
        let chineseLearned = ChineseLearnedWords.shared().hasStoredRecords
        let koreanLearned = KoreanPersonalLearningStore.shared.hasStoredRecords
        let pages = Self.pages(japanese: preferences.japaneseInputEnabled, japaneseWords: japaneseAdded || japaneseLearned,
                               chinese: preferences.chineseInputEnabled, chineseWords: chineseAdded || chineseLearned,
                               korean: preferences.koreanInputEnabled, koreanWords: koreanLearned)
        self.pages = pages
        _language = State(initialValue: Self.start(pages, holding: focus == .added
            // Whether Chinese holds imported words takes reading its database; any stored record will do.
            ? [.japanese: japaneseAdded, .chinese: chineseAdded || chineseLearned]
            : [.japanese: japaneseLearned, .chinese: chineseLearned, .korean: koreanLearned]))
    }

    static func pages(japanese: Bool, japaneseWords: Bool, chinese: Bool, chineseWords: Bool,
                      korean: Bool, koreanWords: Bool) -> [Language] {
        var pages: [Language] = []
        if japanese || japaneseWords { pages.append(.japanese) }
        if chinese || chineseWords { pages.append(.chinese) }
        if korean || koreanWords { pages.append(.korean) }
        return pages.isEmpty ? [.japanese] : pages
    }

    static func start(_ pages: [Language], holding: [Language: Bool]) -> Language {
        pages.first { holding[$0] == true } ?? pages[0]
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
        .navigationTitle("词库").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if pages.count > 1 {
                ToolbarItem(placement: .principal) {
                    VimePageSlider(pages: pages.map { ($0, Self.title($0)) },
                                   selection: $language, position: progress, identifier: "vime.library.language")
                }
            }
        }
    }

    @ViewBuilder private func list(_ page: Language) -> some View {
        switch page {
        case .japanese: JapaneseWordLibraryPage()
        case .chinese: ChineseWordLibraryPage()
        case .korean: KoreanWordLibraryPage()
        }
    }
}

/// The top of every language's page. The slider takes the navigation bar's
/// place, so this is where the page says its name.
struct WordLibraryHeader: View {
    var body: some View {
        Section {
            AppPageHeader(icon: .symbol("character.book.closed"), tint: .orange, title: "词库",
                          detail: "你添加的、导入的和学到的词都在这里，只保存在本机。")
        }
    }
}

/// One of a page's lists: its name, how many words it holds, and the way in.
struct WordLibraryRow<Destination: View>: View {
    let title: LocalizedStringKey
    let symbol: String
    let count: Int
    var loading = false
    let identifier: String
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination) {
            LabeledContent {
                if loading { ProgressView() } else { Text(count, format: .number) }
            } label: {
                Label(title, systemImage: symbol)
            }
        }
        .disabled(loading)
        .accessibilityIdentifier(identifier)
    }
}

/// The full list behind a `WordLibraryRow`: searchable, swipe to delete.
/// Changes write through `words`, so the page behind it keeps its count.
struct WordLibraryList<Word: Identifiable, Row: View>: View {
    let title: LocalizedStringKey
    @Binding var words: [Word]
    let prompt: LocalizedStringKey
    /// What an empty list says about how words get here.
    let emptyNote: LocalizedStringKey
    /// Builds the filter for one query, so per-query work happens once.
    let matcher: (String) -> (Word) -> Bool
    let delete: ([Word]) throws -> Void
    var footer: LocalizedStringKey?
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
                    ContentUnavailableView(words.isEmpty ? "还没有词语" : "没有匹配的词语", systemImage: "character.book.closed",
                                           description: words.isEmpty ? Text(emptyNote) : nil)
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
                if !words.isEmpty, let footer { Text(footer) }
            }
        }
        .listStyle(.insetGrouped)
        .appReadableList()
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: prompt)
        .wordLibraryAlerts(error: $errorMessage)
    }
}

/// A word over its reading, as every list shows it.
struct WordLibraryLabel: View {
    let text: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text).foregroundStyle(Color.primary)
            Text(detail).font(.caption).foregroundStyle(Color.secondary)
        }
    }
}

/// iOS text replacements and contact names, one switch for Japanese and Chinese.
struct TextReplacementsSection: View {
    @AppStorage private var textReplacements: Bool

    init() {
        let preferences = KeyboardPreferences()
        _textReplacements = AppStorage(wrappedValue: preferences.textReplacements, "vime.textReplacements", store: preferences.store)
    }

    var body: some View {
        Section {
            Toggle("使用 iOS 文本替换", isOn: $textReplacements).accessibilityIdentifier("vime.settings.textReplacements")
        } footer: {
            Text("系统“文本替换”里的短语和通讯录姓名会出现在候选中。只在本机读取，不会保存到词库。")
        }
    }
}

extension View {
    /// The failure and "import finished" alerts of the library's pages.
    func wordLibraryAlerts(error: Binding<String?>, summary: Binding<String?> = .constant(nil)) -> some View {
        alert("操作失败", isPresented: Binding(get: { error.wrappedValue != nil }, set: { if !$0 { error.wrappedValue = nil } })) {
            Button("好", role: .cancel) { error.wrappedValue = nil }
        } message: { Text(error.wrappedValue ?? "") }
        .alert("导入完成", isPresented: Binding(get: { summary.wrappedValue != nil }, set: { if !$0 { summary.wrappedValue = nil } })) {
            Button("好", role: .cancel) { summary.wrappedValue = nil }
        } message: { Text(summary.wrappedValue ?? "") }
    }
}

/// A failure whose message is already written for the user.
struct LearnedWordsError: LocalizedError {
    let errorDescription: String?
}

struct UserDictionaryDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .plainText] }
    var data: Data
    init(data: Data = Data()) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

/// A file about to be exported: its contents, type and suggested name.
struct WordLibraryExport {
    var document = UserDictionaryDocument()
    var type = UTType.json
    var name = ""
}

/// Reads a picked file, one byte past `limit` at most so the caller can refuse it.
func readImport(_ result: Result<URL, Error>, limit: Int) throws -> Data {
    let url = try result.get(); let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
    return try handle.read(upToCount: limit + 1) ?? Data()
}

/// Reject stale edits, but keep changes to other entries made while the editor was open.
enum WordLibraryEdit {
    static func saving<T: Identifiable & Equatable>(_ value: T, original: T?, in current: [T]) throws -> [T] {
        var values = current
        if let original {
            guard let index = values.firstIndex(where: { $0.id == value.id }), values[index] == original
            else { throw conflict }
            values[index] = value
        } else {
            guard !values.contains(where: { $0.id == value.id }) else { throw conflict }
            values.append(value)
        }
        return values
    }

    static func removing<T: Identifiable & Equatable>(_ removed: [T], from current: [T]) throws -> [T] {
        let ids = Set(removed.map(\.id))
        guard current.allSatisfy({ !ids.contains($0.id) || removed.contains($0) }) else { throw conflict }
        return current.filter { !ids.contains($0.id) }
    }

    private static var conflict: LearnedWordsError {
        LearnedWordsError(errorDescription: String(localized: "词条已在其他地方更改，请重新打开词库后再试。"))
    }
}
