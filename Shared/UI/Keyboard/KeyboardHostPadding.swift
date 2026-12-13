import CoreGraphics
import Foundation
import Darwin

/// After a system keyboard, iOS keeps that keyboard's top padding in the
/// host's keyboard shell (17 pt after English, 21 after emoji) and draws it
/// above the next custom keyboard. Nothing in the extension reports it, and
/// it lives in the host, per shell, where we cannot see it.
///
/// Signals read when a controller appears:
/// - The system keyboard preferences (`Switch`): a fresh switch by date
///   (including a slow cold start whose process launched right after the
///   switch), or `KeyboardsCurrentAndNext` flipping from another keyboard we
///   already observed (iOS leaves `KeyboardInputModeUpdateDate` unchanged when
///   returning from a password field or from system emoji).
/// - An unclean exit while visible (`SessionTracker`): when Jetsam/crash kills
///   the extension on screen, iOS briefly falls back to a system keyboard and
///   respawns the extension into the same field without changing preferences.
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

    /// Elapsed seconds since the current process was spawned, for distinguishing
    /// a slow cold start right after a keyboard switch from a stale switch date.
    static func currentProcessAge(now: Date = Date()) -> TimeInterval? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_starttime
        let startInterval = TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000
        let age = now.timeIntervalSince1970 - startInterval
        return age >= 0 ? age : nil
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
        /// Maximum total age of a cold-start switch whose process spawned right after the switch.
        static let coldStartMaximum: TimeInterval = 6

        static func isSystemKeyboard(_ identifier: String) -> Bool {
            identifier.contains("@sw=") || identifier.contains("@hw=")
        }

        static func systemPadding(for identifier: String) -> CGFloat {
            identifier.hasPrefix("emoji") ? KeyboardHostPadding.emojiPadding : KeyboardHostPadding.systemPadding
        }

        static func isFresh(switchedAgo: TimeInterval?, processStartedAgo: TimeInterval? = nil) -> Bool? {
            guard let switchedAgo else { return nil }
            if switchedAgo >= 0 && switchedAgo < Self.recent { return true }
            // A slow cold start can cross `recent` before `viewWillAppear` runs,
            // even though the switch happened right as the process was spawned.
            if let processStartedAgo, switchedAgo >= 0, switchedAgo < Self.coldStartMaximum {
                let beforeLaunch = switchedAgo - processStartedAgo
                if beforeLaunch >= -0.5 && beforeLaunch < Self.recent { return true }
            }
            return false
        }

        /// `KeyboardsCurrentAndNext` in `com.apple.keyboard.preferences`
        /// (current, current, next) still reads as before the switch when we
        /// appear, (previous, previous, whatever was next), and as (us, us,
        /// previous) once it settles. A host slow to show us (QQ) lets it
        /// settle first. `KeyboardInputModeUpdateDate` is set at some switches,
        /// before either: while it is fresh (`switchedAgo` under `recent`, or
        /// right before a cold-started process spawned) the list speaks for
        /// this showing. Later showings (3.8 s or more) find an unchanged list
        /// left over. Returning from a password field or system emoji flips
        /// `list[0]` without updating the date; `previousObservedCurrent`
        /// distinguishes a real flip from a stale unchanged list.
        /// Nil when it says neither.
        init?(currentAndNext list: [String]?, own: String, switchedAgo: TimeInterval? = nil,
              processStartedAgo: TimeInterval? = nil, previousObservedCurrent: String? = nil) {
            guard let list, let current = list.first else { return nil }
            let previous: String
            // The list can sit unchanged long after a switch (seen 4.5 s and
            // 18 s later, in WeChat and QQ, with the padding long gone).
            let fresh = Self.isFresh(switchedAgo: switchedAgo, processStartedAgo: processStartedAgo)
            let nextIsOwn = list.count >= 3 && list[2] == own
            if current != own {
                let flippedToUs = previousObservedCurrent != nil
                    && previousObservedCurrent != current
                    && (nextIsOwn || list.count == 1)
                if fresh == true {
                    previous = current
                } else if fresh == nil {
                    guard nextIsOwn else { return nil }
                    previous = current
                } else if flippedToUs {
                    previous = current
                } else {
                    if list.count < 3 { return nil }
                    self = .none
                    return
                }
            } else if fresh == true, list.count >= 3, list[2] != own {
                previous = list[2]
            } else if list.count >= 3 {
                self = .none
                return
            } else {
                return nil
            }
            if Self.isSystemKeyboard(previous) {
                self = .fromSystem(padding: Self.systemPadding(for: previous))
            } else {
                self = .fromOther
            }
        }
    }

    /// Tracks per-process keyboard list observations and cross-process unclean
    /// exits (crash/Jetsam while visible) so returning from password fields,
    /// system emoji, or crash fallbacks recovers the host's padding without
    /// reintroducing stale-list over-compensation.
    @MainActor
    final class SessionTracker {
        nonisolated static let visibleKey = "vime.host.padding.visible"
        nonisolated static let pidKey = "vime.host.padding.pid"
        nonisolated static let documentKey = "vime.host.padding.document"
        /// Maximum idle time after a clean disappear for a non-emoji password-field flip.
        static let passwordFlipWindow: TimeInterval = 120

        static let shared = SessionTracker(defaults: UserDefaults(suiteName: KeyboardPreferences.appGroup))

        private let defaults: UserDefaults?
        /// Last `KeyboardsCurrentAndNext[0]` seen in this process.
        private(set) var observedCurrent: String?
        /// Timestamp of the last clean disappear in this process.
        private var lastDisappearedAt: Date?

        init(defaults: UserDefaults?) {
            self.defaults = defaults
        }

        /// Notes when iOS settles `KeyboardsCurrentAndNext` back to our own
        /// keyboard during a showing, without overwriting with a keyboard we
        /// are switching away to.
        func noteCurrentInputMode(_ list: [String]?, own: String) {
            if list?.first == own { observedCurrent = own }
        }

        /// Evaluates known padding for this showing and records the new
        /// visible session so an abrupt process death can be detected on respawn.
        func beginShowing(pid: Int32, document: String?, currentAndNext list: [String]?, own: String,
                          switchedAgo: TimeInterval?, processStartedAgo: TimeInterval?, now: Date = Date()) -> CGFloat? {
            let previousObserved: String?
            if let observed = observedCurrent, let head = list?.first, head != own {
                let isEmoji = head.hasPrefix("emoji")
                let withinWindow = lastDisappearedAt.map { now.timeIntervalSince($0) < Self.passwordFlipWindow } ?? true
                previousObserved = (isEmoji || withinWindow) ? observed : nil
            } else {
                previousObserved = observedCurrent
            }

            let keyboardSwitch = Switch(currentAndNext: list, own: own, switchedAgo: switchedAgo,
                                        processStartedAgo: processStartedAgo, previousObservedCurrent: previousObserved)
            observedCurrent = list?.first

            let wasVisible = defaults?.bool(forKey: Self.visibleKey) == true
            let lastPid = defaults?.integer(forKey: Self.pidKey) ?? 0
            let lastDocument = defaults?.string(forKey: Self.documentKey)

            defaults?.set(true, forKey: Self.visibleKey)
            defaults?.set(Int(pid), forKey: Self.pidKey)
            if let document, !document.isEmpty {
                defaults?.set(document, forKey: Self.documentKey)
            } else {
                defaults?.removeObject(forKey: Self.documentKey)
            }

            if let padding = KeyboardHostPadding.padding(after: keyboardSwitch) {
                return padding
            }

            // Previous process died while visible (Jetsam/crash): UIKit fell
            // back to a system keyboard and left 17 pt in this shell.
            guard wasVisible, lastPid != 0, lastPid != Int(pid) else { return nil }
            if let document, !document.isEmpty, document == lastDocument {
                return KeyboardHostPadding.systemPadding
            }
            if let head = list?.first, head != own, Switch.isSystemKeyboard(head) {
                return Switch.systemPadding(for: head)
            }
            return nil
        }

        /// Marks a clean dismissal so the next process launch does not look
        /// like a crash while visible.
        func endShowing(pid: Int32, currentAndNext list: [String]?, own: String, now: Date = Date()) {
            noteCurrentInputMode(list, own: own)
            lastDisappearedAt = now
            if defaults?.integer(forKey: Self.pidKey) == Int(pid) {
                defaults?.set(false, forKey: Self.visibleKey)
            }
        }
    }
}
