import Foundation

/// Named numbers that new code can read, so the eval client can try values
/// and code paths without a new build:
///
///     if EvalKnobs.isOn("zh.newGate") { ... }
///     let margin = EvalKnobs.value("zh.gateMargin", default: 2.5)
///
/// Outside eval builds (no VIME_EVAL condition) both just return the
/// default, so shipped behaviour is exactly the default. In eval builds the
/// client sets `values` per variant (`knobs` in the variant spec), and every
/// knob read is listed with its default in the run's knobs.json.
nonisolated enum EvalKnobs {
#if VIME_EVAL
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current: [String: Double] = [:]
    nonisolated(unsafe) private static var read: [String: Double] = [:]

    /// The variant's values; knobs it leaves out read their defaults.
    static var values: [String: Double] {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
    /// Every knob read so far, with its default.
    static var seen: [String: Double] { lock.withLock { read } }

    static func value(_ name: String, default fallback: Double) -> Double {
        lock.withLock {
            read[name] = fallback
            return current[name] ?? fallback
        }
    }
#else
    @inline(__always) static func value(_ name: String, default fallback: Double) -> Double { fallback }
#endif

    @inline(__always) static func isOn(_ name: String, default fallback: Bool = false) -> Bool {
        value(name, default: fallback ? 1 : 0) != 0
    }
}
