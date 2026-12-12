import Foundation

public enum KeyboardNumberSymbols {
    /// The rail shows each symbol as it types it, so the defaults are the marks themselves.
    public static let defaults = ["+", "-", "×", "/", "%", "¥", "(", ")", "=", ":", "@", "#"]
    public static let maximumCount = 32
    static let maximumLength = 4
    public static let settingsURL = URL(string: "vime://settings/number-symbols")!

    public static func normalized(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var symbols: [String] = []
        for value in values {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= maximumLength,
                  !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  seen.insert(text).inserted else { continue }
            symbols.append(text)
            if symbols.count == maximumCount { break }
        }
        return symbols
    }
}
