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
}
