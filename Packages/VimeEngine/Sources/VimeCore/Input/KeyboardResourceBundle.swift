import Foundation

extension Bundle {
    /// The large lexicons ship once, inside the keyboard extension; the app
    /// (and the tests it hosts) read them from the embedded extension. On
    /// Android they are unpacked into the folder the engine names.
    nonisolated static let keyboardResources: Bundle = {
        #if os(Android)
        return VimePlatform.resourcesURL.flatMap(Bundle.init(url:)) ?? .main
        #else
        #if DEBUG && os(macOS)
        // SwiftPM tests run outside the keyboard extension.
        if let path = ProcessInfo.processInfo.environment["VIME_TEST_KEYBOARD_RESOURCES"],
           let bundle = Bundle(path: path) { return bundle }
        #endif
        if Bundle.main.url(forResource: "KoreanLexicon", withExtension: "bin") != nil { return .main }
        if let url = Bundle.main.builtInPlugInsURL?.appendingPathComponent("VimeKeyboard.appex"),
           let bundle = Bundle(url: url) { return bundle }
        return .main
        #endif
    }()

    /// The small resources both the app and the keyboard carry: their own
    /// bundle on iOS, the engine's resource folder on Android.
    nonisolated static var sharedResources: Bundle {
        #if os(Android)
        keyboardResources
        #else
        .main
        #endif
    }
}
