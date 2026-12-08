import XCTest
import UIKit

final class KeyboardHostPaddingTests: XCTestCase {
    private let full: CGFloat = 284

    private func resize(_ padding: inout KeyboardHostPadding, to height: CGFloat, width: CGFloat = 440, givesBack: Bool = true) {
        padding.resized(from: 956, to: height, width: width, fullHeight: full, givesBack: givesBack)
    }

    func testDefaultFrameIsLearnedAndPaddedFramesMeasured() {
        var padding = KeyboardHostPadding()
        padding.appear(document: UUID())
        resize(&padding, to: 224)
        XCTAssertEqual(padding.padding, 0)
        XCTAssertEqual(padding.defaultHeights[440], 224)
        padding.appear(document: UUID())
        resize(&padding, to: 245)
        XCTAssertEqual(padding.padding, 21, "Default plus the emoji keyboard's padding")
        padding.appear(document: UUID())
        resize(&padding, to: 224)
        XCTAssertEqual(padding.padding, 0, "A fresh host")
    }

    func testOtherFramesSayNothing() {
        var padding = KeyboardHostPadding(defaultHeights: [440: 224])
        padding.appear(document: UUID())
        resize(&padding, to: 245)
        XCTAssertEqual(padding.padding, 21)
        padding.resized(from: 245, to: 230, width: 440, fullHeight: full, givesBack: true)
        resize(&padding, to: 400)
        XCTAssertEqual(padding.padding, 21)
        resize(&padding, to: 224, width: 393)
        XCTAssertEqual(padding.padding, 0, "Another width learns its own default")
        XCTAssertEqual(padding.defaultHeights, [440: 224, 393: 224])
    }

    func testCachedHeightCarriesThatAppsPadding() {
        // Seen live: Vime gave back 17 in an app, which cached 267. In another
        // app padding went to 0; back in the first, the host sized us to 267
        // with no transient, which is not 224 + 43.
        var padding = KeyboardHostPadding(defaultHeights: [440: 224])
        padding.appear(document: UUID())
        resize(&padding, to: 284)
        XCTAssertEqual(padding.padding, 0)
        padding.ask(267, givenBack: 17)
        padding.appear(document: UUID())
        resize(&padding, to: 267)
        XCTAssertEqual(padding.padding, 17)
        padding.appear(document: UUID())
        resize(&padding, to: full)
        XCTAssertEqual(padding.padding, 0, "An app that cached our full height has no padding")
        resize(&padding, to: 245)
        XCTAssertEqual(padding.padding, 21, "A height we never asked for is a transient: 224 + 21")
    }

    func testAHeightAskedUnderOtherSettingsIsNoTransient() {
        // The keyboard was short on a first showing: an app cached 267 (17
        // given back) and the keyboard's height changed since, so 267 was
        // read as 224 + 43 and 43 pt given back.
        var padding = KeyboardHostPadding(defaultHeights: [440: 224])
        padding.ask(284, givenBack: 0)
        padding.ask(267, givenBack: 17)
        padding.ask(296, givenBack: 0)
        padding.appear(document: UUID())
        padding.resized(from: 956, to: 267, width: 440, fullHeight: 296, givesBack: true)
        XCTAssertEqual(padding.padding, 17, "That app's padding, not 43")
        padding.appear(document: UUID())
        padding.resized(from: 956, to: 284, width: 440, fullHeight: 296, givesBack: true)
        XCTAssertEqual(padding.padding, 0, "Our old full height: nothing was given back")
    }

    func testLargeDifferencesFromTheDefaultAreOldCachedHeights() {
        // Seen live: an app sized us to 264, cached under an older build;
        // read as 224 + 40 it left the keyboard 40 pt short.
        var padding = KeyboardHostPadding(defaultHeights: [440: 224])
        padding.appear(document: UUID())
        resize(&padding, to: full)
        resize(&padding, to: 264)
        XCTAssertEqual(padding.padding, 0, "Not padding: the last value stands")
        resize(&padding, to: 241)
        XCTAssertEqual(padding.padding, 17)
        resize(&padding, to: 264)
        XCTAssertEqual(padding.padding, 17)
    }

    func testSmallDifferencesFromTheDefaultAreNoPadding() {
        var padding = KeyboardHostPadding(defaultHeights: [440: 216])
        padding.appear(document: UUID())
        resize(&padding, to: 224)
        XCTAssertEqual(padding.padding, 0, "Another default, not padding")
        resize(&padding, to: 233)
        XCTAssertEqual(padding.padding, 17)
    }

    func testStoredHeightsGivingBackMoreThanAPaddingAreDropped() {
        // Seen on a device after a test build: 241 was stored with 40 given
        // back, and 241 is also 224 + 17.
        var padding = KeyboardHostPadding(defaultHeights: [440: 224], asked: [.init(height: 241, padding: 40), .init(height: 281, padding: 0)])
        XCTAssertEqual(padding.asked, [.init(height: 281, padding: 0)])
        padding.appear(document: UUID())
        resize(&padding, to: 241)
        XCTAssertEqual(padding.padding, 17)
    }

    func testAskedHeightsKeepTheNewestOnly() {
        var padding = KeyboardHostPadding()
        padding.ask(267, givenBack: 17)
        padding.ask(267.2, givenBack: 0)
        XCTAssertEqual(padding.asked, [.init(height: 267, padding: 0)])
        for height in 0..<40 { padding.ask(CGFloat(300 + height), givenBack: 0) }
        XCTAssertEqual(padding.asked.count, KeyboardHostPadding.askedLimit)
        XCTAssertEqual(padding.asked.last?.height, 339)
    }

    func testBackFromAnotherKeyboardKeepsThePadding() {
        // Seen live: 224 measured no padding; after WeChat's keyboard and
        // back the host sized us to our cached full height, unpadded.
        // Assuming 17 there left the keyboard 17 pt short.
        let field = UUID()
        var padding = KeyboardHostPadding(defaultHeights: [440: 224])
        padding.appear(document: field)
        resize(&padding, to: 224)
        XCTAssertEqual(padding.padding, 0)
        padding.ask(full, givenBack: 0)
        padding.appear(document: field)
        XCTAssertEqual(padding.padding, KeyboardHostPadding.unsure, "System or not, nothing says: split the difference")
        resize(&padding, to: full)
        XCTAssertEqual(padding.padding, KeyboardHostPadding.unsure, "The cache predates the other keyboard")
        padding.appear(document: field)
        XCTAssertEqual(padding.padding, KeyboardHostPadding.unsure)

        var padded = KeyboardHostPadding(defaultHeights: [440: 224])
        padded.appear(document: field)
        resize(&padded, to: 241)
        XCTAssertEqual(padded.padding, 17)
        padded.ask(full - 17, givenBack: 17)
        padded.appear(document: field)
        resize(&padded, to: full - 17)
        XCTAssertEqual(padded.padding, 17, "A padded host stays padded")
        padded.appear(document: nil)
        padded.appear(document: nil)
        XCTAssertEqual(padded.padding, 17, "No document says nothing")
    }

    func testReturningFrameIsNotLearnedAsTheDefault() {
        let field = UUID()
        var padding = KeyboardHostPadding(lastDocument: field)
        padding.appear(document: field)
        resize(&padding, to: 241)
        XCTAssertEqual(padding.padding, KeyboardHostPadding.unsure)
        XCTAssertNil(padding.defaultHeights[440], "That frame may include the padding")
        padding.appear(document: UUID())
        resize(&padding, to: 224)
        XCTAssertEqual(padding.padding, 0)
        padding.appear(document: field)
        resize(&padding, to: 241)
        XCTAssertEqual(padding.padding, 17, "Measured once the default is known")
    }

    func testAlignedLayoutsKeepTheJudgement() {
        var padding = KeyboardHostPadding(lastDocument: nil, defaultHeights: [440: 224], asked: [.init(height: 267, padding: 17)])
        padding.appear(document: UUID())
        resize(&padding, to: 267)
        XCTAssertEqual(padding.padding, 17)
        resize(&padding, to: full, givesBack: false)
        XCTAssertEqual(padding.padding, 17, "A landscape height says nothing about the padding")
    }

    func testPhoneLayoutGivesThePaddingBack() {
        let plain = KeyboardMetrics(width: 440, compact: false, showsFooter: true)
        var padded = plain
        padded.hostTopPadding = 17
        XCTAssertEqual(padded.hostPaddingFromHeader, plain.toolbarEdgeInset)
        XCTAssertEqual(padded.toolbarTop, 0)
        XCTAssertEqual(padded.headerHeight, plain.headerHeight - plain.toolbarEdgeInset)
        XCTAssertEqual(padded.height, plain.height - 17, accuracy: 0.01, "The shell's total stays put")
        var laidOut = padded
        laidOut.availableHeight = padded.height
        XCTAssertEqual(laidOut.height, padded.height, accuracy: 0.01, "The rows take the rest within the given height")

        let landscape = KeyboardMetrics(width: 956, compact: true, showsFooter: false, hostTopPadding: 17)
        XCTAssertEqual(landscape.hostPaddingReturned, 0, "Aligned toolbars keep their inset")
    }

    func testShortestSettingAtFullWidth() {
        // Height 0.85 at 440 wide is 239.8 tall, a point and a bit under a
        // padded default (224 + 17); given back, it asks for less than 224.
        let short: CGFloat = 239.825
        var padding = KeyboardHostPadding(defaultHeights: [440: 224])
        padding.appear(document: UUID())
        padding.resized(from: 956, to: short, width: 440, fullHeight: short, givesBack: true)
        XCTAssertEqual(padding.padding, 0)
        padding.appear(document: UUID())
        padding.resized(from: 956, to: 241, width: 440, fullHeight: short, givesBack: true)
        XCTAssertEqual(padding.padding, 17, "A padded default, not our full height")
        padding.appear(document: UUID())
        padding.resized(from: 956, to: short - 17, width: 440, fullHeight: short, givesBack: true)
        XCTAssertEqual(padding.padding, 17, "Our current height, though no table holds it")
        XCTAssertEqual(padding.defaultHeights[440], 224, "Not learned as a smaller default")
    }

    func testNarrowShortKeyboardBelowTheDefault() {
        // 375 wide at 0.85 is 204.4 tall, under a 216 default.
        let short: CGFloat = 204.396
        var padding = KeyboardHostPadding()
        padding.appear(document: UUID())
        padding.resized(from: 812, to: 216, width: 375, fullHeight: short, givesBack: true)
        XCTAssertEqual(padding.padding, 0)
        XCTAssertEqual(padding.defaultHeights[375], 216)
        padding.appear(document: UUID())
        padding.resized(from: 812, to: 233, width: 375, fullHeight: short, givesBack: true)
        XCTAssertEqual(padding.padding, 17)
        padding.ask(short - 17, givenBack: 17, width: 375)
        padding.appear(document: UUID())
        padding.resized(from: 812, to: short, width: 375, fullHeight: short, givesBack: true)
        XCTAssertEqual(padding.padding, 0)
        padding.appear(document: UUID())
        padding.resized(from: 812, to: short - 17, width: 375, fullHeight: short, givesBack: true)
        XCTAssertEqual(padding.padding, 17, "Cached from the padded showing")
        XCTAssertEqual(padding.defaultHeights[375], 216)
    }

    func testAskedHeightsAreKeptPerWidth() {
        // Display zoom changes the width; a height asked at the other width
        // says nothing here.
        var padding = KeyboardHostPadding(defaultHeights: [440: 224, 402: 216])
        padding.ask(241, givenBack: 0, width: 402)
        padding.appear(document: UUID())
        resize(&padding, to: 241)
        XCTAssertEqual(padding.padding, 17, "At 440, 241 is 224 + 17")
        padding.ask(260, givenBack: 17, width: 440)
        padding.ask(260, givenBack: 0, width: 402)
        XCTAssertEqual(padding.asked.count, 3, "Same height, different widths")
        let legacy = KeyboardHostPadding(asked: [.init(height: 267, padding: 17)])
        XCTAssertTrue(legacy.asked[0].matches(267, width: 402), "Stored before widths were kept: any width")
    }

    func testEmojiPaddingWithDisplayZoomMarginIsMeasured() {
        var padding = KeyboardHostPadding(defaultHeights: [440: 224])
        padding.appear(document: UUID())
        resize(&padding, to: 250)
        XCTAssertEqual(padding.padding, 26)
        resize(&padding, to: 254)
        XCTAssertEqual(padding.padding, 26, "Over 28 is an old cached height")
    }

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

    func testFromASystemKeyboardInANewFieldGivesItsPadding() {
        // Seen live: English in one field, then Vime in another; the new
        // document and the host's cached full height read as no padding.
        var padding = KeyboardHostPadding(defaultHeights: [440: 224])
        padding.ask(full, givenBack: 0, width: 440)
        padding.appear(document: UUID(), switched: .fromSystem(padding: 17))
        XCTAssertEqual(padding.padding, 17)
        resize(&padding, to: full)
        XCTAssertEqual(padding.padding, 17, "The cache predates the system keyboard")
        padding.appear(document: UUID(), switched: .fromSystem(padding: 21))
        XCTAssertEqual(padding.padding, 21)
    }

    func testFromAnotherCustomKeyboardTheHostIsAsItWas() {
        // Seen live: back from WeChat in the same field with no padding,
        // the split-the-difference 9 left the keyboard 9 pt short.
        let field = UUID()
        var padding = KeyboardHostPadding(defaultHeights: [440: 224])
        padding.appear(document: field, switched: KeyboardHostPadding.Switch.none)
        resize(&padding, to: 224)
        XCTAssertEqual(padding.padding, 0)
        padding.ask(full, givenBack: 0, width: 440)
        padding.appear(document: field, switched: .fromOther)
        XCTAssertEqual(padding.padding, 0)
        resize(&padding, to: full)
        XCTAssertEqual(padding.padding, 0)

        var padded = KeyboardHostPadding(defaultHeights: [440: 224])
        padded.appear(document: field, switched: .fromSystem(padding: 17))
        padded.ask(full - 17, givenBack: 17, width: 440)
        padded.appear(document: field, switched: .fromOther)
        resize(&padded, to: full - 17)
        XCTAssertEqual(padded.padding, 17, "Another custom keyboard leaves the padding in place")
    }

    func testRefocusWithPreferencesKeepsTheUsualReadings() {
        let field = UUID()
        var padding = KeyboardHostPadding(defaultHeights: [440: 224])
        padding.appear(document: field, switched: KeyboardHostPadding.Switch.none)
        resize(&padding, to: 241)
        XCTAssertEqual(padding.padding, 17)
        padding.appear(document: field, switched: KeyboardHostPadding.Switch.none)
        XCTAssertEqual(padding.padding, 17, "No floor of 9 and no change: nothing switched")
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
        XCTAssertEqual(Switch(currentAndNext: [system, system, own], own: own, switchedAgo: 30), .fromSystem(padding: 17),
                       "Mid-switch needs no time")
    }

    func testAHostBackFromTheBackgroundHasNoPadding() {
        // Seen in QQ: back from the background it activates, then shows us
        // in a new field with the height it cached while padded, but the
        // padding itself is gone.
        var padding = KeyboardHostPadding(defaultHeights: [440: 224])
        padding.appear(document: UUID(), switched: .fromSystem(padding: 21))
        padding.ask(full - 21, givenBack: 21, width: 440)
        padding.appear(document: UUID(), switched: KeyboardHostPadding.Switch.none, reactivated: true)
        XCTAssertEqual(padding.padding, 0)
        resize(&padding, to: full - 21)
        XCTAssertEqual(padding.padding, 0, "The cached padded height is stale")

        // The same with the list still naming WeChat's keyboard.
        padding.ask(full - 21, givenBack: 21, width: 440)
        padding.appear(document: UUID(), switched: .fromOther, reactivated: true)
        resize(&padding, to: full - 21)
        XCTAssertEqual(padding.padding, 0)

        // A fresh switch from a system keyboard still gives its padding.
        padding.appear(document: UUID(), switched: .fromSystem(padding: 17), reactivated: true)
        XCTAssertEqual(padding.padding, 17)

        // Seen in QQ: another field then hands back a height it cached
        // padded long before; still nothing to give back.
        var later = KeyboardHostPadding(defaultHeights: [440: 224], asked: [.init(height: full - 17, padding: 17, width: 440)])
        later.appear(document: UUID(), switched: KeyboardHostPadding.Switch.none, reactivated: true)
        resize(&later, to: full)
        later.appear(document: UUID(), switched: KeyboardHostPadding.Switch.none)
        resize(&later, to: full - 17)
        XCTAssertEqual(later.padding, 0, "Stale until a system keyboard is used")
        XCTAssertTrue(later.cacheStale)

        // A transient frame that measures padding ends it.
        later.appear(document: UUID(), switched: KeyboardHostPadding.Switch.none)
        resize(&later, to: 241)
        XCTAssertEqual(later.padding, 17)
        XCTAssertFalse(later.cacheStale)

        // So does a switch from a system keyboard.
        later.appear(document: UUID(), switched: KeyboardHostPadding.Switch.none, reactivated: true)
        XCTAssertTrue(later.cacheStale)
        later.appear(document: UUID(), switched: .fromSystem(padding: 17))
        XCTAssertFalse(later.cacheStale)
        later.appear(document: UUID(), switched: KeyboardHostPadding.Switch.none)
        resize(&later, to: full - 17)
        XCTAssertEqual(later.padding, 17, "The cache is trusted again")
    }

    func testOnlySureReadingsAreGivenBackInFull() {
        XCTAssertFalse(KeyboardHostPadding.exactGuesses)
        var padding = KeyboardHostPadding(defaultHeights: [440: 224])
        padding.appear(document: UUID(), switched: .fromSystem(padding: 17))
        XCTAssertEqual(padding.givenBack, 17, "A switch from a system keyboard is sure")
        padding.ask(full - 17, givenBack: 17, width: 440)

        // Seen in WeChat after the extension restarted: the host handed back
        // a height cached while padded, but had no padding.
        var restarted = KeyboardHostPadding(defaultHeights: [440: 224], asked: padding.asked)
        restarted.appear(document: UUID(), switched: KeyboardHostPadding.Switch.none)
        resize(&restarted, to: full - 17)
        XCTAssertEqual(restarted.padding, 17)
        XCTAssertEqual(restarted.givenBack, 9, "A cached height is a guess")

        padding.appear(document: UUID(), switched: KeyboardHostPadding.Switch.none)
        XCTAssertEqual(padding.givenBack, 9, "So is a padding carried to a later showing")
        resize(&padding, to: 241)
        XCTAssertEqual(padding.givenBack, 17, "A transient frame is measured")
        padding.appear(document: UUID(), switched: .fromOther)
        resize(&padding, to: full)
        XCTAssertEqual(padding.givenBack, 0)
    }
}
