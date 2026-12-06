import SwiftUI
import UniformTypeIdentifiers

/// Learned Korean words stored locally in `KoreanPersonalLearningStore`: the
/// Korean page of 学到的词.
/// The full list sits one level down (by frequency, swipe to delete); this page
/// exports as `word\tcount` text and clears all.
struct KoreanLearnedWordsList: View {
    @Environment(\.scenePhase) private var scenePhase
    private let store: KoreanPersonalLearningStore
    @State private var words: [KoreanPersonalLearningStore.WordRecord] = []
    @State private var confirmClearAll = false
    @State private var exporting = false
    @State private var exportDocument = UserDictionaryDocument()
    @State private var errorMessage: String?

    init(store: KoreanPersonalLearningStore = .shared) {
        self.store = store
    }

    var body: some View {
        List {
            LearnedWordsEntry(count: words.count, loading: false,
                              note: words.isEmpty ? "用韩语输入选过或提交的词语会出现在这里。" : nil,
                              identifier: "vime.koreanLearned.all") {
                LearnedWordsBrowser(words: $words, prompt: "搜索韩语词语", hint: "试试其他词语。",
                                    matcher: { query in { $0.surface.localizedCaseInsensitiveContains(query) } },
                                    delete: { removed in removed.forEach { store.forgetAndPersist(word: $0.surface) } },
                                    footer: { Text("共 \($0) 个。删除后键盘会在下次输入时同步更新。") }) { word in
                    HStack {
                        Text(word.surface)
                        Spacer(minLength: 8)
                        Text(String(localized: "选过 \(word.count) 次"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                Button("导出为文本", systemImage: "square.and.arrow.up") {
                    exportDocument = UserDictionaryDocument(data: store.exportText())
                    exporting = true
                }
                .disabled(words.isEmpty)
                .accessibilityIdentifier("vime.koreanLearned.export")
            } footer: {
                Text("文本每行为“词语 + Tab + 次数”，只保存在本机。")
            }
            Section {
                Button("清空韩语学习记录", systemImage: "trash", role: .destructive) {
                    confirmClearAll = true
                }
                .disabled(words.isEmpty)
                .accessibilityIdentifier("vime.koreanLearned.clearAll")
            }
        }
        .listStyle(.insetGrouped)
        .appReadableList()
        .onAppear { reload() }
        // The keyboard keeps learning in other apps; coming back shows it.
        .onChange(of: scenePhase) { _, phase in if phase == .active { reload() } }
        .confirmationDialog("清空韩语学习记录？", isPresented: $confirmClearAll, titleVisibility: .visible) {
            Button("清空韩语学习记录", role: .destructive) {
                store.clearAllAndPersist()
                words = []
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清空本机保存的所有韩语常用词和下一词联想记录，此操作无法撤销。")
        }
        .fileExporter(
            isPresented: $exporting,
            document: exportDocument,
            contentType: .plainText,
            defaultFilename: "VimeKoreanLearnedWords"
        ) { result in
            if case .failure(let error) = result {
                errorMessage = error.localizedDescription
            }
        }
        .alert("操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func reload() {
        words = store.allWords()
    }
}

extension KoreanPersonalLearningStore.WordRecord: Identifiable {
    var id: String { surface }
}
