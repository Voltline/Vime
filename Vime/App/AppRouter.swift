import VimeCore
import SwiftUI
import Combine

/// All temporary editors share one presenter; external files wait for drafts.
@MainActor
final class AppRouter: ObservableObject {
    enum Tab: Hashable { case typing, customize, settings }
    enum SettingsDestination: Hashable { case numberSymbols, conversion }
    enum Sheet: Identifiable {
        case skin(KeyboardSkinDocument), height
        /// An opened .vimeskin waiting for the user to add it; nothing is saved yet.
        case importSkin(KeyboardSkinDocument, fileSize: Int?)
        case whatsNew
        var id: String {
            switch self {
            case .skin(let doc): "skin-" + doc.id
            case .height: "height"
            case .importSkin(let doc, _): "import-" + doc.id
            case .whatsNew: "whatsNew"
            }
        }
    }
    @Published var tab: Tab = .typing
    @Published var settingsPath: [SettingsDestination] = []
    @Published var sheet: Sheet?
    @Published private(set) var importing = false
    @Published private(set) var skinRevision = 0
    @Published var error: String?
    /// Name of the saved skin an opened file matches; the file is not imported again.
    @Published var alreadyImported: String?
    /// What became of an opened .vimekeyboard file, shown until acknowledged.
    @Published var keyboardImportMessage: String?
    private var pendingFiles: [URL] = []
    private var sheetPresented = false
    private var filePickerPresented = false
    private let store: KeyboardSkinStore
    init(store: KeyboardSkinStore? = nil) { self.store = store ?? KeyboardSkinStore() }

    func present(_ sheet: Sheet) {
        guard !sheetPresented, !importing, !filePickerPresented else { return }
        sheetPresented = true; self.sheet = sheet
    }
    func sheetDismissed() {
        sheetPresented = false; skinRevision += 1
        processPendingFiles()
    }
    func beginFilePicker() { filePickerPresented = true }
    func finishFilePicker(_ result: Result<URL, Error>) {
        filePickerPresented = false
        switch result {
        case .success(let url): enqueue(url)
        case .failure(let failure):
            // Cancelling the system picker is not an import error.
            if (failure as NSError).code != NSUserCancelledError { error = failure.localizedDescription }
        }
        processPendingFiles()
    }
    func finishExport() { filePickerPresented = false; processPendingFiles() }
    func openSkin(_ url: URL) {
        guard url.isFileURL else { return }
        enqueue(url)
        processPendingFiles()
    }
    func openConversionSettings() {
        tab = .settings
        settingsPath = [.conversion]
    }
    func openURL(_ url: URL) {
        if url == KeyboardAppLinks.settings {
            tab = .settings
            settingsPath = []
        } else if url == KeyboardNumberSymbols.settingsURL {
            tab = .settings
            settingsPath = [.numberSymbols]
        } else { openSkin(url) }
    }
    /// The system may delete a shared file right after opening Vime, and the queue can wait
    /// behind a draft, so each file is copied into the app's own staging folder at once.
    private func enqueue(_ url: URL) {
        do { pendingFiles.append(try Self.stage(url)) } catch {
            if self.error == nil { self.error = error.localizedDescription }
        }
    }
    nonisolated static var stagingDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("IncomingSkins", isDirectory: true)
    }
    nonisolated private static func stage(_ url: URL) throws -> URL {
        let url = selfSharedSource(url) ?? url
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let folder = stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent(url.lastPathComponent)
        do { try FileManager.default.copyItem(at: url, to: copy) } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        removeInboxCopy(url)
        return copy
    }
    /// Sharing a skin to Vime itself: the share sheet deletes its copy under our own tmp
    /// before the URL arrives, but the file written for it is still in SharedSkins.
    nonisolated static func selfSharedSource(_ url: URL) -> URL? {
        let manager = FileManager.default
        let tmp = manager.temporaryDirectory.resolvingSymlinksInPath().path + "/"
        guard !manager.fileExists(atPath: url.path),
              url.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(tmp),
              let folders = try? manager.contentsOfDirectory(at: KeyboardSkinShareItem.directory,
                                                             includingPropertiesForKeys: nil) else { return nil }
        return folders.map { $0.appendingPathComponent(url.lastPathComponent) }
            .compactMap { file in
                (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { (file, $0) }
            }
            .max { $0.1 < $1.1 }?.0
    }
    private func processPendingFiles() {
        guard error == nil, alreadyImported == nil, keyboardImportMessage == nil, !sheetPresented, !filePickerPresented,
              !importing, !pendingFiles.isEmpty else { return }
        let url = pendingFiles.removeFirst()
        if url.pathExtension.lowercased() == KeyboardCustomKeyboard.fileExtension {
            importKeyboard(url)
            return
        }
        importing = true
        let directory = store.directory
        Task {
            do {
                let (document, fileSize, existing) = try await Task.detached(priority: .userInitiated) {
                    // The staged copy is ours; drop it whether or not it decodes.
                    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                    let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                    let document = try KeyboardSkinDocument.read(from: url)
                    let existing = document.contentHash.flatMap { KeyboardSkinStore.skin(matching: $0, in: directory) }
                    return (document, fileSize, existing)
                }.value
                importing = false; tab = .customize
                // The same look is already saved: say so instead of offering a duplicate.
                if let existing { alreadyImported = existing.name; return }
                present(.importSkin(document, fileSize: fileSize))
            } catch {
                importing = false; self.error = error.localizedDescription
                // Keep subsequent files queued until the error is acknowledged.
            }
        }
    }
    /// AirDrop and "Open in" copy files into Documents/Inbox; the skin is kept in the store instead.
    nonisolated private static func removeInboxCopy(_ url: URL) {
        guard let inbox = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL,
              url.standardizedFileURL.deletingLastPathComponent() == inbox else { return }
        try? FileManager.default.removeItem(at: url)
    }
    func hasSkin(_ id: String) -> Bool { store.summaries().contains { $0.id == id } }
    /// Saves a previewed skin. An existing skin with the same ID is replaced unless
    /// the user keeps both, in which case the copy gets a new ID. A skin added
    /// next to others (a kept copy, or a shared built-in look, which has a fresh
    /// ID each time) gets a numbered name when the name is already in use.
    func addImported(_ document: KeyboardSkinDocument, keepingBoth: Bool, select: Bool) throws {
        var document = document
        if keepingBoth { document.id = UUID().uuidString }
        let others = store.summaries().filter { $0.id != document.id }.map(\.name)
        document.name = Self.copyName(document.name, taken: Set(others))
        // Save only after validation; a failed import leaves the selection intact.
        try store.save(document)
        if select { store.select(document) }
        skinRevision += 1
    }
    /// "系统" becomes "系统 2", and "系统 2" becomes "系统 3", skipping names already in use.
    static func copyName(_ name: String, taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        var base = name, number = 2
        // A huge trailing number is part of the name; counting past it would overflow.
        if let space = name.lastIndex(of: " "), let value = Int(name[name.index(after: space)...]), (1..<1_000_000).contains(value) {
            base = String(name[..<space]); number = value + 1
        }
        while true {
            let suffix = " \(number)"
            // Skin names are limited to 60 characters.
            let candidate = String(base.prefix(60 - suffix.count)) + suffix
            if !taken.contains(candidate) { return candidate }
            number += 1
        }
    }
    func acknowledgeError() { error = nil; processPendingFiles() }
    /// A custom keyboard file is small: it is added at once, to the end of the list and the rotation.
    private func importKeyboard(_ url: URL) {
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        tab = .customize
        let preferences = KeyboardPreferences()
        var all = preferences.customKeyboards
        guard let data = try? Data(contentsOf: url), data.count < 1_000_000,
              var keyboard = KeyboardCustomKeyboard.importing(data) else {
            keyboardImportMessage = String(localized: "无法读取这个键盘文件。")
            return
        }
        guard all.keyboards.count < KeyboardCustomKeyboards.maximumCount else {
            keyboardImportMessage = String(localized: "自定义键盘已满 \(KeyboardCustomKeyboards.maximumCount) 个，删除一个后再导入。")
            return
        }
        keyboard.name = KeyboardCustomKeyboardsView.uniqueName(keyboard.name, among: all.keyboards)
        all.keyboards.append(keyboard)
        all.enabled.insert(keyboard.id)
        preferences.customKeyboards = all
        keyboardImportMessage = String(localized: "已导入「\(keyboard.name)」并加入语言切换。")
    }
    func acknowledgeKeyboardImport() { keyboardImportMessage = nil; processPendingFiles() }
    func acknowledgeAlreadyImported() { alreadyImported = nil; processPendingFiles() }
}
