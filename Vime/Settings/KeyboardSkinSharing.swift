import SwiftUI
import UniformTypeIdentifiers

/// A skin handed to the share sheet. The .vimeskin file is written only when
/// the user picks a destination, so listing many skins stays cheap.
struct KeyboardSkinShareItem: Transferable {
    enum Source: Sendable { case stored(URL), document(KeyboardSkinDocument) }
    let name: String
    let source: Source

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .vimeSkin) { item in
            SentTransferredFile(try item.writeTemporaryFile())
        }
    }
    /// Recipients see the skin name as the file name, so it must carry the extension.
    static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("SharedSkins", isDirectory: true)
    }
    func writeTemporaryFile() throws -> URL {
        Self.removeStaleFiles()
        let folder = Self.directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(Self.fileName(name)).appendingPathExtension("vimeskin")
        let document = switch source {
        case .stored(let file): try KeyboardSkinDocument.read(from: file)
        case .document(let document): document
        }
        try document.encoded().write(to: url, options: .atomic)
        return url
    }
    /// Files of earlier shares. The share sheet, and a share to Vime itself
    /// (AppRouter.selfSharedSource), are done with them within moments.
    static func removeStaleFiles(in directory: URL = Self.directory, olderThan age: TimeInterval = 600, now: Date = Date()) {
        let manager = FileManager.default
        guard let folders = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        for folder in folders {
            guard let date = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(date) > age else { continue }
            try? manager.removeItem(at: folder)
        }
    }
    static func fileName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        // Reserve room for both extensions. One grapheme may span many bytes.
        var stem = ""
        for character in cleaned.prefix(60) {
            let next = stem + String(character)
            guard next.utf8.count <= 240 else { break }
            stem = next
        }
        return stem.isEmpty || stem.hasPrefix(".") ? "Vime Skin" : stem
    }
    var preview: SharePreview<KeyboardSkinSnapshot, Never> {
        SharePreview(name, image: KeyboardSkinSnapshot(source: source))
    }
}

/// The keyboard picture shown at the top of the share sheet, rendered on demand.
struct KeyboardSkinSnapshot: Transferable {
    let source: KeyboardSkinShareItem.Source
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { snapshot in
            let document = switch snapshot.source {
            case .stored(let file): try KeyboardSkinDocument.read(from: file)
            case .document(let document): document
            }
            return try await MainActor.run {
                guard let data = Self.image(document).pngData() else { throw KeyboardSkinDocument.SkinError.image }
                return data
            }
        }
    }
    @MainActor static func image(_ document: KeyboardSkinDocument, size: CGSize = CGSize(width: 360, height: 200)) -> UIImage {
        let view = SkinPreview.Preview(frame: CGRect(origin: .zero, size: size))
        view.layer.cornerRadius = 16
        view.apply(document); view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat(); format.scale = 2
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIBezierPath(roundedRect: view.bounds, cornerRadius: 16).addClip()
            view.layer.render(in: context.cgContext)
        }
    }
}

/// Opening a .vimeskin shows the skin before anything is saved.
struct KeyboardSkinImportView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var router: AppRouter
    let document: KeyboardSkinDocument
    let fileSize: Int?
    @State private var keepsBoth = false
    @State private var error: String?

    var body: some View {
        let conflict = router.hasSkin(document.id)
        NavigationStack {
            Form {
                Section {
                    SkinPreview(document: document).frame(height: 190)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel("皮肤预览")
                }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                Section {
                    LabeledContent("名称", value: document.name)
                    if !document.author.isEmpty { LabeledContent("作者", value: document.author) }
                    if !document.images.isEmpty {
                        LabeledContent("图片", value: String(localized: "\(document.images.count) 张"))
                    }
                    if let fileSize {
                        LabeledContent("文件大小", value: ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file))
                    }
                }
                if conflict {
                    Section {
                        Picker("已有这款皮肤", selection: $keepsBoth) {
                            Text("替换原来的").tag(false)
                            Text("另存一份").tag(true)
                        }
                        .pickerStyle(.inline).labelsHidden()
                    } header: { Text("已有这款皮肤") } footer: {
                        Text(keepsBoth ? "两份都会保留。" : "原来的版本会被覆盖。")
                    }
                }
                Section {
                    Button { add(select: true) } label: { Text("添加并使用").fontWeight(.semibold) }
                        .accessibilityIdentifier("vime.skin.import.use")
                    Button("仅添加") { add(select: false) }
                        .accessibilityIdentifier("vime.skin.import.add")
                }
            }
            .navigationTitle("导入皮肤").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .alert("皮肤导入失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
        }
    }
    private func add(select: Bool) {
        do {
            try router.addImported(document, keepingBoth: router.hasSkin(document.id) && keepsBoth, select: select)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
