import VimeCore
import SwiftUI
import UniformTypeIdentifiers

/// Exports the keyboard settings and user dictionaries to one file and reads
/// one back, for moving to a new device through Files.
struct KeyboardSettingsBackupView: View {
    static let contentType = UTType(filenameExtension: KeyboardSettingsBackup.fileExtension, conformingTo: .json) ?? .json

    @State private var exporting = false
    @State private var importing = false
    @State private var document = UserDictionaryDocument()
    @State private var message: String?
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                Button("导出设置备份", systemImage: "square.and.arrow.up") { export() }
                    .accessibilityIdentifier("vime.backup.export")
                Button("从备份恢复", systemImage: "square.and.arrow.down") { importing = true }
                    .accessibilityIdentifier("vime.backup.import")
            } footer: {
                Text("备份包含键盘设置、日语和中文用户词典，不含学习记录、皮肤、字体和剪贴板。恢复时覆盖备份里有的设置，词典与现有词条合并；下次打开键盘时生效。")
            }
            if let message {
                Section { Text(message).accessibilityIdentifier("vime.backup.message") }
            }
        }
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
            perform {
                let data = try readImport(result, limit: KeyboardSettingsBackup.maximumBytes)
                let summary = try KeyboardSettingsBackup.restore(data, defaults: KeyboardPreferences().store,
                                                                 japanese: JapaneseUserDictionaryStore(), chinese: ChineseUserDictionaryStore())
                message = String(localized: "已恢复 \(summary.settings) 项设置，日语词典新增 \(summary.japaneseWords) 条，中文词典新增 \(summary.chineseWords) 条。")
            }
        }
        .alert("备份操作失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private func export() {
        perform {
            document = UserDictionaryDocument(data: try KeyboardSettingsBackup.make(
                defaults: KeyboardPreferences().store, japanese: JapaneseUserDictionaryStore(), chinese: ChineseUserDictionaryStore()))
            exporting = true
        }
    }

    private func perform(_ work: () throws -> Void) {
        do { try work() } catch { errorMessage = error.localizedDescription }
    }
}
