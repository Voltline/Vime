import CoreGraphics
import Foundation

/// After a system keyboard, iOS keeps that keyboard's top padding in the
/// host's keyboard shell (17 pt after English, 21 after emoji) and draws it
/// above the next custom keyboard. Nothing in the extension reports it, and
/// it lives in the host, per shell, where we cannot see it.
///
/// Two things say it, both read per controller (hosts make a new one for
/// nearly every showing) and nothing shared between controllers or apps:
/// - The showing that switched to us from a system keyboard (`Switch`).
/// - Otherwise the host's first frame for the new controller: the height
///   this shell last asked of us, which is short by exactly the padding we
///   gave back while the shell was padded (`padding(firstFrame:fullHeight:)`).
///   Hosts keep that height after dropping the padding (WeChat back from a
///   while in the background), so this read is a guess and gives back only
///   `guessedPadding`: off by that much either way, never flush with the
///   shell's top.
enum KeyboardHostPadding {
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

    /// Given back on a guess: half the toolbar's 12 pt inset from the top.
    static let guessedPadding: CGFloat = 6

    /// The padding to give back for a host's first frame for a new
    /// controller. A frame short by what we give back for a padded shell
    /// (in full after a switch, or on a guess) is the height we asked of it
    /// while padded: `guessedPadding`. Any other first frame (our full
    /// height, the host's default) says none.
    static func padding(firstFrame height: CGFloat, fullHeight: CGFloat) -> CGFloat {
        let short = fullHeight - height
        let padded = [systemPadding, emojiPadding, guessedPadding].contains { abs(short - $0) < 1 }
        return padded ? guessedPadding : 0
    }

    /// The padding this showing tells us for sure; nil keeps what the
    /// controller had.
    static func padding(after keyboardSwitch: Switch?) -> CGFloat? {
        if case .fromSystem(let padding) = keyboardSwitch { return padding }
        return nil
    }

    /// What the system's keyboard preferences say about this showing.
    enum Switch: Equatable {
        /// Not a switch: the same keyboard shown again (a new field, a refocus).
        case none
        /// Switched to from a system keyboard, which left `padding`.
        case fromSystem(padding: CGFloat)
        /// Switched to from another custom keyboard, which leaves the host as it was.
        case fromOther

        /// A switch made this long before we appear is still this showing's.
        static let recent: TimeInterval = 2

        /// `KeyboardsCurrentAndNext` in `com.apple.keyboard.preferences`
        /// (current, current, next) still reads as before the switch when we
        /// appear, (previous, previous, whatever was next), and as (us, us,
        /// previous) once it settles. A host slow to show us (QQ) lets it
        /// settle first. `KeyboardInputModeUpdateDate` is set at the switch,
        /// before either: only while it is fresh (`switchedAgo` under
        /// `recent`; 0.1–0.7 s seen) does the list speak for this showing.
        /// Later showings (3.8 s or more) find it left over. Without a date,
        /// only the unsettled form with us next is taken.
        /// Nil when it says neither.
        init?(currentAndNext list: [String]?, own: String, switchedAgo: TimeInterval? = nil) {
            guard let list, list.count >= 3 else { return nil }
            let previous: String
            // The list can sit unchanged long after a switch (seen 4.5 s and
            // 18 s later, in WeChat and QQ, with the padding long gone).
            let fresh = switchedAgo.map { $0 >= 0 && $0 < Self.recent }
            if list[0] != own {
                // Picked from the globe menu, we need not have been next.
                guard fresh == true || (fresh == nil && list[2] == own) else {
                    if fresh == false { self = .none; return }
                    return nil
                }
                previous = list[0]
            } else if fresh == true, list[2] != own {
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
}
