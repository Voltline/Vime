import XCTest

final class CoreMLCompileCacheTests: XCTestCase {
    private var caches: URL!
    private var defaults: UserDefaults!
    private let suite = "CoreMLCompileCacheTests"

    override func setUpWithError() throws {
        caches = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: caches)
        defaults.removePersistentDomain(forName: suite)
    }

    /// Lays out Core ML's cache as on the device:
    /// Caches/<bundle id>/com.apple.e5rt.e5bundlecache/<os build>/<hash>/<hash>[.tmp.<pid>_<n>].bundle
    @discardableResult
    private func bundle(_ name: String, age: TimeInterval) throws -> URL {
        let url = caches.appendingPathComponent("com.Voltline.Vime.Keyboard/\(CoreMLCompileCache.folderName)/24C69/ABC/\(name)/H17.bundle",
                                                isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(count: 16).write(to: url.appendingPathComponent("program"))
        let top = url.deletingLastPathComponent()
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: top.path)
        return top
    }

    private var root: URL {
        caches.appendingPathComponent("com.Voltline.Vime.Keyboard/\(CoreMLCompileCache.folderName)")
    }

    func testNewInstallRemovesTheWholeCacheOnce() throws {
        try bundle("DEF.bundle", age: 3600)
        defaults.set("old-install|Version 27.3 (Build 24C69)", forKey: CoreMLCompileCache.markerKey)
        let removed = CoreMLCompileCache.prune(caches: caches, owner: "new-install|Version 27.3 (Build 24C69)", defaults: defaults)
        XCTAssertEqual(removed.map { $0.standardizedFileURL.path }, [root.standardizedFileURL.path])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        // The model compiles again; the same install keeps it.
        let fresh = try bundle("DEF.bundle", age: 3600)
        XCTAssertTrue(CoreMLCompileCache.prune(caches: caches, owner: "new-install|Version 27.3 (Build 24C69)", defaults: defaults).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
    }

    func testFirstRunWithoutMarkerClearsLeftovers() throws {
        try bundle("DEF.bundle", age: 3600)
        XCTAssertFalse(CoreMLCompileCache.prune(caches: caches, owner: "a|b", defaults: defaults).isEmpty)
        XCTAssertEqual(defaults.string(forKey: CoreMLCompileCache.markerKey), "a|b")
    }

    func testSystemUpdateCountsAsNewOwner() throws {
        try bundle("DEF.bundle", age: 60)
        defaults.set("install|Version 27.3 (Build 24C69)", forKey: CoreMLCompileCache.markerKey)
        CoreMLCompileCache.prune(caches: caches, owner: "install|Version 27.4 (Build 24D10)", defaults: defaults)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func testSameInstallRemovesOnlyAbandonedCompiles() throws {
        let finished = try bundle("DEF.bundle", age: 3 * 86400)
        let abandoned = try bundle("DEF.tmp.4284_4822436736.bundle", age: 3600)
        let running = try bundle("DEF.tmp.5120_1.bundle", age: 30)
        defaults.set("install|os", forKey: CoreMLCompileCache.markerKey)
        let removed = CoreMLCompileCache.prune(caches: caches, owner: "install|os", defaults: defaults)
        XCTAssertEqual(removed.map(\.lastPathComponent), [abandoned.lastPathComponent])
        XCTAssertTrue(FileManager.default.fileExists(atPath: finished.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: running.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: abandoned.path))
    }

    func testNothingToDoWithoutCache() {
        XCTAssertTrue(CoreMLCompileCache.prune(caches: caches, owner: "a|b", defaults: defaults).isEmpty)
    }
}
