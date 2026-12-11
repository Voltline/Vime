import UIKit
import XCTest

@MainActor
final class KeyboardHapticsTests: XCTestCase {
    private final class Recorder: KeyboardHaptics.Generator {
        enum Call: Equatable { case prepare, impact(CGFloat) }
        var calls: [Call] = []
        func prepare() { calls.append(.prepare) }
        func impactOccurred(intensity: CGFloat) { calls.append(.impact(intensity)) }
        var impacts: Int { calls.filter { $0 != .prepare }.count }
    }

    private var made: [Recorder] = []
    private func haptics() -> KeyboardHaptics {
        KeyboardHaptics(makeImpact: { [unowned self] _ in
            let recorder = Recorder()
            self.made.append(recorder)
            return recorder
        }, schedule: { [unowned self] _, work in self.scheduled.append(work) })
    }
    private var scheduled: [@MainActor () -> Void] = []

    func testLongTypingNeverPreparesAfterAnImpact() {
        let haptics = haptics()
        haptics.prepare()
        for _ in 0..<1_000 { haptics.play(intensity: 0.6) }
        // The default preset layers a rigid snap over a heavy body.
        XCTAssertEqual(made.reduce(0) { $0 + $1.impacts }, 2_000)
        for recorder in made {
            // A prepare after an impact leaks a Core Haptics player channel.
            if let firstImpact = recorder.calls.firstIndex(where: { $0 != .prepare }) {
                XCTAssertFalse(recorder.calls[firstImpact...].contains(.prepare))
            }
        }
        XCTAssertEqual(made.first?.calls.first, .prepare, "the keyboard warms the engine before typing")
    }

    func testGeneratorIsReplacedBeforeChannelsRunOut() {
        let haptics = haptics()
        for _ in 0..<1_000 { haptics.play(intensity: 1) }
        XCTAssertGreaterThan(made.count, 1)
        XCTAssertTrue(made.allSatisfy { $0.impacts <= KeyboardHaptics.impactsPerGenerator })
    }

    func testFreshGeneratorsAreWarmedBeforeTheNextPress() {
        let haptics = haptics()
        haptics.prepare()
        // Two layers a press: the press that fills the counter swaps the
        // generators, and the new ones are prepared before the next press.
        for _ in 0..<(KeyboardHaptics.impactsPerGenerator / 2) { haptics.play(intensity: 1) }
        XCTAssertEqual(made.count, 4)
        XCTAssertEqual(made.suffix(2).map(\.calls), [[.prepare], [.prepare]])
        haptics.play(intensity: 1)
        XCTAssertEqual(made.count, 4, "the next press uses the warmed generators")
        XCTAssertEqual(made.suffix(2).map { $0.calls.first }, [.prepare, .prepare])
    }

    func testDelayedLayerPlaysBeforeTheGeneratorsAreSwapped() {
        let haptics = haptics()
        haptics.preset = .double
        for _ in 0..<(KeyboardHaptics.impactsPerGenerator / 2) {
            haptics.play(intensity: 1)
            let pending = scheduled
            scheduled = []
            pending.forEach { $0() }
        }
        XCTAssertEqual(made.prefix(2).reduce(0) { $0 + $1.impacts }, KeyboardHaptics.impactsPerGenerator,
                       "every release layer played on the old generators")
        XCTAssertEqual(made.dropFirst(2).map(\.calls), [[.prepare], [.prepare]])
    }

    func testZeroIntensityPlaysNothing() {
        let haptics = haptics()
        haptics.play(intensity: 0)
        XCTAssertTrue(made.isEmpty)
        haptics.play(intensity: 1.5)
        XCTAssertEqual(made.flatMap(\.calls), [.impact(1), .impact(CGFloat(KeyboardHaptics.letterBodyScale))])
    }

    func testReleaseStartsANewGenerator() {
        let haptics = haptics()
        haptics.play(intensity: 0.5)
        haptics.release()
        haptics.play(intensity: 0.5)
        XCTAssertEqual(made.count, 4)
        XCTAssertEqual(made.map(\.impacts), [1, 1, 1, 1])
    }

    func testEveryPresetFeelsDifferent() {
        let recipes = HapticPreset.allCases.map(KeyboardHaptics.recipe)
        XCTAssertEqual(Set(recipes.map { "\($0.letter)" }).count, HapticPreset.allCases.count)
        XCTAssertEqual(KeyboardHaptics.recipe(.standard).letter, [
            .init(style: .rigid, scale: 1), .init(style: .heavy, scale: KeyboardHaptics.letterBodyScale)])
    }

    func testIntensityScalesEveryPresetAlike() {
        for preset in HapticPreset.allCases {
            made = []; scheduled = []
            let haptics = haptics()
            haptics.preset = preset
            haptics.play(intensity: 0.5)
            scheduled.forEach { $0() }
            let played = made.flatMap(\.calls).compactMap { call -> CGFloat? in
                if case .impact(let value) = call { return value } else { return nil }
            }
            let expected = KeyboardHaptics.recipe(preset).letter.map { CGFloat(min(1, 0.5 * $0.scale)) }
            XCTAssertEqual(played, expected, "\(preset)")
        }
    }

    func testDelayedLayerIsDroppedAfterRelease() {
        let haptics = haptics()
        haptics.preset = .double
        haptics.play(intensity: 1)
        XCTAssertEqual(scheduled.count, 1)
        haptics.release()
        let before = made.reduce(0) { $0 + $1.impacts }
        scheduled.forEach { $0() }
        XCTAssertEqual(made.reduce(0) { $0 + $1.impacts }, before)
    }

    func testPresetPreferenceDefaultsToStandard() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "vime.hapticPreset.test"))
        defaults.removePersistentDomain(forName: "vime.hapticPreset.test")
        let prefs = KeyboardPreferences(defaults: defaults, sharedDefaults: defaults)
        XCTAssertEqual(prefs.hapticPreset, .standard)
        prefs.hapticPreset = .soft
        XCTAssertEqual(prefs.snapshot.hapticPreset, .soft)
        defaults.set("nonsense", forKey: "vime.hapticPreset")
        XCTAssertEqual(prefs.hapticPreset, .standard)
    }
}
