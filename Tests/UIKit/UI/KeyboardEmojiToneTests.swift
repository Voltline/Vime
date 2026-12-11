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

        panel.showTonePicker(for: "👍", variants: ["👍", "👍🏻"], from: CGRect(x: 100, y: 150, width: 40, height: 40))
        panel.frame = CGRect(x: 0, y: 0, width: 844, height: 170)
        panel.layoutIfNeeded()
        XCTAssertNil(descendants(panel).first { $0.accessibilityIdentifier == "vime.symbols.tones" }, "rotation closes it")
    }

    /// VoiceOver picks a tone through the cell's actions, as the picker does.
    func testVoiceOverActionsChooseATone() {
        let panel = KeyboardSymbolPanel(frame: CGRect(x: 0, y: 0, width: 390, height: 260))
        var entered: [String] = []
        panel.onSelect = { entered.append($0) }
        let actions = panel.toneActions(for: "👍", variants: ["👍", "👍🏻", "👍🏿"])
        XCTAssertEqual(actions.map(\.name), ["👍", "👍🏻", "👍🏿"])
        _ = actions[1].actionHandler?(actions[1])
        XCTAssertEqual(entered, ["👍🏻"])
        XCTAssertEqual(panel.emojiTones, ["👍": "👍🏻"])
    }

    func testTwoPeoplesTonesFitALandscapeKeyboard() {
        let panel = KeyboardSymbolPanel(frame: CGRect(x: 0, y: 0, width: 800, height: 170))
        let people = "🧑\u{200D}🤝\u{200D}🧑"
        let tones = ["🏻", "🏼", "🏽", "🏾", "🏿"]
        let variants = [people] + tones.flatMap { a in tones.map { b in "🧑\(a)\u{200D}🤝\u{200D}🧑\(b)" } }
        XCTAssertEqual(variants.count, 26)
        panel.showTonePicker(for: people, variants: variants, from: CGRect(x: 380, y: 90, width: 40, height: 40))
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        let picker = descendants(panel).first { $0.accessibilityIdentifier == "vime.symbols.tones" }
        let card = picker?.subviews.first
        XCTAssertNotNil(card)
        if let card {
            XCTAssertTrue(panel.bounds.contains(card.frame), "\(card.frame)")
            XCTAssertEqual(card.layer.shadowPath?.boundingBox, card.bounds)
        }
        let buttons = descendants(panel).filter { $0.accessibilityIdentifier?.hasPrefix("vime.symbols.tone.") == true }
        XCTAssertEqual(buttons.count, 26)
        XCTAssertTrue(buttons.allSatisfy { panel.bounds.contains($0.convert($0.bounds, to: panel)) })
    }
}
