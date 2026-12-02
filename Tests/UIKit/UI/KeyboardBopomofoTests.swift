import XCTest
import UIKit

/// The 注音 (大千) keyboard: its keys, their labels and what tapping them types.
@MainActor
final class KeyboardBopomofoTests: XCTestCase {
    private static let user = FileManager.default.temporaryDirectory
        .appendingPathComponent("KeyboardBopomofoTests-\(UUID().uuidString)")
    private var suites: [String] = []

    override func tearDown() {
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    private func makeKeyboard() throws -> (KeyboardView, KeyboardTouchSurface, ChineseInputSession) {
        let suite = "VimeBopomofoTests." + UUID().uuidString
        suites.append(suite)
        let preferences = KeyboardPreferences(defaults: UserDefaults(suiteName: suite)!)
        preferences.phraseSuggestions = false
        preferences.chineseLanguageModel = false
        preferences.chineseLayout = .bopomofo
        let data = try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled")
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: Self.user))
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: session, preferences: preferences)
        keyboard.frame.size.height = keyboard.preferredHeight(for: 440)
        keyboard.layoutIfNeeded()
        let surface = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardTouchSurface }.first)
        return (keyboard, surface, session)
    }

    private func key(_ id: String, in keyboard: KeyboardView) throws -> KeyboardKey {
        try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == id } as? KeyboardKey, id)
    }

    private func press(_ key: KeyboardKey, on surface: KeyboardTouchSurface) {
        let id = UUID()
        let point = CGPoint(x: key.frame.midX, y: key.frame.midY)
        XCTAssertTrue(surface.beginPress(id: id, at: point))
        surface.endPress(id: id, at: point)
    }

    private func waitUntilCurrent(_ session: ChineseInputSession, keyboard: KeyboardView) {
        let deadline = Date().addingTimeInterval(10)
        while !session.candidatesAreCurrent && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        keyboard.refresh()
        keyboard.layoutIfNeeded()
    }

    func testEverySymbolHasAKey() throws {
        let (keyboard, _, _) = try makeKeyboard()
        XCTAssertTrue(keyboard.bopomofoActive)
        var frames: [CGRect] = []
        for symbol in Bopomofo.rows.joined() {
            let key = try key("vime.key." + String(symbol), in: keyboard)
            XCTAssertFalse(key.isHidden, String(symbol))
            XCTAssertGreaterThan(key.frame.width, 20, String(symbol))
            XCTAssertTrue(keyboard.bounds.contains(key.frame), String(symbol))
            frames.append(key.frame)
        }
        for (i, a) in frames.enumerated() {
            for b in frames[(i + 1)...] { XCTAssertFalse(a.intersects(b), "keys overlap") }
        }
    }

    /// The docked iPad: its own 注音 rows on iPad mini and 11", the 大千
    /// hardware positions on 13".
    func testIPadRowsHoldEverySymbolWithoutOverlap() throws {
        for (width, large) in [(CGFloat(834), false), (1194, false), (1032, true), (1376, true)] {
            let (keyboard, surface, _) = try makeKeyboard()
            defer { keyboard.stopInteractions() }
            keyboard.pad = true; keyboard.padLarge = large; keyboard.showsFooter = true; keyboard.needsGlobe = true
            keyboard.frame = CGRect(x: 0, y: 0, width: width, height: keyboard.preferredHeight(for: width))
            keyboard.layoutIfNeeded()
            XCTAssertEqual(keyboard.padPlan?.style, large ? .full : .standard)
            for symbol in Bopomofo.rows.joined() {
                let key = try key("vime.key." + String(symbol), in: keyboard)
                XCTAssertTrue(keyboard.bounds.contains(key.frame), String(symbol))
            }
            for region in surface.regions {
                for other in surface.regions where other.key !== region.key {
                    XCTAssertFalse(region.body.intersects(other.body), "keys overlap")
                }
            }
            let ㄅ = try key("vime.key.ㄅ", in: keyboard), delete = try key("vime.key.delete", in: keyboard)
            XCTAssertEqual(ㄅ.frame.midY, delete.frame.midY, accuracy: 0.01, "Delete ends the first row")
            XCTAssertNotNil(try? key("vime.key.dismiss", in: keyboard))
            if large {
                // ㄝ types ，under Shift, as on a 大千 hardware keyboard.
                var edits: [KeyboardEdit] = []
                keyboard.onEdit = { edits += $0 }
                try key("vime.key.shift", in: keyboard).sendActions(for: .touchUpInside)
                try key("vime.key.ㄝ", in: keyboard).sendActions(for: .touchUpInside)
                XCTAssertTrue(edits.contains(.insert("，")), "\(edits)")
            }
            let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: keyboard.bounds).image {
                UIColor.systemBackground.setFill(); $0.fill(keyboard.bounds); keyboard.layer.render(in: $0.cgContext)
            })
            attachment.name = "pad-\(Int(width))-bopomofo"; attachment.lifetime = .keepAlways; add(attachment)
        }
    }

    func testTonesReadAsTones() {
        XCTAssertEqual(KeyboardView.bopomofoAccessibilityLabel("ˊ"), String(localized: "二声"))
        XCTAssertEqual(KeyboardView.bopomofoAccessibilityLabel("ˇ"), String(localized: "三声"))
        XCTAssertEqual(KeyboardView.bopomofoAccessibilityLabel("ˋ"), String(localized: "四声"))
        XCTAssertEqual(KeyboardView.bopomofoAccessibilityLabel("˙"), String(localized: "轻声"))
        XCTAssertEqual(KeyboardView.bopomofoAccessibilityLabel("ㄅ"), "ㄅ")
    }

    func testTappingKeysTypes() throws {
        let (keyboard, surface, session) = try makeKeyboard()
        for symbol in ["ㄋ", "ㄧ", "ˇ", "ㄏ", "ㄠ", "ˇ"] {
            press(try key("vime.key." + symbol, in: keyboard), on: surface)
        }
        waitUntilCurrent(session, keyboard: keyboard)
        XCTAssertEqual(session.candidatePresentations.first?.text, "你好")
        XCTAssertEqual(session.markedText?.text, "ㄋㄧˇ" + ChineseInputSession.syllableGap + "ㄏㄠˇ")
    }

    func testLeavingZhuyinRestoresTheLetters() throws {
        let (keyboard, _, _) = try makeKeyboard()
        XCTAssertNoThrow(try key("vime.key.ㄅ", in: keyboard))
        keyboard.preferences.chineseLayout = .fullPinyin
        keyboard.reloadPreferences()
        keyboard.refresh() // as closing the settings panel does
        keyboard.layoutIfNeeded()
        XCTAssertFalse(keyboard.bopomofoActive)
        XCTAssertNil(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.key.ㄅ" && !$0.isHidden })
    }
}
