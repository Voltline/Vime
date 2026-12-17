import Foundation
import os

/// Core ML compiles each model for the device into Library/Caches
/// (`com.apple.e5rt.e5bundlecache`, about 80 MB per model) and never removes
/// old copies. A new install moves the model to a new path and an iOS update
/// changes the build, so each compiles again beside the old copies. A
/// keyboard ended by the system in the middle of a compile also leaves its
/// unfinished `.tmp` bundle. Without cleanup the extension's caches reached
/// several gigabytes.
///
/// Once per process, before the first model loads: after a new install or
/// an iOS update, the whole compile cache goes (everything in it is for the
/// old model paths or the old system); otherwise only unfinished bundles
/// older than a compile could take.
nonisolated enum CoreMLCompileCache {
    static let folderName = "com.apple.e5rt.e5bundlecache"
    /// A compile in progress is much younger; an older `.tmp` bundle was abandoned.
    static let abandonedAge: TimeInterval = 10 * 60
    static let markerKey = "vime.coreMLCompileCacheOwner"

    private static let once: Void = {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let removed = prune(caches: caches, owner: currentOwner(), defaults: .standard)
        if !removed.isEmpty {
            Logger(subsystem: "com.Voltline.Vime", category: "LanguageModel")
                .info("Removed \(removed.count, privacy: .public) stale Core ML compile cache item(s)")
        }
    }()

    static func pruneOnce() { _ = once }

    /// The install and the system the cache was compiled for. Every install,
    /// including an update, puts the app in a new bundle path.
    static func currentOwner() -> String {
        Bundle.main.bundlePath + "|" + ProcessInfo.processInfo.operatingSystemVersionString
    }

    /// Removes stale compile caches under `caches`, directly or one folder
    /// down (Core ML nests them under the bundle identifier). Returns what was removed.
    @discardableResult
    static func prune(caches: URL, owner: String, defaults: UserDefaults, now: Date = Date(),
                      fileManager: FileManager = .default) -> [URL] {
        var roots = [caches.appendingPathComponent(folderName, isDirectory: true)]
        if let children = try? fileManager.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil) {
            roots += children.map { $0.appendingPathComponent(folderName, isDirectory: true) }
        }
        roots = roots.filter { fileManager.fileExists(atPath: $0.path) }
        var removed: [URL] = []
        if defaults.string(forKey: markerKey) != owner {
            for root in roots where (try? fileManager.removeItem(at: root)) != nil { removed.append(root) }
            defaults.set(owner, forKey: markerKey)
            return removed
        }
        for root in roots {
            guard let walker = fileManager.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                                      options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in walker where url.lastPathComponent.contains(".tmp.") {
                walker.skipDescendants()
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                guard let modified, now.timeIntervalSince(modified) > abandonedAge else { continue }
                if (try? fileManager.removeItem(at: url)) != nil { removed.append(url) }
            }
        }
        return removed
    }
}
