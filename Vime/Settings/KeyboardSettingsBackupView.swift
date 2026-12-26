import VimeCore
import SwiftUI
import UniformTypeIdentifiers

/// Exports the keyboard settings, user dictionaries and, unless switched off,
/// what input learned to one file and reads one back, for moving to a new
/// device through Files.
struct KeyboardSettingsBackupView: View {
    static let contentType = UTType(filenameExtension: KeyboardSettingsBackup.fileExtension, conformingTo: .json) ?? .json

    @State private var exporting = false
    @State private var preparing = false
    @State private var includeLearning = true
    @State private var importing = false
    @State private var document = UserDictionaryDocument()
    @State private var message: String?
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                Toggle("包含学习记录", isOn: $includeLearning)
                    .accessibilityIdentifier("vime.backup.includeLearning")
                Button("导出设置备份", systemImage: "square.and.arrow.up") { export() }
                    .accessibilityIdentifier("vime.backup.export")
                Button("从备份恢复", systemImage: "square.and.arrow.down") { importing = true }
                    .accessibilityIdentifier("vime.backup.import")
            } footer: {
                Text("备份包含键盘设置、日语和中文里你添加的词，以及中文、日语和韩语的学习记录和导入的词（可关闭），不含皮肤、字体和剪贴板。恢复时覆盖备份里有的设置，词库和学习记录与现有内容合并；下次打开键盘时生效。")
            }
            if let message {
                Section { Text(message).accessibilityIdentifier("vime.backup.message") }
            }
        }
        .disabled(preparing)
        .appReadableList()
        .navigationTitle("设置备份").navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $exporting, document: document, contentType: Self.contentType,
                      defaultFilename: KeyboardSettingsBackup.suggestedFileName()) { result in
            switch result {
            case .success: message = String(localized: "已导出设置备份。")
            case .failure(let error): errorMessage = error.localizedDescription
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [Self.contentType, .json]) { result in
            restore(result)
        }
        .alert("备份操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    /// Reading Chinese learning copies and exports Rime's database, so the
    /// file is made off the main thread.
    private func export() {
        message = nil
        preparing = true
        let learning = includeLearning
        Task {
            defer { preparing = false }
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try KeyboardSettingsBackup.make(defaults: KeyboardPreferences().store, japanese: JapaneseUserDictionaryStore(),
                                                    chinese: ChineseUserDictionaryStore(), learning: learning ? .shared() : nil)
                }.value
                document = UserDictionaryDocument(data: data)
                exporting = true
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func restore(_ result: Result<URL, Error>) {
        message = nil
        preparing = true
        Task {
            defer { preparing = false }
            do {
                // Keep the stores and the non-Sendable summary on the worker.
                let notice = try await Task.detached(priority: .userInitiated) {
                    let data = try readImport(result, limit: KeyboardSettingsBackup.maximumBytes)
                    let summary = try KeyboardSettingsBackup.restore(
                        data, defaults: KeyboardPreferences().store, japanese: JapaneseUserDictionaryStore(),
                        chinese: ChineseUserDictionaryStore(), learning: .shared())
                    return String(localized: "已恢复 \(summary.settings) 项设置，日语词典新增 \(summary.japaneseWords) 条，中文词典新增 \(summary.chineseWords) 条。")
                        + (summary.learnedRecords > 0 ? String(localized: "学习记录新增 \(summary.learnedRecords) 条。") : "")
                }.value
                message = notice
            } catch { errorMessage = error.localizedDescription }
        }
    }
}
