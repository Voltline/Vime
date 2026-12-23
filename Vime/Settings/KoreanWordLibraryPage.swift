import VimeCore
import SwiftUI
import UniformTypeIdentifiers

/// The Korean page of 词库. Korean has no dictionary to add to: its words are
/// the ones `KoreanPersonalLearningStore` learned.
struct KoreanWordLibraryPage: View {
    @Environment(\.scenePhase) private var scenePhase
    private let store: KoreanPersonalLearningStore
    @State private var words: [KoreanPersonalLearningStore.WordRecord] = []
    @State private var confirmClear = false
    @State private var exporting = false
    @State private var file = WordLibraryExport()
    @State private var errorMessage: String?

    init(store: KoreanPersonalLearningStore = .shared) {
        self.store = store
    }

    var body: some View {
        List {
            WordLibraryHeader()
            Section {
                WordLibraryRow(title: "学到的", symbol: "brain", count: words.count, identifier: "vime.library.korean.learned") {
                    WordLibraryList(title: "学到的", words: $words, prompt: "搜索韩语词语",
                                    emptyNote: "用韩语输入选过或提交的词语会出现在这里。",
                                    matcher: { query in { $0.surface.localizedCaseInsensitiveContains(query) } },
                                    delete: { removed in removed.forEach { store.forgetAndPersist(word: $0.surface) } },
                                    footer: "删除后键盘会在下次输入时同步更新。") { word in
                        LabeledContent(word.surface) {
                            Text("选过 \(word.count) 次").font(.caption)
                        }
                    }
                }
            }
            Section {
                Button("导出", systemImage: "square.and.arrow.up") {
                    file = WordLibraryExport(document: .init(data: store.exportText()), type: .plainText, name: "VimeKoreanLearnedWords")
                    exporting = true
                }
                .disabled(words.isEmpty)
                .accessibilityIdentifier("vime.library.exportKorean")
            }
            Section {
                Button("清空学到的词", systemImage: "trash", role: .destructive) { confirmClear = true }
                    .disabled(words.isEmpty)
                    .accessibilityIdentifier("vime.library.clearKoreanLearned")
            }
        }
        .listStyle(.insetGrouped)
        .appReadableList()
        .onAppear { reload() }
        // The keyboard keeps learning in other apps; coming back shows it.
        .onChange(of: scenePhase) { _, phase in if phase == .active { reload() } }
        .confirmationDialog("清空韩语学到的词？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空学到的词", role: .destructive) { store.clearAllAndPersist(); words = [] }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清空本机保存的所有韩语常用词和下一词联想记录，此操作无法撤销。")
        }
        .fileExporter(isPresented: $exporting, document: file.document, contentType: file.type, defaultFilename: file.name) { result in
            if case .failure(let error) = result { errorMessage = error.localizedDescription }
        }
        .wordLibraryAlerts(error: $errorMessage)
    }

    private func reload() {
        words = store.allWords()
    }
}
