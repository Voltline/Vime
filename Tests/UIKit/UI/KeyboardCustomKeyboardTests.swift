import XCTest
import UIKit

@MainActor
final class KeyboardCustomKeyboardTests: XCTestCase {
    typealias Custom = KeyboardCustomKeyboard

    func testNormalizationKeepsKeysWithinTheLimits() throws {
        let long = String(repeating: "あ", count: 40)
        var keyboard = Custom(name: "  ", glyph: "記号です", rows: [
            [.text(" a "), .text(""), .text(long, swipeUp: "\u{7}!"), Custom.Key(action: .delete, output: "x", swipeUp: "y", width: 9)],
            [],
            [.text("b", width: 1.1), .text("c", width: 0.1), .text("d", width: .nan)],
            [.text("e")], [.text("f")], [.text("g")],
        ])
        keyboard.rows[0] += (0..<20).map { Custom.Key.text("\($0)") }
        let normalized = try XCTUnwrap(keyboard.normalized)
        XCTAssertEqual(normalized.name, String(localized: "自定义键盘"), "A blank name gets the default")
        XCTAssertEqual(normalized.glyph, "記号")
        XCTAssertEqual(normalized.rows.count, 3, "Empty rows go, and at most four rows are read")
        let first = normalized.rows[0]
        XCTAssertEqual(first.count, Custom.maximumKeysPerRow)
        XCTAssertEqual(first[0].output, " a ", "Text keys keep their spaces")
        XCTAssertEqual(first[1].output.count, Custom.maximumOutputLength, "The empty key is dropped; long text is cut")
        XCTAssertEqual(first[1].swipeUp, "!", "Control characters are removed")
        XCTAssertEqual(first[2].action, .delete)
        XCTAssertEqual(first[2].output, "", "Action keys type nothing of their own")
        XCTAssertEqual(first[2].width, Custom.widthRange.upperBound)
        XCTAssertEqual(normalized.rows[1].map(\.width), [1, Custom.widthRange.lowerBound, 1], "Widths snap to the editor's steps")
        XCTAssertNil(Custom(name: "x", rows: [[.text("")], []]).normalized, "A keyboard needs a key")
        XCTAssertEqual(Custom(name: "Greek", rows: [[.text("α")]]).languageGlyph, "G")
    }

    func testCollectionDropsDuplicatesAndUnknownEnabledIDs() {
        let a = Custom.qwerty(name: "A"), b = Custom.blank(name: "B")
        var all = KeyboardCustomKeyboards()
        all.keyboards = [a, a, b] + (0..<10).map { Custom.blank(name: "\($0)") }
        all.enabled = [a.id, UUID()]
        let normalized = all.normalized
        XCTAssertEqual(normalized.keyboards.count, KeyboardCustomKeyboards.maximumCount)
        XCTAssertEqual(normalized.keyboards.prefix(2).map(\.name), ["A", "B"])
        XCTAssertEqual(normalized.enabled, [a.id])
        XCTAssertEqual(KeyboardCustomKeyboards.decode(normalized.encoded()), normalized)
        XCTAssertEqual(KeyboardCustomKeyboards.decode(Data("junk".utf8)), KeyboardCustomKeyboards())
    }

    func testNewerDataKeepsWhatThisVersionReads() throws {
        let json = #"""
        {"version":2,"enabled":[],"keyboards":[
          {"id":"11111111-1111-1111-1111-111111111111","name":"New","engine":"thai","rows":[[
            {"action":"emoji"},{"action":"text","output":"ก","width":2,"color":"red"},{"action":"cursorLeft"}]]},
          {"name":"Broken","rows":"nope"}]}
        """#
        let decoded = KeyboardCustomKeyboards.decode(Data(json.utf8))
        XCTAssertEqual(decoded.keyboards.count, 1, "A keyboard without keys is skipped")
        let keyboard = try XCTUnwrap(decoded.keyboards.first)
        XCTAssertEqual(keyboard.engine, .direct, "An unknown engine types directly")
        XCTAssertEqual(keyboard.rows[0].map(\.action), [.text, .cursorLeft], "An unknown action with no text is dropped")
        XCTAssertEqual(keyboard.rows[0][0].output, "ก")
        XCTAssertEqual(keyboard.rows[0][0].width, 2)
    }

    func testFilesImportAsANewKeyboard() throws {
        var keyboard = Custom.qwerty(name: "Mine")
        keyboard.engine = .japanese
        let data = try XCTUnwrap(keyboard.fileData())
        let imported = try XCTUnwrap(Custom.importing(data))
        XCTAssertNotEqual(imported.id, keyboard.id)
        XCTAssertNotEqual(imported.rows[0][0].id, keyboard.rows[0][0].id)
        XCTAssertEqual(imported.name, "Mine")
        XCTAssertEqual(imported.engine, .japanese)
        XCTAssertEqual(imported.rows.map { $0.map(\.output) }, keyboard.rows.map { $0.map(\.output) })
        XCTAssertNil(Custom.importing(Data(#"{"format":"vime.skin","keyboard":{}}"#.utf8)))
        XCTAssertNil(Custom.importing(Data("{}".utf8)))
    }

    func testOnlyKeyboardsInTheRotationWithTheirInputMethodOnAreAvailable() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let preferences = fixture.preferences
        let direct = Custom.blank(name: "Marks")
        var korean = Custom.blank(name: "Jamo"); korean.engine = .korean
        let off = Custom.blank(name: "Off")
        preferences.customKeyboards = KeyboardCustomKeyboards(keyboards: [direct, korean, off], enabled: [direct.id, korean.id])
        XCTAssertEqual(preferences.availableCustomKeyboards.map(\.name), ["Marks"], "Korean input is off")
        preferences.koreanInputEnabled = true
        XCTAssertEqual(preferences.availableCustomKeyboards.map(\.name), ["Marks", "Jamo"])
        preferences.customKeyboardID = off.id
        XCTAssertNil(preferences.activeCustomKeyboard, "A keyboard out of the rotation is not shown")
        preferences.customKeyboardID = korean.id
        XCTAssertEqual(preferences.activeCustomKeyboard?.name, "Jamo")
        preferences.customKeyboards = KeyboardCustomKeyboards()
        XCTAssertNil(preferences.store.object(forKey: "vime.customKeyboards"), "No keyboards store nothing")
        XCTAssertTrue(KeyboardPreferences.backupKeys.contains("vime.customKeyboards"))
    }

    func testCustomRowsReplaceTheLettersAndTypeTheirText() throws {
        var keyboard = Custom(name: "Marks", glyph: "記", rows: [
            [.text("α", swipeUp: "Α"), .text("→", width: 2), Custom.Key(output: "hello world", label: "hi")],
            [.text("b"), .action(.space, width: 3), .action(.delete, width: 1.5)],
        ])
        keyboard = try XCTUnwrap(keyboard.normalized)
        let fixture = try Fixture(active: keyboard)
        defer { fixture.close() }
        XCTAssertNil(fixture.keys.first { $0.accessibilityIdentifier == "vime.key.q" }, "The letters give way to the custom rows")
        let custom = fixture.keys.filter { $0.accessibilityIdentifier == "vime.custom.key" }
        XCTAssertEqual(custom.map { $0.title(for: .normal) }, ["α", "→", "hi", "b"])
        XCTAssertTrue(custom.allSatisfy { $0.correctionLetter == nil }, "No hit correction or glide on custom keys")
        XCTAssertNotNil(try fixture.key("vime.key.language"))

        // Frames: inside the keyboard, in order, widths in proportion, rows stacked.
        let first = custom.prefix(3).map(\.frame)
        XCTAssertEqual(first[1].width, (first[0].width + 7 * fixture.keyboard.bounds.width / 440) * 2 - 7 * fixture.keyboard.bounds.width / 440, accuracy: 0.5)
        for (left, right) in zip(first, first.dropFirst()) { XCTAssertLessThan(left.maxX, right.minX) }
        XCTAssertGreaterThan(custom[3].frame.minY, first[0].maxY)
        XCTAssertLessThan(custom[3].frame.maxY, try fixture.key("vime.key.return").frame.minY)
        XCTAssertGreaterThanOrEqual(fixture.keys.map(\.frame.minX).min() ?? -1, 0)

        custom[0].action?()
        custom[0].alternateAction?()
        custom[2].action?()
        try fixture.key("vime.custom.space").action?()
        XCTAssertTrue(fixture.inserted.hasPrefix("αΑhello world"), fixture.inserted)
        XCTAssertEqual(fixture.inserted.count, "αΑhello world".count + 1, "The custom space key types a space")
    }

    func testShiftCapitalizesLatinKeys() throws {
        let keyboard = try XCTUnwrap(Custom(name: "Latin", rows: [[.action(.shift), .text("é"), .text("ok")]]).normalized)
        let fixture = try Fixture(active: keyboard)
        defer { fixture.close() }
        let keys = fixture.keys.filter { $0.accessibilityIdentifier == "vime.custom.key" }
        try fixture.key("vime.key.shift").action?()
        XCTAssertEqual(keys[0].title(for: .normal), "É", "Single letters show Shift")
        keys[0].action?()
        keys[1].action?()
        XCTAssertEqual(fixture.inserted, "Éok", "Shift applies to one key")
    }

    func testJapaneseKeyboardComposesItsLetters() throws {
        var keyboard = try XCTUnwrap(Custom(name: "Kana", rows: [[.text("k"), .text("a"), .text("な"), .text("！")]]).normalized)
        keyboard.engine = .japanese
        let fixture = try Fixture(active: keyboard)
        defer { fixture.close() }
        let keys = fixture.keys.filter { $0.accessibilityIdentifier == "vime.custom.key" }
        keys[0].action?(); keys[1].action?(); keys[2].action?()
        XCTAssertEqual(fixture.keyboard.session.markedText?.text, "かな")
        XCTAssertEqual(fixture.inserted, "")
        XCTAssertTrue(KeyboardView.engineComposes("ー", engine: .japanese))
        XCTAssertFalse(KeyboardView.engineComposes("！", engine: .japanese))
        XCTAssertTrue(KeyboardView.engineComposes("ㄱ", engine: .korean))
        XCTAssertFalse(KeyboardView.engineComposes("a", engine: .korean))
        XCTAssertFalse(KeyboardView.engineComposes("あ", engine: .chinese))
    }

    func testLanguageKeyMovesThroughTheRotation() throws {
        let marks = try XCTUnwrap(Custom.blank(name: "Marks").normalized)
        let greek = try XCTUnwrap(Custom(name: "Greek", rows: [[.text("α")]]).normalized)
        let fixture = try Fixture(active: marks, others: [greek])
        defer { fixture.close() }
        let language = try fixture.key("vime.key.language")
        // あ 中 Marks Greek: from Marks, up-left is 中 and up-right Greek.
        XCTAssertEqual(language.swipeOptions?.map(\.title), ["中", "G"])
        XCTAssertEqual(language.holdOptions?(), [KeyboardView.nativeName(.japanese, traditional: false),
                                                 KeyboardView.nativeName(.chinese, traditional: false), "Greek"])
        language.holdOptionAction?("Greek")
        XCTAssertEqual(fixture.preferences.customKeyboardID, greek.id)
        XCTAssertEqual(fixture.keys.filter { $0.accessibilityIdentifier == "vime.custom.key" }.map { $0.title(for: .normal) }, ["α"])
        try fixture.key("vime.key.language").holdOptionAction?(KeyboardView.nativeName(.japanese, traditional: false))
        XCTAssertNil(fixture.preferences.customKeyboardID)
        XCTAssertNotNil(try fixture.key("vime.key.q"), "Back on the built-in letters")
    }

    func testWithoutCustomKeyboardsTheLanguageSwitchIsUnchanged() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let language = try fixture.key("vime.key.language")
        XCTAssertNil(language.holdOptions)
        XCTAssertEqual(language.alternateTitle, "中")
    }

    func testArrowKeySwipesDoNotDelete() throws {
        let keyboard = try XCTUnwrap(Custom(name: "Arrows", rows: [[.text("a"), .action(.cursorLeft), .action(.cursorRight)]]).normalized)
        let fixture = try Fixture(active: keyboard)
        defer { fixture.close() }
        fixture.keyboard.deletionAvailabilityProvider = { true }
        let surface = try XCTUnwrap(fixture.surface)
        let scale = surface.scale
        for (index, id) in ["vime.custom.left", "vime.custom.right"].enumerated() {
            let region = try XCTUnwrap(surface.regions.first { $0.key.accessibilityIdentifier == id })
            let center = CGPoint(x: region.body.midX, y: region.body.midY)
            for (step, end) in [CGPoint(x: center.x, y: center.y - 40 * scale),
                                CGPoint(x: center.x - 30 * scale, y: center.y)].enumerated() {
                let touch = index * 10 + step
                surface.beginPress(id: touch, at: center)
                surface.movePress(id: touch, to: end)
                surface.endPress(id: touch, at: end)
            }
        }
        XCTAssertFalse(fixture.edits.contains { $0.contains("delete") }, "\(fixture.edits)")
        let left = try XCTUnwrap(surface.regions.first { $0.key.accessibilityIdentifier == "vime.custom.left" })
        let tap = CGPoint(x: left.body.midX, y: left.body.midY)
        surface.beginPress(id: 99, at: tap); surface.endPress(id: 99, at: tap)
        XCTAssertTrue(fixture.edits.contains { $0.contains("moveCursor") }, "The arrow keys still move the caret")
    }

    @MainActor private final class Fixture {
        let keyboard: KeyboardView
        let preferences: KeyboardPreferences
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 900))
        var inserted = ""
        var edits: [String] = []
        private let suite = "vime.custom.\(UUID())"

        init(active: KeyboardCustomKeyboard? = nil, others: [KeyboardCustomKeyboard] = []) throws {
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            preferences = KeyboardPreferences(defaults: defaults)
            preferences.sound = false; preferences.hapticIntensity = 0
            preferences.japaneseInputEnabled = true; preferences.chineseInputEnabled = true; preferences.koreanInputEnabled = false
            preferences.inputLanguage = .japanese
            let all = (active.map { [$0] } ?? []) + others
            preferences.customKeyboards = KeyboardCustomKeyboards(keyboards: all, enabled: Set(all.map(\.id)))
            preferences.customKeyboardID = active?.id
            keyboard = KeyboardView(frame: CGRect(x: 0, y: 400, width: 440, height: 350), session: KeyboardSession(), preferences: preferences)
            keyboard.onEditsAndPreeditChange = { [unowned self] edits, _ in
                for case .insert(let text) in edits { inserted += text }
                self.edits += edits.map { String(describing: $0) }
            }
            window.rootViewController = UIViewController()
            window.rootViewController?.view.addSubview(keyboard)
            window.isHidden = false
            keyboard.followsInputLanguage = true
            keyboard.layoutIfNeeded()
        }
        var keys: [KeyboardKey] {
            func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
            return all(keyboard).compactMap { $0 as? KeyboardKey }.filter { $0.superview != nil && !$0.isHidden }
        }
        var surface: KeyboardTouchSurface? {
            func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
            return all(keyboard).compactMap { $0 as? KeyboardTouchSurface }.first
        }
        func key(_ id: String) throws -> KeyboardKey {
            keyboard.layoutIfNeeded()
            return try XCTUnwrap(keys.first { $0.accessibilityIdentifier == id }, id)
        }
        func close() {
            keyboard.stopInteractions(); window.isHidden = true
            preferences.store.removePersistentDomain(forName: suite)
        }
    }
}
