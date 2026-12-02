import AudioToolbox
import XCTest

@MainActor
final class KeySoundPlayerTests: XCTestCase {
    func testSystemSchemeUsesTheKeyboardClick() {
        let player = KeySoundPlayer(playSound: { _ in })
        XCTAssertEqual(player.sound(for: .system), 1104)
    }

    func testEveryPackIsBundledAsOneSmallSoundWithVariants() throws {
        var roll = 0.0
        let player = KeySoundPlayer(playSound: { _ in }, random: { roll })
        defer { player.release() }
        for scheme in KeySoundScheme.allCases where scheme != .system {
            for index in 1...3 {
                let url = try XCTUnwrap(Bundle.main.url(forResource: "KeySound-\(scheme.rawValue)-\(index)", withExtension: "wav"),
                                        "\(scheme) \(index)")
                let size = try XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
                XCTAssertLessThan(size, 8_000, "\(scheme) \(index)")
            }
            roll = 0
            let first = try XCTUnwrap(player.sound(for: scheme))
            roll = 0.99
            let last = try XCTUnwrap(player.sound(for: scheme))
            XCTAssertNotEqual(first, last, "presses vary a little")
        }
    }

    func testSchemePreferenceDefaultsToSystem() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "vime.keySound.test"))
        defaults.removePersistentDomain(forName: "vime.keySound.test")
        let prefs = KeyboardPreferences(defaults: defaults, sharedDefaults: defaults)
        XCTAssertEqual(prefs.keySound, .system)
        prefs.keySound = .wooden
        XCTAssertEqual(prefs.snapshot.keySound, .wooden)
        defaults.set("nonsense", forKey: "vime.keySound")
        XCTAssertEqual(prefs.keySound, .system)
    }
}
