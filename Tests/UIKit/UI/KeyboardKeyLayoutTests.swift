import XCTest
import UIKit

@MainActor
final class KeyboardKeyLayoutTests: XCTestCase {
    func testNormalizationKeepsOnlyUsableSymbolsAndTheRequiredKeys() {
        var layout = KeyboardKeyLayout()
        XCTAssertTrue(layout.isDefault)
        XCTAssertEqual(layout.swipeSymbol(for: "q"), "1")
        XCTAssertEqual(layout.swipeSymbol(for: "m"), "…")
        layout.swipeSymbols = ["q": " ！ ", "w": "", "e": "3", "r": "toolong", "é": "x", "t": "\u{7}"]
        layout.bottomRow = [.symbol("。"), .language, .symbol("。"), .symbol("@"), .symbol(".com"), .emoji, .symbol("")]
        let normalized = layout.normalized
        XCTAssertEqual(normalized.swipeSymbols, ["q": "！", "w": ""], "Defaults, long, unknown and control values are dropped")
        XCTAssertEqual(normalized.swipeSymbol(for: "q"), "！")
        XCTAssertNil(normalized.swipeSymbol(for: "w"), "An empty symbol removes the swipe")
        XCTAssertEqual(normalized.swipeSymbol(for: "r"), "4")
        XCTAssertEqual(normalized.bottomRow, [.symbol("。"), .language, .symbol("@"), .emoji, .space],
                       "Duplicates and a third symbol key go; the space bar comes back")
        XCTAssertFalse(normalized.isDefault)
        var restored = normalized
        restored.swipeSymbols = ["q": "1"]
        restored.bottomRow = KeyboardKeyLayout.defaultBottomRow
        XCTAssertTrue(restored.isDefault, "Setting a symbol back to its default is the default layout")
    }

    func testStoredLayoutRoundTripsAndToleratesDamagedOrNewerData() throws {
        var layout = KeyboardKeyLayout()
        layout.swipeSymbols = ["a": "¥"]
        layout.bottomRow = [.space, .symbol("。"), .language]
        XCTAssertEqual(KeyboardKeyLayout.decode(layout.encoded()), layout)
        XCTAssertEqual(KeyboardKeyLayout.decode(Data("nonsense".utf8)), KeyboardKeyLayout())
        XCTAssertEqual(KeyboardKeyLayout.decode(nil), KeyboardKeyLayout())
        let newer = Data(#"{"version":3,"swipeSymbols":{"z":"!"},"bottomRow":["cursor","space","symbol:#","language"],"keys":[]}"#.utf8)
        let decoded = KeyboardKeyLayout.decode(newer)
        XCTAssertEqual(decoded.swipeSymbols, ["z": "!"])
        XCTAssertEqual(decoded.bottomRow, [.space, .symbol("#"), .language], "Unknown keys are skipped, known ones kept")

        let suite = "vime.keys.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = KeyboardPreferences(defaults: defaults)
        preferences.keyLayout = layout
        XCTAssertEqual(preferences.keyLayout, layout)
        XCTAssertEqual(preferences.snapshot.keyLayout, layout)
        preferences.keyLayout = KeyboardKeyLayout()
        XCTAssertNil(preferences.store.object(forKey: "vime.keyLayout"), "The default layout stores nothing")
    }

    func testKeyboardUsesTheSwipeSymbolsAndBottomRow() throws {
        var layout = KeyboardKeyLayout()
        layout.swipeSymbols = ["q": "!", "w": ""]
        layout.bottomRow = [.language, .space, .symbol("。"), .emoji]
        let fixture = try Fixture(layout: layout)
        defer { fixture.close() }
        XCTAssertEqual(try fixture.key("vime.key.q").alternateTitle, "!")
        XCTAssertNil(try fixture.key("vime.key.w").alternateTitle)
        XCTAssertEqual(try fixture.key("vime.key.e").alternateTitle, "3")

        let bottom = fixture.bottomRow
        XCTAssertEqual(bottom.dropFirst().map(\.accessibilityIdentifier),
                       ["vime.key.language", "vime.key.space", "vime.key.symbol.。", "vime.key.emoji", "vime.key.return"])
        XCTAssertNil(fixture.keys.first { $0.accessibilityIdentifier == "vime.key.comma" }, "A removed key is not built")
        for (left, right) in zip(bottom, bottom.dropFirst()) {
            XCTAssertLessThan(left.frame.maxX, right.frame.minX, "Keys must not overlap")
            XCTAssertEqual(left.frame.minY, right.frame.minY)
        }
        XCTAssertLessThanOrEqual(try XCTUnwrap(bottom.last).frame.maxX, fixture.keyboard.bounds.width)
        let space = try fixture.key("vime.key.space"), emoji = try fixture.key("vime.key.emoji")
        XCTAssertGreaterThan(space.frame.width, emoji.frame.width * 3)

        try fixture.key("vime.key.symbol.。").action?()
        XCTAssertEqual(fixture.inserted, "。")
    }

    func testAddressFieldsKeepTheKeysTheUserRemoved() throws {
        let noComma: [KeyboardKeyLayout.BottomKey] = [.emoji, .space, .language]
        let bare: [KeyboardKeyLayout.BottomKey] = [.space, .language]
        XCTAssertEqual(KeyboardView.letterBottomRow(noComma, field: .email), [.emoji, .punctuation, .space, .language])
        XCTAssertEqual(KeyboardView.letterBottomRow(bare, field: .url), [.emoji, .punctuation, .space, .language])
        XCTAssertEqual(KeyboardView.letterBottomRow(bare, field: .other), bare, "A Latin-only field keeps the user's row")
        XCTAssertEqual(KeyboardView.letterBottomRow(noComma, field: nil), noComma)
        XCTAssertEqual(KeyboardView.letterBottomRow(KeyboardKeyLayout.defaultBottomRow, field: .email),
                       KeyboardKeyLayout.defaultBottomRow, "A row that has them keeps them where they are")

        var layout = KeyboardKeyLayout()
        layout.bottomRow = bare
        let fixture = try Fixture(layout: layout)
        defer { fixture.close() }
        XCTAssertNil(fixture.keys.first { $0.accessibilityIdentifier == "vime.key.field-symbol" })
        fixture.keyboard.setField(keyboardType: .emailAddress, textContentType: nil)
        fixture.keyboard.layoutIfNeeded()
        let at = try fixture.key("vime.key.field-symbol")
        XCTAssertEqual(at.title(for: .normal), "@")
        at.action?()
        XCTAssertEqual(fixture.inserted, "@")
        XCTAssertEqual(fixture.bottomRow.dropFirst().map(\.accessibilityIdentifier),
                       ["vime.key.field-symbol", "vime.key.period", "vime.key.space", "vime.key.language", "vime.key.return"])
    }

    func testDefaultLayoutKeepsTheStandardBottomRowFrames() throws {
        let fixture = try Fixture(layout: KeyboardKeyLayout())
        defer { fixture.close() }
        let bottom = fixture.bottomRow
        XCTAssertEqual(bottom.map(\.accessibilityIdentifier).dropFirst(),
                       ["vime.key.emoji", "vime.key.comma", "vime.key.space", "vime.key.language", "vime.key.return"])
        let keyboard = fixture.keyboard
        let metrics = KeyboardMetrics(width: keyboard.bounds.width, compact: keyboard.compact, showsFooter: keyboard.showsFooter,
            heightFactor: keyboard.heightFactor, availableHeight: keyboard.bounds.height, pad: false, padLarge: false)
        for (column, key) in bottom.enumerated() {
            let expected = metrics.frame(row: 3, column: column)
            XCTAssertEqual(key.frame.minX, expected.minX, accuracy: 0.01, "Column \(column)")
            XCTAssertEqual(key.frame.width, expected.width, accuracy: 0.01, "Column \(column)")
        }
        XCTAssertEqual(metrics.bottomFrame(column: 0, middle: [36.8, 36.8, nil, 41.2]), metrics.frame(row: 3, column: 0))
        XCTAssertEqual(metrics.bottomFrame(column: 5, middle: [36.8, 36.8, nil, 41.2]), metrics.frame(row: 3, column: 5))
    }

    @MainActor private final class Fixture {
        let keyboard: KeyboardView
        let preferences: KeyboardPreferences
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 900))
        var inserted = ""
        private let suite = "vime.keys.\(UUID())"

        init(layout: KeyboardKeyLayout) throws {
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            preferences = KeyboardPreferences(defaults: defaults)
            preferences.sound = false; preferences.hapticIntensity = 0
            preferences.keyLayout = layout
            let session = KeyboardSession()
            _ = session.activateEnglish()
            keyboard = KeyboardView(frame: CGRect(x: 0, y: 400, width: 440, height: 350), session: session, preferences: preferences)
            keyboard.onEditsAndPreeditChange = { [unowned self] edits, _ in
                for case .insert(let text) in edits { inserted += text }
            }
            window.rootViewController = UIViewController()
            window.rootViewController?.view.addSubview(keyboard)
            window.isHidden = false
            keyboard.layoutIfNeeded()
        }
        var keys: [KeyboardKey] {
            func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
            return all(keyboard).compactMap { $0 as? KeyboardKey }.filter { $0.superview != nil && !$0.isHidden }
        }
        func key(_ id: String) throws -> KeyboardKey {
            try XCTUnwrap(keys.first { $0.accessibilityIdentifier == id }, id)
        }
        var bottomRow: [KeyboardKey] {
            let returnKey = keys.first { $0.accessibilityIdentifier == "vime.key.return" }
            return keys.filter { abs($0.frame.midY - (returnKey?.frame.midY ?? 0)) < 1 }.sorted { $0.frame.minX < $1.frame.minX }
        }
        func close() {
            keyboard.stopInteractions(); window.isHidden = true
            preferences.store.removePersistentDomain(forName: suite)
        }
    }
}
