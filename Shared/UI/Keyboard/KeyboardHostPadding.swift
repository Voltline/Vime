import CoreGraphics
import Foundation

/// After a system keyboard, iOS keeps that keyboard's top padding in the
/// shell (17 pt after English, 21 after emoji) and draws it above the next
/// custom keyboard. Nothing in the extension reports it, so it is inferred:
/// - When the host recomputes the keyboard's height it first sizes the root
///   to its default height plus the padding. The smallest such frame seen
///   at a width is the default, so the difference is the padding.
/// - Switched to from another keyboard: the system's keyboard preferences
///   name the keyboard we came from (see `Switch`). After a system keyboard
///   the host pads us by that keyboard's padding; after another custom one
///   (WeChat's) the host's padding is what it was, so the usual readings
///   stand.
/// - Without those preferences, back in the same document means the user
///   went to another keyboard and came back, system or not. A padding from
///   before stands; with none, give back half of 17, so either way the
///   keyboard is off by 8 or 9 pt, not 17.
/// - A host that reuses its cache sizes the root to a height we asked for
///   in that app before, under whatever settings and padding stood then:
///   that padding still stands there. Heights we asked for are remembered
///   with the padding they gave back, so an old height (a keyboard height
///   or layout changed since) is never mistaken for a padded default.
///   Heights are kept per width: a display-zoom change or another device
///   width never reads one asked under the other.
/// - The height we are asking for right now is ours, whatever the table
///   holds. A keyboard set short can ask for less than the host's default,
///   and taken for a smaller default that would skew every later reading.
/// - Otherwise the last value stands.
///
/// Only a switch from a system keyboard and a measured transient frame are
/// sure. A padding read from a cached height or carried from an earlier
/// showing is a guess, and hosts drop their padding while keeping heights
/// cached with it (QQ back from the background, any app after the
/// extension restarts): given back in full, a wrong guess sat the toolbar
/// flush with the shell. A guess gives back only `unsure` (`givenBack`).
struct KeyboardHostPadding: Equatable {
    /// Give guesses back in full, and read a host back from the background
    /// as having no padding (`appear(reactivated:)`). Off: those rules did
    /// not cover every host seen (WeChat after the extension restarted).
    static let exactGuesses = false
    /// Frames this much over our height are not ours.
    static let largest: CGFloat = 50
    /// System keyboards pad 17 pt (21 after emoji; a few points of margin
    /// for display zoom). A larger difference from the default is a height
    /// an app cached for us under an older layout, not padding: those seen
    /// were 40 and 43.
    static let largestPadding: CGFloat = 28
    /// Back from a keyboard that may or may not have padded the host.
    static let unsure: CGFloat = 9
    /// System keyboards pad 17 pt or more; a smaller difference from the
    /// default is another default (a number pad), not padding.
    static let smallest: CGFloat = 10
    /// Asked heights remembered, newest last.
    static let askedLimit = 32
    /// iOS releases seen leaving the padding, first and last (major, minor).
    /// Raise `lastAffected` with each Vime release while iOS still does it;
    /// on a later iOS the keyboard gives nothing back.
    static let firstAffected = (major: 27, minor: 0)
    static let lastAffected = (major: 27, minor: 3)

    static func compensates(on version: OperatingSystemVersion) -> Bool {
        let release = (version.majorVersion, version.minorVersion)
        return release >= firstAffected && release <= lastAffected
    }
    /// Left by the system's emoji keyboard, and by its other keyboards.
    static let emojiPadding: CGFloat = 21
    static let systemPadding: CGFloat = 17

    /// What the system's keyboard preferences say about this showing.
    enum Switch: Equatable {
        /// Not a switch: the same keyboard shown again (a new field, a refocus).
        case none
        /// Switched to from a system keyboard, which left `padding`.
        case fromSystem(padding: CGFloat)
        /// Switched to from another custom keyboard, which leaves the host as it was.
        case fromOther

        /// A switch made this long before we appear is still this showing's.
        static let recent: TimeInterval = 1

        /// `KeyboardsCurrentAndNext` in `com.apple.keyboard.preferences`
        /// reads (previous, previous, us) while a switch to us is being made
        /// and (us, us, previous) once it settles. A host slow to show us
        /// (QQ) lets it settle first; `KeyboardInputModeUpdateDate`, set at
        /// the switch, then tells a fresh switch (`switchedAgo` under a
        /// second; 0.1–0.4 s seen) from a later showing (seconds or more).
        /// Nil when it says neither.
        init?(currentAndNext list: [String]?, own: String, switchedAgo: TimeInterval? = nil) {
            guard let list, list.count >= 3 else { return nil }
            let previous: String
            if list[0] != own {
                guard list[2] == own else { return nil }
                previous = list[0]
            } else if let ago = switchedAgo, ago >= 0, ago < Self.recent, list[2] != own {
                previous = list[2]
            } else {
                self = .none
                return
            }
            if previous.contains("@sw=") || previous.contains("@hw=") {
                self = .fromSystem(padding: previous.hasPrefix("emoji") ? KeyboardHostPadding.emojiPadding : KeyboardHostPadding.systemPadding)
            } else {
                self = .fromOther
            }
        }
    }

    private(set) var padding: CGFloat = 0
    /// `padding` is a guess: carried from an earlier showing or read from a
    /// cached height.
    private(set) var guessed = false

    /// What to give back: a guess only `unsure`, unless `exactGuesses`.
    var givenBack: CGFloat {
        guard guessed, !Self.exactGuesses, padding > 0 else { return padding }
        return Self.unsure
    }
    private(set) var lastDocument: UUID?
    /// The host's default height by rounded width.
    private(set) var defaultHeights: [Int: CGFloat] = [:]
    /// Heights we asked for (rounded) with the padding each gave back and
    /// the width they were asked at (nil: stored before widths were kept).
    private(set) var asked: [Asked] = []
    private var returning = false
    /// The host's cached heights may carry padding it no longer has. Only a
    /// system keyboard brings padding back, so this holds until a switch
    /// from one or a transient frame that measures padding.
    private(set) var cacheStale = false

    struct Asked: Equatable {
        let height: CGFloat
        let padding: CGFloat
        var width: Int? = nil

        func matches(_ height: CGFloat, width: Int) -> Bool {
            abs(self.height - height.rounded()) < 0.5 && (self.width == nil || self.width == width)
        }
    }

    init(lastDocument: UUID? = nil, defaultHeights: [Int: CGFloat] = [:], asked: [Asked] = []) {
        self.lastDocument = lastDocument
        self.defaultHeights = defaultHeights
        // Nothing over the largest padding is ever given back; an entry
        // saying so was stored by an older build and would leave the
        // keyboard that much short.
        self.asked = Array(asked.filter { $0.padding <= Self.largestPadding }.suffix(Self.askedLimit))
    }

    /// `reactivated`: the host became active before showing us, as QQ does
    /// when it comes back from the background and focuses a field again.
    /// Such a host has dropped the padding but still hands back the height
    /// it cached with it, and later hands back heights it cached padded for
    /// other fields too. Unless we were just switched to from a system
    /// keyboard, nothing is given back and cached padded heights are not
    /// trusted until a system keyboard is used again.
    mutating func appear(document: UUID?, switched: Switch? = nil, reactivated: Bool = false) {
        let sameDocument = document != nil && document == lastDocument
        if let document { lastDocument = document }
        if case .fromSystem = switched { cacheStale = false; guessed = false } else { guessed = true }
        if reactivated {
            if case .fromSystem = switched {} else {
                returning = false
                cacheStale = true
                padding = 0
                return
            }
        }
        switch switched {
        case .fromSystem(let systemPadding)?:
            // The host's cached heights predate that keyboard.
            returning = true
            padding = systemPadding
        case .fromOther?, .none?:
            returning = false
        case nil:
            returning = sameDocument
            if returning, padding < Self.unsure { padding = Self.unsure }
        }
    }

    /// We asked the host for `height` at `width`, giving back `givenBack`.
    mutating func ask(_ height: CGFloat, givenBack: CGFloat, width: CGFloat? = nil) {
        let entry = Asked(height: height.rounded(), padding: givenBack.rounded(), width: width.map { Int($0.rounded()) })
        guard asked.last != entry else { return }
        asked.removeAll { $0.height == entry.height && ($0.width == nil || $0.width == entry.width) }
        asked.append(entry)
        if asked.count > Self.askedLimit { asked.removeFirst(asked.count - Self.askedLimit) }
    }

    /// The root resized from `old` to `new` points tall. `fullHeight` is our
    /// height with nothing given back; `givesBack` says whether the layout
    /// gives padding back (our height is then `fullHeight - padding`).
    mutating func resized(from old: CGFloat, to new: CGFloat, width: CGFloat, fullHeight full: CGFloat, givesBack: Bool) {
        guard new > 0, old > full * 1.5, new < full + Self.largest else { return }
        // Half a point: at the shortest setting our full height (239.8 at
        // 440 wide) is just over a point below a padded default (241).
        if abs(new - full) < 0.5 {
            if givesBack, !returning { padding = 0; guessed = false }
            return
        }
        let key = Int(width.rounded())
        // Ours: what we ask for now, or a guess's full padding asked before.
        if givesBack, padding > 0, [padding, givenBack].contains(where: { abs(new - (full - $0)) < 0.5 }) { return }
        if let cached = asked.last(where: { $0.matches(new, width: key) }) {
            if cacheStale { return }
            // The host's cached height for this app. Back from another
            // keyboard, the padding came after it was cached.
            if givesBack, !returning {
                padding = cached.padding
                guessed = true
            }
            return
        }
        if let base = defaultHeights[key], new > base - 0.5 {
            let extra = (new - base).rounded()
            if extra < Self.smallest {
                padding = 0
                guessed = false
            } else if extra <= Self.largestPadding {
                padding = extra
                guessed = false
                cacheStale = false
            }
        } else if defaultHeights[key] != nil || !returning {
            // A first or smaller default. Back from another keyboard, the
            // first frame may already include padding: don't learn from it.
            defaultHeights[key] = new
            padding = 0
            guessed = false
        }
    }
}
