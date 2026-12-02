import XCTest

/// The installed extension on an iPad simulator: the docked keyboard uses the
/// iPad rows (the full-size ones on a 13" screen) in both orientations.
/// Skipped on iPhone.
@MainActor
final class KeyboardPadExtensionUITests: XCTestCase {
    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func enableVime() {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        for _ in 0..<6 {
            let back = settings.navigationBars.buttons["BackButton"]
            guard back.exists else { break }; back.tap()
        }
        settings.staticTexts["通用"].firstMatch.tap()
        settings.staticTexts["键盘"].firstMatch.tap()
        settings.buttons["KEYBOARDS"].firstMatch.tap()
        let vime = settings.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Vime'")).firstMatch
        if !vime.waitForExistence(timeout: 2) {
            settings.buttons.matching(NSPredicate(format: "label CONTAINS '添加新键盘'")).firstMatch.tap()
            XCTAssertTrue(vime.waitForExistence(timeout: 5)); vime.tap()
        }
        settings.terminate()
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testDockedKeyboardUsesTheIPadRowsInBothOrientations() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad only")
        let screen = UIScreen.main.bounds.size
        let large = min(screen.width, screen.height) >= 1000
        enableVime()
        let app = XCUIApplication()
        app.launchArguments = ["--keyboard-extension-test"]
        app.launch()
        let editor = app.textViews["vime.extension.editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        let q = app.keys["vime.key.q"]
        if !q.waitForExistence(timeout: 15) {
            let globe = app.buttons.matching(NSPredicate(format: "label IN %@",
                ["Next keyboard", "下一键盘", "下一个键盘", "切换系统键盘", "次のキーボード"] as NSArray)).firstMatch
            for _ in 0..<8 {
                if q.exists { break }; guard globe.exists else { break }
                globe.tap(); _ = q.waitForExistence(timeout: 1)
            }
        }
        XCTAssertTrue(q.exists, "Vime is not selected: \(app.debugDescription)")
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            let name = orientation == .portrait ? "portrait" : "landscape"
            // Wait for the window to really turn (slow on some simulators)
            // and for the keyboard to lay out its keys for the new width.
            let window = app.windows.firstMatch
            let turned = waitUntil(timeout: 15) {
                let size = window.frame.size
                return orientation == .portrait ? size.height > size.width : size.width > size.height
            }
            XCTAssertTrue(turned, "\(name): the window did not rotate")
            let onScreen = waitUntil(timeout: 5) { q.exists && window.frame.contains(q.frame) && q.isHittable }
            if !onScreen, q.frame.minY >= window.frame.maxY {
                // iPadOS keeps the extension loaded but parks it below the
                // screen while the simulator reports a hardware keyboard.
                throw XCTSkip("\(name): the software keyboard is minimised (hardware keyboard attached)")
            }
            XCTAssertTrue(onScreen, "\(name): q is not laid out on screen")
            XCTAssertTrue(app.keys["vime.key.dismiss"].waitForExistence(timeout: 3), name)
            XCTAssertEqual(app.keys["vime.key.tab"].exists, large, "\(name): the full-size rows only on 13\"")
            XCTAssertTrue(app.keys["vime.key.shift.right"].exists, name)
            if !large {
                XCTAssertEqual(app.keys["vime.key.delete"].frame.midY, q.frame.midY, accuracy: 1, "\(name): delete ends the q row")
            }
            shot(app, "pad-extension-\(name)-letters")
            app.keys["vime.key.q"].tap()
            shot(app, "pad-extension-\(name)-composing")
            app.keys["vime.key.delete"].tap()
        }
        app.keys["vime.key.dismiss"].tap()
        XCTAssertTrue(app.keys["vime.key.q"].waitForNonExistence(timeout: 3), "Hide keyboard closes it")
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }
}
