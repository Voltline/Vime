import Foundation
import KanaKanjiConverterModule

/// azooKey's default dictionary ships once, inside the keyboard extension:
/// only VimeKeyboard links KanaKanjiConverterModuleWithDefaultDictionary, whose
/// resource bundle the app (and the tests it hosts) read through Bundle.keyboardResources.
nonisolated enum AzooKeyResources {
    static let bundleName = "AzooKeyKanaKanjiConverter_KanaKanjiConverterModuleWithDefaultDictionary"
    static let bundleURL = Bundle.keyboardResources.url(forResource: bundleName, withExtension: "bundle")
        ?? Bundle.main.bundleURL.appendingPathComponent("\(bundleName).bundle", isDirectory: true)

    static func dictionary() -> DicdataStore {
        DicdataStore(dictionaryURL: bundleURL.appendingPathComponent("Dictionary", isDirectory: true))
    }

    static func emojiReplacer() -> TextReplacer {
        TextReplacer {
            // Same file withDefaultEmojiDictionary picks on iOS 18.
            let name = if #available(iOS 18.4, *) { "emoji_all_E16.0.txt" } else { "emoji_all_E15.1.txt" }
            return bundleURL.appendingPathComponent("EmojiDictionary", isDirectory: true)
                .appendingPathComponent(name, isDirectory: false)
        }
    }
}
