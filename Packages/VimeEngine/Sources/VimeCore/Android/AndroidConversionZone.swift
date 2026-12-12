#if os(Android)
import Foundation

/// Android can expose an ambiguous abbreviation (e.g. CST) to Foundation.
/// Prefer the device's IANA zone, falling back to its current offset if the
/// bundled time-zone database cannot resolve the name or differs from Android.
nonisolated final class AndroidConversionZone: @unchecked Sendable {
    static let shared = AndroidConversionZone()
    private let lock = NSLock()
    private var zone: TimeZone?

    func update(id: String, offset: Int) {
        let resolved = TimeZone(identifier: id)
        let value = resolved?.secondsFromGMT() == offset ? resolved : TimeZone(secondsFromGMT: offset)
        lock.withLock { zone = value }
    }

    var current: TimeZone { lock.withLock { zone } ?? .current }
}

// ChineseInputSession calls the three-argument form. Supply the explicit zone
// to the shared implementation without changing the process's global TZ.
extension ChineseSpecialConversions {
    static func candidates(for input: String, now: Date, options: Options) -> [Candidate] {
        candidates(for: input, now: now, options: options, timeZone: AndroidConversionZone.shared.current)
    }
}
#endif
