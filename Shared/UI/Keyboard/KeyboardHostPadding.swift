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
/// - A host that reuses its cache sizes the root to the height we last asked
///   for in that app: our full height minus the padding we gave back then.
///   That padding still stands there.
/// - Otherwise the last value stands.
struct KeyboardHostPadding: Equatable {
    static let afterSystemKeyboard: CGFloat = 17
    /// Larger differences are not padding.
    static let largest: CGFloat = 50

    private(set) var padding: CGFloat = 0
    private(set) var lastDocument: UUID?
    /// The host's default height by rounded width.
    private(set) var defaultHeights: [Int: CGFloat] = [:]
    /// Paddings we have given back, so a host's cached height can be read.
    private(set) var givenBack: Set<CGFloat> = [0, afterSystemKeyboard]
    private var returning = false

    init(lastDocument: UUID? = nil, defaultHeights: [Int: CGFloat] = [:], givenBack: Set<CGFloat> = []) {
        self.lastDocument = lastDocument
        self.defaultHeights = defaultHeights
        self.givenBack = givenBack.union([0, Self.afterSystemKeyboard])
    }

    mutating func appear(document: UUID?) {
        returning = document != nil && document == lastDocument
        if let document { lastDocument = document }
        if returning { set(Self.afterSystemKeyboard) }
    }

    private mutating func set(_ value: CGFloat) {
        padding = value
        givenBack.insert(value)
    }

    /// The root resized from `old` to `new` points tall. `fullHeight` is our
    /// height with nothing given back; `givesBack` says whether the layout
    /// gives padding back (our height is then `fullHeight - padding`).
    mutating func resized(from old: CGFloat, to new: CGFloat, width: CGFloat, fullHeight full: CGFloat, givesBack: Bool) {
        guard new > 0, old > full * 1.5, new < full + Self.largest else { return }
        let echoed = (full - new).rounded()
        if abs(new - full) < 1 || (givesBack && givenBack.contains(echoed)) {
            // The host's cached height for this app. Back from another
            // keyboard, the padding came after it was cached.
            if givesBack, !returning { set(max(0, echoed)) }
            return
        }
        let key = Int(width.rounded())
        if let base = defaultHeights[key], new > base - 0.5 {
            let extra = (new - base).rounded()
            if extra <= Self.largest { set(extra) }
        } else if defaultHeights[key] != nil || !returning {
            // A first or smaller default. Back from another keyboard, the
            // first frame may already include padding: don't learn from it.
            defaultHeights[key] = new
            set(0)
        }
    }
}
