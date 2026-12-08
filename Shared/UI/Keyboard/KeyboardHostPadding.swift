import CoreGraphics
import Foundation

/// After a system keyboard, iOS keeps that keyboard's top padding in the
/// shell (17 pt after English, 21 after emoji) and draws it above the next
/// custom keyboard. Nothing in the extension reports it, so it is inferred:
/// - When the host recomputes the keyboard's height it first sizes the root
///   to its default height plus the padding. The smallest such frame seen
///   at a width is the default, so the difference is the padding.
/// - Back in the same document, focus never moved: the user went to another
///   keyboard and came back, so assume the system keyboard's padding.
/// - Otherwise the host reuses its cached state and the last value stands.
struct KeyboardHostPadding: Equatable {
    static let afterSystemKeyboard: CGFloat = 17
    /// Larger differences are not padding.
    static let largest: CGFloat = 50

    private(set) var padding: CGFloat = 0
    private(set) var lastDocument: UUID?
    /// The host's default height by rounded width.
    private(set) var defaultHeights: [Int: CGFloat] = [:]
    private var returning = false

    init(lastDocument: UUID? = nil, defaultHeights: [Int: CGFloat] = [:]) {
        self.lastDocument = lastDocument
        self.defaultHeights = defaultHeights
    }

    mutating func appear(document: UUID?) {
        returning = document != nil && document == lastDocument
        if let document { lastDocument = document }
        if returning { padding = Self.afterSystemKeyboard }
    }

    /// The root resized from `old` to `new` points tall. `ownHeights` are the
    /// heights we ask for, which say nothing about the host.
    mutating func resized(from old: CGFloat, to new: CGFloat, width: CGFloat, ownHeights: [CGFloat]) {
        let own = ownHeights.max() ?? 0
        guard new > 0, old > own * 1.5, new < own + Self.largest,
              !ownHeights.contains(where: { abs($0 - new) < 1 }) else { return }
        let key = Int(width.rounded())
        if let base = defaultHeights[key], new > base - 0.5 {
            let extra = (new - base).rounded()
            if extra <= Self.largest { padding = extra }
        } else if defaultHeights[key] != nil || !returning {
            // A first or smaller default. Back from another keyboard, the
            // first frame may already include padding: don't learn from it.
            defaultHeights[key] = new
            padding = 0
        }
    }
}
