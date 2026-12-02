import SwiftUI
import Combine

/// All temporary editors share one presenter; external files wait for drafts.
@MainActor
final class AppRouter: ObservableObject {
    enum Tab: Hashable { case typing, customize, settings }
    enum SettingsDestination: Hashable { case numberSymbols }
    enum Sheet: Identifiable {
        case skin(KeyboardSkinDocument), height
        /// An opened .vimeskin waiting for the user to add it; nothing is saved yet.
        case importSkin(KeyboardSkinDocument, fileSize: Int?)
        var id: String {
            switch self {
            case .skin(let doc): "skin-" + doc.id
            case .height: "height"
            case .importSkin(let doc, _): "import-" + doc.id
            }
        }
    }
    @Published var tab: Tab = .typing
    @Published var settingsPath: [SettingsDestination] = []
    @Published var sheet: Sheet?
    @Published private(set) var importing = false
    @Published private(set) var skinRevision = 0
    @Published var error: String?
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
        case .success(let url): pendingFiles.append(url)
        case .failure(let failure):
            // Cancelling the system picker is not an import error.
            if (failure as NSError).code != NSUserCancelledError { error = failure.localizedDescription }
        }
        processPendingFiles()
    }
    func finishExport() { filePickerPresented = false; processPendingFiles() }
    func openSkin(_ url: URL) {
        guard url.isFileURL else { return }
        pendingFiles.append(url)
        processPendingFiles()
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
    private func processPendingFiles() {
        guard error == nil, !sheetPresented, !filePickerPresented, !importing, !pendingFiles.isEmpty else { return }
        let url = pendingFiles.removeFirst()
        importing = true
        Task {
            do {
                let (document, fileSize) = try await Task.detached(priority: .userInitiated) {
                    let document = try KeyboardSkinDocument.read(from: url)
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                    Self.removeInboxCopy(url)
                    return (document, fileSize)
                }.value
                importing = false; tab = .customize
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
    /// the user keeps both, in which case the copy gets a new ID.
    func addImported(_ document: KeyboardSkinDocument, keepingBoth: Bool, select: Bool) throws {
        var document = document
        if keepingBoth { document.id = UUID().uuidString }
        // Save only after validation; a failed import leaves the selection intact.
        try store.save(document)
        if select { store.select(document) }
        skinRevision += 1
    }
    func acknowledgeError() { error = nil; processPendingFiles() }
}
