import XCTest
import UIKit

@MainActor
final class KeyboardInputDetailTests: XCTestCase {
    private func preferences() throws -> KeyboardPreferences {
        let suite = "VimeInputDetail." + UUID().uuidString
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return KeyboardPreferences(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }
    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    func testDeleteWithNothingToDeleteActsOncePerPressButNeverRepeats() {
        let key = KeyboardKey()
        var feedback = 0, actions = 0
        key.repeats = true
        key.canRepeat = { false }
        key.feedback = { feedback += 1 }
        key.action = { actions += 1 }
        for press in 1...3 {
            key.beginResolvedPress(deferRepeatingAction: true)
            XCTAssertTrue(key.isHighlighted)
            XCTAssertEqual(feedback, press, "Each press answers once")
            key.finishResolvedPress(cancelled: false, alternate: false, stillPressed: false, deferredRepeat: true)
            XCTAssertFalse(key.isHighlighted)
        }
        // Each press still sends its one delete: apps such as QQ remove a
        // quoted reply on a delete in an empty field.
        XCTAssertEqual(actions, 3)

        // A hold with nothing to delete answers once, starts no repeat and
        // sends its one delete on release.
        key.beginResolvedPress(deferRepeatingAction: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        XCTAssertEqual(feedback, 4)
        XCTAssertEqual(actions, 3)
        key.finishResolvedPress(cancelled: false, alternate: false, stillPressed: false, deferredRepeat: true)
        XCTAssertEqual(actions, 4)
    }

    func testSwipeSymbolsFollowTheJapaneseFullWidthSetting() throws {
        let preferences = try preferences()
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: KeyboardSession(),
                                    preferences: preferences)
        defer { keyboard.stopInteractions() }
        XCTAssertEqual(["b", "n", "g", "h", "z"].map { keyboard.swipeSymbol(for: $0) }, ["？", "！", "（", "）", "＠"])
        preferences.japaneseFullWidthSymbols = false
        XCTAssertEqual(["b", "n", "g", "h", "z"].map { keyboard.swipeSymbol(for: $0) }, ["?", "!", "(", ")", "@"])
        // Chinese punctuation is a setting of its own.
        preferences.japaneseFullWidthSymbols = true
        preferences.chinesePunctuation = false
        XCTAssertEqual(keyboard.swipeSymbol(for: "b"), "？")
    }

    /// An address field types ASCII however the language was chosen, as the
    /// iPad's punctuation keys and the phone's comma key there do.
    func testSwipeSymbolsInAnAddressFieldAreASCII() throws {
        let preferences = try preferences()
        let session = KeyboardSession()
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: session,
                                    preferences: preferences)
        defer { keyboard.stopInteractions() }
        keyboard.keyboardType = .emailAddress
        XCTAssertTrue(session.inputTraits.isEnglish, "The field switches to English")
        _ = session.toggleEnglish()
        XCTAssertFalse(session.inputTraits.isEnglish, "Chosen in the field, Japanese stays")
        XCTAssertEqual(["z", "s", "b", "k"].map { keyboard.swipeSymbol(for: $0) }, ["@", "/", "?", "\""])
        keyboard.keyboardType = .default
        XCTAssertEqual(keyboard.swipeSymbol(for: "z"), "＠")
    }

    func testEnglishSwipeSymbolsAreASCII() throws {
        let preferences = try preferences()
        let session = KeyboardSession()
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: session,
                                    preferences: preferences)
        defer { keyboard.stopInteractions() }
        _ = session.activateEnglish()
        let symbols = Array("qwertyuiopasdfghjklzxcvbnm").compactMap { keyboard.swipeSymbol(for: String($0)) }
        XCTAssertEqual(symbols.count, 26)
        XCTAssertTrue(symbols.allSatisfy { $0.unicodeScalars.allSatisfy(\.isASCII) }, "\(symbols)")
    }

    func testASwipeSymbolTheUserPickedIsTypedAsPickedInEnglish() throws {
        let preferences = try preferences()
        var layout = preferences.keyLayout; layout.swipeSymbols["q"] = "“"
        preferences.keyLayout = layout
        let session = KeyboardSession()
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: session,
                                    preferences: preferences)
        defer { keyboard.stopInteractions() }
        _ = session.activateEnglish()
        XCTAssertEqual(keyboard.swipeSymbol(for: "q"), "“")
        XCTAssertEqual(keyboard.swipeSymbol(for: "k"), "\"", "The default stays ASCII")
    }

    func testALetterWithoutASwipeSymbolTypesItselfOnAnUpwardTap() throws {
        let preferences = try preferences()
        var layout = preferences.keyLayout; layout.swipeSymbols["q"] = ""
        preferences.keyLayout = layout
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: KeyboardSession(),
                                    preferences: preferences)
        defer { keyboard.stopInteractions() }
        var edits: [KeyboardEdit] = []; keyboard.onEdit = { edits += $0 }
        let q = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.key.q" } as? KeyboardKey)
        XCTAssertFalse(q.updateSwipe(x: 0, y: -30), "No swipe to take")
        q.finishSwipe(cancelled: false)
        XCTAssertTrue(edits.isEmpty)
        let w = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.key.w" } as? KeyboardKey)
        XCTAssertTrue(w.updateSwipe(x: 0, y: -30), "Other letters keep theirs")
        w.finishSwipe(cancelled: true)
    }

}
