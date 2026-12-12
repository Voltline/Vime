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
        let key = locale.identifier + "\u{1F}" + pattern
        formattersLock.lock(); defer { formattersLock.unlock() }
        if let formatter = formatters[key] { return formatter.string(from: date) }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = locale
        // A kept formatter still follows a change of time zone.
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = pattern
        // Phrases are few and patterns repeat; a full table just starts over.
        if formatters.count >= 32 { formatters.removeAll() }
        formatters[key] = formatter
        return formatter.string(from: date)
    }

    /// Formatters are costly to make and are asked for on every key while a
    /// phrase with a variable matches. Used from the Japanese and Chinese
    /// worker queues, so the table and its formatters stay under the lock.
    private static let formattersLock = NSLock()
    nonisolated(unsafe) private static var formatters: [String: DateFormatter] = [:]
}
