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
}
