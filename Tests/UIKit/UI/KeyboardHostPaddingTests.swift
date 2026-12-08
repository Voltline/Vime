import XCTest
import UIKit

final class KeyboardHostPaddingTests: XCTestCase {
    private let own: [CGFloat] = [284]

    func testDefaultFrameIsLearnedAndPaddedFramesMeasured() {
        var padding = KeyboardHostPadding()
        padding.appear(document: UUID())
        padding.resized(from: 956, to: 224, width: 440, ownHeights: own)
        XCTAssertEqual(padding.padding, 0)
        XCTAssertEqual(padding.defaultHeights[440], 224)
        padding.appear(document: UUID())
        padding.resized(from: 956, to: 245, width: 440, ownHeights: own)
        XCTAssertEqual(padding.padding, 21, "Default plus the emoji keyboard's padding")
        padding.appear(document: UUID())
        padding.resized(from: 956, to: 224, width: 440, ownHeights: own)
        XCTAssertEqual(padding.padding, 0, "A fresh host")
    }

    func testOwnHeightsAndOtherFramesSayNothing() {
        var padding = KeyboardHostPadding(defaultHeights: [440: 224])
        padding.appear(document: UUID())
        padding.resized(from: 956, to: 245, width: 440, ownHeights: own)
        XCTAssertEqual(padding.padding, 21)
        padding.resized(from: 956, to: 284, width: 440, ownHeights: own)
        padding.resized(from: 245, to: 230, width: 440, ownHeights: own)
        padding.resized(from: 956, to: 400, width: 440, ownHeights: own)
        XCTAssertEqual(padding.padding, 21)
        padding.resized(from: 956, to: 224, width: 393, ownHeights: own)
        XCTAssertEqual(padding.padding, 0, "Another width learns its own default")
        XCTAssertEqual(padding.defaultHeights, [440: 224, 393: 224])
    }

    func testSameDocumentMeansBackFromAnotherKeyboard() {
        let field = UUID()
        var padding = KeyboardHostPadding()
        padding.appear(document: field)
        XCTAssertEqual(padding.padding, 0)
        padding.appear(document: field)
        XCTAssertEqual(padding.padding, KeyboardHostPadding.afterSystemKeyboard)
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
        padding.resized(from: 956, to: 241, width: 440, ownHeights: own)
        XCTAssertEqual(padding.padding, 17)
        XCTAssertNil(padding.defaultHeights[440], "That frame may include the padding")
        padding.appear(document: UUID())
        padding.resized(from: 956, to: 224, width: 440, ownHeights: own)
        XCTAssertEqual(padding.padding, 0)
        padding.appear(document: field)
        padding.resized(from: 956, to: 241, width: 440, ownHeights: own)
        XCTAssertEqual(padding.padding, 17, "Measured once the default is known")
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
