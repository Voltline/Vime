import XCTest

@MainActor
final class KeyboardEmojiToneTests: XCTestCase {
    func testTonesFoldIntoTheirEmoji() throws {
        let people = try XCTUnwrap(KeyboardSymbolCatalog.emojiGroups.first { $0.name == "People & Body" })
        let folded = KeyboardEmojiTones.fold(people.items)
        XCTAssertLessThan(folded.items.count, people.items.count / 3, "one key per emoji")
        let bases = folded.items.map { KeyboardEmojiTones.base(of: $0.text) }
        XCTAssertEqual(Set(bases).count, bases.count, "no emoji has two keys")
        XCTAssertEqual(folded.variants["👍"], ["👍", "👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"])
        let pointing = try XCTUnwrap(folded.items.first { KeyboardEmojiTones.base(of: $0.text) == "☝" }?.text)
        XCTAssertEqual(folded.variants[pointing]?.count, 6, "☝️ and ☝🏻 are one emoji despite U+FE0F")
        XCTAssertGreaterThan(folded.variants.values.map(\.count).max() ?? 0, 6, "two people keep their mixed tones")
    }

    func testTheChosenToneIsShown() {
        let variants = ["👍": ["👍", "👍🏻", "👍🏽"]]
        XCTAssertEqual(KeyboardEmojiTones.shown("👍", chosen: ["👍": "👍🏽"], variants: variants), "👍🏽")
        XCTAssertEqual(KeyboardEmojiTones.shown("👍", chosen: ["👍": "👋🏽"], variants: variants), "👍", "not one of its forms")
        XCTAssertEqual(KeyboardEmojiTones.shown("😀", chosen: [:], variants: variants), "😀")
    }

    func testPreferencesRememberTheTone() throws {
        let suite = "KeyboardEmojiToneTests." + UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let preferences = KeyboardPreferences(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        preferences.chooseEmojiTone("👍🏾", for: "👍")
        XCTAssertEqual(preferences.emojiTones, ["👍": "👍🏾"])
        preferences.chooseEmojiTone("👍", for: "👍")
        XCTAssertEqual(preferences.emojiTones, [:], "the plain form needs no entry")
    }

    func testSearchOffersTheChosenToneOnly() {
        let plain = KeyboardEmojiSearch.results(reading: "", typed: "thumbs")
        XCTAssertTrue(plain.contains("👍"))
        XCTAssertFalse(plain.contains { KeyboardEmojiTones.hasTone($0) })
        let toned = KeyboardEmojiSearch.results(reading: "", typed: "thumbs", tones: ["👍": "👍🏽"])
        XCTAssertTrue(toned.contains("👍🏽"))
        XCTAssertFalse(toned.contains("👍"))
    }

    func testEnglishWordsNameTheirEmoji() {
        XCTAssertEqual(KeyboardEmojiSearch.english("cat").first, "🐱", "cat face first in the catalog")
        XCTAssertTrue(KeyboardEmojiSearch.english("Pizza").contains("🍕"))
        XCTAssertEqual(KeyboardEmojiSearch.english("face"), [], "whole names only")
        XCTAssertEqual(KeyboardEmojiSearch.english("ca"), [])
        XCTAssertEqual(KeyboardEmojiSearch.english("baby", tones: ["👶": "👶🏽"]).first, "👶🏽")
        XCTAssertLessThanOrEqual(KeyboardEmojiSearch.english("dog").count, 2)
    }

    func testThePickerEntersAndRemembersTheTone() throws {
        let panel = KeyboardSymbolPanel(frame: CGRect(x: 0, y: 0, width: 390, height: 260))
        var entered: [String] = [], chosen: [(String, String)] = []
        panel.onSelect = { entered.append($0) }
        panel.onEmojiToneChoice = { chosen.append(($0, $1)) }
        panel.showTonePicker(for: "👍", variants: ["👍", "👍🏻", "👍🏿"], from: CGRect(x: 100, y: 150, width: 40, height: 40))
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        let picker = try XCTUnwrap(descendants(panel).first { $0.accessibilityIdentifier == "vime.symbols.tones" })
        let dark = try XCTUnwrap(descendants(picker).first { $0.accessibilityIdentifier == "vime.symbols.tone.👍🏿" } as? UIButton)
        XCTAssertLessThan(dark.convert(dark.bounds, to: panel).maxY, 150, "above the key")
        dark.sendActions(for: .touchUpInside)
        XCTAssertEqual(entered, ["👍🏿"])
        XCTAssertEqual(chosen.map(\.1), ["👍🏿"])
        XCTAssertEqual(panel.emojiTones, ["👍": "👍🏿"])
        XCTAssertNil(descendants(panel).first { $0.accessibilityIdentifier == "vime.symbols.tones" }, "closes after a choice")

        panel.showTonePicker(for: "👍", variants: ["👍", "👍🏻"], from: CGRect(x: 100, y: 150, width: 40, height: 40))
        (descendants(panel).first { $0.accessibilityIdentifier == "vime.symbols.tones" } as? UIControl)?.sendActions(for: .touchUpInside)
        XCTAssertNil(descendants(panel).first { $0.accessibilityIdentifier == "vime.symbols.tones" }, "a tap outside dismisses it")
        XCTAssertEqual(entered.count, 1)
    }
}
