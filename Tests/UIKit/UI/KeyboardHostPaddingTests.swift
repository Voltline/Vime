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
        XCTAssertTrue(padding.givenBack.contains(21))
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
        padding.appear(document: UUID())
        resize(&padding, to: 267)
        XCTAssertEqual(padding.padding, 17)
        padding.appear(document: UUID())
        resize(&padding, to: full)
        XCTAssertEqual(padding.padding, 0, "An app that cached our full height has no padding")
        resize(&padding, to: 263)
        XCTAssertEqual(padding.padding, 39, "A height we never asked for is a transient: 224 + 39")
    }

    func testSameDocumentMeansBackFromAnotherKeyboard() {
        let field = UUID()
        var padding = KeyboardHostPadding(defaultHeights: [440: 224])
        padding.appear(document: field)
        XCTAssertEqual(padding.padding, 0)
        padding.appear(document: field)
        XCTAssertEqual(padding.padding, KeyboardHostPadding.afterSystemKeyboard)
        resize(&padding, to: full)
        XCTAssertEqual(padding.padding, 17, "The cache predates the other keyboard")
        padding.appear(document: UUID())
        XCTAssertEqual(padding.padding, KeyboardHostPadding.afterSystemKeyboard, "Refocusing keeps the host's padding")
        padding.appear(document: nil)
        padding.appear(document: nil)
        XCTAssertEqual(padding.padding, KeyboardHostPadding.afterSystemKeyboard, "No document says nothing")
    }

    func testReturningFrameIsNotLearnedAsTheDefault() {
        let field = UUID()
        var padding = KeyboardHostPadding(lastDocument: field)
        padding.appear(document: field)
        resize(&padding, to: 241)
        XCTAssertEqual(padding.padding, 17)
        XCTAssertNil(padding.defaultHeights[440], "That frame may include the padding")
        padding.appear(document: UUID())
        resize(&padding, to: 224)
        XCTAssertEqual(padding.padding, 0)
        padding.appear(document: field)
        resize(&padding, to: 241)
        XCTAssertEqual(padding.padding, 17, "Measured once the default is known")
    }

    func testAlignedLayoutsKeepTheJudgement() {
        var padding = KeyboardHostPadding(lastDocument: nil, defaultHeights: [440: 224])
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
