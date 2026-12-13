import XCTest
import UIKit

final class KeyboardHostPaddingTests: XCTestCase {
    func testKeyboardPreferencesNameTheKeyboardWeCameFrom() {
        // Seen on a device in viewWillAppear: (previous, previous, us) while
        // switching, (us, us, previous) once settled.
        let own = "com.Voltline.Vime.Keyboard"
        let english = "en_US@sw=QWERTY;hw=Automatic"
        typealias Switch = KeyboardHostPadding.Switch
        XCTAssertEqual(Switch(currentAndNext: [english, english, own], own: own), .fromSystem(padding: 17))
        XCTAssertEqual(Switch(currentAndNext: ["emoji@sw=Emoji;hw=Automatic", "emoji@sw=Emoji;hw=Automatic", own], own: own),
                       .fromSystem(padding: 21))
        XCTAssertEqual(Switch(currentAndNext: ["com.tencent.wetype.keyboard", "com.tencent.wetype.keyboard", own], own: own), .fromOther)
        XCTAssertEqual(Switch(currentAndNext: [own, own, english], own: own), KeyboardHostPadding.Switch.none, "A refocus, not a switch")
        XCTAssertNil(Switch(currentAndNext: [english, english, "com.tencent.wetype.keyboard"], own: own), "Says nothing about us")
        XCTAssertNil(Switch(currentAndNext: nil, own: own))
        XCTAssertNil(Switch(currentAndNext: [english], own: own))
    }

    func testOnlyAffectedReleasesAreCompensated() {
        func version(_ major: Int, _ minor: Int, _ patch: Int = 0) -> OperatingSystemVersion {
            OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch)
        }
        XCTAssertFalse(KeyboardHostPadding.compensates(on: version(26, 4)))
        XCTAssertTrue(KeyboardHostPadding.compensates(on: version(27, 0)))
        XCTAssertTrue(KeyboardHostPadding.compensates(on: version(27, 3, 1)))
        XCTAssertFalse(KeyboardHostPadding.compensates(on: version(27, 4)))
        XCTAssertFalse(KeyboardHostPadding.compensates(on: version(28, 0)))
    }

    func testASettledSwitchIsReadFromItsTime() {
        // Seen in QQ: the list had already settled to (us, us, previous)
        // when Vime appeared, 0.1 s after the switch.
        let own = "com.Voltline.Vime.Keyboard"
        let system = "intl@hw=Automatic"
        typealias Switch = KeyboardHostPadding.Switch
        XCTAssertEqual(Switch(currentAndNext: [own, own, system], own: own, switchedAgo: 0.1), .fromSystem(padding: 17))
        XCTAssertEqual(Switch(currentAndNext: [own, own, "com.tencent.wetype.keyboard"], own: own, switchedAgo: 0.4), .fromOther)
        XCTAssertEqual(Switch(currentAndNext: [own, own, system], own: own, switchedAgo: 3.8), KeyboardHostPadding.Switch.none,
                       "A later showing in a new field")
        XCTAssertEqual(Switch(currentAndNext: [own, own, system], own: own), KeyboardHostPadding.Switch.none)
        XCTAssertEqual(Switch(currentAndNext: [own, own, system], own: own, switchedAgo: -5), KeyboardHostPadding.Switch.none,
                       "A clock change says nothing")
        XCTAssertEqual(Switch(currentAndNext: [system, system, own], own: own, switchedAgo: 0.4), .fromSystem(padding: 17))
        XCTAssertEqual(Switch(currentAndNext: [system, system, own], own: own, switchedAgo: 4.5), KeyboardHostPadding.Switch.none,
                       "Seen in WeChat: the mid-switch form long after the switch")
        XCTAssertEqual(Switch(currentAndNext: [system, system, own], own: own), .fromSystem(padding: 17), "No date: trust the list")
        let pinyin = "zh_Hans-Pinyin@sw=Pinyin-Simplified;hw=Automatic"
        XCTAssertEqual(Switch(currentAndNext: [pinyin, pinyin, system], own: own, switchedAgo: 0.67), .fromSystem(padding: 17),
                       "Seen in the simulator: picked from the globe menu, we were not next")
        XCTAssertNil(Switch(currentAndNext: [pinyin, pinyin, system], own: own), "No date: not about us")
    }

    func testSingleEntryListAndSlowColdStartAreRecognized() {
        let own = "com.Voltline.Vime.Keyboard"
        let english = "en_US@sw=QWERTY;hw=Automatic"
        typealias Switch = KeyboardHostPadding.Switch
        // Seen right after a crash fallback: KeyboardsCurrentAndNext shrunk to 1 entry.
        XCTAssertEqual(Switch(currentAndNext: [english], own: own, switchedAgo: 0.6), .fromSystem(padding: 17))
        XCTAssertNil(Switch(currentAndNext: [english], own: own, switchedAgo: 4.5))
        // Slow cold start: switch happened 2.8 s ago, process launched 2.5 s ago (0.3 s after switch).
        XCTAssertEqual(Switch(currentAndNext: [english, english, own], own: own, switchedAgo: 2.8, processStartedAgo: 2.5),
                       .fromSystem(padding: 17))
        XCTAssertEqual(Switch(currentAndNext: [own, own, english], own: own, switchedAgo: 2.8, processStartedAgo: 2.5),
                       .fromSystem(padding: 17))
        // Stale switch 4.5 s ago in a warm process or freshly launched 4.3 s later must stay .none.
        XCTAssertEqual(Switch(currentAndNext: [english, english, own], own: own, switchedAgo: 4.5, processStartedAgo: 100),
                       KeyboardHostPadding.Switch.none)
        XCTAssertEqual(Switch(currentAndNext: [english, english, own], own: own, switchedAgo: 4.5, processStartedAgo: 0.2),
                       KeyboardHostPadding.Switch.none)
    }

    func testListFlipWithoutUpdateDateIsRecognizedOnce() {
        let own = "com.Voltline.Vime.Keyboard"
        let english = "en_US@sw=QWERTY;hw=Automatic"
        let emoji = "emoji@sw=Emoji"
        typealias Switch = KeyboardHostPadding.Switch
        // Password field or system emoji flips list[0] without bumping KeyboardInputModeUpdateDate.
        XCTAssertEqual(Switch(currentAndNext: [english, english, own], own: own, switchedAgo: 30, previousObservedCurrent: own),
                       .fromSystem(padding: 17))
        XCTAssertEqual(Switch(currentAndNext: [emoji, emoji, own], own: own, switchedAgo: 56, previousObservedCurrent: own),
                       .fromSystem(padding: 21))
        // Stale unchanged list (already observed the same head) or brand-new process (nil) stays .none.
        XCTAssertEqual(Switch(currentAndNext: [english, english, own], own: own, switchedAgo: 30, previousObservedCurrent: english),
                       KeyboardHostPadding.Switch.none)
        XCTAssertEqual(Switch(currentAndNext: [english, english, own], own: own, switchedAgo: 30, previousObservedCurrent: nil),
                       KeyboardHostPadding.Switch.none)
    }

    func testOnlyASwitchFromASystemKeyboardSetsThePadding() {
        typealias Switch = KeyboardHostPadding.Switch
        XCTAssertEqual(KeyboardHostPadding.padding(after: .fromSystem(padding: 17)), 17)
        XCTAssertEqual(KeyboardHostPadding.padding(after: .fromSystem(padding: 21)), 21)
        XCTAssertNil(KeyboardHostPadding.padding(after: .fromOther), "Another custom keyboard leaves the host as it was")
        XCTAssertNil(KeyboardHostPadding.padding(after: Switch.none), "A refocus keeps what this controller had")
        XCTAssertNil(KeyboardHostPadding.padding(after: nil))
    }

    func testAHostsFirstFrameShowsThePaddingWeGaveBack() {
        // Seen in WeChat: back from QQ, its first frame was the 268.3 asked
        // while padded; QQ's was our full 285.3; a fresh shell's its default.
        // It may also be a height the host kept after dropping its padding
        // (WeChat back from the background), so only half the toolbar's
        // inset is given back; the height asked with that reads the same.
        XCTAssertEqual(KeyboardHostPadding.padding(firstFrame: 268.3, fullHeight: 285.3), 6)
        XCTAssertEqual(KeyboardHostPadding.padding(firstFrame: 264.3, fullHeight: 285.3), 6)
        XCTAssertEqual(KeyboardHostPadding.padding(firstFrame: 279.3, fullHeight: 285.3), 6)
        XCTAssertEqual(KeyboardHostPadding.padding(firstFrame: 285.3, fullHeight: 285.3), 0)
        XCTAssertEqual(KeyboardHostPadding.padding(firstFrame: 224, fullHeight: 285.3), 0)
        XCTAssertEqual(KeyboardHostPadding.padding(firstFrame: 275, fullHeight: 285.3), 0, "An older setting's height")
    }

    @MainActor
    func testSessionTrackerDetectsCrashRespawnPasswordAndEmojiWithoutStaleLeaks() {
        let suiteName = "com.Voltline.Vime.HostPaddingTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let own = "com.Voltline.Vime.Keyboard"
        let english = "en_US@sw=QWERTY;hw=Automatic"
        let emoji = "emoji@sw=Emoji"
        let now = Date(timeIntervalSince1970: 1_000_000)

        // 1. Clean showing with settled list, then crash (no endShowing!) -> new PID into same document.
        let proc1 = KeyboardHostPadding.SessionTracker(defaults: defaults)
        XCTAssertNil(proc1.beginShowing(pid: 100, document: "DOC-A", currentAndNext: [own, own, english],
                                        own: own, switchedAgo: 120, processStartedAgo: 0.2, now: now))

        let proc2 = KeyboardHostPadding.SessionTracker(defaults: defaults)
        XCTAssertEqual(proc2.beginShowing(pid: 200, document: "DOC-A", currentAndNext: [own, own, english],
                                          own: own, switchedAgo: 123, processStartedAgo: 0.1, now: now.addingTimeInterval(3)),
                       17, "Crash respawn into the same field must compensate the fallback shell's 17 pt")
        // Second showing in proc2 is not a crash.
        XCTAssertNil(proc2.beginShowing(pid: 200, document: "DOC-A", currentAndNext: [own, own, english],
                                        own: own, switchedAgo: 130, processStartedAgo: 7.0, now: now.addingTimeInterval(10)))

        // 2. Password field return without UpdateDate bump: list flipped from own -> english.
        proc2.endShowing(pid: 200, currentAndNext: [own, own, english], own: own, now: now.addingTimeInterval(12))
        XCTAssertEqual(proc2.beginShowing(pid: 200, document: "DOC-B", currentAndNext: [english, english, own],
                                          own: own, switchedAgo: 140, processStartedAgo: 15, now: now.addingTimeInterval(18)),
                       17, "Returning from a password field flips list[0] without bumping UpdateDate")
        // Subsequent showing with the same unchanged stale list must NOT fire again.
        proc2.endShowing(pid: 200, currentAndNext: [english, english, own], own: own, now: now.addingTimeInterval(20))
        XCTAssertNil(proc2.beginShowing(pid: 200, document: "DOC-C", currentAndNext: [english, english, own],
                                        own: own, switchedAgo: 150, processStartedAgo: 25, now: now.addingTimeInterval(25)),
                     "Unchanged stale list must not over-compensate")

        // 3. Emoji return without UpdateDate bump (even after > 120 s).
        proc2.noteCurrentInputMode([own, own, english], own: own)
        proc2.endShowing(pid: 200, currentAndNext: [emoji, emoji, own], own: own, now: now.addingTimeInterval(30))
        XCTAssertEqual(proc2.beginShowing(pid: 200, document: "DOC-C", currentAndNext: [emoji, emoji, own],
                                          own: own, switchedAgo: 400, processStartedAgo: 300, now: now.addingTimeInterval(300)),
                       21, "Returning from system emoji flips list[0] without bumping UpdateDate")

        // 4. Crash while visible followed by an unrelated clean app (different document, list[0] == own) -> nil (no over-compensation).
        let proc3 = KeyboardHostPadding.SessionTracker(defaults: defaults)
        XCTAssertNil(proc3.beginShowing(pid: 300, document: "DOC-UNRELATED", currentAndNext: [own, own, emoji],
                                        own: own, switchedAgo: 450, processStartedAgo: 0.1, now: now.addingTimeInterval(350)))

        // 5. Crash while visible followed by globe-switch from fallback single-entry system list -> 17 pt.
        let proc4 = KeyboardHostPadding.SessionTracker(defaults: defaults)
        XCTAssertEqual(proc4.beginShowing(pid: 400, document: "DOC-OTHER", currentAndNext: [english],
                                          own: own, switchedAgo: 2.4, processStartedAgo: 0.1, now: now.addingTimeInterval(355)),
                       17, "Crash fallback leaving a 1-entry system list must compensate 17 pt")

        // 6. Clean exit (endShowing) before new PID into same document -> nil (not a crash).
        proc4.endShowing(pid: 400, currentAndNext: [own, own, english], own: own, now: now.addingTimeInterval(360))
        let proc5 = KeyboardHostPadding.SessionTracker(defaults: defaults)
        XCTAssertNil(proc5.beginShowing(pid: 500, document: "DOC-OTHER", currentAndNext: [own, own, english],
                                        own: own, switchedAgo: 500, processStartedAgo: 0.1, now: now.addingTimeInterval(370)))
    }
}
