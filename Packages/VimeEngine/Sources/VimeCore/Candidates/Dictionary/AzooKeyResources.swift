import Foundation
import KanaKanjiConverterModule

/// azooKey's default dictionary ships once, inside the keyboard extension:
/// only VimeKeyboard links KanaKanjiConverterModuleWithDefaultDictionary, whose
/// resource bundle the app (and the tests it hosts) read through Bundle.keyboardResources.
nonisolated enum AzooKeyResources {
    static let bundleName = "AzooKeyKanaKanjiConverter_KanaKanjiConverterModuleWithDefaultDictionary"
    static let bundleURL = testBundleURL ?? Bundle.keyboardResources.url(forResource: bundleName, withExtension: "bundle")
        ?? Bundle.main.bundleURL.appendingPathComponent("\(bundleName).bundle", isDirectory: true)
    /// Where the files are: the bundle itself on iOS, Contents/Resources on macOS.
    static var resourcesURL: URL { Bundle(url: bundleURL)?.resourceURL ?? bundleURL }

    /// SwiftPM tests on macOS run from the xctest tool's folder, away from
    /// the bundle; they name it here.
    private static var testBundleURL: URL? {
        #if DEBUG && os(macOS)
        ProcessInfo.processInfo.environment["VIME_AZOOKEY_BUNDLE"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        #else
        nil
        #endif
    }

    static func dictionary() -> DicdataStore {
        DicdataStore(dictionaryURL: resourcesURL.appendingPathComponent("Dictionary", isDirectory: true))
    }

    static func emojiReplacer() -> TextReplacer {
        TextReplacer {
            // Same file withDefaultEmojiDictionary picks on iOS 18.
            let name = if #available(iOS 18.4, *) { "emoji_all_E16.0.txt" } else { "emoji_all_E15.1.txt" }
            return resourcesURL.appendingPathComponent("EmojiDictionary", isDirectory: true)
                .appendingPathComponent(name, isDirectory: false)
        }
    }
}
