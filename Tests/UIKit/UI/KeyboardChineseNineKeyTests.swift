import XCTest
import UIKit

@MainActor
final class KeyboardChineseNineKeyTests: XCTestCase {
    private static let user = FileManager.default.temporaryDirectory
        .appendingPathComponent("KeyboardChineseNineKeyTests-\(UUID().uuidString)")
    private var suites: [String] = []

    override func tearDown() {
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    private func makeKeyboard() throws -> (KeyboardView, KeyboardTouchSurface, ChineseInputSession, KeyboardPreferences) {
        let suite = "VimeChineseNineKeyTests." + UUID().uuidString
        suites.append(suite)
        let preferences = KeyboardPreferences(defaults: UserDefaults(suiteName: suite)!)
        preferences.phraseSuggestions = false
        preferences.chineseLanguageModel = false
        preferences.chineseLayout = .nineKey
        let data = try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled")
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: Self.user))
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: session, preferences: preferences)
        keyboard.frame.size.height = keyboard.preferredHeight(for: 440)
        keyboard.layoutIfNeeded()
        let surface = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardTouchSurface }.first)
        return (keyboard, surface, session, preferences)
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

    /// The pad's keys learn touch offsets like the letter rows: a key whose
    /// taps land to its right takes the gap beside it, and a committed word
    /// teaches the keys that typed it, by digit.
    func testPadKeysTakePartInTouchCalibration() throws {
        let (keyboard, surface, _, _) = try makeKeyboard()
        let calibration = KeyHitCalibration(directory: nil)
        keyboard.hitCalibration = calibration
        let two = try key("vime.nineKey.2", in: keyboard), three = try key("vime.nineKey.3", in: keyboard)
        XCTAssertEqual(two.correctionLetter, "2")
        XCTAssertGreaterThan(three.frame.minX, two.frame.maxX, "the keys have a gap between them")
        let gap = CGPoint(x: two.frame.maxX + (three.frame.minX - two.frame.maxX) * 0.75, y: two.frame.midY)
        XCTAssertTrue(surface.resolvedKey(at: gap) === three, "untrained, the gap's right part is 3's")
        let bucket = keyboard.hitCalibrationBucket
        for _ in 0..<200 {
            calibration.learnCommittedTap(letter: "2", point: CGPoint(x: two.frame.midX + two.frame.width * 0.22, y: two.frame.midY),
                                          body: two.frame, bucket: bucket)
        }
        XCTAssertTrue(surface.resolvedKey(at: gap) === two, "2's taps land right, so it takes the gap")

        let fresh = KeyHitCalibration(directory: nil)
        keyboard.hitCalibration = fresh
        press(try key("vime.nineKey.6", in: keyboard), on: surface)
        press(try key("vime.nineKey.4", in: keyboard), on: surface)
        keyboard.recordCalibrationEdits([.insert("你")])
        let learned = fresh.currentSnapshot().buckets[bucket.storageKey(prolongedRow: false)]
        XCTAssertEqual(learned?["6"]?.count, 1)
        XCTAssertEqual(learned?["4"]?.count, 1)
    }

    func testPadTypesDigitsAndTheRailPicksSyllables() throws {
        let (keyboard, surface, session, _) = try makeKeyboard()
        XCTAssertTrue(keyboard.chineseNineKeyActive)
        let rail = try XCTUnwrap(keyboard.syllableRail)
        XCTAssertFalse(rail.isHidden)
        XCTAssertEqual(rail.symbols, KeyboardView.nineKeyPunctuation, "punctuation while nothing is typed")
        for digit in "94664486" { press(try key("vime.nineKey.\(digit)", in: keyboard), on: surface) }
        waitUntilCurrent(session, keyboard: keyboard)
        XCTAssertEqual(session.raw, "94664486")
        XCTAssertTrue(rail.symbols.contains("xiong"), "\(rail.symbols)")
        XCTAssertEqual(rail.highlighted, rail.symbols.first)
        XCTAssertEqual(try key("vime.nineKey.1", in: keyboard).title(for: .normal), String(localized: "分词"))
        XCTAssertEqual(try key("vime.nineKey.1", in: keyboard).accessibilityLabel, String(localized: "分词"), "VoiceOver follows the title")
        attach(keyboard, name: "nine-key-composing")
        rail.onSelect?("xiong")
        waitUntilCurrent(session, keyboard: keyboard)
        XCTAssertEqual(session.raw, "xiong'486")
        XCTAssertTrue(rail.symbols.contains("gu"))
        press(try key("vime.nineKey.retype", in: keyboard), on: surface)
        waitUntilCurrent(session, keyboard: keyboard)
        XCTAssertFalse(session.isComposing)
        XCTAssertEqual(rail.symbols, KeyboardView.nineKeyPunctuation)
        XCTAssertEqual(try key("vime.nineKey.1", in: keyboard).accessibilityLabel, String(localized: "标点"))
    }

    func testEnglishAndFullPinyinKeepQWERTY() throws {
        let (keyboard, _, session, preferences) = try makeKeyboard()
        _ = session.toggleEnglish()
        keyboard.refresh()
        XCTAssertFalse(keyboard.chineseNineKeyActive, "English types on QWERTY")
        XCTAssertTrue(keyboard.syllableRail?.isHidden ?? true)
        _ = session.toggleEnglish()
        keyboard.refresh()
        XCTAssertTrue(keyboard.chineseNineKeyActive)
        preferences.chineseLayout = .fullPinyin
        keyboard.refresh()
        XCTAssertFalse(keyboard.chineseNineKeyActive)
    }

    func testComposingLeavesTheSpaceBarAsItWas() throws {
        let (keyboard, surface, session, preferences) = try makeKeyboard()
        let space = try key("vime.key.space", in: keyboard)
        XCTAssertEqual(space.title(for: .normal), String(localized: "空格"))
        for digit in "64" { press(try key("vime.nineKey.\(digit)", in: keyboard), on: surface) }
        waitUntilCurrent(session, keyboard: keyboard)
        XCTAssertTrue(session.isComposing)
        XCTAssertEqual(space.title(for: .normal), String(localized: "空格"), "Like the system pinyin keyboard")
        XCTAssertEqual(try key("vime.key.return", in: keyboard).title(for: .normal), String(localized: "确认"))
        keyboard.resetComposition()
        preferences.chineseLayout = .fullPinyin
        keyboard.refresh()
        try key("vime.key.n", in: keyboard).sendActions(for: .touchUpInside)
        waitUntilCurrent(session, keyboard: keyboard)
        XCTAssertTrue(session.isComposing)
        XCTAssertEqual(try key("vime.key.space", in: keyboard).title(for: .normal) ?? "", "")
        XCTAssertEqual(try key("vime.key.return", in: keyboard).title(for: .normal), String(localized: "确认"))
    }

    /// Held, a pad key offers its digit and each of its letters: a letter
    /// goes into the input as itself (u and v apart, i, English words), the
    /// digit goes in as text.
    func testHoldingAPadKeyPicksALetterOrTheDigit() throws {
        let (keyboard, surface, session, _) = try makeKeyboard()
        var edits: [KeyboardEdit] = []
        keyboard.onEdit = { edits += $0 }
        func center(_ id: String) throws -> CGPoint {
            let key = try key(id, in: keyboard)
            return key.convert(CGPoint(x: key.bounds.midX, y: key.bounds.midY), to: surface)
        }
        func popup() -> KeyHoldOptionsPopup? { descendants(keyboard).compactMap { $0 as? KeyHoldOptionsPopup }.first }
        func pick(_ digit: Character, _ option: String, id: Int) throws {
            let point = try center("vime.nineKey.\(digit)")
            surface.beginPress(id: id, at: point)
            RunLoop.main.run(until: Date().addingTimeInterval(KeyboardKey.holdDelay + 0.15))
            let row = try XCTUnwrap(popup(), "no row for \(digit)")
            let index = try XCTUnwrap(row.options.firstIndex(of: option), "\(row.options)")
            let cell = row.cells[index]
            let target = cell.convert(CGPoint(x: cell.bounds.midX, y: cell.bounds.midY), to: surface)
            surface.movePress(id: id, to: target)
            surface.endPress(id: id, at: target)
            waitUntilCurrent(session, keyboard: keyboard)
        }
        let point = try center("vime.nineKey.8")
        surface.beginPress(id: 1, at: point)
        RunLoop.main.run(until: Date().addingTimeInterval(KeyboardKey.holdDelay + 0.15))
        XCTAssertEqual(popup()?.options, ["8", "t", "u", "v"])
        surface.endPress(id: 1, at: point)
        waitUntilCurrent(session, keyboard: keyboard)
        XCTAssertEqual(edits, [.insert("8")], "released where it started, the digit goes in as text")
        XCTAssertFalse(session.isComposing)

        try pick("8", "u", id: 2)
        try pick("7", "s", id: 3)
        try pick("3", "e", id: 4)
        XCTAssertEqual(session.raw, "use")
        XCTAssertEqual(session.markedText?.text, "use")
        try pick("4", "i", id: 5)
        XCTAssertEqual(session.raw, "usei")
        press(try key("vime.key.return", in: keyboard), on: surface)
        waitUntilCurrent(session, keyboard: keyboard)
        XCTAssertEqual(edits.last, .insert("usei"), "\(edits)")
        XCTAssertFalse(session.isComposing)
    }

    /// The rail offers each letter of the first key too, so u, v and i
    /// can be typed and an English word spelled letter by letter.
    func testRailPicksASingleLetter() throws {
        let (keyboard, surface, session, _) = try makeKeyboard()
        var edits: [KeyboardEdit] = []
        keyboard.onEdit = { edits += $0 }
        let rail = try XCTUnwrap(keyboard.syllableRail)
        for (digit, letter) in [("8", "u"), ("7", "s"), ("3", "e")] {
            press(try key("vime.nineKey.\(digit)", in: keyboard), on: surface)
            waitUntilCurrent(session, keyboard: keyboard)
            XCTAssertTrue(rail.symbols.contains(letter), "\(letter) in \(rail.symbols)")
            rail.onSelect?(letter)
            waitUntilCurrent(session, keyboard: keyboard)
        }
        XCTAssertEqual(session.markedText?.text.replacingOccurrences(of: ChineseInputSession.syllableGap, with: ""), "use")
        press(try key("vime.key.return", in: keyboard), on: surface)
        waitUntilCurrent(session, keyboard: keyboard)
        XCTAssertEqual(edits.last, .insert("use"), "\(edits)")
        press(try key("vime.nineKey.4", in: keyboard), on: surface)
        waitUntilCurrent(session, keyboard: keyboard)
        XCTAssertTrue(rail.symbols.contains("i"), "\(rail.symbols)")
    }

    func testHoldingAPinyinVowelOffersItsTones() throws {
        XCTAssertEqual(PinyinTones.options(for: "a", uppercase: false), ["ā", "á", "ǎ", "à"])
        XCTAssertEqual(PinyinTones.options(for: "v", uppercase: false), ["ü", "ǖ", "ǘ", "ǚ", "ǜ"])
        XCTAssertEqual(PinyinTones.options(for: "b", uppercase: false), [])
        let (keyboard, surface, session, preferences) = try makeKeyboard()
        preferences.chineseLayout = .fullPinyin
        keyboard.refresh()
        keyboard.layoutIfNeeded()
        var edits: [KeyboardEdit] = []
        keyboard.onEdit = { edits += $0 }
        func center(_ id: String) throws -> CGPoint {
            let key = try key(id, in: keyboard)
            return key.convert(CGPoint(x: key.bounds.midX, y: key.bounds.midY), to: surface)
        }
        func hold() { RunLoop.main.run(until: Date().addingTimeInterval(KeyboardKey.holdDelay + 0.15)) }
        func popup() -> KeyHoldOptionsPopup? { descendants(keyboard).compactMap { $0 as? KeyHoldOptionsPopup }.first }

        // A tap still types the reading.
        let n = try center("vime.key.n")
        surface.beginPress(id: 1, at: n); surface.endPress(id: 1, at: n)
        XCTAssertTrue(session.isComposing)
        // Held, a vowel offers its tones; the choice goes in as text after what was typed.
        let a = try center("vime.key.a")
        surface.beginPress(id: 2, at: a); hold()
        let row = try XCTUnwrap(popup())
        XCTAssertEqual(row.options, ["ā", "á", "ǎ", "à"])
        let third = row.cells[2].convert(CGPoint(x: row.cells[2].bounds.midX, y: row.cells[2].bounds.midY), to: surface)
        surface.movePress(id: 2, to: third)
        surface.endPress(id: 2, at: third)
        XCTAssertFalse(session.isComposing)
        XCTAssertEqual(edits.last, .insert("ǎ"))
        XCTAssertEqual(edits.count, 2, "The composition was committed first: \(edits)")
        // A consonant has no row.
        let b = try center("vime.key.b")
        surface.beginPress(id: 3, at: b); hold()
        XCTAssertNil(popup())
        surface.endPress(id: 3, at: b)
        // 仓颉-style and 9-key layouts keep holds to themselves.
        preferences.chineseLayout = .wubi
        XCTAssertFalse(keyboard.typesPinyinTones)
        preferences.chineseLayout = .shuangpin
        XCTAssertTrue(keyboard.typesPinyinTones)
    }

    private func attach(_ view: UIView, name: String) {
        let image = UIGraphicsImageRenderer(bounds: view.bounds).image { view.layer.render(in: $0.cgContext) }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = ProcessInfo.processInfo.environment["VIME_SNAPSHOT_DIR"] {
            try? image.pngData()?.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        }
    }
}

@MainActor
final class KeyboardShuangpinTests: XCTestCase {
    private static let user = FileManager.default.temporaryDirectory
        .appendingPathComponent("KeyboardShuangpinTests-\(UUID().uuidString)")
    private var suites: [String] = []

    override func tearDown() {
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    private func key(_ id: String, in keyboard: KeyboardView) throws -> KeyboardKey {
        try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == id } as? KeyboardKey, id)
    }

    func testLanguageKeyKeepsItsSwitchClearOfTheQuickSwitchHint() throws {
        let suite = "VimeLanguageKey." + UUID().uuidString
        suites.append(suite)
        let preferences = KeyboardPreferences(defaults: UserDefaults(suiteName: suite)!)
        preferences.chineseLanguageModel = false
        preferences.chineseInputEnabled = true
        preferences.japaneseInputEnabled = true
        preferences.chineseLayout = .fullPinyin
        let data = try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled")
        for width in [320, 375, 440] as [CGFloat] {
            let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: Self.user))
            let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: width, height: 300), session: session, preferences: preferences)
            defer { keyboard.stopInteractions() }
            keyboard.followsInputLanguage = true
            keyboard.frame.size.height = keyboard.preferredHeight(for: width)
            keyboard.layoutIfNeeded()
            let language = try key("vime.key.language", in: keyboard)
            language.layoutIfNeeded()
            XCTAssertEqual(language.hint, "あ", "Quick switch to Japanese")
            let image = try XCTUnwrap(language.imageView)
            XCTAssertGreaterThanOrEqual(image.frame.minY, language.hintLabel.frame.maxY, "\(width): the switch stays below the hint")
            XCTAssertTrue(language.bounds.contains(image.frame), "\(width): the switch stays inside the key")
            XCTAssertGreaterThanOrEqual(image.frame.height, 13, "\(width): still readable")
            if let directory = ProcessInfo.processInfo.environment["VIME_SNAPSHOT_DIR"] {
                let shot = UIGraphicsImageRenderer(bounds: language.bounds).image { language.layer.render(in: $0.cgContext) }
                try? shot.pngData()?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("language-\(Int(width)).png"))
            }
        }
    }

    func testFullNumberPageFollowsTheChineseLayout() throws {
        let suite = "VimeChineseNumbers." + UUID().uuidString
        suites.append(suite)
        let preferences = KeyboardPreferences(defaults: UserDefaults(suiteName: suite)!)
        preferences.chineseLanguageModel = false
        preferences.chineseLayout = .fullPinyin
        preferences.nineKeyNumbers = false
        let data = try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled")
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: Self.user))
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: session, preferences: preferences)
        defer { keyboard.stopInteractions() }
        keyboard.page = .numbers; keyboard.rebuildKeys(); keyboard.layoutIfNeeded()
        let rows = keyboard.rows.map { $0.compactMap { $0.0.title(for: .normal) } }
        XCTAssertEqual(rows[0], Array("1234567890").map(String.init))
        XCTAssertEqual(rows[1], ["-", "/", ":", "~", "(", ")", "…", "@", "“", "”"])
        XCTAssertEqual(rows[2].filter { $0.count == 1 }, ["。", "，", "、", "？", "！", ".", "'"], "#+= and delete around them")
        keyboard.frame.size.height = keyboard.preferredHeight(for: 440); keyboard.setNeedsLayout(); keyboard.layoutIfNeeded()
        XCTAssertEqual(try XCTUnwrap(keyboard.rows[2].last).0.frame.maxX, try XCTUnwrap(keyboard.rows[0].last).0.frame.maxX,
            accuracy: 1, "Delete ends the row like 0 does, with no gap")
        // The bottom row has no language key; 符号 takes its place, right of the space bar.
        let bottom = try XCTUnwrap(keyboard.rows.last).map(\.0)
        XCTAssertEqual(bottom.map { $0.accessibilityIdentifier ?? $0.title(for: .normal) ?? "" },
                       ["ABC", "vime.key.emoji", "vime.key.space", "vime.key.symbols", "vime.key.return"])
        XCTAssertNil(keyboard.languageKey)
        XCTAssertEqual(bottom[0].fillColor, KeyboardPalette.accent, "ABC stands out like the number pad's")
        XCTAssertEqual(bottom[4].frame.maxX, try XCTUnwrap(keyboard.rows[0].last).0.frame.maxX, accuracy: 1)
        for (left, right) in zip(bottom, bottom.dropFirst()) { XCTAssertLessThan(left.frame.maxX, right.frame.minX) }
        keyboard.page = .symbols; keyboard.rebuildKeys()
        let more = keyboard.rows.flatMap { $0.compactMap { $0.0.title(for: .normal) } }
        for moved in [";", "¥", "&", "\""] { XCTAssertTrue(more.contains(moved), "\(moved) moves to #+=") }
    }

    func testLetterKeysShowTheSchemeFinals() throws {
        let suite = "VimeShuangpinTests." + UUID().uuidString
        suites.append(suite)
        let preferences = KeyboardPreferences(defaults: UserDefaults(suiteName: suite)!)
        preferences.chineseLanguageModel = false
        preferences.chineseLayout = .shuangpin
        let data = try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled")
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: Self.user))
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: session, preferences: preferences)
        keyboard.frame.size.height = keyboard.preferredHeight(for: 440)
        keyboard.layoutIfNeeded()
        XCTAssertFalse(keyboard.chineseNineKeyActive, "QWERTY")
        XCTAssertEqual(try key("vime.key.c", in: keyboard).footnote, "ao")
        XCTAssertEqual(try key("vime.key.v", in: keyboard).footnote, "zh ui")
        XCTAssertNil(try key("vime.key.a", in: keyboard).footnote)
        let image = UIGraphicsImageRenderer(bounds: keyboard.bounds).image { keyboard.layer.render(in: $0.cgContext) }
        if let directory = ProcessInfo.processInfo.environment["VIME_SNAPSHOT_DIR"] {
            try? image.pngData()?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("shuangpin.png"))
        }
        preferences.shuangpinScheme = .ziranma
        keyboard.refresh()
        XCTAssertEqual(try key("vime.key.c", in: keyboard).footnote, "iao")
        _ = session.toggleEnglish()
        keyboard.refresh()
        XCTAssertNil(try key("vime.key.c", in: keyboard).footnote, "English shows no finals")
        _ = session.toggleEnglish()
        preferences.chineseLayout = .fullPinyin
        keyboard.refresh()
        XCTAssertNil(try key("vime.key.c", in: keyboard).footnote)
    }

    func testMicrosoftShuangpinAddsTheSemicolonKey() throws {
        let suite = "VimeShuangpinTests." + UUID().uuidString
        suites.append(suite)
        let preferences = KeyboardPreferences(defaults: UserDefaults(suiteName: suite)!)
        preferences.chineseLanguageModel = false
        preferences.chineseLayout = .shuangpin
        preferences.shuangpinScheme = .mspy
        let data = try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled")
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: Self.user))
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: session, preferences: preferences)
        defer { keyboard.stopInteractions() }
        keyboard.frame.size.height = keyboard.preferredHeight(for: 440)
        keyboard.layoutIfNeeded()
        let semicolon = try key("vime.key.semicolon", in: keyboard)
        XCTAssertEqual(semicolon.footnote, "ing")
        XCTAssertEqual(keyboard.rows[1].count, 10, "a s d f g h j k l ;")
        XCTAssertEqual(semicolon.frame.maxX, try key("vime.key.p", in: keyboard).frame.maxX, accuracy: 1, "ends the row like p")
        preferences.shuangpinScheme = .flypy
        keyboard.refresh()
        XCTAssertNil(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.key.semicolon" }, "小鹤 has none")
    }

    func testTheKeyboardSettingsSwitchTheLayout() throws {
        let suite = "VimeShuangpinTests." + UUID().uuidString
        suites.append(suite)
        let preferences = KeyboardPreferences(defaults: UserDefaults(suiteName: suite)!)
        preferences.chineseLanguageModel = false
        let data = try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled")
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: Self.user))
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: session, preferences: preferences)
        keyboard.frame.size.height = keyboard.preferredHeight(for: 440)
        keyboard.layoutIfNeeded()
        keyboard.toggleSettings()
        keyboard.layoutIfNeeded()
        let control = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.setting.layout" } as? UIButton)
        let panel = try XCTUnwrap(control.superview(of: KeyboardSettingsPanel.self))
        XCTAssertEqual(panel.layoutMenuTitles.first?.0, ChineseKeyboardLayout.fullPinyin.title)
        XCTAssertEqual(panel.layoutMenuTitles.filter(\.1).map(\.0), [ChineseKeyboardLayout.fullPinyin.title])
        XCTAssertEqual(control.accessibilityValue, ChineseKeyboardLayout.fullPinyin.title)
        panel.chooseLayout(at: 2)
        XCTAssertEqual(preferences.chineseLayout, .shuangpin)
        XCTAssertEqual(control.accessibilityValue, ChineseKeyboardLayout.shuangpin.title)
        keyboard.layoutIfNeeded()
        panel.scrollRectToVisible(control.convert(control.bounds, to: panel), animated: false)
        if let directory = ProcessInfo.processInfo.environment["VIME_SNAPSHOT_DIR"] {
            let image = UIGraphicsImageRenderer(bounds: keyboard.bounds).image { keyboard.layer.render(in: $0.cgContext) }
            try? image.pngData()?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("settings-panel.png"))
        }
        keyboard.toggleSettings()
        keyboard.layoutIfNeeded()
        XCTAssertEqual(try key("vime.key.c", in: keyboard).footnote, "ao")
        keyboard.toggleSettings()
        panel.chooseLayout(at: 1)
        keyboard.toggleSettings()
        keyboard.layoutIfNeeded()
        XCTAssertTrue(keyboard.chineseNineKeyActive)
        let rail = try XCTUnwrap(keyboard.syllableRail)
        let right = try key("vime.nineKey.retype", in: keyboard)
        XCTAssertEqual(rail.frame.width, right.frame.width, accuracy: 0.5, "the rail is as wide as the right column")
    }
}

private extension UIView {
    func superview<T: UIView>(of type: T.Type) -> T? { superview.flatMap { $0 as? T ?? $0.superview(of: type) } }
}
