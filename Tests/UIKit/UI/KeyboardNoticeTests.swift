import XCTest
import UIKit

/// A keyboard extension may not present UIAlertController, so messages show
/// over the keys instead.
@MainActor
final class KeyboardNoticeTests: XCTestCase {
    private func notices(_ keyboard: KeyboardView) -> [UIControl] {
        keyboard.subviews.compactMap { $0 as? UIControl }.filter { $0.accessibilityIdentifier == KeyboardView.noticeIdentifier }
    }

    func testNoticeShowsOverTheKeysAndATapPutsItAway() throws {
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: KeyboardSession())
        defer { keyboard.stopInteractions() }
        keyboard.showNotice("first")
        keyboard.showNotice("second")
        let notice = try XCTUnwrap(notices(keyboard).first)
        XCTAssertEqual(notices(keyboard).count, 1, "a new notice replaces the one showing")
        XCTAssertEqual(notice.accessibilityLabel, "second")
        keyboard.layoutIfNeeded()
        XCTAssertTrue(keyboard.bounds.contains(notice.frame))
        notice.sendActions(for: .touchUpInside)
        XCTAssertTrue(notices(keyboard).isEmpty)
    }

    func testTheExtensionNeverBuildsAnAlertController() throws {
        // UIKit aborts a keyboard extension that creates one (12-05 crash on
        // 打开 App 设置 without full access).
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        for folder in ["Keyboard", "Shared"] {
            let files = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            while let url = files?.nextObject() as? URL {
                guard url.pathExtension == "swift" else { continue }
                let source = try String(contentsOf: url, encoding: .utf8)
                XCTAssertFalse(source.contains("UIAlertController("), url.lastPathComponent)
                XCTAssertFalse(source.contains("UIAlertController.init"), url.lastPathComponent)
            }
        }
    }
}
