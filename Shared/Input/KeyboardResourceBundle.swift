import Foundation

extension Bundle {
    /// The large lexicons ship once, inside the keyboard extension; the app
    /// (and the tests it hosts) read them from the embedded extension.
    nonisolated static let keyboardResources: Bundle = {
        if Bundle.main.url(forResource: "KoreanLexicon", withExtension: "bin") != nil { return .main }
        if let url = Bundle.main.builtInPlugInsURL?.appendingPathComponent("VimeKeyboard.appex"),
           let bundle = Bundle(url: url) { return bundle }
        return .main
    }()
}
