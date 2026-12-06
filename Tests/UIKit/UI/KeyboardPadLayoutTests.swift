import XCTest
import UIKit

/// The docked iPad keyboard: the standard rows on iPad mini and 11", the
/// full-size rows on 13", in portrait and landscape; and the floating
/// keyboard's fallback to the iPhone layout.
@MainActor
final class KeyboardPadLayoutTests: XCTestCase {
    /// iPad mini, 11" and 13" iPads: (portrait, landscape) keyboard widths.
    private let sizes: [(name: String, portrait: CGFloat, landscape: CGFloat)] = [
        ("mini", 744, 1133), ("11in", 834, 1194), ("13in", 1032, 1376)]
    private var suites: [String] = []

    override func tearDown() {
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
    private func view(_ id: String, in view: UIView) throws -> UIView {
        try XCTUnwrap(descendants(view).first { $0.accessibilityIdentifier == id })
    }
    private func button(_ id: String, in view: UIView) throws -> UIButton {
        try XCTUnwrap(self.view(id, in: view) as? UIButton)
    }
    private func frame(_ view: UIView, in keyboard: UIView) -> CGRect { view.convert(view.bounds, to: keyboard) }
    private func capture(_ view: UIView, name: String) {
        let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: view.bounds).image {
            UIColor.systemBackground.setFill(); $0.fill(view.bounds); view.layer.render(in: $0.cgContext)
        })
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    private func makeKeyboard(width: CGFloat, large: Bool = false, kana: Bool = false, nineKeyNumbers: Bool = true,
                              keyLayout: KeyboardKeyLayout = KeyboardKeyLayout(),
                              session: KeyboardSession? = nil) -> KeyboardView {
        let suite = "VimePadLayoutTests." + UUID().uuidString
        suites.append(suite)
        let preferences = KeyboardPreferences(defaults: UserDefaults(suiteName: suite)!)
        preferences.phraseSuggestions = false
        preferences.kanaLayout = kana
        preferences.nineKeyNumbers = nineKeyNumbers
        preferences.keyLayout = keyLayout
        let keyboard = KeyboardView(frame: .zero, session: session ?? KeyboardSession(), preferences: preferences)
        // iPad keyboards always need their own globe.
        keyboard.pad = true; keyboard.padLarge = large; keyboard.showsFooter = true; keyboard.needsGlobe = true
        keyboard.frame = CGRect(x: 0, y: 0, width: width, height: keyboard.preferredHeight(for: width))
        keyboard.layoutIfNeeded()
        return keyboard
    }

    private func key(_ id: String, in view: UIView) throws -> KeyboardKey {
        try XCTUnwrap(descendants(view).first { $0.accessibilityIdentifier == id } as? KeyboardKey, id)
    }
    private func globe(in keyboard: UIView) throws -> UIButton {
        try XCTUnwrap(descendants(keyboard).first { $0.accessibilityLabel == "切换系统键盘" } as? UIButton)
    }
    private func surface(of keyboard: UIView) throws -> KeyboardTouchSurface {
        try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardTouchSurface }.first)
    }

    private func assertKeysSeparated(_ keyboard: KeyboardView, file: StaticString = #filePath, line: UInt = #line) throws {
        let surface = try surface(of: keyboard)
        XCTAssertFalse(surface.regions.isEmpty, file: file, line: line)
        for region in surface.regions {
            XCTAssertTrue(keyboard.bounds.contains(region.body), "\(region.body) leaves the keyboard", file: file, line: line)
            XCTAssertGreaterThanOrEqual(keyboard.bounds.maxY - region.body.maxY, 6,
                "iPad has no system bar below the last row", file: file, line: line)
            XCTAssertGreaterThanOrEqual(region.body.minY - keyboard.header.frame.maxY, -0.01, file: file, line: line)
            for other in surface.regions where other.key !== region.key {
                XCTAssertFalse(region.body.intersects(other.body), "Painted keys must stay separated", file: file, line: line)
            }
        }
    }

    func testDockedKeyboardUsesTheIPadPlansInBothOrientations() throws {
        for size in sizes {
            let large = size.name == "13in"
            let portrait = makeKeyboard(width: size.portrait, large: large).preferredHeight(for: size.portrait)
            let landscape = makeKeyboard(width: size.landscape, large: large).preferredHeight(for: size.landscape)
            XCTAssertGreaterThan(landscape, portrait, "\(size.name): landscape iPad keys are taller")
            for (orientation, width) in [("portrait", size.portrait), ("landscape", size.landscape)] {
                let name = "\(size.name) \(orientation)"
                let keyboard = makeKeyboard(width: width, large: large)
                defer { keyboard.stopInteractions() }
                let metrics = KeyboardMetrics(width: width, compact: false, showsFooter: true, pad: true, padLarge: large)
                XCTAssertEqual(metrics.padStyle, large ? .full : .standard)
                XCTAssertEqual(metrics.footerHeight, 0, "The iPad globe lives in the bottom row, not a footer band")
                XCTAssertEqual(keyboard.preferredHeight(for: width), metrics.contentHeight, accuracy: 0.001)
                XCTAssertTrue((300...470).contains(keyboard.bounds.height), "\(name): \(keyboard.bounds.height)")
                let q = try key("vime.key.q", in: keyboard), w = try key("vime.key.w", in: keyboard)
                let delete = try key("vime.key.delete", in: keyboard)
                XCTAssertTrue((60...76).contains(q.frame.height), "\(name): key height \(q.frame.height)")
                XCTAssertEqual(w.frame.minX - q.frame.maxX, KeyboardMetrics.padGap, accuracy: 0.01)
                XCTAssertEqual(delete.frame.midY, large ? q.frame.midY - q.frame.height * 0.875 - 10 : q.frame.midY,
                               accuracy: 1, "\(name): delete ends the top row")
                let left: CGFloat
                if large {
                    // Spans the screen like Apple's 13" keyboard.
                    let tab = try key("vime.key.tab", in: keyboard)
                    left = tab.frame.minX
                    XCTAssertEqual(left, 6, accuracy: 0.01)
                    XCTAssertEqual(delete.frame.maxX, width - 6, accuracy: 0.01)
                } else {
                    // Square-ish keys with capped pitch; the rest becomes margins.
                    left = q.frame.minX
                    XCTAssertLessThanOrEqual(w.frame.minX - q.frame.minX, KeyboardMetrics.padMaximumUnit + 0.01)
                    XCTAssertEqual(left, width - delete.frame.maxX, accuracy: 0.01, "\(name): rows are centered")
                }
                // The globe opens the bottom row; the toolbar starts with the brand.
                let globe = try globe(in: keyboard), dismiss = try key("vime.key.dismiss", in: keyboard)
                let brand = try button("vime.brand.settings", in: keyboard)
                let arrow = try button("vime.candidates.expand", in: keyboard)
                XCTAssertFalse(globe.isHidden)
                let globeFrame = frame(globe, in: keyboard), brandFrame = frame(brand, in: keyboard)
                XCTAssertEqual(globeFrame.minX, left, accuracy: 0.01)
                XCTAssertEqual(globeFrame.midY, dismiss.frame.midY, accuracy: 0.01)
                XCTAssertEqual(dismiss.frame.maxX, delete.frame.maxX, accuracy: 0.01)
                XCTAssertEqual(brandFrame.minX, left, accuracy: 0.01)
                XCTAssertEqual(frame(arrow, in: keyboard).maxX, delete.frame.maxX, accuracy: 0.01)
                XCTAssertLessThanOrEqual(brandFrame.maxY + 8, (large ? delete : q).frame.minY, "The toolbar needs room above the first row")
                XCTAssertTrue(keyboard.hitTest(CGPoint(x: globeFrame.midX, y: globeFrame.midY), with: nil) === globe)
                XCTAssertTrue(keyboard.hitTest(CGPoint(x: brandFrame.midX, y: brandFrame.midY), with: nil) === brand)
                try assertKeysSeparated(keyboard)
                capture(keyboard, name: "pad-\(size.name)-\(orientation)-letters")
                try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardKey }.first { $0.title(for: .normal) == "123" })
                    .sendActions(for: .touchUpInside)
                keyboard.layoutIfNeeded()
                try assertKeysSeparated(keyboard)
                capture(keyboard, name: "pad-\(size.name)-\(orientation)-numbers")
                keyboard.keyboardType = .numberPad; keyboard.layoutIfNeeded()
                try assertKeysSeparated(keyboard)
                capture(keyboard, name: "pad-\(size.name)-\(orientation)-number-pad")
            }
        }
    }

    func testStandardRowsCarryReturnShiftsAndPunctuation() throws {
        for width in [CGFloat(834), 1194] {
            let keyboard = makeKeyboard(width: width)
            defer { keyboard.stopInteractions() }
            let a = try key("vime.key.a", in: keyboard), l = try key("vime.key.l", in: keyboard)
            let z = try key("vime.key.z", in: keyboard), m = try key("vime.key.m", in: keyboard)
            let enter = try key("vime.key.return", in: keyboard)
            XCTAssertEqual(enter.frame.midY, a.frame.midY, accuracy: 0.01)
            // Japanese puts ー before it.
            let before = (try? key("vime.key.prolonged", in: keyboard)) ?? l
            XCTAssertEqual(enter.frame.minX - before.frame.maxX, KeyboardMetrics.padGap, accuracy: 0.01)
            XCTAssertGreaterThan(enter.frame.width, a.frame.width * 1.4, "A wide return key, as on Apple's iPad keyboard")
            let shift = try key("vime.key.shift", in: keyboard), right = try key("vime.key.shift.right", in: keyboard)
            let comma = try key("vime.key.symbol.comma", in: keyboard), period = try key("vime.key.symbol.period", in: keyboard)
            XCTAssertEqual(shift.frame.maxX + KeyboardMetrics.padGap, z.frame.minX, accuracy: 0.01)
            XCTAssertEqual(comma.frame.minX - m.frame.maxX, KeyboardMetrics.padGap, accuracy: 0.01)
            XCTAssertEqual(period.frame.minX - comma.frame.maxX, KeyboardMetrics.padGap, accuracy: 0.01)
            XCTAssertEqual(right.frame.minX - period.frame.maxX, KeyboardMetrics.padGap, accuracy: 0.01)
            XCTAssertNotNil(comma.hint); XCTAssertNotNil(period.hint)
            XCTAssertEqual(try key("vime.key.q", in: keyboard).hint, "1", "Letters show their pull-down symbol")
        }
    }

    /// The key layout set in the app is the phone's full keyboard; the iPad keeps its corners.
    func testIPadIgnoresThePhoneKeyLayout() throws {
        var layout = KeyboardKeyLayout()
        layout.swipeSymbols = ["q": "!", "w": ""]
        layout.bottomRow = [.language, .space, .symbol("。")]
        let keyboard = makeKeyboard(width: 834, keyLayout: layout)
        defer { keyboard.stopInteractions() }
        XCTAssertEqual(try key("vime.key.q", in: keyboard).alternateTitle, "1")
        XCTAssertEqual(try key("vime.key.w", in: keyboard).alternateTitle, "2")
        XCTAssertNil(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.key.symbol.。" })
    }

    func testFullLayoutAddsTheNumberRowTabAndBrackets() throws {
        for width in [CGFloat(1032), 1376] {
            let keyboard = makeKeyboard(width: width, large: true)
            defer { keyboard.stopInteractions() }
            let q = try key("vime.key.q", in: keyboard), p = try key("vime.key.p", in: keyboard)
            let one = try key("vime.key.symbol.1", in: keyboard), tab = try key("vime.key.tab", in: keyboard)
            XCTAssertLessThan(one.frame.maxY, q.frame.minY)
            XCTAssertEqual(one.frame.height, q.frame.height * KeyboardMetrics.padNumberRowRatio, accuracy: 0.01)
            XCTAssertEqual(tab.frame.midY, q.frame.midY, accuracy: 0.01)
            XCTAssertNil(q.hint, "Every symbol has its own key; letters carry no corner symbol")
            let bracket = try key("vime.key.symbol.[", in: keyboard)
            XCTAssertEqual(bracket.frame.minX - p.frame.maxX, KeyboardMetrics.padGap, accuracy: 0.01)
            let shift = try key("vime.key.shift", in: keyboard), right = try key("vime.key.shift.right", in: keyboard)
            XCTAssertEqual(shift.frame.width, right.frame.width, accuracy: 0.01)
            XCTAssertEqual(try key("vime.key.language", in: keyboard).frame.midY,
                           try key("vime.key.a", in: keyboard).frame.midY, accuracy: 0.01, "中/A sits where caps lock is")
            XCTAssertNotNil(one.hint)
            try assertKeysSeparated(keyboard)
        }
    }

    func testFullSymbolPagesFillEveryRow() throws {
        let english = KeyboardSession()
        _ = english.toggleEnglish()
        for (name, session) in [("japanese", KeyboardSession()), ("english", english)] {
            let keyboard = makeKeyboard(width: 1376, large: true, session: session)
            defer { keyboard.stopInteractions() }
            func page(_ title: String) throws {
                try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardKey }.first { $0.title(for: .normal) == title },
                              "\(name): \(title)").sendActions(for: .touchUpInside)
                keyboard.layoutIfNeeded()
            }
            var seen = Set<String>()
            for title in ["123", "#+="] {
                try page(title)
                let tab = try key("vime.key.tab", in: keyboard), symbols = try key("vime.key.symbols", in: keyboard)
                let keys = descendants(keyboard).compactMap { $0 as? KeyboardKey }.filter { !$0.isHidden }
                func isSymbol(_ key: KeyboardKey) -> Bool { key.accessibilityIdentifier?.hasPrefix("vime.key.symbol.") == true }
                func symbolCount(inRowOf row: KeyboardKey) -> Int {
                    keys.filter { abs($0.frame.midY - row.frame.midY) < 1 && isSymbol($0) }.count
                }
                XCTAssertEqual(symbolCount(inRowOf: tab), 13, "\(name) \(title): tab row")
                XCTAssertEqual(symbolCount(inRowOf: symbols), 11, "\(name) \(title): 符号 row")
                let switches = keys.filter { $0.title(for: .normal) == (title == "123" ? "#+=" : "123") }
                XCTAssertEqual(switches.count, 2, "\(name) \(title)")
                XCTAssertEqual(symbolCount(inRowOf: try XCTUnwrap(switches.first)), 10, "\(name) \(title): page row")
                for key in keys where isSymbol(key) && key.frame.minY >= tab.frame.minY - 1 && key.frame.maxY <= switches[0].frame.maxY + 1 {
                    XCTAssertTrue(seen.insert(key.title(for: .normal) ?? "").inserted,
                                  "\(name): \(key.title(for: .normal) ?? "") appears twice")
                }
                try assertKeysSeparated(keyboard)
                capture(keyboard, name: "pad-1376-\(name)-symbols-\(title)")
            }
        }
    }

    func testShiftTabAndDismissOnTheIPadKeys() throws {
        let session = KeyboardSession()
        _ = session.toggleEnglish()
        let keyboard = makeKeyboard(width: 1032, large: true, session: session)
        defer { keyboard.stopInteractions() }
        var edits: [KeyboardEdit] = []
        keyboard.onEdit = { edits += $0 }
        try key("vime.key.symbol.1", in: keyboard).sendActions(for: .touchUpInside)
        try key("vime.key.shift", in: keyboard).sendActions(for: .touchUpInside)
        try key("vime.key.symbol.1", in: keyboard).sendActions(for: .touchUpInside)
        try key("vime.key.tab", in: keyboard).sendActions(for: .touchUpInside)
        let typed = edits.compactMap { if case .insert(let text) = $0 { text } else { nil } }.joined()
        XCTAssertEqual(typed, "1!\t", "Shift types the upper symbol once, then lets go")
        var dismissed = false
        keyboard.onDismiss = { dismissed = true }
        try key("vime.key.dismiss", in: keyboard).sendActions(for: .touchUpInside)
        XCTAssertTrue(dismissed)
    }

    func testPullDownTypesTheCornerSymbolAndSwipeUpStillWorks() throws {
        let keyboard = makeKeyboard(width: 834)
        defer { keyboard.stopInteractions() }
        let surface = try surface(of: keyboard)
        let q = try XCTUnwrap(surface.regions.first { $0.key.accessibilityIdentifier == "vime.key.q" })
        var typed: [String] = []
        q.key.action = { typed.append("q") }
        q.key.alternateAction = { typed.append("1") }
        let center = CGPoint(x: q.body.midX, y: q.body.midY), height = q.body.height
        for (id, dy, expected) in [(1, height * 0.1, "q"), (2, height * 0.45, "1"), (3, -height, "1")] as [(Int, CGFloat, String)] {
            typed = []
            let end = CGPoint(x: center.x, y: center.y + dy)
            XCTAssertTrue(surface.beginPress(id: id, at: center))
            surface.movePress(id: id, to: CGPoint(x: center.x, y: center.y + dy / 2))
            surface.movePress(id: id, to: end)
            surface.endPress(id: id, at: end)
            XCTAssertEqual(typed, [expected], "drag \(dy)")
        }
        // Pulled down, then back up near the start: the letter again.
        typed = []
        surface.beginPress(id: 4, at: center)
        surface.movePress(id: 4, to: CGPoint(x: center.x, y: center.y + height * 0.45))
        surface.movePress(id: 4, to: CGPoint(x: center.x, y: center.y + height * 0.05))
        surface.endPress(id: 4, at: CGPoint(x: center.x, y: center.y + height * 0.05))
        XCTAssertEqual(typed, ["q"])
    }

    func testFlickKanaNineKeyAndNumberPadsStayCentered() throws {
        for (width, large) in [(CGFloat(834), false), (1194, false), (1376, true)] {
            let kana = makeKeyboard(width: width, large: large, kana: true)
            defer { kana.stopInteractions() }
            try assertKeysSeparated(kana)
            let regions = try surface(of: kana).regions
            let left = regions.map(\.body.minX).min() ?? 0, right = regions.map(\.body.maxX).max() ?? 0
            XCTAssertLessThanOrEqual(right - left, KeyboardMetrics.padGridMaximumWidth)
            XCTAssertEqual(left + right, width, accuracy: 1, "The flick pad sits centered")
            capture(kana, name: "pad-\(Int(width))-kana")
            let numbers = makeKeyboard(width: width, large: large, nineKeyNumbers: false)
            defer { numbers.stopInteractions() }
            numbers.keyboardType = .numbersAndPunctuation; numbers.layoutIfNeeded()
            try assertKeysSeparated(numbers)
            capture(numbers, name: "pad-\(Int(width))-numbers-full")
            let pad = makeKeyboard(width: width, large: large)
            defer { pad.stopInteractions() }
            pad.keyboardType = .numberPad; pad.layoutIfNeeded()
            let digits = try surface(of: pad).regions
            let padLeft = digits.map(\.body.minX).min() ?? 0, padRight = digits.map(\.body.maxX).max() ?? 0
            XCTAssertLessThanOrEqual(padRight - padLeft, KeyboardMetrics.padGridMaximumWidth)
            XCTAssertEqual(padLeft + padRight, width, accuracy: 1)
        }
    }

    func testHitCalibrationLearnsPerIPadPlan() {
        let standard = makeKeyboard(width: 834), full = makeKeyboard(width: 1032, large: true), floating = makeKeyboard(width: 320)
        defer { [standard, full, floating].forEach { $0.stopInteractions() } }
        XCTAssertEqual(standard.hitCalibrationBucket, .pad)
        XCTAssertEqual(full.hitCalibrationBucket, .padLarge)
        XCTAssertNotEqual(floating.hitCalibrationBucket, .pad, "The floating keyboard has phone keys")
        XCTAssertNotEqual(floating.hitCalibrationBucket, .padLarge)
    }

    func testIPadPanelsAlignToTheKeyPlaneAndKeepReadableLists() throws {
        for width in [CGFloat(834), 1032, 1194, 1376] {
            let session = KeyboardSession()
            let keyboard = makeKeyboard(width: width, large: [1032, 1376].contains(width), session: session)
            defer { keyboard.stopInteractions() }
            let delete = try key("vime.key.delete", in: keyboard)
            let left = KeyboardMetrics(width: width, compact: false, showsFooter: true, pad: true, padLarge: [1032, 1376].contains(width)).contentLeft
            let right = delete.frame.maxX
            let globe = try globe(in: keyboard)

            _ = session.type("nihongo"); session.onCandidatesChange?(); keyboard.layoutIfNeeded()
            let strip = frame(try view("vime.candidates", in: keyboard), in: keyboard)
            let arrow = try button("vime.candidates.expand", in: keyboard)
            XCTAssertFalse(globe.isHidden, "The globe stays available while composing")
            XCTAssertGreaterThanOrEqual(strip.minX, left - 0.5)
            XCTAssertGreaterThanOrEqual(arrow.frame.midX - strip.maxX, 22)
            capture(keyboard, name: "pad-\(Int(width))-candidate-strip")

            arrow.sendActions(for: .touchUpInside); keyboard.layoutIfNeeded()
            let title = try view("vime.candidates.title", in: keyboard)
            let close = try button("vime.panel.close", in: keyboard)
            XCTAssertGreaterThanOrEqual(title.frame.minX, left - 0.5)
            XCTAssertEqual(close.frame.maxX, right, accuracy: 0.01)
            let panel = try XCTUnwrap(view("vime.candidates.panel", in: keyboard) as? UIScrollView)
            let cells = panel.subviews.compactMap { $0 as? KeyboardCandidateButton }.filter { !$0.isHidden }
            XCTAssertGreaterThanOrEqual(cells.filter { $0.frame.minY == cells.first?.frame.minY }.count, 5,
                "A wide iPad shows more candidates per row")
            for cell in cells {
                XCTAssertGreaterThanOrEqual(cell.frame.minX, left - 0.01)
                XCTAssertLessThanOrEqual(cell.frame.maxX, right + 0.01)
            }
            capture(keyboard, name: "pad-\(Int(width))-expanded-candidates")
            close.sendActions(for: .touchUpInside); session.reset(); session.onCandidatesChange?(); keyboard.layoutIfNeeded()

            try button("vime.brand.settings", in: keyboard).sendActions(for: .touchUpInside)
            keyboard.layoutIfNeeded()
            let settings = try view("vime.settings", in: keyboard)
            settings.layoutIfNeeded()
            let stack = try XCTUnwrap(settings.subviews.compactMap { $0 as? UIStackView }.first)
            let pixel = 1 / keyboard.traitCollection.displayScale
            XCTAssertLessThanOrEqual(stack.frame.width, KeyboardView.padListWidth + pixel, "Settings keep a readable width")
            XCTAssertEqual(stack.frame.midX, width / 2, accuracy: pixel, "and sit centered over the keys")
            capture(keyboard, name: "pad-\(Int(width))-settings")

            keyboard.openClipboardHistory(); keyboard.layoutIfNeeded()
            let list = try view("vime.clipboard.history.list", in: keyboard)
            let listFrame = frame(list, in: keyboard)
            XCTAssertLessThanOrEqual(listFrame.width, KeyboardView.padListWidth + pixel)
            XCTAssertEqual(listFrame.midX, width / 2, accuracy: pixel)
            capture(keyboard, name: "pad-\(Int(width))-clipboard-history")
            try button("vime.clipboard.history.back", in: keyboard).sendActions(for: .touchUpInside)
            try button("vime.panel.close", in: keyboard).sendActions(for: .touchUpInside)
            keyboard.layoutIfNeeded()

            try button("vime.key.emoji", in: keyboard).sendActions(for: .touchUpInside); keyboard.layoutIfNeeded()
            let symbols = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardSymbolPanel }.first)
            XCTAssertTrue(globe.isHidden, "The symbol panel has its own header")
            for mode in [KeyboardSymbolPanel.Mode.emoji, .kaomoji, .symbols] {
                symbols.selectMode(mode); symbols.layoutIfNeeded()
                let grid = try XCTUnwrap(view("vime.symbols.grid", in: symbols) as? UICollectionView)
                grid.layoutIfNeeded()
                let gridFrame = frame(grid, in: keyboard)
                XCTAssertTrue(keyboard.bounds.insetBy(dx: -pixel, dy: -pixel).contains(gridFrame))
                // Emoji availability loads in the background.
                let deadline = Date().addingTimeInterval(5)
                while grid.numberOfItems(inSection: 0) == 0 && Date() < deadline {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01)); grid.layoutIfNeeded()
                }
                let cells = grid.visibleCells.filter { !$0.isHidden }
                XCTAssertFalse(cells.isEmpty)
                // A page of a short category can be partly filled; count its rows of keys.
                let rows = try XCTUnwrap((grid.collectionViewLayout as? KeyboardSymbolPanel.SymbolLayout)?.sections.first?.rows)
                XCTAssertGreaterThanOrEqual(rows, 5, "The taller iPad panel shows at least as many rows as the iPhone")
                if mode == .emoji { XCTAssertEqual(Set(cells.map { $0.frame.minY.rounded() }).count, rows) }
                for cell in cells {
                    XCTAssertGreaterThanOrEqual(cell.frame.height, 40)
                    XCTAssertLessThanOrEqual(cell.frame.maxY, grid.bounds.height + pixel)
                }
                capture(keyboard, name: "pad-\(Int(width))-symbols-\(mode.rawValue)")
            }
        }
    }

    func testFloatingIPadKeyboardFallsBackToThePhoneLayout() throws {
        for width in [CGFloat(320), 375] {
            let keyboard = makeKeyboard(width: width)
            defer { keyboard.stopInteractions() }
            let phone = KeyboardMetrics(width: width, compact: false, showsFooter: true)
            let metrics = KeyboardMetrics(width: width, compact: false, showsFooter: true, pad: true)
            XCTAssertFalse(metrics.regular)
            XCTAssertEqual(keyboard.preferredHeight(for: width), phone.height, accuracy: 0.001)
            let q = try button("vime.key.q", in: keyboard)
            let expected = phone.frame(row: 0, column: 0)
            XCTAssertEqual(q.frame.minX, expected.minX, accuracy: 0.001)
            XCTAssertEqual(q.frame.width, expected.width, accuracy: 0.001)
            XCTAssertEqual(q.frame.height, expected.height, accuracy: 0.001)
            let globe = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityLabel == "切换系统键盘" } as? UIButton)
            XCTAssertFalse(globe.isHidden)
            XCTAssertGreaterThanOrEqual(globe.frame.minY, phone.contentHeight, "The floating keyboard keeps the footer globe")
            try assertKeysSeparated(keyboard)
            capture(keyboard, name: "pad-floating-\(Int(width))")
        }
    }

    /// Home-button iPhones and the Duo have no system globe bar, so the keyboard
    /// draws its own globe. It goes in the toolbar, not in a footer band.
    func testPhoneWithoutSystemGlobeBarPutsTheGlobeInTheToolbar() throws {
        for (width, compact) in [(CGFloat(375), false), (466, false), (667, true)] {
            let suite = "VimePadLayoutTests." + UUID().uuidString
            suites.append(suite)
            let preferences = KeyboardPreferences(defaults: UserDefaults(suiteName: suite)!)
            preferences.phraseSuggestions = false
            let session = KeyboardSession()
            let keyboard = KeyboardView(frame: .zero, session: session, preferences: preferences)
            defer { keyboard.stopInteractions() }
            keyboard.compact = compact; keyboard.showsFooter = false; keyboard.needsGlobe = true
            keyboard.frame = CGRect(x: 0, y: 0, width: width, height: keyboard.preferredHeight(for: width))
            keyboard.layoutIfNeeded()
            let metrics = KeyboardMetrics(width: width, compact: compact, showsFooter: false)
            XCTAssertEqual(metrics.footerHeight, 0)
            XCTAssertEqual(keyboard.preferredHeight(for: width), metrics.height, accuracy: 0.001, "No band below the keys")

            let globe = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityLabel == "切换系统键盘" } as? UIButton)
            let brand = try button("vime.brand.settings", in: keyboard)
            XCTAssertFalse(globe.isHidden)
            let slot = metrics.leadingToolbarFrame(index: 0)
            XCTAssertEqual(globe.frame.minX, slot.minX, accuracy: 0.001)
            XCTAssertEqual(globe.frame.midY, slot.midY, accuracy: 0.001)
            XCTAssertEqual(globe.frame.width, slot.width, accuracy: 0.001)
            XCTAssertEqual(brand.frame.minX, metrics.leadingToolbarFrame(index: 1).minX, accuracy: 0.001)
            XCTAssertLessThanOrEqual(globe.frame.maxY, keyboard.header.frame.maxY)
            XCTAssertTrue(keyboard.hitTest(CGPoint(x: globe.frame.midX, y: globe.frame.midY), with: nil) === globe)

            _ = session.type("nihongo"); session.onCandidatesChange?(); keyboard.layoutIfNeeded()
            let strip = frame(try view("vime.candidates", in: keyboard), in: keyboard)
            XCTAssertFalse(globe.isHidden, "The globe stays available while composing")
            XCTAssertGreaterThanOrEqual(strip.minX - globe.frame.midX, 22, "Candidates never cover the globe")
            capture(keyboard, name: "phone-\(Int(width))-toolbar-globe")
        }
    }

    func testPhoneLayoutIsUnchangedAtIPadWidthsWithoutTheIPadFlag() {
        for width in [CGFloat(375), 440, 1032] {
            let phone = KeyboardMetrics(width: width, compact: false, showsFooter: false)
            XCTAssertFalse(phone.regular)
            let scale = min(width / 440, 1.3)
            XCTAssertEqual(phone.keyHeight, 46.5 * scale, accuracy: 0.001)
            XCTAssertEqual(phone.rowStep, 56 * scale, accuracy: 0.001)
            XCTAssertEqual(phone.height, max(44, 56 * scale) + 56 * scale * 3 + 46.5 * scale + 1.5 * scale, accuracy: 0.001)
            XCTAssertEqual(phone.frame(row: 0, column: 0).width, 36.8 * width / 440, accuracy: 0.001)
        }
    }

    func testInputRootSizesTheDockedIPadKeyboard() throws {
        let keyboard = makeKeyboard(width: 1032)
        defer { keyboard.stopInteractions() }
        let input = KeyboardInputView(keyboard: keyboard)
        input.frame = CGRect(x: 0, y: 0, width: 1032, height: 224)
        input.refreshSizing()
        XCTAssertEqual(input.intrinsicContentSize.height, keyboard.preferredHeight(for: 1032), accuracy: 0.001)
        input.frame.size.width = 1376; input.refreshSizing()
        XCTAssertEqual(input.intrinsicContentSize.height, keyboard.preferredHeight(for: 1376), accuracy: 0.001)
        keyboard.pad = false
        XCTAssertEqual(input.intrinsicContentSize.height, KeyboardMetrics(width: 1376, compact: false, showsFooter: true).height,
            accuracy: 0.001, "Leaving the iPad (e.g. a test host) restores the phone height")
    }
}
