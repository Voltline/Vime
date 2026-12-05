import Foundation

/// Variables in a user dictionary phrase, filled in when the phrase becomes a
/// candidate: `{date}` and `{time}`, or a date pattern of your own such as
/// `{date:yyyy年M月d日}` or `{date:M/d(E)}` (Unicode date field symbols).
/// Anything else in braces is left as it is.
nonisolated enum PhraseTemplate {
    static let defaultDatePattern = "yyyy-MM-dd"
    static let defaultTimePattern = "HH:mm"
    static let maximumPatternLength = 32

    static func containsVariable(_ text: String) -> Bool {
        text.contains("{date") || text.contains("{time")
    }

    /// The phrase with its variables filled in for `date`. Weekday and month
    /// names follow `locale` (ja for Japanese phrases, zh for Chinese ones).
    static func expand(_ text: String, at date: Date = Date(), locale: Locale) -> String {
        guard containsVariable(text) else { return text }
        var result = ""
        var rest = text[...]
        while let open = rest.firstIndex(of: "{") {
            result += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "}"),
                  let pattern = pattern(String(rest[rest.index(after: open)..<close])) else {
                result.append("{")
                rest = rest[rest.index(after: open)...]
                continue
            }
            result += format(date, pattern: pattern, locale: locale)
            rest = rest[rest.index(after: close)...]
        }
        return result + rest
    }

    /// `date`, `time`, `date:PATTERN` or `time:PATTERN`, or nil for other text.
    private static func pattern(_ body: String) -> String? {
        let parts = body.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let custom = parts.count == 2 ? String(parts[1]) : nil
        if let custom, custom.isEmpty || custom.count > maximumPatternLength || custom.contains("{") { return nil }
        switch parts[0] {
        case "date": return custom ?? defaultDatePattern
        case "time": return custom ?? defaultTimePattern
        default: return nil
        }
    }

    private static func format(_ date: Date, pattern: String, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = locale
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
