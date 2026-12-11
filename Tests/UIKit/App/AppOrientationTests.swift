import XCTest
@testable import Vime

final class AppOrientationTests: XCTestCase {
    func testFirstLaunchKeepsAnIPhoneUprightAndLeavesIPadsAlone() {
        XCTAssertEqual(VimeAppDelegate.orientations(portraitOnly: true, idiom: .phone), .portrait)
        XCTAssertEqual(VimeAppDelegate.orientations(portraitOnly: false, idiom: .phone), .allButUpsideDown,
                       "as the iPhone's Info.plist orientations")
        XCTAssertEqual(VimeAppDelegate.orientations(portraitOnly: true, idiom: .pad), .all)
    }
}
