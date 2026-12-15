import Foundation

extension NativeEngine {
    /// The dictionary the keyboard carries, `native.vdict`, with the host's
    /// tables beside it in the same bundle; nil where it carries none.
    public nonisolated static var bundledDictionary: URL? {
        Bundle.keyboardResources.url(forResource: "native", withExtension: "vdict")
    }

    /// One engine per process, opened on first use and shared by every
    /// language's session. Nil when there is no dictionary or it fails its
    /// check; the keyboard then keeps the older engines.
    public static func bundled() -> NativeEngine? {
        if let shared { return shared }
        guard !openFailed, let dictionary = bundledDictionary else { return nil }
        let fileManager = FileManager.default
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vime/Native", isDirectory: true)
        let store = personalStoreDirectory()
        try? fileManager.createDirectory(at: caches, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: store, withIntermediateDirectories: true)
        let started = ProcessInfo.processInfo.systemUptime
        let size = (try? dictionary.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Double.init) ?? -1
        do {
            let instance = try NativeEngine(dictionary: dictionary, privateCache: caches,
                                            personalStore: store.appendingPathComponent("personal.vusr"))
            instance.syncsSharedUserStores = true
            shared = instance
#if DEBUG && targetEnvironment(simulator)
            let isIsolatedUITest = UserDefaults(suiteName: KeyboardPreferences.appGroup)?.string(forKey: "VimeExtensionLearningTestID") != nil
#else
            let isIsolatedUITest = false
#endif
            if !isIsolatedUITest {
                LegacyLearningMigrator.importIfNeeded(into: instance)
            }
            var fields = KeyboardDiagnosticLog.memory()
            fields["ms"] = (ProcessInfo.processInfo.systemUptime - started) * 1000
            fields["dictionaryMiB"] = size / 1_048_576
            KeyboardDiagnosticLog.record(.engineOpened, fields)
        } catch {
            openFailed = true
            KeyboardDiagnosticLog.record(.engineOpenFailed, ["ms": (ProcessInfo.processInfo.systemUptime - started) * 1000,
                                                             "dictionaryMiB": size / 1_048_576])
        }
        return shared
    }

    nonisolated(unsafe) private static var shared: NativeEngine?
    nonisolated(unsafe) private static var openFailed = false

    /// As with Rime's learned words, the keyboard extension owns the
    /// personal store in the App Group and the app keeps its own, so two
    /// processes never write one file.
    nonisolated static func personalStoreDirectory() -> URL {
        let local = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        guard Bundle.main.bundleURL.pathExtension == "appex" else {
            return local.appendingPathComponent("Vime/NativeApp", isDirectory: true)
        }
        let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup) ?? local
#if DEBUG && targetEnvironment(simulator)
        // Installed-extension UI tests use their own store, never normal history.
        if let id = UserDefaults(suiteName: KeyboardPreferences.appGroup)?.string(forKey: "VimeExtensionLearningTestID"),
           let uuid = UUID(uuidString: id) {
            return root.appendingPathComponent("Vime/Testing/Native/" + uuid.uuidString, isDirectory: true)
        }
#endif
        return root.appendingPathComponent("Vime/Native", isDirectory: true)
    }
}
