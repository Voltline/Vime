import VimeCore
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
///   already observed (live KVO catches switches while hidden and persists them
///   across process restarts even when iOS leaves `KeyboardInputModeUpdateDate`
///   unchanged, such as returning from a password field or system emoji).
/// - An unclean exit while visible (`SessionTracker`): when Jetsam/crash kills
///   the extension on screen, iOS briefly falls back to a system keyboard and
///   respawns the extension into the same field without changing preferences.
/// - Otherwise the host's first frame for the new controller: the height
///   this shell last asked of us, which is short by exactly the padding we
///   gave back while the shell was padded (`padding(firstFrame:fullHeight:trustCachedFull:)`).
///   While the host stays in the foreground (`trustCachedFull == true`), it
///   keeps that padding across dismissals and rotations so an exact 17/21 pt
///   short frame returns its full padding. After returning from the background
///   or a cold process launch (`trustCachedFull == false`), a host can keep
///   that cached height after dropping the padding, so only `guessedPadding`
///   (6 pt, half the toolbar's top inset) is given back — off by that much
///   either way, never flush with the shell's top.
enum KeyboardHostPadding {
    /// iOS releases seen leaving the padding, first and last (major, minor).
    /// Raise `lastAffected` with each Vime release while iOS still does it;
    /// on a later iOS the keyboard gives nothing back.
    static let firstAffected = (major: 27, minor: 0)
    static let lastAffected = (major: 27, minor: 3)

    /// Off since 12-19: across hosts the inference gave back padding the host
    /// no longer had about as often as it caught padding that was there, so the
    /// keyboard went both shorter and taller. A steady gap reads better than
    /// one that changes. The rules stay below in case a direct signal appears.
    static let isEnabled = false

    static func compensates(on version: OperatingSystemVersion) -> Bool {
        isEnabled && affects(version)
    }

    static func affects(_ version: OperatingSystemVersion) -> Bool {
        let release = (version.majorVersion, version.minorVersion)
        return release >= firstAffected && release <= lastAffected
    }
    /// Left by the system's emoji keyboard, and by its other keyboards.
    static let emojiPadding: CGFloat = 21
    static let systemPadding: CGFloat = 17

    /// Given back on a background/cold-start guess: half the portrait phone
    /// toolbar's 12 pt inset, so a host that dropped its padding stays clearly
    /// off the top edge while a still-padded shell avoids the full +17 pt jump.
    static let guessedPadding: CGFloat = 6

    /// The padding to give back for a host's first frame for a new controller.
    /// While the host stayed in the foreground (`trustCachedFull`), an exact
    /// 17 or 21 pt short frame keeps its full compensation; after a background
    /// return or cold process launch it steps back to `guessedPadding`. Any
    /// other first frame (our full height, the host's default) says none.
    static func padding(firstFrame height: CGFloat, fullHeight: CGFloat, trustCachedFull: Bool = false) -> CGFloat {
        let short = fullHeight - height
        if abs(short - systemPadding) < 1 { return trustCachedFull ? systemPadding : guessedPadding }
        if abs(short - emojiPadding) < 1 { return trustCachedFull ? emojiPadding : guessedPadding }
        if abs(short - guessedPadding) < 1 { return guessedPadding }
        return 0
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

    /// Tracks per-process keyboard list observations, live KVO updates while
    /// hidden, host foreground/background transitions, and cross-process
    /// unclean exits (crash/Jetsam while visible) so returning from password
    /// fields, system emoji, or crash fallbacks recovers the host's padding
    /// without reintroducing stale-list over-compensation.
    @MainActor
    final class SessionTracker {
        nonisolated static let visibleKey = "vime.host.padding.visible"
        nonisolated static let pidKey = "vime.host.padding.pid"
        nonisolated static let documentKey = "vime.host.padding.document"
        nonisolated static let pendingSystemKey = "vime.host.padding.pendingSystem"
        nonisolated static let pendingSystemAtKey = "vime.host.padding.pendingSystemAt"
        /// Maximum idle time after a clean disappear (or live KVO flip) for a non-emoji system flip.
        static let passwordFlipWindow: TimeInterval = 120
        /// Maximum idle time between dismissal and reopen to still trust a cached 17/21 pt frame in full.
        static let foregroundReopenWindow: TimeInterval = 15
        /// Maximum UpdateDate age for a non-same-document crash fallback list.
        static let crashFallbackWindow: TimeInterval = 30

        static let shared = SessionTracker(defaults: UserDefaults(suiteName: KeyboardPreferences.appGroup))

        private let defaults: UserDefaults?
        /// Last `KeyboardsCurrentAndNext[0]` seen in this process.
        private(set) var observedCurrent: String?
        /// Timestamp of the last clean disappear in this process.
        private var lastDisappearedAt: Date?
        /// System keyboard head last handled in `beginShowing`, to ignore duplicate KVO echoes.
        private var lastHandledBeginHead: String?
        /// Whether this process has already completed at least one showing in the foreground.
        private var hasCompletedShowingInProcess = false
        /// Set when the host enters background or returns to foreground before the next showing.
        private var hostReturnedFromBackground = false
        /// Retained keyboard preferences suite and KVO observer for live hidden-state updates.
        private var observedPreferences: UserDefaults?
        private var preferencesObserver: PreferencesKVOObserver?
        private var lifecycleObservers: [NSObjectProtocol] = []

        private final class PreferencesKVOObserver: NSObject {
            private let onChange: @Sendable () -> Void
            init(onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }
            override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                                       change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
                onChange()
            }
        }

        init(defaults: UserDefaults?) {
            self.defaults = defaults
        }

        /// Starts process-wide public KVO on `com.apple.keyboard.preferences`
        /// and host foreground/background lifecycle observers (idempotent).
        func startObserving(own: String) {
            if preferencesObserver == nil,
               let prefs = UserDefaults(suiteName: "com.apple.keyboard.preferences") {
                let observer = PreferencesKVOObserver { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, let prefs = self.observedPreferences else { return }
                        let list = prefs.array(forKey: "KeyboardsCurrentAndNext") as? [String]
                        self.noteObservedPreferencesChange(currentAndNext: list, own: own)
                    }
                }
                prefs.addObserver(observer, forKeyPath: "KeyboardsCurrentAndNext", options: [.new], context: nil)
                observedPreferences = prefs
                preferencesObserver = observer
            }
            if lifecycleObservers.isEmpty {
                let nc = NotificationCenter.default
                let hostEvents: [NSNotification.Name] = [
                    .NSExtensionHostWillResignActive,
                    .NSExtensionHostDidEnterBackground,
                    .NSExtensionHostWillEnterForeground
                ]
                for name in hostEvents {
                    lifecycleObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.noteHostBackgroundTransition() }
                    })
                }
            }
        }

        /// Notes that the host left or re-entered the foreground, so the next
        /// cached-height `firstFrame` check cannot assume the padding survived.
        func noteHostBackgroundTransition() {
            hostReturnedFromBackground = true
        }

        /// Processes a live `KeyboardsCurrentAndNext` change observed via KVO
        /// (including while the keyboard extension is hidden in memory).
        func noteObservedPreferencesChange(currentAndNext list: [String]?, own: String, now: Date = Date()) {
            guard let head = list?.first else { return }
            if head == own {
                observedCurrent = own
                lastHandledBeginHead = nil
                clearPendingSystemSwitch()
                return
            }
            // Ignore echoes of the same system head we just compensated on appear.
            if head == lastHandledBeginHead { return }
            if Switch.isSystemKeyboard(head) {
                defaults?.set(head, forKey: Self.pendingSystemKey)
                defaults?.set(now.timeIntervalSince1970, forKey: Self.pendingSystemAtKey)
            } else {
                // Switched to another third-party keyboard: clear any pending system switch.
                clearPendingSystemSwitch()
                observedCurrent = head
            }
        }

        private func clearPendingSystemSwitch() {
            defaults?.removeObject(forKey: Self.pendingSystemKey)
            defaults?.removeObject(forKey: Self.pendingSystemAtKey)
        }

        /// Notes when iOS settles `KeyboardsCurrentAndNext` back to our own
        /// keyboard during a showing, without overwriting with a keyboard we
        /// are switching away to.
        func noteCurrentInputMode(_ list: [String]?, own: String) {
            if list?.first == own {
                observedCurrent = own
                lastHandledBeginHead = nil
            }
        }

        /// Result of evaluating a showing: an explicit `padding` when the switch
        /// or fallback is known, and `trustCachedFull` saying whether an exact
        /// 17/21 pt short `firstFrame` can safely restore its full compensation.
        struct ShowingDecision: Equatable {
            let padding: CGFloat?
            let trustCachedFull: Bool
        }

        /// Evaluates known padding for this showing and records the new
        /// visible session so an abrupt process death can be detected on respawn.
        func beginShowingDecision(pid: Int32, document: String?, currentAndNext list: [String]?, own: String,
                                  switchedAgo: TimeInterval?, processStartedAgo: TimeInterval?,
                                  now: Date = Date()) -> ShowingDecision {
            let recentForegroundReopen = lastDisappearedAt.map {
                let elapsed = now.timeIntervalSince($0)
                return elapsed >= 0 && elapsed < Self.foregroundReopenWindow
            } ?? false
            let trustCachedFull = hasCompletedShowingInProcess && !hostReturnedFromBackground && recentForegroundReopen
            hostReturnedFromBackground = false
            hasCompletedShowingInProcess = true

            let padding = beginShowing(pid: pid, document: document, currentAndNext: list, own: own,
                                       switchedAgo: switchedAgo, processStartedAgo: processStartedAgo, now: now)
            return ShowingDecision(padding: padding, trustCachedFull: trustCachedFull)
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

            // Check any pending system switch captured live via KVO before a hidden Jetsam kill
            // or slow host settle (especially system emoji, which never bumps UpdateDate).
            let pendingSystem = defaults?.string(forKey: Self.pendingSystemKey)
            let pendingAt = defaults?.double(forKey: Self.pendingSystemAtKey) ?? 0
            clearPendingSystemSwitch()

            let head = list?.first
            observedCurrent = head
            lastHandledBeginHead = (head != nil && head != own) ? head : nil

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

            if let pendingSystem, Switch.isSystemKeyboard(pendingSystem) {
                let isEmoji = pendingSystem.hasPrefix("emoji")
                let age = pendingAt > 0 ? now.timeIntervalSince1970 - pendingAt : 0
                let withinTTL = isEmoji || (age >= -1 && age < Self.passwordFlipWindow)
                // Only match mid-switch lists where list[0] is still that system keyboard;
                // an already-settled [own, own, system] list in another clean app must not fire.
                let matchesMidSwitch = head == pendingSystem && (list?.count == 1 || (list?.count ?? 0) >= 3 && list?[2] == own)
                if withinTTL && matchesMidSwitch {
                    return Switch.systemPadding(for: pendingSystem)
                }
            }

            // Previous process died while visible (Jetsam/crash): UIKit fell
            // back to a system keyboard and left 17 pt in this shell.
            guard wasVisible, lastPid != 0, lastPid != Int(pid) else { return nil }
            if let document, !document.isEmpty, document == lastDocument {
                return KeyboardHostPadding.systemPadding
            }
            if let head, head != own, Switch.isSystemKeyboard(head), let list {
                let relatesToUs = list.count == 1 || (list.count >= 3 && list[2] == own)
                let recentEnough = head.hasPrefix("emoji")
                    || (switchedAgo.map { $0 >= 0 && $0 < Self.crashFallbackWindow } ?? true)
                if relatesToUs && recentEnough {
                    return Switch.systemPadding(for: head)
                }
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
