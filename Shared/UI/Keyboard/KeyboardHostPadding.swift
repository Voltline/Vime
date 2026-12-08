import CoreGraphics
import Foundation

/// After a system keyboard, iOS keeps that keyboard's top padding in the
/// shell (17 pt after English, 21 after emoji) and draws it above the next
/// custom keyboard. Nothing in the extension reports it, so it is inferred:
/// - When the host recomputes the keyboard's height it first sizes the root
///   to its default height plus the padding. The smallest such frame seen
///   at a width is the default, so the difference is the padding.
/// - Back in the same document, focus never moved: the user went to another
///   keyboard and came back. After a system keyboard the host now pads us,
///   after another custom keyboard (WeChat's) it does not, and both look the
///   same from here. A padding from before stands; with none, give back
///   half of 17, so either way the keyboard is off by 8 or 9 pt, not 17.
/// - A host that reuses its cache sizes the root to a height we asked for
///   in that app before, under whatever settings and padding stood then:
///   that padding still stands there. Heights we asked for are remembered
///   with the padding they gave back, so an old height (a keyboard height
///   or layout changed since) is never mistaken for a padded default.
/// - Otherwise the last value stands.
struct KeyboardHostPadding: Equatable {
    /// Frames this much over our height are not ours.
    static let largest: CGFloat = 50
    /// System keyboards pad 17 pt (21 after emoji). A larger difference
    /// from the default is a height an app cached for us under an older
    /// layout, not padding.
    static let largestPadding: CGFloat = 25
    /// Back from a keyboard that may or may not have padded the host.
    static let unsure: CGFloat = 9
    /// System keyboards pad 17 pt or more; a smaller difference from the
    /// default is another default (a number pad), not padding.
    static let smallest: CGFloat = 10
    /// Asked heights remembered, newest last.
    static let askedLimit = 32

    private(set) var padding: CGFloat = 0
    private(set) var lastDocument: UUID?
    /// The host's default height by rounded width.
    private(set) var defaultHeights: [Int: CGFloat] = [:]
    /// Heights we asked for (rounded) with the padding each gave back.
    private(set) var asked: [Asked] = []
    private var returning = false

    struct Asked: Equatable {
        let height: CGFloat
        let padding: CGFloat
    }

    init(lastDocument: UUID? = nil, defaultHeights: [Int: CGFloat] = [:], asked: [Asked] = []) {
        self.lastDocument = lastDocument
        self.defaultHeights = defaultHeights
        // Nothing over the largest padding is ever given back; an entry
        // saying so was stored by an older build and would leave the
        // keyboard that much short.
        self.asked = Array(asked.filter { $0.padding <= Self.largestPadding }.suffix(Self.askedLimit))
    }

    mutating func appear(document: UUID?) {
        returning = document != nil && document == lastDocument
        if let document { lastDocument = document }
        if returning, padding < Self.unsure { padding = Self.unsure }
    }

    /// We asked the host for `height`, giving back `givenBack`.
    mutating func ask(_ height: CGFloat, givenBack: CGFloat) {
        let entry = Asked(height: height.rounded(), padding: givenBack.rounded())
        guard asked.last != entry else { return }
        asked.removeAll { $0.height == entry.height }
        asked.append(entry)
        if asked.count > Self.askedLimit { asked.removeFirst(asked.count - Self.askedLimit) }
    }

    /// The root resized from `old` to `new` points tall. `fullHeight` is our
    /// height with nothing given back; `givesBack` says whether the layout
    /// gives padding back (our height is then `fullHeight - padding`).
    mutating func resized(from old: CGFloat, to new: CGFloat, width: CGFloat, fullHeight full: CGFloat, givesBack: Bool) {
        guard new > 0, old > full * 1.5, new < full + Self.largest else { return }
        if abs(new - full) < 1 {
            if givesBack, !returning { padding = 0 }
            return
        }
        if let cached = asked.last(where: { abs($0.height - new) < 1 }) {
            // The host's cached height for this app. Back from another
            // keyboard, the padding came after it was cached.
            if givesBack, !returning { padding = cached.padding }
            return
        }
        let key = Int(width.rounded())
        if let base = defaultHeights[key], new > base - 0.5 {
            let extra = (new - base).rounded()
            if extra < Self.smallest { padding = 0 } else if extra <= Self.largestPadding { padding = extra }
        } else if defaultHeights[key] != nil || !returning {
            // A first or smaller default. Back from another keyboard, the
            // first frame may already include padding: don't learn from it.
            defaultHeights[key] = new
            padding = 0
        }
    }
}
