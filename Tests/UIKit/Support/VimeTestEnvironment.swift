import XCTest

/// The test bundle's principal class. Keyboards built from stored settings
/// read the App Group, which a simulator keeps between runs (a skin or font
/// picked by hand changed what the keyboard tests saw). Each run starts from
/// empty App Group settings, with the input language pinned to Japanese,
/// Chinese input on in simplified characters and live conversion off (it
/// changes what typing shows); the previous settings are kept in a file and
/// restored afterwards, or on the next run if this one crashed. Key hit calibration stays in
/// memory, so taps one run teaches never move the keys of the next. The
/// leftover-mark flag uses a private suite.
func requireBundledV42Model() throws -> VimeLanguageModel {
    do { return try VimeLanguageModel() }
    catch VimeLanguageModel.Failure.resources { throw XCTSkip("V4.2 model retired") }
}

@objc(VimeTestEnvironment)
final class VimeTestEnvironment: NSObject, XCTestObservation {
    private static let orphanedMarkSuite = "VimeTestEnvironment.orphanedMark"
    private static let backup = FileManager.default.temporaryDirectory.appendingPathComponent("VimeTestEnvironment.appGroup.plist")

    override init() {
        super.init()
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    func testBundleWillStart(_ testBundle: Bundle) {
        JapaneseCandidateWorker.LanguageModelStorage.testBundle = testBundle
        MainActor.assumeIsolated {
            KeyHitCalibration.shared = KeyHitCalibration(directory: nil)
            // A leftover-mark flag from one test must not clear the next test's input.
            UserDefaults().removePersistentDomain(forName: Self.orphanedMarkSuite)
            KeyboardOrphanedMark.sharedDefaults = UserDefaults(suiteName: Self.orphanedMarkSuite)
            Self.isolateAppGroupSettings()
            let preferences = KeyboardPreferences()
            preferences.inputLanguage = .japanese
            preferences.chineseInputEnabled = true
            preferences.liveConversion = false
            preferences.setTraditionalChinese(false, for: .fullPinyin)
        }
    }

    /// Backs up the App Group settings (unless a crashed run left its backup)
    /// and empties them.
    private static func isolateAppGroupSettings() {
        guard KeyboardPreferences.sharedStore() != nil else { return }
        let suite = KeyboardPreferences.appGroup
        if !FileManager.default.fileExists(atPath: backup.path) {
            let current = UserDefaults.standard.persistentDomain(forName: suite) ?? [:]
            try? PropertyListSerialization.data(fromPropertyList: current, format: .binary, options: 0).write(to: backup, options: .atomic)
        }
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    private static func restoreAppGroupSettings() {
        guard KeyboardPreferences.sharedStore() != nil, let data = try? Data(contentsOf: backup),
              let saved = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return }
        UserDefaults.standard.setPersistentDomain(saved, forName: KeyboardPreferences.appGroup)
        try? FileManager.default.removeItem(at: backup)
    }

    func testCaseWillStart(_ testCase: XCTestCase) {
        KeyboardOrphanedMark.sharedDefaults?.removeObject(forKey: KeyboardOrphanedMark.defaultsKey)
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        Self.restoreAppGroupSettings()
    }
}
