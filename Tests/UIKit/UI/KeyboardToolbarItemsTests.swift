import XCTest
import UIKit

/// The user's toolbar buttons (`vime.toolbarItems`) and the V's gear badge.
@MainActor
final class KeyboardToolbarItemsTests: XCTestCase {
    private var suites: [String] = []

    override func tearDown() {
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    private func preferences() -> KeyboardPreferences {
        let suite = "VimeToolbarItemsTests." + UUID().uuidString
        suites.append(suite)
        let preferences = KeyboardPreferences(defaults: UserDefaults(suiteName: suite)!)
        preferences.phraseSuggestions = false
        return preferences
    }

    private func makeKeyboard(_ preferences: KeyboardPreferences) -> (KeyboardView, KeyboardSession) {
        let session = KeyboardSession()
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: session, preferences: preferences)
        keyboard.frame.size.height = keyboard.preferredHeight(for: 440)
        keyboard.layoutIfNeeded()
        return (keyboard, session)
    }

    func testStoredIdsAreCleanedUp() {
        XCTAssertEqual(KeyboardToolbarItem.items(from: nil), [.script, .dismiss])
        XCTAssertEqual(KeyboardToolbarItem.items(from: ["emoji", "later", "emoji", "edit", "dismiss", "script", "clipboard"]),
                       [.emoji, .edit, .dismiss, .script, .clipboard], "unknown ids and repeats drop out")
        XCTAssertEqual(KeyboardToolbarItem.items(from: []), [])
        XCTAssertEqual(KeyboardToolbarItem.trailingOrder([.edit, .dismiss, .script, .emoji]), [.emoji, .script, .edit],
                       "dismiss is placed apart; the rest run right to left")

        let preferences = preferences()
        XCTAssertEqual(preferences.toolbarItems, KeyboardToolbarItem.defaults)
        preferences.toolbarItems = [.edit, .dismiss]
        XCTAssertEqual(preferences.store.stringArray(forKey: "vime.toolbarItems"), ["edit", "dismiss"])
        preferences.toolbarItems = KeyboardToolbarItem.defaults
        XCTAssertNil(preferences.store.object(forKey: "vime.toolbarItems"), "the default is stored as nothing")
        XCTAssertTrue(KeyboardPreferences.backupKeys.contains("vime.toolbarItems"))
        XCTAssertTrue(KeyboardPreferences.backupKeys.contains("vime.brandGearBadge"))
    }

    func testDefaultToolbarIsUnchanged() {
        let (keyboard, _) = makeKeyboard(preferences())
        XCTAssertFalse(keyboard.expandButton.isHidden)
        XCTAssertFalse(keyboard.modeButton.isHidden)
        XCTAssertTrue(keyboard.editToolbarButton.isHidden)
        XCTAssertTrue(keyboard.clipboardToolbarButton.isHidden)
        XCTAssertTrue(keyboard.emojiToolbarButton.isHidden)
        XCTAssertTrue(keyboard.brandGear.isHidden)
        XCTAssertLessThan(keyboard.modeButton.frame.maxX, keyboard.expandButton.frame.minX)
    }

    func testButtonsFollowTheListAndDismissReturnsWhileTyping() {
        let preferences = preferences()
        preferences.toolbarItems = [.edit, .script, .emoji]
        let (keyboard, session) = makeKeyboard(preferences)
        XCTAssertTrue(keyboard.expandButton.isHidden, "taken out of the list, dismiss leaves the idle toolbar")
        XCTAssertTrue(keyboard.clipboardToolbarButton.isHidden)
        let edit = keyboard.editToolbarButton.frame, script = keyboard.modeButton.frame, emoji = keyboard.emojiToolbarButton.frame
        XCTAssertFalse(keyboard.editToolbarButton.isHidden)
        XCTAssertFalse(keyboard.emojiToolbarButton.isHidden)
        XCTAssertLessThan(edit.maxX, script.minX, "left to right as listed")
        XCTAssertLessThan(script.maxX, emoji.minX)
        XCTAssertEqual(emoji, keyboard.expandButton.frame, "the last button takes the free rightmost place")

        _ = session.type("k")
        keyboard.refresh()
        keyboard.layoutIfNeeded()
        XCTAssertTrue(session.isComposing)
        XCTAssertFalse(keyboard.expandButton.isHidden, "typing brings back the candidate button")
        XCTAssertTrue(keyboard.editToolbarButton.isHidden, "the user's buttons give the toolbar to the candidates")
        XCTAssertTrue(keyboard.emojiToolbarButton.isHidden)
    }

    func testToolbarButtonsOpenTheirPanels() {
        let preferences = preferences()
        preferences.toolbarItems = [.edit, .clipboard, .emoji, .dismiss]
        let (keyboard, _) = makeKeyboard(preferences)
        keyboard.editToolbarButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(keyboard.panel, .edit)
        keyboard.expandButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(keyboard.panel, .keyboard)
        keyboard.clipboardToolbarButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(keyboard.panel, .clipboardHistory)
        XCTAssertTrue(keyboard.clipboardHistoryFromToolbar)
        keyboard.clipboardHistoryPanel?.onBack?()
        XCTAssertEqual(keyboard.panel, .keyboard, "back from the toolbar's history goes to the keys")
        keyboard.emojiToolbarButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(keyboard.panel, .symbols)
    }

    func testGearBadgeFollowsItsSetting() {
        let preferences = preferences()
        let (keyboard, _) = makeKeyboard(preferences)
        XCTAssertTrue(keyboard.brandGear.isHidden)
        preferences.brandGearBadge = true
        keyboard.reloadPreferences()
        keyboard.layoutIfNeeded()
        XCTAssertFalse(keyboard.brandGear.isHidden)
        let brand = keyboard.brandButton.frame, gear = keyboard.brandGear.frame
        XCTAssertGreaterThan(gear.midX, brand.midX, "on the right")
        XCTAssertLessThan(gear.midY, brand.midY, "at the top")
        XCTAssertEqual(gear.width, brand.width * (KeyboardBrandGearBadge.sizeRatio + 2 * 1.5 / 36), accuracy: 0.01)
    }
}
