import XCTest
import UIKit
import CoreText
import Compression

@MainActor
final class KeyboardFeatureTests: XCTestCase {
    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    private func fixture(session: KeyboardSession? = nil) throws -> (KeyboardView, KeyboardTouchSurface, UITextView, UIWindow) {
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 240, width: 440, height: 350), session: session ?? KeyboardSession())
        keyboard.hasFullAccess = false
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIViewController()
        let text = UITextView(frame: CGRect(x: 0, y: 0, width: 440, height: 220))
        text.font = .systemFont(ofSize: 23)
        window.rootViewController?.view.addSubview(text)
        window.rootViewController?.view.addSubview(keyboard)
        window.isHidden = false
        keyboard.layoutIfNeeded()
        var x: CGFloat?
        let host = KeyboardHostConnection(setMarkedText: { text.setMarkedText($0, selectedRange: $1) },
            unmarkText: { text.unmarkText() }, insertText: { text.insertText($0) }, deleteBackward: { text.deleteBackward() },
            moveCursor: { KeyboardTextNavigation.move(in: text, horizontal: $0, vertical: $1, preferredX: &x) },
            deleteToLineStart: { KeyboardTextNavigation.deleteLinePrefix(in: text) },
            undoAnchor: {
                let value = text.text as NSString, range = text.selectedRange
                return KeyboardUndoAnchor(document: "fixture", before: value.substring(to: range.location),
                    after: value.substring(from: NSMaxRange(range)), selection: value.substring(with: range))
            })
        host.onUndoAvailabilityChange = { [weak keyboard] in keyboard?.canUndoLineDeletion = $0 }
        keyboard.onEdit = { host.apply($0) }; keyboard.onPreeditChange = { host.updatePreedit($0) }
        keyboard.onReplaceText = { host.replaceText($0) }
        keyboard.deletionAvailabilityProvider = { text.selectedRange.length > 0 || text.selectedRange.location > 0 }
        return (keyboard, try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardTouchSurface }.first), text, window)
    }

    private func point(_ id: String, in surface: KeyboardTouchSurface) throws -> CGPoint {
        let region = try XCTUnwrap(surface.regions.first { $0.key.accessibilityIdentifier == id })
        return CGPoint(x: region.body.midX, y: region.body.midY)
    }

    private func button(_ id: String, in view: UIView) throws -> UIButton {
        try XCTUnwrap(descendants(view).first { $0.accessibilityIdentifier == id } as? UIButton)
    }

    private func attachAppearance(_ view: UIView, name: String) {
        view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: view.bounds).image {
            UIColor.systemBackground.setFill(); $0.fill(view.bounds)
            view.layer.render(in: $0.cgContext)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name; attachment.lifetime = .keepAlways
        add(attachment) // Local xcresult only; never added to repository assets.
    }

    func testHorizontalSweepMovesCaretWithoutTypingAndRestoresKeys() throws {
        let session = KeyboardSession()
        let (keyboard, surface, text, window) = try fixture(session: session)
        defer { keyboard.stopInteractions(); window.isHidden = true }
        text.text = "abc👩🏽‍💻def"; text.selectedRange = NSRange(location: 0, length: 0)
        let q = try point("vime.key.q", in: surface)
        surface.beginPress(id: 1, at: q)
        let start = CGPoint(x: q.x + 80, y: q.y)
        surface.movePress(id: 1, to: start)
        XCTAssertTrue(surface.regions.allSatisfy { $0.key.alpha == 0 })
        let end = CGPoint(x: start.x + 24, y: start.y)
        surface.movePress(id: 1, to: end)
        surface.endPress(id: 1, at: end)
        XCTAssertEqual(text.selectedRange.location, "abc👩🏽‍💻".utf16.count, "Each step crosses a complete composed character")
        XCTAssertEqual(text.text, "abc👩🏽‍💻def")
        XCTAssertNil(session.preedit)
        XCTAssertTrue(surface.regions.allSatisfy { $0.key.alpha == 1 })
        surface.beginPress(id: 2, at: q)
        surface.movePress(id: 2, to: start)
        surface.endPress(id: 2, at: start, cancelled: true)
        XCTAssertTrue(surface.regions.allSatisfy { $0.key.alpha == 1 })
        XCTAssertEqual(text.text, "abc👩🏽‍💻def")
    }

    func testCaretDragDefersHostRefreshesUntilItEnds() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        text.text = "abcdefghij"; text.selectedRange = NSRange(location: 5, length: 0)
        var ends = 0
        keyboard.onCursorGestureEnd = { ends += 1 }
        let start = try point("vime.key.g", in: surface)
        surface.beginPress(id: 1, at: start)
        XCTAssertFalse(keyboard.isMovingCursor)
        let right = CGPoint(x: start.x + 80 * surface.scale, y: start.y)
        surface.movePress(id: 1, to: right)
        XCTAssertTrue(keyboard.isMovingCursor)
        XCTAssertGreaterThan(text.selectedRange.location, 5, "The caret follows the drag")
        keyboard.hostContextDidChange()
        XCTAssertEqual(ends, 0)
        surface.endPress(id: 1, at: right)
        XCTAssertFalse(keyboard.isMovingCursor)
        XCTAssertEqual(ends, 1, "The host catches up once, when the drag ends")
        XCTAssertTrue(surface.regions.allSatisfy { $0.key.alpha == 1 })
        XCTAssertEqual(text.text, "abcdefghij")
    }

    func testProxyCaretLayoutMovesWholeCharactersWithoutLayout() {
        let layout = KeyboardProxyCursorLayout()
        let before = "ab👩🏽‍💻", after = "c\nde"
        layout.beginGesture(before: before, after: after, width: 440)
        XCTAssertEqual(layout.moveInGesture(horizontal: -1, vertical: 0), -"👩🏽‍💻".utf16.count, "An emoji is one step")
        XCTAssertEqual(layout.moveInGesture(horizontal: -5, vertical: 0), -2, "Stops at the start of the text")
        XCTAssertEqual(layout.moveInGesture(horizontal: 0, vertical: 0), 0)
        XCTAssertEqual(layout.moveInGesture(horizontal: 9, vertical: 0), (before + after).utf16.count, "Stops at the end")
        let up = layout.moveInGesture(horizontal: 0, vertical: -1)
        XCTAssertLessThanOrEqual((before + after).utf16.count + up, (before + "c").utf16.count,
                                 "A vertical step after horizontal ones lays out the same text and reaches the first line")
    }

    func testOneKeyHorizontalDriftInputsOriginalCharacterInHost() throws {
        let session = KeyboardSession()
        let (keyboard, surface, text, window) = try fixture(session: session)
        defer { keyboard.stopInteractions(); window.isHidden = true }
        let origin = try point("vime.key.e", in: surface)
        let neighbor = try point("vime.key.w", in: surface)
        surface.beginPress(id: 1, at: origin)
        surface.movePress(id: 1, to: neighbor)
        XCTAssertTrue(text.text.isEmpty, "Moving one key does not edit the host or move its caret")
        surface.endPress(id: 1, at: neighbor)
        XCTAssertEqual(session.composition, "え")
        XCTAssertEqual(text.text, "え", "The original e key, not the neighboring w, reaches the host")
    }

    func testLongSpaceMovesAcrossLinesAndShortSpaceStillInserts() async throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        text.text = "abcdef\nabcdef\nabcdef"; text.selectedRange = NSRange(location: 2, length: 0)
        text.layoutIfNeeded()
        let space = try point("vime.key.space", in: surface)
        surface.beginPress(id: 1, at: space)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(surface.regions.allSatisfy { $0.key.alpha == 0 })
        let down = CGPoint(x: space.x + 8 * surface.scale, y: space.y + 24 * surface.scale)
        surface.movePress(id: 1, to: down)
        surface.endPress(id: 1, at: down)
        XCTAssertEqual(text.selectedRange.location, 10, "Move right once and down to the same column")
        XCTAssertEqual(text.text, "abcdef\nabcdef\nabcdef", "Long space does not insert a space")
        surface.beginPress(id: 2, at: space); surface.endPress(id: 2, at: space)
        XCTAssertEqual(text.text, "abcdef\nabc def\nabcdef")

        let layout = KeyboardProxyCursorLayout()
        let prefix = "abc👩🏽‍💻"
        layout.beginGesture(before: prefix, after: "d\nx\nabc👩🏽‍💻d", width: 440)
        let offset = layout.moveInGesture(horizontal: 0, vertical: 1)
        XCTAssertEqual(offset, 3, "Proxy offset uses UTF-16 and clamps the preferred column on a short line")
        let next = layout.moveInGesture(horizontal: 0, vertical: 1)
        XCTAssertEqual(prefix.utf16.count + offset + next, "abc👩🏽‍💻d\nx\nabc👩🏽‍💻".utf16.count,
                       "Production gesture navigation restores the column after a short line without splitting emoji")
    }

    func testLetterSwipeMovesAcrossLinesOnceStarted() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        text.text = "abcdef\nabcdef\nabcdef"; text.selectedRange = NSRange(location: 1, length: 0)
        text.layoutIfNeeded()
        let q = try point("vime.key.q", in: surface)
        surface.beginPress(id: 1, at: q)
        let start = CGPoint(x: q.x + 60 * surface.scale, y: q.y)
        surface.movePress(id: 1, to: start)
        XCTAssertTrue(surface.regions.allSatisfy { $0.key.alpha == 0 })
        XCTAssertEqual(text.selectedRange.location, 2, "The swipe starts with one step right")
        let down = CGPoint(x: start.x, y: start.y + 24 * surface.scale)
        surface.movePress(id: 1, to: down)
        surface.endPress(id: 1, at: down)
        XCTAssertEqual(text.selectedRange.location, 9, "Then down to the same column on the next line")
        XCTAssertEqual(text.text, "abcdef\nabcdef\nabcdef", "The swipe types nothing")
        XCTAssertTrue(surface.regions.allSatisfy { $0.key.alpha == 1 })
    }

    func testDeleteSwipeRemovesOnlyPrefixAndCancellationDoesNotDelete() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        let region = try XCTUnwrap(surface.regions.first { $0.key.repeats })
        let center = CGPoint(x: region.body.midX, y: region.body.midY)
        let up = CGPoint(x: center.x, y: center.y - 40 * surface.scale)
        text.text = "first\nprefixsuffix"; text.selectedRange = NSRange(location: 12, length: 0)
        surface.beginPress(id: 1, at: center)
        XCTAssertEqual(text.text, "first\nprefixsuffix", "No early backspace before the gesture is resolved")
        surface.movePress(id: 1, to: up); surface.endPress(id: 1, at: up)
        XCTAssertEqual(text.text, "first\nsuffix")
        XCTAssertEqual(text.selectedRange.location, 6)
        let undo = try button("vime.delete.undo", in: keyboard)
        XCTAssertFalse(undo.isHidden)
        undo.sendActions(for: .touchUpInside)
        XCTAssertEqual(text.text, "first\nprefixsuffix")
        XCTAssertTrue(undo.isHidden)
        surface.beginPress(id: 10, at: center)
        let prompt = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.delete.prompt" })
        XCTAssertTrue(prompt.isHidden, "Ordinary backspace must not show a floating prompt")
        // The track rises out of the delete key: it covers the key and reaches above it.
        XCTAssertGreaterThan(prompt.frame.maxY, region.body.midY)
        XCTAssertLessThan(prompt.frame.minY, region.body.minY)
        surface.movePress(id: 10, to: up); keyboard.layoutIfNeeded()
        XCTAssertFalse(prompt.isHidden, "Show the prompt only after an upward deletion gesture")
        attachAppearance(keyboard, name: "delete-swipe-callout")
        surface.movePress(id: 10, to: center); surface.endPress(id: 10, at: center)
        XCTAssertEqual(text.text, "first\nprefixsuffix", "Sliding back cancels line deletion without a stray backspace")
        XCTAssertTrue(prompt.isHidden)
        surface.beginPress(id: 11, at: center)
        surface.movePress(id: 11, to: up); surface.endPress(id: 11, at: up)
        text.text = "different document"; text.selectedRange = NSRange(location: 0, length: 0)
        undo.sendActions(for: .touchUpInside)
        XCTAssertEqual(text.text, "different document", "Stale undo cannot insert at a different position/document")
        text.text = "first\nsuffix"; text.selectedRange = NSRange(location: 6, length: 0)
        surface.beginPress(id: 2, at: center)
        surface.movePress(id: 2, to: up); surface.endPress(id: 2, at: up)
        XCTAssertEqual(text.text, "first\nsuffix", "At the start of a line, preserve the preceding newline")
        text.selectedRange = NSRange(location: text.text.utf16.count, length: 0)
        surface.beginPress(id: 3, at: center)
        surface.movePress(id: 3, to: up); surface.endPress(id: 3, at: up, cancelled: true)
        XCTAssertEqual(text.text, "first\nsuffix")
        surface.beginPress(id: 4, at: center); surface.endPress(id: 4, at: center)
        XCTAssertEqual(text.text, "first\nsuffi", "An ordinary short backspace still deletes once")
    }

    func testDeleteKeyLeftSwipeDeletesStepByStepAndGivesBack() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.preferences.deleteSwipeSwapped = false; keyboard.stopInteractions(); window.isHidden = true }
        keyboard.preferences.deleteSwipeSwapped = false
        keyboard.leftContextProvider = { (text.text as NSString).substring(to: text.selectedRange.location) }
        let region = try XCTUnwrap(surface.regions.first { $0.key.repeats })
        let center = CGPoint(x: region.body.midX, y: region.body.midY)
        let step = KeyboardTouchSurface.deleteStep * surface.scale
        let prompt = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.delete.prompt" } as? KeyboardDeletePrompt)
        text.text = "hello👋🏽"; text.selectedRange = NSRange(location: text.text.utf16.count, length: 0)
        surface.beginPress(id: 1, at: center)
        let start = CGPoint(x: center.x - 24 * surface.scale, y: center.y)
        surface.movePress(id: 1, to: start)
        XCTAssertEqual(text.text, "hello", "The swipe starts by deleting one character, an emoji whole")
        XCTAssertFalse(prompt.isHidden)
        XCTAssertEqual(prompt.direction, .left)
        XCTAssertEqual(prompt.purpose, .steps)
        let reach = prompt.reach
        surface.movePress(id: 1, to: CGPoint(x: start.x - 2 * step, y: start.y))
        XCTAssertEqual(text.text, "hel")
        XCTAssertEqual(prompt.stepsCaption, String(localized: "删除 \("lo👋🏽")"), "The caption shows what was taken, in order")
        XCTAssertGreaterThan(prompt.reach, reach, "The track follows the finger")
        keyboard.layoutIfNeeded(); attachAppearance(keyboard, name: "delete-steps-left")
        surface.movePress(id: 1, to: CGPoint(x: start.x - step, y: start.y))
        XCTAssertEqual(text.text, "hell", "Sliding back gives the latest one back")
        surface.movePress(id: 1, to: CGPoint(x: start.x + 4 * step, y: start.y))
        XCTAssertEqual(text.text, "hello👋🏽", "Sliding past the start gives back no more than was taken")
        surface.movePress(id: 1, to: CGPoint(x: start.x + 2 * step, y: start.y))
        surface.endPress(id: 1, at: CGPoint(x: start.x + 2 * step, y: start.y))
        XCTAssertEqual(text.text, "hell", "Steps count from where the finger turned, as the caret; release adds no backspace")
        XCTAssertTrue(prompt.isHidden)
        // An upward swipe still clears the line.
        text.text = "first\nsecond"; text.selectedRange = NSRange(location: text.text.utf16.count, length: 0)
        let up = CGPoint(x: center.x, y: center.y - 40 * surface.scale)
        surface.beginPress(id: 2, at: center); surface.movePress(id: 2, to: up); surface.endPress(id: 2, at: up)
        XCTAssertEqual(text.text, "first\n")

        // Swapped: left clears the line, up steps.
        keyboard.preferences.deleteSwipeSwapped = true
        text.text = "first\nsecond"; text.selectedRange = NSRange(location: text.text.utf16.count, length: 0)
        let left = CGPoint(x: center.x - 40 * surface.scale, y: center.y)
        surface.beginPress(id: 3, at: center); surface.movePress(id: 3, to: left)
        XCTAssertFalse(prompt.isHidden)
        XCTAssertEqual(prompt.direction, .left, "Swapped, the clearing track runs left")
        XCTAssertEqual(prompt.purpose, .clear)
        keyboard.layoutIfNeeded(); attachAppearance(keyboard, name: "delete-clear-left")
        surface.endPress(id: 3, at: left)
        XCTAssertEqual(text.text, "first\n")
        surface.beginPress(id: 4, at: center); surface.movePress(id: 4, to: up)
        XCTAssertEqual(text.text, "first\n", "Swiping up starts the steps without deleting")
        surface.movePress(id: 4, to: CGPoint(x: up.x - 2 * step, y: up.y))
        keyboard.layoutIfNeeded(); attachAppearance(keyboard, name: "delete-steps-up")
        surface.endPress(id: 4, at: CGPoint(x: up.x - 2 * step, y: up.y))
        XCTAssertEqual(text.text, "firs")
    }

    func testKatakanaPanelExclusivityAndSymbolExit() async throws {
        let session = KeyboardSession()
        let (keyboard, surface, text, window) = try fixture(session: session)
        defer { keyboard.stopInteractions(); window.isHidden = true }
        let brand = try button("vime.brand.settings", in: keyboard)
        let candidates = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.candidates.panel" })
        brand.sendActions(for: .touchUpInside)
        let settings = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.settings" })
        XCTAssertFalse(settings.isHidden)
        XCTAssertTrue(surface.isHidden)
        XCTAssertTrue(candidates.isHidden)
        brand.sendActions(for: .touchUpInside)
        XCTAssertTrue(settings.isHidden)
        XCTAssertFalse(surface.isHidden)
        brand.sendActions(for: .touchUpInside)
        try button("vime.panel.close", in: keyboard).sendActions(for: .touchUpInside)
        XCTAssertTrue(settings.isHidden)
        XCTAssertFalse(surface.isHidden)
        for c in "nihongo" { try button("vime.key.\(c)", in: keyboard).sendActions(for: .touchUpInside) }
        let index = try XCTUnwrap(session.candidates.firstIndex(of: "ニホンゴ"))
        XCTAssertLessThan(index, session.candidates.count, "Direct katakana remains available without a reserved slot")
        let strip = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.candidates" })
        XCTAssertFalse(strip.isHidden)
        try button("vime.candidates.expand", in: keyboard).sendActions(for: .touchUpInside)
        XCTAssertTrue(strip.isHidden)
        XCTAssertTrue(surface.isHidden)
        XCTAssertFalse(candidates.isHidden)
        XCTAssertTrue(settings.isHidden)
        try button("vime.panel.close", in: keyboard).sendActions(for: .touchUpInside)
        XCTAssertFalse(strip.isHidden)
        XCTAssertTrue(candidates.isHidden)
        keyboard.resetComposition()
        let emoji = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityLabel == "表情" } as? UIButton)
        emoji.sendActions(for: .touchUpInside); keyboard.layoutIfNeeded()
        let panel = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardSymbolPanel }.first)
        let grid = try XCTUnwrap(descendants(panel).compactMap { $0 as? UICollectionView }.first)
        for scroll in descendants(panel).compactMap({ $0 as? UIScrollView }) {
            XCTAssertEqual(scroll.contentInsetAdjustmentBehavior, .never)
            if #available(iOS 26.0, *) {
                XCTAssertTrue(scroll.topEdgeEffect.isHidden)
                XCTAssertTrue(scroll.bottomEdgeEffect.isHidden, "No glass overlay over the last emoji row")
            }
        }
        XCTAssertFalse(panel.isHidden)
        XCTAssertTrue(candidates.isHidden)
        XCTAssertTrue(settings.isHidden)
        XCTAssertEqual(panel.frame, keyboard.bounds, "Use the former header and footer for symbols")
        XCTAssertTrue(strip.superview?.isHidden ?? false, "No title/header above symbols")
        XCTAssertTrue(surface.isHidden)
        XCTAssertEqual(KeyboardSymbolCatalog.emoji.version, "18.0", "The generated catalog must be bundled in the app/extension")
        let items = KeyboardSymbolCatalog.emojiGroups.flatMap(\.items)
        XCTAssertEqual(items.count, 3739)
        XCTAssertEqual(Set(items.map(\.text)).count, items.count)
        XCTAssertTrue(items.contains { $0.text == "👩🏽‍💻" })
        XCTAssertTrue(items.contains { $0.text == "🇯🇵" })
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertGreaterThan(grid.numberOfItems(inSection: 0), 100)
        panel.layoutIfNeeded(); grid.layoutIfNeeded()
        attachAppearance(keyboard, name: "emoji-panel")
        let mode = try XCTUnwrap(descendants(panel).first { $0.accessibilityIdentifier == "vime.symbols.mode" } as? UISegmentedControl)
        XCTAssertFalse(mode.isHidden)
        XCTAssertEqual(mode.numberOfSegments, 2)
        XCTAssertEqual(mode.titleForSegment(at: 0), "表情")
        XCTAssertEqual(mode.titleForSegment(at: 1), "颜文字")
        XCTAssertFalse(try button("vime.symbols.search", in: panel).isHidden)
        let close = try button("vime.symbols.close", in: panel)
        XCTAssertEqual(close.backgroundColor, KeyboardPalette.accent, "ABC is the accented way back")
        XCTAssertEqual(close.titleColor(for: .normal), .white)
        panel.selectMode(.symbols); panel.layoutIfNeeded()
        XCTAssertTrue(mode.isHidden, "The symbol panel stands alone")
        XCTAssertTrue(try button("vime.symbols.search", in: panel).isHidden, "Search finds emoji only")
        XCTAssertEqual(grid.numberOfSections, KeyboardSymbolCatalog.symbols(for: .japanese).count)
        panel.selectMode(.emoji); panel.layoutIfNeeded()
        mode.selectedSegmentIndex = 1; mode.sendActions(for: .valueChanged); panel.layoutIfNeeded()
        XCTAssertEqual(panel.displayedMode, .kaomoji)
        XCTAssertEqual(KeyboardSymbolCatalog.kaomoji.flatMap(\.items).count, 160)
        XCTAssertEqual(grid.numberOfSections, KeyboardSymbolCatalog.kaomoji.count, "Kaomoji alone, no emoji or symbols around them")
        XCTAssertEqual(grid.numberOfItems(inSection: 0), 20)
        grid.layoutIfNeeded()
        attachAppearance(keyboard, name: "kaomoji-panel")
        panel.collectionView(grid, didSelectItemAt: IndexPath(item: 0, section: 0))
        XCTAssertEqual(text.text, "(^_^)")
        XCTAssertFalse(panel.isHidden, "Keep the panel open for repeated symbol insertion")
        try button("vime.symbols.close", in: panel).sendActions(for: .touchUpInside)
        XCTAssertTrue(panel.isHidden)
        XCTAssertFalse(surface.isHidden)
    }

    func testDeleteRepeatsStopFeedbackAtEmptyAndAtCaretStart() async throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        let deletion = try XCTUnwrap(surface.regions.first { $0.key.repeats })
        let center = CGPoint(x: deletion.body.midX, y: deletion.body.midY)
        var feedback = 0
        deletion.key.feedback = { feedback += 1 }
        text.text = "ab"; text.selectedRange = NSRange(location: 2, length: 0)
        surface.beginPress(id: 1, at: center)
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(text.text, "")
        XCTAssertGreaterThan(feedback, 0)
        let stopped = feedback
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(feedback, stopped, "No feedback continues after the final character is deleted")
        surface.endPress(id: 1, at: center)
        surface.beginPress(id: 2, at: center)
        try await Task.sleep(for: .milliseconds(500))
        surface.endPress(id: 2, at: center)
        XCTAssertEqual(feedback, stopped + 1, "Holding an empty delete answers the press once, then stays quiet")
        text.text = "suffix"; text.selectedRange = NSRange(location: 0, length: 0)
        XCTAssertTrue(deletion.key.accessibilityActivate())
        XCTAssertEqual(feedback, stopped + 2, "Every press answers")
        XCTAssertEqual(text.text, "suffix", "Text after the caret is not deletable content")
        text.selectedRange = NSRange(location: 0, length: 6)
        XCTAssertTrue(deletion.key.accessibilityActivate())
        XCTAssertEqual(text.text, "")
        XCTAssertEqual(feedback, stopped + 3, "A selected range can be deleted even at the start")
        try button("vime.key.a", in: keyboard).sendActions(for: .touchUpInside)
        XCTAssertFalse(text.text.isEmpty)
        XCTAssertTrue(deletion.key.accessibilityActivate())
        XCTAssertEqual(text.text, "", "Uncommitted composition remains deletable")
    }

    func testNativeInputClickOwnerAndBlueActionReturn() throws {
        let (keyboard, _, _, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        let oldSound = keyboard.preferences.sound
        defer { keyboard.preferences.sound = oldSound }
        let input = KeyboardInputView(keyboard: keyboard)
        let globe = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityLabel == "切换系统键盘" } as? UIButton)
        keyboard.needsGlobe = true
        XCTAssertTrue(globe.actions(forTarget: keyboard, forControlEvent: .touchDown)?.contains("toolbarFeedback") == true)
        keyboard.needsGlobe = false
        XCTAssertTrue(globe.actions(forTarget: keyboard, forControlEvent: .touchDown)?.contains("toolbarFeedback") == true)
        keyboard.preferences.sound = true
        XCTAssertTrue(input.enableInputClicksWhenVisible)
        keyboard.preferences.sound = false
        XCTAssertFalse(input.enableInputClicksWhenVisible)
        keyboard.returnKeyType = .send
        let key = try XCTUnwrap(button("vime.key.return", in: keyboard) as? KeyboardKey)
        XCTAssertEqual(key.title(for: .normal), "发送")
        XCTAssertEqual(key.fillColor, UIColor(cgColor: VimeLogo.blue))
        XCTAssertEqual(key.titleColor(for: .normal), .white)
        try button("vime.key.a", in: keyboard).sendActions(for: .touchUpInside)
        XCTAssertEqual(key.title(for: .normal), "確定")
        XCTAssertNotEqual(key.fillColor, UIColor(cgColor: VimeLogo.blue))
        keyboard.resetComposition()
        XCTAssertEqual(key.fillColor, UIColor(cgColor: VimeLogo.blue))
        keyboard.returnKeyType = .default
        XCTAssertNotEqual(key.fillColor, UIColor(cgColor: VimeLogo.blue))
        // Every action key says what it does, not 换行 on a blue key.
        for (type, title) in [(UIReturnKeyType.continue, "继续"), (.route, "路线"), (.google, "搜索"), (.yahoo, "搜索")] {
            keyboard.returnKeyType = type
            XCTAssertEqual(key.title(for: .normal), title)
            XCTAssertEqual(key.fillColor, UIColor(cgColor: VimeLogo.blue))
        }
        keyboard.returnKeyType = .emergencyCall
        XCTAssertEqual(key.title(for: .normal), "换行")
        XCTAssertNotEqual(key.fillColor, UIColor(cgColor: VimeLogo.blue))
    }

    func testCategorizedSymbolsFromBothNumericLayouts() throws {
        let (keyboard, _, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        let oldLayout = keyboard.preferences.nineKeyNumbers
        defer { keyboard.preferences.nineKeyNumbers = oldLayout }
        let settings = try button("vime.brand.settings", in: keyboard)
        keyboard.returnKeyType = .send
        attachAppearance(keyboard, name: "blue-logo-send")
        for nineKey in [true, false] {
            settings.sendActions(for: .touchUpInside)
            let layout = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.setting.numbers" } as? UISegmentedControl)
            layout.selectedSegmentIndex = nineKey ? 0 : 1; layout.sendActions(for: .valueChanged)
            settings.sendActions(for: .touchUpInside)
            let numeric = try XCTUnwrap(descendants(keyboard).first { ($0 as? UIButton)?.title(for: .normal) == "123" } as? UIButton)
            numeric.sendActions(for: .touchUpInside); keyboard.layoutIfNeeded()
            let symbols = try button(nineKey ? "vime.number.符号" : "vime.key.symbols", in: keyboard)
            symbols.sendActions(for: .touchUpInside); keyboard.layoutIfNeeded()
            let panel = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardSymbolPanel }.first)
            let mode = try XCTUnwrap(descendants(panel).compactMap { $0 as? UISegmentedControl }.first)
            XCTAssertTrue(mode.isHidden, "Symbols open in a panel of their own")
            XCTAssertEqual(panel.displayedMode, .symbols)
            let arrowSection = try XCTUnwrap(KeyboardSymbolCatalog.symbols(for: .japanese).firstIndex { KeyboardSymbolCatalog.title(for: $0.name) == "箭头" })
            let arrows = try XCTUnwrap(descendants(panel).first { ($0 as? UIButton)?.title(for: .normal) == "箭头" } as? UIButton)
            arrows.sendActions(for: .touchUpInside); panel.layoutIfNeeded()
            let grid = try XCTUnwrap(descendants(panel).compactMap { $0 as? UICollectionView }.first)
            XCTAssertGreaterThanOrEqual(grid.numberOfItems(inSection: arrowSection), 4)
            attachAppearance(keyboard, name: nineKey ? "symbols-arrows" : "symbols-arrows-full-numbers")
            // Tapping ABC in the symbol panel returns straight to the input page, not numbers.
            try button("vime.symbols.close", in: panel).sendActions(for: .touchUpInside); keyboard.layoutIfNeeded()
            XCTAssertTrue(panel.isHidden)
            XCTAssertNotNil(descendants(keyboard).first { ($0 as? UIButton)?.title(for: .normal) == "123" },
                            "ABC in symbol panel should return to the input page, not the number page")

            // Re-open the symbol panel and tap a symbol: it inserts and auto-returns to the input page.
            let numericAgain = try XCTUnwrap(descendants(keyboard).first { ($0 as? UIButton)?.title(for: .normal) == "123" } as? UIButton)
            numericAgain.sendActions(for: .touchUpInside); keyboard.layoutIfNeeded()
            let symbolsAgain = try button(nineKey ? "vime.number.符号" : "vime.key.symbols", in: keyboard)
            symbolsAgain.sendActions(for: .touchUpInside); keyboard.layoutIfNeeded()
            let arrowsAgain = try XCTUnwrap(descendants(panel).first { ($0 as? UIButton)?.title(for: .normal) == "箭头" } as? UIButton)
            arrowsAgain.sendActions(for: .touchUpInside); panel.layoutIfNeeded()
            text.text = ""; text.selectedRange = NSRange(location: 0, length: 0)
            panel.collectionView(grid, didSelectItemAt: IndexPath(item: 0, section: arrowSection))
            keyboard.layoutIfNeeded()
            XCTAssertEqual(text.text, "↑")
            XCTAssertTrue(panel.isHidden, "Tapping any symbol in the symbol panel should return to the input page")
            XCTAssertNotNil(descendants(keyboard).first { ($0 as? UIButton)?.title(for: .normal) == "123" },
                            "Tapping a symbol should return to the input page, not the number page")
        }
        for language in [KeyboardInputLanguage.japanese, .chinese, .korean, .english] {
            let symbols = KeyboardSymbolCatalog.symbols(for: language)
            XCTAssertEqual(symbols[0].items.count, 33, "常用 fills the first page: 7 × 5 less ABC and delete")
            XCTAssertGreaterThan(symbols.flatMap(\.items).count, 450)
            for group in symbols {
                XCTAssertFalse(group.items.contains { $0.text.isEmpty })
                XCTAssertEqual(Set(group.items.map(\.text)).count, group.items.count)
            }
            XCTAssertTrue(symbols.contains { $0.items.contains { $0.text == "|" } })
        }
        XCTAssertTrue(KeyboardSymbolCatalog.symbols(for: .chinese)[0].items.contains { $0.text == "，" })
        XCTAssertTrue(KeyboardSymbolCatalog.symbols(for: .japanese)[0].items.contains { $0.text == "・" })
        // Korean and English write half-width punctuation; neither page carries the Japanese full-width marks.
        for language in [KeyboardInputLanguage.korean, .english] {
            let common = Set(KeyboardSymbolCatalog.symbols(for: language)[0].items.map(\.text))
            XCTAssertTrue(common.isSuperset(of: [".", ",", "?", "!"]), "\(language)")
            XCTAssertTrue(common.isDisjoint(with: ["、", "。", "「", "」", "・", "〜", "※", "々", "〒"]), "\(language)")
        }
        XCTAssertTrue(Set(KeyboardSymbolCatalog.symbols(for: .korean)[0].items.map(\.text)).isSuperset(of: ["^", "ㅋ", "ㅠ", "₩"]))
    }

    func testEmojiScrollContinuouslyAndSymbolsTurnPages() async throws {
        try skipSlowTestUnlessFullRun()
        let panel = KeyboardSymbolPanel(frame: CGRect(x: 0, y: 0, width: 440, height: 350))
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIViewController(); window.makeKeyAndVisible()
        window.rootViewController?.view.addSubview(panel)
        defer { window.isHidden = true }
        panel.layoutIfNeeded()
        let grid = try XCTUnwrap(descendants(panel).first { $0.accessibilityIdentifier == "vime.symbols.grid" } as? UICollectionView)
        let modes = try XCTUnwrap(descendants(panel).first { $0.accessibilityIdentifier == "vime.symbols.mode" } as? UISegmentedControl)
        let categories = try XCTUnwrap(descendants(panel).first { $0.accessibilityIdentifier == "vime.symbols.categories" } as? UIScrollView)
        let indicator = try XCTUnwrap(descendants(panel).first { $0.accessibilityIdentifier == "vime.symbols.category.indicator" })
        var emoji = [[KeyboardSymbolCatalog.Item]]()
        for group in KeyboardSymbolCatalog.emojiGroups {
            emoji.append(await withCheckedContinuation { continuation in
                // Skin tones fold into their emoji; a long press offers them.
                KeyboardEmojiAvailability.load(group) { continuation.resume(returning: KeyboardEmojiTones.fold($0).items) }
            })
        }
        XCTAssertFalse(KeyboardSymbolCatalog.emojiGroups.contains { $0.name == "Component" || $0.name == "Symbols" },
            "Skin-tone components and symbol emoji stay out of the emoji panel")
        try await Task.sleep(for: .milliseconds(30)); panel.layoutIfNeeded(); grid.layoutIfNeeded()
        XCTAssertFalse(grid.isPagingEnabled, "Emoji scroll continuously")
        XCTAssertEqual(grid.numberOfSections, emoji.count, "Emoji alone")
        XCTAssertEqual(descendants(panel).compactMap { $0 as? UICollectionView }.count, 1)
        XCTAssertEqual(grid.contentSize.height, grid.bounds.height, "No competing vertical scrolling")
        var inserted = [String](); panel.onSelect = { inserted.append($0) }
        func first(_ section: Int) throws -> CGRect {
            try XCTUnwrap(grid.collectionViewLayout.layoutAttributesForItem(at: IndexPath(item: 0, section: section))).frame
        }
        let column = try first(0)
        let columnCells = (grid.collectionViewLayout.layoutAttributesForElements(in:
            CGRect(x: column.minX, y: 0, width: column.width, height: grid.bounds.height)) ?? [])
            .filter { $0.indexPath.section == 0 && abs($0.frame.minX - column.minX) < 0.1 }
        XCTAssertEqual(columnCells.count, 5, "Portrait uses the reference keyboard's five rows")
        XCTAssertLessThanOrEqual(columnCells.map(\.frame.minY).min() ?? 100, 4)
        XCTAssertGreaterThanOrEqual(columnCells.map(\.frame.maxY).max() ?? 0, grid.bounds.height - 4,
            "First and last rows fill the viewport without large top/bottom margins")
        let boundary = try first(1).minX - 6
        let columnStride = try first(0).width + 4
        grid.contentOffset.x = 37.3
        XCTAssertEqual(grid.contentOffset.x, 37.3, accuracy: 0.5, "A drag can stop between columns without snapping")
        grid.contentOffset.x = boundary - columnStride * 0.6
        XCTAssertEqual(indicator.frame.minX, 8 + 56 * 0.4, accuracy: 0.5)
        let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: panel.bounds).image { panel.layer.render(in: $0.cgContext) })
        attachment.name = "emoji-continuous-category-boundary"; attachment.lifetime = .keepAlways; add(attachment)
        let lastTab = KeyboardSymbolCatalog.emojiGroups.count - 1
        try button("vime.symbols.category.\(lastTab)", in: panel).sendActions(for: .touchUpInside)
        XCTAssertEqual(categories.contentOffset.x, max(0, categories.contentSize.width - categories.bounds.width), accuracy: 0.5,
            "The tab bar follows to its last tab")
        try button("vime.symbols.category.1", in: panel).sendActions(for: .touchUpInside)
        XCTAssertEqual(grid.contentOffset.x, try first(1).minX - 6, accuracy: 0.5)
        // Every supported emoji must remain reachable and fit the viewport.
        for (section, items) in emoji.enumerated() {
            XCTAssertEqual(grid.numberOfItems(inSection: section), items.count)
            var visited = Set<Int>()
            for item in stride(from: 0, to: items.count, by: 20) {
                grid.scrollToItem(at: IndexPath(item: item, section: section), at: .left, animated: false); grid.layoutIfNeeded()
                for path in grid.indexPathsForVisibleItems where path.section == section {
                    visited.insert(path.item)
                    let cell = try XCTUnwrap(grid.cellForItem(at: path))
                    XCTAssertGreaterThanOrEqual(cell.frame.minY, 0)
                    XCTAssertLessThanOrEqual(cell.frame.maxY, grid.bounds.height)
                    XCTAssertEqual(cell.accessibilityIdentifier, "vime.symbol.\(items[path.item].text)")
                    XCTAssertEqual(cell.contentView.backgroundColor, .clear)
                }
                XCTAssertLessThan(grid.visibleCells.count, 90, "Only viewport cells are realized")
            }
            XCTAssertEqual(visited.count, items.count, "Continuous layout cannot omit items")
        }

        // Symbols, then kaomoji: pages of keys, one category after another.
        XCTAssertEqual(modes.selectedSegmentIndex, 0)
        for mode in [KeyboardSymbolPanel.Mode.symbols, .kaomoji] {
            panel.selectMode(mode); panel.layoutIfNeeded(); grid.layoutIfNeeded()
            XCTAssertEqual(modes.isHidden, mode == .symbols)
            if mode == .kaomoji { XCTAssertEqual(modes.selectedSegmentIndex, 1) }
            XCTAssertTrue(grid.isPagingEnabled, "\(mode) turns whole pages")
            XCTAssertEqual(grid.contentOffset.x, 0, "\(mode) opens on its first page")
            let groups = mode == .symbols ? KeyboardSymbolCatalog.symbols(for: .japanese) : KeyboardSymbolCatalog.kaomoji
            XCTAssertEqual(grid.numberOfSections, groups.count)
            let page = grid.bounds.width
            if mode == .symbols {
                // No bottom bar: ABC and delete end the last row, above the grid, and take touches.
                let cells = grid.indexPathsForVisibleItems.filter { $0.section == 0 }.compactMap { grid.cellForItem(at: $0) }
                let lastRow = try XCTUnwrap(cells.map { $0.frame.minY }.max())
                let row = cells.filter { abs($0.frame.minY - lastRow) < 0.5 }.map { grid.convert($0.frame, to: panel) }
                XCTAssertEqual(row.count, 5, "常用 fills its first page, the last row between ABC and delete")
                for id in ["vime.symbols.close", "vime.symbols.delete"] {
                    let key = try button(id, in: panel)
                    XCTAssertEqual(key.frame.midY, try XCTUnwrap(row.first).midY, accuracy: 0.5, "\(id) sits on the last row")
                    XCTAssertTrue(panel.hitTest(CGPoint(x: key.frame.midX, y: key.frame.midY), with: nil)?.isDescendant(of: key) == true,
                        "\(id) takes its touches")
                }
                XCTAssertLessThan(try button("vime.symbols.close", in: panel).frame.maxX, try XCTUnwrap(row.map(\.minX).min()))
                XCTAssertGreaterThan(try button("vime.symbols.delete", in: panel).frame.minX, try XCTUnwrap(row.map(\.maxX).max()))
            }
            for (section, group) in groups.enumerated() {
                XCTAssertEqual(grid.numberOfItems(inSection: section), group.items.count)
                try button("vime.symbols.category.\(section)", in: panel).sendActions(for: .touchUpInside)
                XCTAssertEqual(grid.contentOffset.x.truncatingRemainder(dividingBy: page), 0, accuracy: 0.5, "Categories start a page")
                var visited = Set<Int>(), offset = grid.contentOffset.x
                while visited.count < group.items.count, offset < grid.contentSize.width {
                    grid.contentOffset.x = offset; grid.layoutIfNeeded()
                    let shown = grid.indexPathsForVisibleItems.filter { $0.section == section }
                        .compactMap { path in grid.cellForItem(at: path).map { (path, $0) } }
                        .filter { $0.1.frame.minX >= offset - 0.5 && $0.1.frame.maxX <= offset + page + 0.5 }
                    if shown.isEmpty { break }
                    let rows = Dictionary(grouping: shown) { $0.1.frame.minY.rounded() }
                    let ordered = rows.keys.sorted().flatMap { y in rows[y]!.sorted { $0.1.frame.minX < $1.1.frame.minX }.map(\.0.item) }
                    XCTAssertEqual(ordered, ordered.sorted(), "A page reads row by row")
                    for (path, cell) in shown {
                        visited.insert(path.item)
                        XCTAssertGreaterThanOrEqual(cell.frame.minY, 0)
                        XCTAssertLessThanOrEqual(cell.frame.maxY, grid.bounds.height)
                        let label = try XCTUnwrap(cell.contentView.subviews.compactMap { $0 as? UILabel }.first)
                        XCTAssertEqual(label.text, group.items[path.item].text)
                    }
                    offset += page
                }
                XCTAssertEqual(visited.count, group.items.count, "Pages cannot omit items")
            }
        }
        XCTAssertTrue(inserted.isEmpty)
        panel.selectMode(.emoji)
        grid.scrollToItem(at: IndexPath(item: 80, section: 0), at: .left, animated: false); grid.layoutIfNeeded()
        panel.frame.size = CGSize(width: 860, height: 250); panel.compact = true; panel.layoutIfNeeded(); grid.layoutIfNeeded()
        XCTAssertTrue(grid.indexPathsForVisibleItems.contains(IndexPath(item: 80, section: 0)), "Rotation keeps the visible item")
        panel.selectMode(.kaomoji); panel.layoutIfNeeded()
        panel.collectionView(grid, didSelectItemAt: IndexPath(item: 0, section: 0))
        XCTAssertEqual(inserted, ["(^_^)"])
    }

    func testEmojiPanelReusesWarmImagesUntilPressureOrAppearanceChange() throws {
        let (keyboard, _, _, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true; KeyboardEmojiImages.clear() }
        let image = try XCTUnwrap(KeyboardEmojiImages.displayImage("😀", scale: 3))
        let generation = KeyboardEmojiImages.cacheGeneration
        for _ in 0..<3 {
            try XCTUnwrap(descendants(keyboard).first { $0.accessibilityLabel == "表情" } as? UIButton)
                .sendActions(for: .touchUpInside)
            let panel = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardSymbolPanel }.first)
            XCTAssertFalse(panel.isHidden)
            XCTAssertTrue(KeyboardEmojiImages.cachedImage("😀", scale: 3) === image)
            try button("vime.symbols.close", in: panel).sendActions(for: .touchUpInside)
            XCTAssertTrue(panel.isHidden)
            XCTAssertEqual(KeyboardEmojiImages.cacheGeneration, generation)
            XCTAssertTrue(KeyboardEmojiImages.cachedImage("😀", scale: 3) === image)
        }
        XCTAssertLessThanOrEqual(KeyboardEmojiImages.retainedBytes, KeyboardEmojiImages.byteLimit)
        keyboard.handleMemoryPressure()
        XCTAssertNil(KeyboardEmojiImages.cachedImage("😀", scale: 3))
        XCTAssertEqual(KeyboardEmojiImages.retainedBytes, 0)
        try XCTUnwrap(descendants(keyboard).first { $0.accessibilityLabel == "表情" } as? UIButton)
            .sendActions(for: .touchUpInside)
        _ = try XCTUnwrap(KeyboardEmojiImages.displayImage("😀", scale: 3))
        let oldSkin = KeyboardPalette.skin
        defer { KeyboardPalette.skin = oldSkin }
        var document = KeyboardSkinDocument(); document.palette.text = "#F01234"
        KeyboardPalette.skin = KeyboardSkinAppearance(document)
        try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardSymbolPanel }.first).applyTheme()
        XCTAssertNil(KeyboardEmojiImages.cachedImage("😀", scale: 3))
    }

    func testEmojiInkStaysThePanelsWhateverTraitsAreCurrent() throws {
        let old = KeyboardPalette.theme, oldSkin = KeyboardPalette.skin
        defer { KeyboardPalette.theme = old; KeyboardPalette.skin = oldSkin; KeyboardEmojiImages.clear() }
        KeyboardPalette.theme = .system; KeyboardPalette.skin = nil
        KeyboardEmojiImages.synchronizeAppearance(UITraitCollection(userInterfaceStyle: .dark))
        let generation = KeyboardEmojiImages.cacheGeneration
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            _ = KeyboardEmojiImages.cachedImage("😀", scale: 3)
            _ = KeyboardEmojiImages.displayImage("😀", scale: 3)
        }
        XCTAssertEqual(KeyboardEmojiImages.cacheGeneration, generation, "a lookup under other traits neither clears nor recolors")
        KeyboardEmojiImages.synchronizeAppearance(UITraitCollection(userInterfaceStyle: .light))
        XCTAssertGreaterThan(KeyboardEmojiImages.cacheGeneration, generation, "the panel's own change does")
    }

    func testEmbeddedEmojiBitmapsCoverSupportedCatalog() async throws {
        try skipSlowTestUnlessFullRun()
        defer { KeyboardEmojiImages.clear() }
        for group in KeyboardSymbolCatalog.emojiGroups {
            let items = await withCheckedContinuation { continuation in
                KeyboardEmojiAvailability.load(group) { continuation.resume(returning: $0) }
            }
            for item in items {
                let prepared = await KeyboardEmojiImages.image(item.text, scale: 3)
                autoreleasepool {
                    guard let image = prepared?.cgImage,
                          let data = image.dataProvider?.data else { return XCTFail("Embedded bitmap: \(item.text)") }
                    XCTAssertEqual(image.bitsPerPixel, 32)
                    let bytes = data as Data
                    let alphaFirst = image.alphaInfo == .first || image.alphaInfo == .premultipliedFirst
                    let littleEndian = image.bitmapInfo.contains(.byteOrder32Little)
                    let alpha = alphaFirst == littleEndian ? 3 : 0
                    XCTAssertTrue(bytes.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                        stride(from: alpha, to: buffer.count, by: 4).contains { buffer[$0] != 0 }
                    }, "The complete supported catalog contains no empty glyph: \(item.text)")
                    XCTAssertLessThanOrEqual(KeyboardEmojiImages.retainedBytes, KeyboardEmojiImages.byteLimit)
                }
            }
        }
    }

    func testEmojiRequestsCoalesceCancelAndDoNotRefillClearedCache() async throws {
        KeyboardEmojiImages.clear()
        defer { KeyboardEmojiImages.clear() }
        var cancelledCalls = 0
        let cancelled = KeyboardEmojiImages.request("👩🏻‍❤️‍👨🏿", scale: 3) { _ in cancelledCalls += 1 }
        let ready = expectation(description: "Another subscriber receives the shared decode")
        var delivered: UIImage?
        KeyboardEmojiImages.request("👩🏻‍❤️‍👨🏿", scale: 3) { image in delivered = image; ready.fulfill() }
        KeyboardEmojiImages.cancel(cancelled)
        await fulfillment(of: [ready], timeout: 3)
        XCTAssertNotNil(delivered)
        XCTAssertTrue(delivered === KeyboardEmojiImages.cachedImage("👩🏻‍❤️‍👨🏿", scale: 3))
        XCTAssertEqual(cancelledCalls, 0)
        KeyboardEmojiImages.clear()
        // No run-loop yield until cancellation: includes a running job and
        // queued speculative jobs from a cold rapid change of direction.
        for item in KeyboardSymbolCatalog.emojiGroups[0].items.prefix(100) {
            KeyboardEmojiImages.request(item.text, scale: 3)
        }
        XCTAssertLessThanOrEqual(KeyboardEmojiImages.pendingCount, KeyboardEmojiImages.prefetchLimit)
        KeyboardEmojiImages.clear()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(KeyboardEmojiImages.pendingCount, 0)
        XCTAssertEqual(KeyboardEmojiImages.retainedBytes, 0, "Old work cannot refill cleared cache")
        let recovered = await KeyboardEmojiImages.image("😀", scale: 3)
        XCTAssertNotNil(recovered, "A new generation recovers normally")
    }

    func testRapidEmojiReuseKeepsImagesMatchedToCurrentItems() async throws {
        KeyboardEmojiImages.clear()
        let panel = KeyboardSymbolPanel(frame: CGRect(x: 0, y: 0, width: 440, height: 350))
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIViewController(); window.makeKeyAndVisible()
        window.rootViewController?.view.addSubview(panel)
        defer { window.isHidden = true; KeyboardEmojiImages.clear() }
        for group in KeyboardSymbolCatalog.emojiGroups {
            _ = await withCheckedContinuation { continuation in
                KeyboardEmojiAvailability.load(group) { continuation.resume(returning: $0) }
            }
        }
        panel.layoutIfNeeded()
        let grid = try XCTUnwrap(descendants(panel).compactMap { $0 as? UICollectionView }.first)
        for index in [1, 5, 2, 6, 3, 7, 0] {
            try button("vime.symbols.category.\(index)", in: panel).sendActions(for: .touchUpInside)
            panel.layoutIfNeeded(); grid.layoutIfNeeded()
        }
        // Clearing in-flight work must not strand cell request handles or
        // turn cancelled jobs into native-glyph fallbacks on reopening.
        panel.applyTheme(); KeyboardEmojiImages.clear()
        panel.isHidden = true; panel.isHidden = false
        let deadline = Date().addingTimeInterval(3)
        while grid.visibleCells.contains(where: { descendants($0).compactMap { $0 as? UIImageView }.first?.image == nil }) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        for cell in grid.visibleCells {
            let identifier = try XCTUnwrap(cell.accessibilityIdentifier)
            let text = String(identifier.dropFirst("vime.symbol.".count))
            let image = try XCTUnwrap(descendants(cell).compactMap { $0 as? UIImageView }.first?.image)
            let prepared = await KeyboardEmojiImages.image(text, scale: window.screen.scale)
            let expected = try XCTUnwrap(prepared)
            XCTAssertEqual(image.cgImage?.dataProvider?.data as Data?, expected.cgImage?.dataProvider?.data as Data?, "A reused cell never receives its previous emoji")
        }
    }

    func testColdEmojiCategoryJumpsAreReadyInTheDisplayingTurn() async throws {
        let panel = KeyboardSymbolPanel(frame: CGRect(x: 0, y: 0, width: 440, height: 350))
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIViewController(); window.makeKeyAndVisible()
        window.rootViewController?.view.addSubview(panel)
        defer { window.isHidden = true; KeyboardEmojiImages.clear() }
        for group in KeyboardSymbolCatalog.emojiGroups {
            _ = await withCheckedContinuation { continuation in
                KeyboardEmojiAvailability.load(group) { continuation.resume(returning: $0) }
            }
        }
        panel.layoutIfNeeded()
        let grid = try XCTUnwrap(descendants(panel).compactMap { $0 as? UICollectionView }.first)
        // No sleeps or main-queue drain between movement and inspection. Jump
        // beyond the lookahead, then reverse immediately with a cold cache.
        for index in [5, 1, 6, 2, 7, 0] {
            KeyboardEmojiImages.clear()
            try button("vime.symbols.category.\(index)", in: panel).sendActions(for: .touchUpInside)
            panel.layoutIfNeeded(); grid.layoutIfNeeded()
            let paths = grid.indexPathsForVisibleItems
            XCTAssertFalse(paths.isEmpty)
            for path in paths {
                let cell = try XCTUnwrap(grid.cellForItem(at: path))
                let image = try XCTUnwrap(descendants(cell).compactMap { $0 as? UIImageView }.first)
                XCTAssertNotNil(image.image, "Ready before display, without asynchronous delivery: \(path)")
                XCTAssertTrue(try XCTUnwrap(descendants(cell).compactMap { $0 as? UILabel }.first).isHidden)
            }
        }
    }

    func testEmojiDecoderContinuesWhileMainThreadIsBusyWithBoundedDeliveries() async throws {
        _ = await KeyboardEmojiImages.image("😀", scale: 3)
        KeyboardEmojiImages.clear()
        KeyboardPerformance.configure(enabled: true, reset: true)
        defer { KeyboardPerformance.configure(enabled: false); KeyboardEmojiImages.clear() }
        for item in KeyboardSymbolCatalog.emojiGroups[0].items.prefix(80) {
            KeyboardEmojiImages.request(item.text, scale: 3)
        }
        // Simulate gesture/layout work without servicing main-thread delivery.
        // The former implementation could prepare only one image in this gap.
        func busyMainThread() { Thread.sleep(forTimeInterval: 0.05) }
        busyMainThread()
        let decoded = KeyboardPerformance.takeWindowReport()["emojiDecode"]?["windowCount"] ?? 0
        XCTAssertGreaterThan(decoded, 4, "Background throughput must not depend on a main-thread round trip per glyph")
        XCTAssertLessThanOrEqual(decoded, 24, "Completed images awaiting delivery have a hard bound")
        let alreadyCached = KeyboardSymbolCatalog.emojiGroups[0].items.prefix(80).filter {
            KeyboardEmojiImages.cachedImage($0.text, scale: 3) != nil
        }.count
        XCTAssertGreaterThan(alreadyCached, 4, "Prepared pixels are readable before any main-thread delivery")
        KeyboardEmojiImages.clear()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(KeyboardEmojiImages.pendingCount, 0)
        XCTAssertEqual(KeyboardEmojiImages.retainedBytes, 0)
    }

    func testVisibleEmojiBypassesSaturatedPreparationQueue() throws {
        KeyboardEmojiImages.clear()
        defer { KeyboardEmojiImages.clear() }
        for item in KeyboardSymbolCatalog.emojiGroups.flatMap(\.items).prefix(KeyboardEmojiImages.pendingLimit) {
            KeyboardEmojiImages.request(item.text, scale: 3, priority: .prepared)
        }
        XCTAssertEqual(KeyboardEmojiImages.pendingCount, KeyboardEmojiImages.pendingLimit)
        let text = "👩🏽‍💻"
        XCTAssertNotNil(KeyboardEmojiImages.displayImage(text, scale: 3), "A full speculative queue cannot leave a visible cell blank")
        XCTAssertNotNil(KeyboardEmojiImages.cachedImage(text, scale: 3))
        XCTAssertLessThanOrEqual(KeyboardEmojiImages.retainedBytes, KeyboardEmojiImages.byteLimit)
    }

    func testEmojiBitmapDecoderChecksDimensionsStreamsAndAlpha() throws {
        func fixture(_ alpha: UInt8 = 255, filter: UInt8 = 0) -> Data {
            let raw: [UInt8] = [alpha, filter, 64, 0, 0]
            var destination = [UInt8](repeating: 0, count: 1024)
            let count = raw.withUnsafeBufferPointer { source in
                destination.withUnsafeMutableBufferPointer {
                    compression_encode_buffer($0.baseAddress!, $0.count, source.baseAddress!, source.count, nil, COMPRESSION_LZFSE)
                }
            }
            var header = Data([0x65, 0x6d, 0x6a, 0x31, 0, 1, 1, 0xa1, 1, 0, 1, 0, 0, 0, 0, 0])
            header.append(contentsOf: destination.prefix(count)); return header
        }
        let valid = fixture()
        let image = try XCTUnwrap(EmojiBitmapDecoder.decode(valid))
        XCTAssertEqual(image.width, 1); XCTAssertEqual(image.height, 1)
        XCTAssertEqual(try XCTUnwrap(image.dataProvider?.data) as Data, Data([32, 32, 32, 255]))
        let transparent = try XCTUnwrap(EmojiBitmapDecoder.decode(fixture(0)))
        XCTAssertEqual((try XCTUnwrap(transparent.dataProvider?.data) as Data).last, 0)
        XCTAssertNil(EmojiBitmapDecoder.decode(fixture(filter: 5)))
        for length in 0..<valid.count { XCTAssertNil(EmojiBitmapDecoder.decode(Data(valid.prefix(length)))) }
        var oversized = valid; oversized[8] = 1; oversized[9] = 2
        XCTAssertNil(EmojiBitmapDecoder.decode(oversized))
        var unknown = valid; unknown[4] = 2
        XCTAssertNil(EmojiBitmapDecoder.decode(unknown))
    }

    func testEmojiShapingAndLatestCategoryWins() async throws {
        for value in ["😀", "👩🏽‍💻", "🇯🇵", "1️⃣", "👨‍👩‍👧‍👦", "🏴", "❤️", "👍🏿", "🫱🏻‍🫲🏼", "👩🏻‍❤️‍👨🏿", "👩🏻‍🤝‍👨🏼"] {
            XCTAssertTrue(KeyboardEmojiAvailability.supports(value), value)
        }
        XCTAssertFalse(KeyboardEmojiAvailability.supports("a"))
        XCTAssertFalse(KeyboardEmojiAvailability.supports("\u{10FFFF}"))
        XCTAssertFalse(KeyboardEmojiAvailability.supports("😀😀"), "A decomposed multi-glyph sequence is not one supported emoji")
        let panel = KeyboardSymbolPanel(frame: CGRect(x: 0, y: 0, width: 440, height: 350))
        let grid = try XCTUnwrap(descendants(panel).compactMap { $0 as? UICollectionView }.first)
        try button("vime.symbols.category.1", in: panel).sendActions(for: .touchUpInside)
        panel.selectMode(.symbols)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(grid.numberOfItems(inSection: 0), KeyboardSymbolCatalog.symbols(for: .japanese)[0].items.count,
            "An old emoji availability request must never overwrite the symbol category")
        panel.selectMode(.emoji)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertGreaterThan(grid.numberOfItems(inSection: 0), 100)
    }

    func testRegionalEmojiExclusionsApplyOnlyInTheirRegion() {
        let excluded = KeyboardEmojiAvailability.excluded(in: "CN")
        XCTAssertFalse(excluded.isEmpty)
        XCTAssertTrue(KeyboardEmojiAvailability.excluded(in: "JP").isEmpty)
        XCTAssertTrue(KeyboardEmojiAvailability.excluded(in: nil).isEmpty)
        for value in excluded {
            XCTAssertTrue(KeyboardEmojiAvailability.isRegionallyHidden(value, excluded: excluded))
            XCTAssertTrue(KeyboardEmojiAvailability.isRegionallyHidden("x" + value, excluded: excluded))
            XCTAssertFalse(KeyboardEmojiAvailability.isRegionallyHidden(value, excluded: []))
        }
        XCTAssertFalse(KeyboardEmojiAvailability.isRegionallyHidden("🇯🇵", excluded: excluded))
    }

    func testEmojiCellsPreserveColorAndCompositeGlyphs() async throws {
        // Keycaps, hearts and gender signs are symbol emoji, outside the panel.
        let samples = ["😀", "🫡", "👩🏽‍💻", "🇯🇵", "👍🏿", "🫱🏻‍🫲🏼", "👩🏻‍❤️‍👨🏿", "👩🏻‍🤝‍👨🏼", "👨‍👩‍👧‍👦", "🚶‍➡️", "🧑🏽‍🦯‍➡️"]
        let panel = KeyboardSymbolPanel(frame: CGRect(x: 0, y: 0, width: 440, height: 350))
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIViewController(); window.makeKeyAndVisible()
        window.rootViewController?.view.addSubview(panel)
        defer { window.isHidden = true }
        let grid = try XCTUnwrap(descendants(panel).compactMap { $0 as? UICollectionView }.first)
        let font = CTFontCreateWithName("AppleColorEmoji" as CFString, 29, nil)
        func reference(_ text: String) -> UIImage {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text,
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font, .foregroundColor: KeyboardPalette.text]))
            return UIGraphicsImageRenderer(size: CGSize(width: 36, height: 36)).image { renderer in
                let context = renderer.cgContext, ink = CTLineGetImageBounds(line, renderer.cgContext)
                guard !ink.isEmpty else { return }
                let scale = min(1, min(34 / ink.width, 34 / ink.height))
                context.translateBy(x: 18, y: 18); context.scaleBy(x: scale, y: -scale)
                context.textPosition = CGPoint(x: -ink.midX, y: -ink.midY)
                CTLineDraw(line, context)
            }
        }
        func pixels(_ image: UIImage) throws -> [UInt8] {
            let image = try XCTUnwrap(image.cgImage)
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            try bytes.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            return bytes
        }
        // UIKit centers a typographic line; the reference centers ink. Compare
        // the actual colored shape after removing that intentional translation.
        func normalizedInk(_ image: UIImage) throws -> UIImage {
            let cg = try XCTUnwrap(image.cgImage), bytes = try pixels(image)
            var minX = cg.width, minY = cg.height, maxX = -1, maxY = -1
            for y in 0..<cg.height {
                for x in 0..<cg.width where bytes[(y * cg.width + x) * 4 + 3] > 8 {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
            XCTAssertGreaterThan(maxX, minX, "Emoji must contain visible ink")
            XCTAssertGreaterThan(minX, 0, "Keep the complete glyph inside the cell")
            XCTAssertGreaterThan(minY, 0)
            XCTAssertLessThan(maxX, cg.width - 1)
            XCTAssertLessThan(maxY, cg.height - 1)
            // The bitmap CGContext above has a bottom-left origin; CGImage's
            // cropping coordinates start at the top left.
            let cropped = try XCTUnwrap(cg.cropping(to: CGRect(x: minX, y: cg.height - maxY - 1,
                width: maxX - minX + 1, height: maxY - minY + 1)))
            let factor = min(32 / CGFloat(cropped.width), 32 / CGFloat(cropped.height))
            let size = CGSize(width: CGFloat(cropped.width) * factor, height: CGFloat(cropped.height) * factor)
            return UIGraphicsImageRenderer(size: CGSize(width: 36, height: 36)).image { _ in
                UIImage(cgImage: cropped).draw(in: CGRect(x: (36 - size.width) / 2, y: (36 - size.height) / 2,
                    width: size.width, height: size.height))
            }
        }
        var images = [UIImage]()
        for sample in samples {
            let groupIndex = try XCTUnwrap(KeyboardSymbolCatalog.emojiGroups.firstIndex { $0.items.contains { $0.text == sample } })
            let items = await withCheckedContinuation { continuation in
                KeyboardEmojiAvailability.load(KeyboardSymbolCatalog.emojiGroups[groupIndex]) { continuation.resume(returning: $0) }
            }
            try button("vime.symbols.category.\(groupIndex)", in: panel).sendActions(for: .touchUpInside)
            panel.layoutIfNeeded()
            // Toned forms fold into their emoji's key, which shows the chosen tone.
            let folded = KeyboardEmojiTones.fold(items).items
            let keyIndex = try XCTUnwrap(folded.firstIndex { KeyboardEmojiTones.base(of: $0.text) == KeyboardEmojiTones.base(of: sample) })
            let key = folded[keyIndex].text
            if key != sample { panel.emojiTones[key] = sample }
            let path = IndexPath(item: keyIndex, section: groupIndex)
            grid.scrollToItem(at: path, at: .left, animated: false); grid.layoutIfNeeded()
            let deadline = Date().addingTimeInterval(2)
            while grid.cellForItem(at: path)?.contentView.subviews.compactMap({ $0 as? UIImageView }).first?.image == nil && Date() < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            let cell = try XCTUnwrap(grid.cellForItem(at: path))
            XCTAssertNotNil(cell.contentView.subviews.compactMap { $0 as? UILabel }.first)
            XCTAssertEqual(cell.accessibilityIdentifier, "vime.symbol.\(key)")
            XCTAssertEqual(cell.accessibilityLabel, sample)
            var selected: String?
            panel.onSelect = { selected = $0 }; panel.collectionView(grid, didSelectItemAt: path)
            XCTAssertEqual(selected, sample, "Insert the complete skin-tone/ZWJ sequence")
            let expected = try normalizedInk(reference(sample))
            let decoded = try XCTUnwrap(cell.contentView.subviews.compactMap { $0 as? UIImageView }.first?.image, sample)
            let actual = try normalizedInk(decoded)
            let a = try pixels(actual), b = try pixels(expected)
            let opaque = stride(from: 3, to: a.count, by: 4).filter { a[$0] > 32 }.count
            XCTAssertGreaterThan(opaque, 100, "Missing emoji ink: \(sample)")
            let error = zip(a, b).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(a.count)
            print("VIME_EMOJI_RASTER sample=\(sample) mean_pixel_error=\(error) ink_pixels=\(opaque)")
            // Native text and bitmap drawing can use different font strikes
            // and antialiasing. Verify coverage and color rather than exact
            // pixels; the gallery also exposes misplaced composite overlays.
            let referenceOpaque = stride(from: 3, to: b.count, by: 4).filter { b[$0] > 32 }.count
            let coverage = Double(opaque) / Double(referenceOpaque)
            XCTAssertGreaterThan(coverage, 0.8, "A composite glyph must not lose an overlay: \(sample)")
            XCTAssertLessThan(coverage, 1.2)
            func meanColor(_ bytes: [UInt8], channel: Int) -> Double {
                let pixels = stride(from: 0, to: bytes.count, by: 4).filter { bytes[$0 + 3] > 32 }
                return pixels.reduce(0.0) { $0 + Double(bytes[$1 + channel]) } / Double(pixels.count)
            }
            for channel in 0..<3 {
                XCTAssertLessThan(abs(meanColor(a, channel: channel) - meanColor(b, channel: channel)), 12,
                    "Preserve emoji colors, including mixed skin tones: \(sample)")
            }
            images += [expected, actual]
        }
        let gallery = UIGraphicsImageRenderer(size: CGSize(width: CGFloat(samples.count) * 72, height: 144)).image { renderer in
            UIColor.white.setFill(); renderer.fill(CGRect(x: 0, y: 0, width: samples.count * 72, height: 144))
            for (index, image) in images.enumerated() {
                image.draw(in: CGRect(x: (index / 2) * 72 + 18, y: (index % 2) * 72 + 18, width: 36, height: 36))
            }
        }
        let attachment = XCTAttachment(image: gallery)
        attachment.name = "emoji-reference-top-current-bottom"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testCompleteEmojiCatalogCanLoadEveryCategory() async throws {
        var rows: [[String: Any]] = []
        for group in KeyboardSymbolCatalog.emojiGroups {
            let started = ProcessInfo.processInfo.systemUptime
            let available = await withCheckedContinuation { continuation in
                KeyboardEmojiAvailability.load(group) { continuation.resume(returning: $0) }
            }
            XCTAssertFalse(available.isEmpty, group.name)
            XCTAssertEqual(Set(available.map(\.text)).count, available.count)
            let supported = Set(available.map(\.text))
            rows.append(["group": group.name, "catalogCount": group.items.count,
                "availableCount": available.count,
                "backgroundLoadMs": (ProcessInfo.processInfo.systemUptime - started) * 1000,
                "unavailable": group.items.filter { !supported.contains($0.text) }.map(\.name)])
        }
        let report: [String: Any] = ["os": UIDevice.current.systemVersion,
            "version": KeyboardSymbolCatalog.emoji.version, "groups": rows]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "emoji-native-coverage"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testSoftWrappedTextMovesVerticallyWithoutNewlines() async throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        let value = String(repeating: "这是自动折行的日语与Emoji👩🏽‍💻文字。", count: 6)
        text.frame.size.width = 180; text.font = .systemFont(ofSize: 17)
        let start = value.prefix(45).utf16.count
        text.text = value; text.selectedRange = NSRange(location: start, length: 0)
        text.layoutManager.ensureLayout(for: text.textContainer)
        let space = try point("vime.key.space", in: surface)
        surface.beginPress(id: 1, at: space)
        try await Task.sleep(for: .milliseconds(400))
        let up = CGPoint(x: space.x, y: space.y - 24 * surface.scale)
        surface.movePress(id: 1, to: up); surface.endPress(id: 1, at: up)
        XCTAssertLessThan(text.selectedRange.location, start)
        XCTAssertEqual(text.text, value)

        let layout = KeyboardProxyCursorLayout()
        let ns = value as NSString
        layout.beginGesture(before: ns.substring(to: start), after: ns.substring(from: start), width: 180)
        let offset = layout.moveInGesture(horizontal: 0, vertical: -1)
        XCTAssertLessThan(offset, 0, "A soft wrap must not resolve to the old zero offset")
        let moved = start + offset
        let back = layout.moveInGesture(horizontal: 0, vertical: 1)
        XCTAssertGreaterThan(back, 0)
        XCTAssertEqual(moved + back, start, "Keep the horizontal column across wrapped lines")
        // A host may expose no after-context, even after moving up. Preserve
        // this gesture's original text so downward movement can retrace it.
        layout.beginGesture(before: ns.substring(to: start), after: "", width: 180)
        let gestureUp = layout.moveInGesture(horizontal: 0, vertical: -1)
        XCTAssertLessThan(gestureUp, 0)
        let gestureDown = layout.moveInGesture(horizontal: 0, vertical: 1)
        XCTAssertEqual(gestureUp + gestureDown, 0)
    }

    func testKeyCornerRadiusPreferenceRoundsTheKeys() throws {
        let suite = "VimeKeyCornerRadius." + UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let preferences = KeyboardPreferences(defaults: UserDefaults(suiteName: suite)!)
        defer { KeyboardKey.baseCornerRadius = CGFloat(KeyboardPreferences.defaultKeyCornerRadius) }
        XCTAssertEqual(preferences.keyCornerRadius, KeyboardPreferences.defaultKeyCornerRadius)
        preferences.keyCornerRadius = 99
        XCTAssertEqual(preferences.keyCornerRadius, KeyboardPreferences.keyCornerRadiusRange.upperBound)
        preferences.keyCornerRadius = .nan
        XCTAssertEqual(preferences.keyCornerRadius, KeyboardPreferences.defaultKeyCornerRadius)

        preferences.keyCornerRadius = 12
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: KeyboardSession(), preferences: preferences)
        keyboard.frame.size.height = keyboard.preferredHeight(for: 440); keyboard.layoutIfNeeded()
        let q = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.key.q" })
        XCTAssertEqual(q.layer.cornerRadius, 12, accuracy: 0.01)
        preferences.keyCornerRadius = 2
        keyboard.reloadPreferences(); keyboard.layoutIfNeeded()
        XCTAssertEqual(q.layer.cornerRadius, 2, accuracy: 0.01, "a new radius applies without rebuilding the keys")
    }

    func testHeightDragAndSharedPreferenceReachExtension() throws {
        let preferences = KeyboardPreferences()
        let old = preferences.heightFactor
        defer { preferences.heightFactor = old }
        let adjustment = KeyboardHeightAdjustmentView(frame: CGRect(x: 0, y: 0, width: 440, height: 540))
        adjustment.factor = 1; adjustment.layoutIfNeeded()
        let baseline = adjustment.keyboard.preferredHeight(for: 440)
        adjustment.beginAdjustment(); adjustment.adjust(translationY: -45); adjustment.layoutIfNeeded()
        XCTAssertGreaterThan(adjustment.keyboard.preferredHeight(for: 440), baseline)
        adjustment.keyboard.layoutIfNeeded()
        let surface = try XCTUnwrap(descendants(adjustment.keyboard).compactMap { $0 as? KeyboardTouchSurface }.first)
        let q = try XCTUnwrap(surface.regions.first { $0.key.accessibilityIdentifier == "vime.key.q" })
        XCTAssertNotNil(surface.resolvedKey(at: CGPoint(x: q.cell.maxX, y: q.body.midY)))
        attachAppearance(adjustment, name: "height-drag-preview")
        preferences.heightFactor = Double(adjustment.factor)
        XCTAssertNotNil(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup))
        let group = try XCTUnwrap(UserDefaults(suiteName: KeyboardPreferences.appGroup))
        XCTAssertEqual(group.double(forKey: "vime.heightFactor"), Double(adjustment.factor), accuracy: 0.0001)
        let controller = KeyboardViewController()
        controller.loadViewIfNeeded(); controller.viewWillAppear(false)
        let extensionKeyboard = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? KeyboardView }.first)
        XCTAssertEqual(extensionKeyboard.heightFactor, adjustment.factor, accuracy: 0.0001)
        controller.viewWillDisappear(false)
        adjustment.beginAdjustment(); adjustment.adjust(translationY: 10000)
        XCTAssertEqual(Double(adjustment.factor), KeyboardPreferences.heightRange.lowerBound)
        // VoiceOver steps the grip by 5 points, within the range.
        adjustment.factor = 1
        adjustment.step(up: true)
        XCTAssertEqual(Double(adjustment.factor), 1.05, accuracy: 0.0001)
        let grip = try XCTUnwrap(descendants(adjustment).first { $0.accessibilityIdentifier == "vime.height.grip" })
        XCTAssertTrue(grip.accessibilityTraits.contains(.adjustable))
        XCTAssertEqual(grip.accessibilityValue, "105%")
        grip.accessibilityDecrement()
        XCTAssertEqual(Double(adjustment.factor), 1, accuracy: 0.0001)
        for _ in 0..<40 { adjustment.step(up: true) }
        XCTAssertEqual(Double(adjustment.factor), KeyboardPreferences.heightRange.upperBound, accuracy: 0.0001)
    }

    func testThemeChoicePersistsAndAppliesToExistingKeys() throws {
        let old = KeyboardPreferences().theme
        defer { KeyboardPreferences().theme = old; KeyboardPalette.theme = old }
        let (keyboard, surface, _, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        let settings = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityLabel == "键盘设置" } as? UIButton)
        settings.sendActions(for: .touchUpInside); keyboard.layoutIfNeeded()
        XCTAssertNotNil(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.setting.numbers" })
        for id in ["theme", "ranking", "suggestions", "prolonged", "previews"] {
            XCTAssertNil(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.setting.\(id)" })
        }
        // The containing app writes the same preferences; existing keys should
        // adopt the new theme on keyboard re-entry.
        KeyboardPreferences().theme = .midnight
        keyboard.reloadPreferences()
        XCTAssertEqual(KeyboardPreferences().theme, .midnight)
        XCTAssertEqual(keyboard.overrideUserInterfaceStyle, .dark)
        XCTAssertEqual(surface.regions.first?.key.titleColor(for: .normal), .white)
        try button("vime.panel.close", in: keyboard).sendActions(for: .touchUpInside)
        XCTAssertFalse(surface.isHidden)
        attachAppearance(keyboard, name: "midnight-keyboard")
    }

    /// Mean brightness of the opaque pixels of `image`, 0 (black) to 1 (white).
    private func inkBrightness(_ image: UIImage) throws -> Double {
        let cg = try XCTUnwrap(image.cgImage)
        var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: cg.width, height: cg.height,
                bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        }
        var sum = 0.0, count = 0.0
        for i in stride(from: 0, to: bytes.count, by: 4) where bytes[i + 3] > 200 {
            sum += (Double(bytes[i]) + Double(bytes[i + 1]) + Double(bytes[i + 2])) / 3 / Double(bytes[i + 3])
            count += 1
        }
        return count > 0 ? sum / count : 0
    }

    func testTheLanguageKeyIsDrawnInTheKeyboardsInkWhateverRebuildsIt() throws {
        let old = KeyboardPreferences().theme, oldSkin = KeyboardPreferences().customSkinID
        defer {
            KeyboardPreferences().theme = old; KeyboardPalette.theme = old
            KeyboardPreferences().customSkinID = oldSkin; KeyboardPalette.skin = nil
        }
        let (keyboard, _, _, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        window.overrideUserInterfaceStyle = .light
        KeyboardPreferences().theme = .midnight
        keyboard.reloadPreferences()
        // A rebuild outside UIKit's trait updates (a new field, a layout
        // change) runs under whatever trait collection is current.
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent { keyboard.rebuildKeys() }
        XCTAssertGreaterThan(try inkBrightness(XCTUnwrap(button("vime.key.language", in: keyboard).image(for: .normal))), 0.6,
                             "white ink on Midnight's dark keys")

        // A skin with dark keys and light ink in a light system: no trait
        // changes, so the theme change itself redraws the key.
        var document = KeyboardSkinDocument()
        document.palette.key = "#202020"; document.palette.utility = "#202020"; document.palette.text = "#F0F0F0"
        let store = KeyboardSkinStore()
        try store.save(document)
        defer { try? store.remove(document.id) }
        KeyboardPreferences().customSkinID = document.id
        KeyboardPreferences().theme = .custom
        keyboard.reloadPreferences()
        XCTAssertGreaterThan(try inkBrightness(XCTUnwrap(button("vime.key.language", in: keyboard).image(for: .normal))), 0.6,
                             "the skin's light ink")
        // Hints and toolbar glyphs fade the skin's ink rather than take the system's gray.
        let mode = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "切换平假名和片假名" })
        var white: CGFloat = 0, alpha: CGFloat = 0
        try XCTUnwrap(mode.titleColor(for: .normal)).resolvedColor(with: keyboard.traitCollection).getWhite(&white, alpha: &alpha)
        XCTAssertGreaterThan(white, 0.9)
        XCTAssertEqual(alpha, 0.6, accuracy: 0.01)
        XCTAssertEqual(keyboard.traitCollection.userInterfaceStyle, .dark,
                       "system controls on the skin follow its light ink, not the light system")
        KeyboardPreferences().theme = .system
        keyboard.reloadPreferences()
        XCTAssertEqual(keyboard.traitCollection.userInterfaceStyle, .light, "themes follow the system again")
        XCTAssertLessThan(try inkBrightness(XCTUnwrap(button("vime.key.language", in: keyboard).image(for: .normal))), 0.4,
                          "the system theme in light mode: dark ink")
        XCTAssertEqual(mode.titleColor(for: .normal), .secondaryLabel, "themes keep the system's secondary ink")
    }

    func testEnglishHitCorrectionLeavesAddressesAndUncorrectedFieldsAlone() throws {
        let (keyboard, _, _, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        try button("vime.key.language", in: keyboard).sendActions(for: .touchUpInside)
        keyboard.leftContextProvider = { "th" }
        guard keyboard.hitCorrectionPrior(held: "") != nil else { throw XCTSkip("English spelling data not loaded") }
        keyboard.keyboardType = .emailAddress
        XCTAssertNil(keyboard.hitCorrectionPrior(held: ""), "An address is typed as tapped")
        keyboard.keyboardType = .default
        keyboard.autocorrectionType = .no
        XCTAssertNil(keyboard.hitCorrectionPrior(held: ""))
        keyboard.autocorrectionType = .default
        XCTAssertNotNil(keyboard.hitCorrectionPrior(held: ""))
    }

    func testAnAddressFieldRebuildsTheKeysOnce() throws {
        let (keyboard, _, _, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        XCTAssertFalse(keyboard.session.inputTraits.isEnglish)
        // One rebuild's worth of grid invalidations, from a single type change.
        var generation = keyboard.keyGridGeneration
        keyboard.rebuildKeys()
        let oneRebuild = keyboard.keyGridGeneration - generation
        XCTAssertGreaterThan(oneRebuild, 0)
        generation = keyboard.keyGridGeneration
        keyboard.setField(keyboardType: .twitter, textContentType: .name)
        XCTAssertEqual(keyboard.keyGridGeneration, generation, "Another ordinary field keeps its keys")
        keyboard.setField(keyboardType: .default, textContentType: nil)
        generation = keyboard.keyGridGeneration
        keyboard.setField(keyboardType: .emailAddress, textContentType: .emailAddress)
        XCTAssertEqual(keyboard.keyGridGeneration - generation, oneRebuild, "Both types change, one rebuild")
        XCTAssertTrue(keyboard.session.inputTraits.isEnglish, "An address field still switches to English")
        keyboard.setField(keyboardType: .default, textContentType: nil)
        XCTAssertFalse(keyboard.session.inputTraits.isEnglish, "And back on leaving it")
        generation = keyboard.keyGridGeneration
        keyboard.setField(keyboardType: .URL, textContentType: nil)
        keyboard.setField(keyboardType: .emailAddress, textContentType: nil)
        XCTAssertEqual(keyboard.keyGridGeneration - generation, 2 * oneRebuild, "Into a URL field, then email's own @ key")
        keyboard.setField(keyboardType: .default, textContentType: nil)
        let unchanged = keyboard.keyGridGeneration
        keyboard.setField(keyboardType: .default, textContentType: nil)
        XCTAssertEqual(keyboard.keyGridGeneration, unchanged)
    }

    func testSettingsChangedTogetherRebuildTheKeysOnce() throws {
        let preferences = KeyboardPreferences()
        let old = (preferences.keyLayout, preferences.nineKeyNumbers, preferences.koreanInputEnabled)
        defer { preferences.keyLayout = old.0; preferences.nineKeyNumbers = old.1; preferences.koreanInputEnabled = old.2 }
        let (keyboard, _, _, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        var generation = keyboard.keyGridGeneration
        preferences.nineKeyNumbers.toggle(); keyboard.reloadPreferences()
        let oneRebuild = keyboard.keyGridGeneration - generation
        XCTAssertGreaterThan(oneRebuild, 0)
        generation = keyboard.keyGridGeneration
        var layout = preferences.keyLayout; layout.swipeSymbols["q"] = "Q1"
        preferences.keyLayout = layout
        preferences.koreanInputEnabled.toggle()
        keyboard.reloadPreferences()
        XCTAssertEqual(keyboard.keyGridGeneration - generation, oneRebuild)
    }

    func testVoiceOverNamesTheSpaceByWhatItDoes() throws {
        let (keyboard, _, _, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        try button("vime.key.language", in: keyboard).sendActions(for: .touchUpInside)
        XCTAssertTrue(keyboard.session.inputTraits.isEnglish)
        XCTAssertEqual(try button("vime.key.space", in: keyboard).accessibilityLabel, "空格", "An English space converts nothing")
        let numbers = try XCTUnwrap(descendants(keyboard).first { ($0 as? UIButton)?.title(for: .normal) == "123" } as? UIButton)
        XCTAssertEqual(numbers.accessibilityLabel, "数字", "Not read as one hundred twenty-three")
        numbers.sendActions(for: .touchUpInside)
        func titled(_ title: String) throws -> UIButton {
            try XCTUnwrap(descendants(keyboard).first { ($0 as? UIButton)?.title(for: .normal) == title } as? UIButton)
        }
        XCTAssertEqual(try titled("ABC").accessibilityLabel, "字母", "The number pad's way back")
        try titled("ABC").sendActions(for: .touchUpInside)
        let nineKey = KeyboardPreferences().nineKeyNumbers
        defer { KeyboardPreferences().nineKeyNumbers = nineKey }
        KeyboardPreferences().nineKeyNumbers = false
        keyboard.reloadPreferences()
        try titled("123").sendActions(for: .touchUpInside)
        XCTAssertEqual(try titled("ABC").accessibilityLabel, "字母")
        try titled("#+=").sendActions(for: .touchUpInside)
        XCTAssertEqual(try titled("123").accessibilityLabel, "数字", "The symbols page's way back to the numbers")
        try titled("ABC").sendActions(for: .touchUpInside)
        try button("vime.key.language", in: keyboard).sendActions(for: .touchUpInside)
        XCTAssertEqual(try button("vime.key.space", in: keyboard).accessibilityLabel, "空格，转换候选")
        keyboard.returnKeyType = .send
        keyboard.refresh()
        XCTAssertEqual(try button("vime.key.return", in: keyboard).accessibilityLabel, "发送", "Read as what it does, not 换行")
        try button("vime.key.a", in: keyboard).sendActions(for: .touchUpInside)
        let returnKey = try button("vime.key.return", in: keyboard)
        XCTAssertEqual(returnKey.accessibilityLabel, returnKey.title(for: .normal), "While composing too")
        keyboard.resetComposition()
        keyboard.returnKeyType = .default
    }

    func testDoubleTapShiftLocksCapitalsUntilTappedAgain() throws {
        let (keyboard, _, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        func tap(_ id: String) throws { try button(id, in: keyboard).sendActions(for: .touchUpInside) }
        try tap("vime.key.language")
        try tap("vime.key.shift"); try tap("vime.key.a"); try tap("vime.key.b")
        XCTAssertEqual(text.text, "Ab", "A single shift capitalizes one letter")
        try tap("vime.key.shift")
        XCTAssertTrue(keyboard.shifted && !keyboard.capsLocked, "A letter between two quick Shift taps does not lock")
        try tap("vime.key.shift")
        XCTAssertTrue(keyboard.capsLocked)
        XCTAssertEqual(try button("vime.key.shift", in: keyboard).image(for: .normal), UIImage(systemName: "capslock.fill"))
        try tap("vime.key.c"); try tap("vime.key.d")
        XCTAssertEqual(text.text, "AbCD", "Caps lock keeps capitals after each letter")
        try tap("vime.key.shift"); try tap("vime.key.e")
        XCTAssertFalse(keyboard.capsLocked)
        XCTAssertEqual(text.text, "AbCDe")

        // The second release may come well after the first, as in a relaxed
        // double tap; two separate taps still just toggle.
        keyboard.lastShiftTap = 0
        keyboard.shift(at: 100); keyboard.shift(at: 100.4)
        XCTAssertTrue(keyboard.capsLocked)
        keyboard.shift(at: 101)
        XCTAssertFalse(keyboard.capsLocked || keyboard.shifted)
        keyboard.shift(at: 200); keyboard.shift(at: 200.6)
        XCTAssertFalse(keyboard.capsLocked || keyboard.shifted)
    }

    func testEnglishKeycapsReadLowercaseUntilShift() throws {
        let (keyboard, _, _, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        func title(_ id: String) throws -> String? { try button(id, in: keyboard).title(for: .normal) }
        XCTAssertEqual(try title("vime.key.q"), "Q", "Chinese keycaps stay capitals")
        try button("vime.key.language", in: keyboard).sendActions(for: .touchUpInside)
        XCTAssertEqual(try title("vime.key.q"), "q", "English reads lowercase, as Apple's keyboard does")
        try button("vime.key.shift", in: keyboard).sendActions(for: .touchUpInside)
        XCTAssertEqual(try title("vime.key.q"), "Q")
        try button("vime.key.q", in: keyboard).sendActions(for: .touchUpInside)
        XCTAssertEqual(try title("vime.key.q"), "q", "Shift goes with the letter it capitalized")
        try button("vime.key.language", in: keyboard).sendActions(for: .touchUpInside)
        XCTAssertEqual(try title("vime.key.q"), "Q")
    }

    func testEnglishAutoCapitalizationAndDoubleSpacePeriodAreOptIn() throws {
        let (keyboard, _, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        let preferences = keyboard.preferences
        let old = (preferences.autoCapitalize, preferences.doubleSpacePeriod)
        defer { preferences.autoCapitalize = old.0; preferences.doubleSpacePeriod = old.1; keyboard.reloadPreferences() }
        keyboard.leftContextProvider = { text.text }
        func tap(_ id: String) throws { try button(id, in: keyboard).sendActions(for: .touchUpInside) }
        preferences.autoCapitalize = false; preferences.doubleSpacePeriod = false
        keyboard.reloadPreferences()
        try tap("vime.key.language")
        try tap("vime.key.a")
        keyboard.space(at: 10); keyboard.space(at: 10.2)
        XCTAssertEqual(text.text, "a  ", "Both options stay off by default")

        text.text = ""
        preferences.autoCapitalize = true; preferences.doubleSpacePeriod = true
        keyboard.reloadPreferences()
        keyboard.hostContextDidChange()
        XCTAssertTrue(keyboard.shifted, "An empty field starts a sentence")
        try tap("vime.key.h"); try tap("vime.key.i")
        keyboard.space(at: 20); keyboard.space(at: 20.3)
        XCTAssertEqual(text.text, "Hi. ")
        XCTAssertTrue(keyboard.shifted, "The period starts a new sentence")
        try tap("vime.key.o"); try tap("vime.key.k")
        keyboard.space(at: 30); keyboard.space(at: 31)
        XCTAssertEqual(text.text, "Hi. Ok  ", "Slow spaces stay spaces")
        text.text = "(see)"; keyboard.space(at: 40); keyboard.space(at: 40.3)
        XCTAssertEqual(text.text, "(see). ", "A closing bracket after the word takes the period too")

        keyboard.autocapitalizationType = .none
        text.text = ""; keyboard.hostContextDidChange()
        XCTAssertFalse(keyboard.shifted, "Fields without capitalization stay lowercase")
        XCTAssertTrue(KeyboardView.capitalizes(after: "one ", type: .words))
        XCTAssertFalse(KeyboardView.capitalizes(after: "one", type: .words))
        XCTAssertTrue(KeyboardView.capitalizes(after: "Done!\n", type: .sentences))
        XCTAssertFalse(KeyboardView.capitalizes(after: "e.g, ", type: .sentences))
        XCTAssertTrue(KeyboardView.capitalizes(after: "\"Stop!\" ", type: .sentences), "A closing quote keeps the sentence end")
        XCTAssertTrue(KeyboardView.capitalizes(after: "(Done.) ", type: .sentences))
        XCTAssertTrue(KeyboardView.capitalizes(after: "好的。 ", type: .sentences))
        XCTAssertFalse(KeyboardView.capitalizes(after: "\"stop\" ", type: .sentences))
    }

    func testEnglishContractionsAreFixedOnSpaceAndUndoneByDelete() throws {
        XCTAssertEqual(EnglishContractions.fix("dont"), "don't")
        XCTAssertEqual(EnglishContractions.fix("Dont"), "Don't")
        XCTAssertEqual(EnglishContractions.fix("DONT"), "DON'T")
        XCTAssertEqual(EnglishContractions.fix("im"), "I'm")
        XCTAssertEqual(EnglishContractions.fix("i"), "I")
        XCTAssertNil(EnglishContractions.fix("I"))
        XCTAssertNil(EnglishContractions.fix("cant"), "A word in its own right stays")
        XCTAssertNil(EnglishContractions.fix("well"))

        let (keyboard, _, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        let preferences = keyboard.preferences
        let old = preferences.englishContractions
        defer { preferences.englishContractions = old; keyboard.reloadPreferences() }
        keyboard.leftContextProvider = { text.text }
        func delete() throws {
            let key = try button("vime.key.delete", in: keyboard)
            key.sendActions(for: .touchDown); key.sendActions(for: .touchUpInside)
        }
        func type(_ word: String) throws {
            for letter in word { try button("vime.key." + String(letter), in: keyboard).sendActions(for: .touchUpInside) }
        }
        try button("vime.key.language", in: keyboard).sendActions(for: .touchUpInside)
        preferences.englishContractions = false; keyboard.reloadPreferences()
        try type("dont"); keyboard.space(at: 10)
        XCTAssertEqual(text.text, "dont ", "Off by default")

        text.text = ""
        preferences.englishContractions = true; keyboard.reloadPreferences()
        try type("i"); keyboard.space(at: 20)
        try type("dont"); keyboard.space(at: 30)
        try type("know"); keyboard.space(at: 40)
        XCTAssertEqual(text.text, "I don't know ")
        try type("im"); keyboard.space(at: 50)
        XCTAssertEqual(text.text, "I don't know I'm ")
        try delete()
        XCTAssertEqual(text.text, "I don't know im", "A delete right after puts the typed word back")
        keyboard.space(at: 52)
        XCTAssertEqual(text.text, "I don't know im ", "Space keeps the word the delete put back")
        try delete()
        XCTAssertEqual(text.text, "I don't know im", "The next delete is an ordinary one")
        try type("x"); keyboard.space(at: 54)
        try type("dont"); keyboard.space(at: 56)
        XCTAssertEqual(text.text, "I don't know imx don't ", "Only that one Space keeps the word")

        text.text = "mail me@dont"
        keyboard.space(at: 60)
        XCTAssertEqual(text.text, "mail me@dont ", "Part of a longer token stays")
        text.text = "x"
        try type("thats"); keyboard.space(at: 70)
        XCTAssertEqual(text.text, "xthats ")
        // A field with autocorrection off (a terminal, a code editor) keeps the word too.
        keyboard.autocorrectionType = .no
        text.text = ""
        try type("dont"); keyboard.space(at: 75)
        XCTAssertEqual(text.text, "dont ", "Autocorrection off keeps the word")
        keyboard.autocorrectionType = .default

        // An address field takes words as typed, and offers no spelling or emoji for them.
        keyboard.keyboardType = .emailAddress
        defer { keyboard.keyboardType = .default }
        text.text = ""
        try type("im"); keyboard.space(at: 80)
        XCTAssertEqual(text.text, "im ", "An address field keeps the word")
        text.text = "cat"
        keyboard.learningContextProvider = { KeyboardLearningContext(document: "test", before: text.text, after: "") }
        let completion = preferences.englishCompletion
        defer { preferences.englishCompletion = completion; keyboard.reloadPreferences() }
        preferences.englishCompletion = true; keyboard.reloadPreferences()
        XCTAssertFalse(keyboard.englishWordItems().map(\.title).contains("🐱"))
        keyboard.keyboardType = .default
        XCTAssertTrue(keyboard.englishWordItems().map(\.title).contains("🐱"), "An ordinary field names the emoji")
    }

    func testJapaneseSpaceWidthFollowsTheSettingAndShiftPicksTheOther() throws {
        let session = KeyboardSession()
        let (keyboard, _, text, window) = try fixture(session: session)
        defer { keyboard.stopInteractions(); window.isHidden = true }
        let preferences = keyboard.preferences
        let old = preferences.fullWidthSpace
        defer { preferences.fullWidthSpace = old; keyboard.reloadPreferences() }
        func tap(_ id: String) throws { try button(id, in: keyboard).sendActions(for: .touchUpInside) }
        preferences.fullWidthSpace = false; keyboard.reloadPreferences()
        keyboard.space(at: 10)
        XCTAssertEqual(text.text, " ", "Half width stays the default")
        keyboard.shift(at: 15); keyboard.space(at: 20)
        XCTAssertEqual(text.text, " \u{3000}")
        XCTAssertFalse(keyboard.shifted, "Shift applies to one space")
        preferences.fullWidthSpace = true; keyboard.reloadPreferences()
        keyboard.space(at: 30)
        keyboard.shift(at: 35); keyboard.space(at: 40)
        XCTAssertEqual(text.text, " \u{3000}\u{3000} ")
        try tap("vime.key.a"); keyboard.space(at: 50)
        XCTAssertTrue(session.isComposing, "Space still converts a reading")
        _ = session.confirmAll(); text.text = ""
        try tap("vime.key.language"); keyboard.space(at: 60)
        XCTAssertEqual(text.text, " ", "English keeps a half-width space")
    }

    func testLiveConversionFollowsTheSetting() throws {
        let session = KeyboardSession()
        let (keyboard, _, _, window) = try fixture(session: session)
        defer { keyboard.stopInteractions(); window.isHidden = true }
        let preferences = keyboard.preferences
        let old = preferences.liveConversion
        defer { preferences.liveConversion = old; keyboard.reloadPreferences() }
        XCTAssertFalse(KeyboardPreferences(defaults: UserDefaults(suiteName: UUID().uuidString)!).liveConversion, "Off by default")
        preferences.liveConversion = true; keyboard.reloadPreferences()
        XCTAssertTrue(session.liveConversion)
        preferences.liveConversion = false; keyboard.reloadPreferences()
        XCTAssertFalse(session.liveConversion)

        // The keyboard's own settings panel switches it without the app.
        try button("vime.brand.settings", in: keyboard).sendActions(for: .touchUpInside)
        keyboard.layoutIfNeeded()
        let toggle = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.setting.liveConversion" } as? UISwitch)
        XCTAssertFalse(toggle.isOn)
        toggle.isOn = true; toggle.sendActions(for: .valueChanged)
        XCTAssertTrue(preferences.liveConversion)
        XCTAssertTrue(session.liveConversion)
        toggle.isOn = false; toggle.sendActions(for: .valueChanged)
        XCTAssertFalse(session.liveConversion)
    }

    func testTextReplacementsReplaceLatinWordsAndFeedKanaReadings() throws {
        let (keyboard, _, text, window) = try fixture()
        let preferences = keyboard.preferences
        let old = (preferences.textReplacements, preferences.englishCompletion)
        defer {
            preferences.textReplacements = old.0; preferences.englishCompletion = old.1
            keyboard.reloadPreferences(); JapaneseSystemShortcuts.update([])
            keyboard.stopInteractions(); window.isHidden = true
        }
        keyboard.leftContextProvider = { text.text }
        keyboard.learningContextProvider = { KeyboardLearningContext(document: "fixture", before: text.text, after: "") }
        func tap(_ id: String) throws { try button(id, in: keyboard).sendActions(for: .touchUpInside) }
        preferences.textReplacements = true; preferences.englishCompletion = false; keyboard.reloadPreferences()
        keyboard.setTextReplacements([("omw", "On my way!"), ("おつ", "お疲れさまです")])
        XCTAssertEqual(JapaneseSystemShortcuts.entries.map(\.word), ["お疲れさまです"], "Only kana shortcuts join conversion")
        try tap("vime.key.language")
        try tap("vime.key.shift")
        for key in "omw" { try tap("vime.key.\(key)") }
        XCTAssertEqual(text.text, "Omw")
        let item = try XCTUnwrap(keyboard.quickCandidateItems().first)
        XCTAssertEqual(item.title, "On my way!", "Shortcuts match regardless of case")
        keyboard.selectQuickCandidate(item)
        XCTAssertEqual(text.text, "On my way! ")
        XCTAssertTrue(keyboard.quickCandidateItems().isEmpty)
        keyboard.space(at: 100)
        XCTAssertEqual(text.text, "On my way! ", "The chosen phrase already has its space")

        preferences.textReplacements = false; keyboard.reloadPreferences()
        XCTAssertTrue(JapaneseSystemShortcuts.entries.isEmpty)
        for key in "omw" { try tap("vime.key.\(key)") }
        XCTAssertTrue(keyboard.quickCandidateItems().isEmpty, "The setting turns replacements off")
    }

    func testSuggestionsLookAtTheTextAfterTheCaret() throws {
        let (keyboard, _, _, window) = try fixture()
        let preferences = keyboard.preferences
        let old = (preferences.textReplacements, preferences.englishCompletion)
        defer {
            preferences.textReplacements = old.0; preferences.englishCompletion = old.1
            keyboard.reloadPreferences(); keyboard.stopInteractions(); window.isHidden = true
        }
        var before = "omw", after = ""
        keyboard.leftContextProvider = { before }
        keyboard.learningContextProvider = { KeyboardLearningContext(document: "fixture", before: before, after: after) }
        preferences.textReplacements = true; preferences.englishCompletion = false; keyboard.reloadPreferences()
        keyboard.setTextReplacements([("omw", "On my way!")])
        try button("vime.key.language", in: keyboard).sendActions(for: .touchUpInside)
        func replacementText() -> String? {
            guard case .replacement(let replacement) = keyboard.englishWordItems().first?.action else { return nil }
            return replacement.text
        }
        XCTAssertEqual(replacementText(), "On my way! ")
        after = " later"
        XCTAssertEqual(replacementText(), "On my way!", "The space after the caret serves")
        after = ", later"
        XCTAssertEqual(replacementText(), "On my way!", "Punctuation after the caret follows the word")
        after = "\" she said"
        XCTAssertEqual(replacementText(), "On my way!", "A quote right after the word closes it")
        after = "x later"
        XCTAssertNil(replacementText(), "The caret inside a word offers nothing")
        before = "om"; after = "w"
        XCTAssertNil(replacementText())
    }

    func testContactNamesAreSpelledOffTheMainThread() throws {
        let (keyboard, _, _, window) = try fixture()
        let preferences = keyboard.preferences
        let old = preferences.textReplacements
        defer {
            preferences.textReplacements = old; keyboard.reloadPreferences()
            KeyboardView.systemLexiconQueue.sync {}; ChineseSystemLexicon.clear()
            keyboard.stopInteractions(); window.isHidden = true
        }
        preferences.textReplacements = true; keyboard.reloadPreferences()
        KeyboardView.systemLexiconQueue.sync {}
        keyboard.setTextReplacements([], contacts: ["欧阳娜娜"])
        KeyboardView.systemLexiconQueue.sync {}
        XCTAssertEqual(ChineseSystemLexicon.contacts(for: "ouyangnana"), ["欧阳娜娜"])
    }

    func testEnglishCompletionsKeepTheWordsCaseAndCanBeTurnedOff() throws {
        let (keyboard, _, text, window) = try fixture()
        let preferences = keyboard.preferences
        let old = preferences.englishCompletion
        defer { preferences.englishCompletion = old; keyboard.reloadPreferences(); keyboard.stopInteractions(); window.isHidden = true }
        keyboard.leftContextProvider = { text.text }
        keyboard.learningContextProvider = { KeyboardLearningContext(document: "fixture", before: text.text, after: "") }
        func tap(_ id: String) throws { try button(id, in: keyboard).sendActions(for: .touchUpInside) }
        preferences.englishCompletion = true; keyboard.reloadPreferences()
        try tap("vime.key.language")
        try tap("vime.key.shift")
        for key in "hel" { try tap("vime.key.\(key)") }
        // The system spell checker may still be loading its English data.
        var items = keyboard.quickCandidateItems()
        let deadline = Date().addingTimeInterval(5)
        while items.isEmpty && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            items = keyboard.quickCandidateItems()
        }
        XCTAssertFalse(items.isEmpty)
        guard !items.isEmpty else { return }
        XCTAssertTrue(items.allSatisfy { $0.title.hasPrefix("Hel") && $0.title != "Hel" }, "\(items.map(\.title))")
        keyboard.selectQuickCandidate(items[0])
        XCTAssertEqual(text.text, items[0].title + " ")
        XCTAssertTrue(keyboard.quickCandidateItems().isEmpty, "A finished word has nothing to complete")
        try tap("vime.key.comma")
        XCTAssertEqual(text.text, items[0].title + ". ", "Punctuation goes before the chosen word's space")
        let delete = try button("vime.key.delete", in: keyboard)
        delete.sendActions(for: .touchDown); delete.sendActions(for: .touchUpInside)
        XCTAssertEqual(text.text, items[0].title + ".", "Delete takes one character, not the word")
        XCTAssertTrue(keyboard.completions(for: "HEL").allSatisfy { $0 == $0.uppercased() })
        let contractions = keyboard.completions(for: "I'")
        XCTAssertTrue(contractions.allSatisfy { $0.hasPrefix("I'") && $0 != $0.uppercased() }, "\(contractions)")
        XCTAssertTrue(keyboard.completions(for: "h").isEmpty, "One letter is too little to guess from")
        if keyboard.englishCheckerWorks {
            XCTAssertTrue(keyboard.completions(for: "qzxvjk").isEmpty)
            XCTAssertEqual(keyboard.completionCache?.word, "qzxvjk", "a word with no completions is not asked again")
        }

        preferences.englishCompletion = false; keyboard.reloadPreferences()
        for key in "hel" { try tap("vime.key.\(key)") }
        XCTAssertTrue(keyboard.quickCandidateItems().isEmpty)
    }

    func testBackspaceNeverUndoesAConversionButTheChipDoes() throws {
        let preferences = KeyboardPreferences()
        let old = preferences.undoConversionOnBackspace
        defer { preferences.undoConversionOnBackspace = old }
        // An earlier version's setting no longer counts.
        preferences.undoConversionOnBackspace = true
        let session = KeyboardSession()
        let (keyboard, _, text, window) = try fixture(session: session)
        defer { keyboard.stopInteractions(); window.isHidden = true }
        keyboard.reloadPreferences()
        XCTAssertFalse(session.undoesCommitOnBackspace)

        // After a conversion the next-word row starts with a chip that returns it to its reading.
        keyboard.apply(session.type("nihongo"))
        let index = try XCTUnwrap(session.candidateSnapshots.firstIndex { $0.fullConsumption && $0.text != "にほんご" })
        let converted = session.candidateSnapshots[index].text
        keyboard.apply(session.choose(index))
        XCTAssertEqual(text.text, converted)
        let chip = try button("vime.reconvertCommit", in: keyboard)
        XCTAssertFalse(chip.isHidden)
        XCTAssertEqual(chip.configuration?.title, "にほんご")
        XCTAssertEqual(chip.frame.minX, 0, "The chip leads the row")
        XCTAssertTrue(keyboard.stripButtons.allSatisfy { $0.frame.minX >= chip.frame.maxX })
        chip.sendActions(for: .touchUpInside)
        XCTAssertEqual(text.text, "にほんご", "The conversion is replaced by its marked reading")
        XCTAssertNotNil(text.markedTextRange)
        XCTAssertEqual(session.preedit, "にほんご")
        XCTAssertTrue(chip.isHidden, "The chip leaves while the reading is composed again")
    }

    func testOneHandedModeNarrowsKeysTowardOneSideAndRestores() throws {
        let (keyboard, surface, _, window) = try fixture()
        let preferences = keyboard.preferences
        let old = preferences.oneHanded
        defer { preferences.oneHanded = old; keyboard.reloadPreferences(); keyboard.stopInteractions(); window.isHidden = true }
        preferences.oneHanded = .off; keyboard.reloadPreferences(); keyboard.layoutIfNeeded()
        let fullQ = try button("vime.key.q", in: keyboard).frame, fullP = try button("vime.key.p", in: keyboard).frame
        XCTAssertTrue(keyboard.oneHandedButton.isHidden)

        preferences.oneHanded = .right; keyboard.reloadPreferences(); keyboard.layoutIfNeeded()
        let q = try button("vime.key.q", in: keyboard).frame, p = try button("vime.key.p", in: keyboard).frame
        let restore = keyboard.oneHandedButton
        XCTAssertFalse(restore.isHidden)
        XCTAssertLessThan(p.width, fullP.width)
        XCTAssertGreaterThan(q.minX, restore.frame.maxX, "Keys sit beside the restore strip")
        XCTAssertLessThan(p.maxX, keyboard.bounds.width)
        XCTAssertTrue(surface.regions.allSatisfy { $0.cell.minX >= restore.frame.maxX - 0.5 }, "No key claims the strip")

        preferences.oneHanded = .left; keyboard.reloadPreferences(); keyboard.layoutIfNeeded()
        XCTAssertEqual(try button("vime.key.q", in: keyboard).frame.minX, fullQ.minX * (keyboard.oneHandedKeyArea.upperBound / keyboard.bounds.width), accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(restore.frame.minX, try button("vime.key.p", in: keyboard).frame.maxX)
        keyboard.compact = true; keyboard.layoutIfNeeded()
        XCTAssertTrue(restore.isHidden, "Landscape keeps the full width")
        keyboard.compact = false; keyboard.layoutIfNeeded()

        restore.sendActions(for: .touchUpInside)
        keyboard.layoutIfNeeded()
        XCTAssertEqual(preferences.oneHanded, .off)
        XCTAssertTrue(restore.isHidden)
        XCTAssertEqual(try button("vime.key.q", in: keyboard).frame, fullQ)
    }
}

extension KeyboardFeatureTests {
    func testEnglishSpaceAndUndoRespectSelectionsAndWordBoundaries() throws {
        let (keyboard, _, text, window) = try fixture()
        let preferences = keyboard.preferences
        let old = preferences.englishContractions
        defer {
            preferences.englishContractions = old
            keyboard.reloadPreferences()
            keyboard.stopInteractions()
            window.isHidden = true
        }
        try button("vime.key.language", in: keyboard).sendActions(for: .touchUpInside)
        preferences.englishContractions = true
        keyboard.reloadPreferences()
        keyboard.leftContextProvider = { (text.text as NSString).substring(to: text.selectedRange.location) }
        keyboard.learningContextProvider = {
            let range = text.selectedRange
            let value = text.text as NSString
            return KeyboardLearningContext(document: "fixture", before: value.substring(to: range.location),
                                           after: value.substring(from: NSMaxRange(range)), hasSelection: range.length > 0)
        }
        text.text = "dontcare"
        text.selectedRange = NSRange(location: 4, length: 4)
        keyboard.space(at: 10)
        XCTAssertEqual(text.text, "dont ")
        text.text = "dontcare"
        text.selectedRange = NSRange(location: 4, length: 0)
        keyboard.space(at: 20)
        XCTAssertEqual(text.text, "dont care")

        text.text = "dont"
        text.selectedRange = NSRange(location: 4, length: 0)
        keyboard.space(at: 30)
        XCTAssertEqual(text.text, "don't ")
        text.text = "don't care"
        text.selectedRange = NSRange(location: 6, length: 4)
        XCTAssertFalse(keyboard.undoContractionFix())
        XCTAssertEqual(text.text, "don't care")
    }
}

extension KeyboardFeatureTests {
    func testSteppedDeleteRestoresWholeSelectionAtFieldStart() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        keyboard.leftContextProvider = { (text.text as NSString).substring(to: text.selectedRange.location) }
        keyboard.selectedTextProvider = { (text.text as NSString).substring(with: text.selectedRange) }
        let selected = "茶🍵"
        text.text = selected + "和面包"
        text.selectedRange = NSRange(location: 0, length: selected.utf16.count)
        surface.onGestureChange?(.deleteSteps)
        surface.onDeleteStep?(-1)
        XCTAssertEqual(text.text, "和面包")
        XCTAssertEqual(keyboard.deleteStepsTaken, [.text(selected)])
        surface.onDeleteStep?(1)
        XCTAssertEqual(text.text, selected + "和面包")
        surface.onDeleteStep?(-1)
        surface.onGestureChange?(nil)
        XCTAssertTrue(keyboard.deleteStepsTaken.isEmpty)
        XCTAssertFalse(keyboard.deletePrompt.stepsCaption.contains("🍵"))
    }

    func testSteppedDeleteRestoresLineBreaksWithoutSending() throws {
        let (keyboard, surface, text, window) = try fixture()
        defer { keyboard.stopInteractions(); window.isHidden = true }
        keyboard.leftContextProvider = { (text.text as NSString).substring(to: text.selectedRange.location) }
        keyboard.selectedTextProvider = { (text.text as NSString).substring(with: text.selectedRange) }
        for (type, restored) in [(UIReturnKeyType.send, "早餐\r面包"), (.default, "早餐\n面包")] {
            keyboard.returnKeyType = type
            text.text = "早餐\n面包"
            text.selectedRange = NSRange(location: (text.text as NSString).length, length: 0)
            surface.onGestureChange?(.deleteSteps)
            surface.onDeleteStep?(-3)
            XCTAssertEqual(text.text, "早餐", "\(type.rawValue)")
            surface.onDeleteStep?(3)
            // A line feed in a field that sends on Return would send the message.
            XCTAssertEqual(text.text, restored, "\(type.rawValue)")
            surface.onGestureChange?(nil)
        }
    }

    func testCursorLayoutReportsTheEndOfTheKnownLine() {
        let layout = KeyboardProxyCursorLayout()
        // A proxy's after-context stops at the line break.
        layout.beginGesture(before: "早餐\n面", after: "包", width: 200)
        XCTAssertFalse(layout.isAtRecordedEnd)
        XCTAssertEqual(layout.moveInGesture(horizontal: 3, vertical: 0), 1)
        XCTAssertTrue(layout.isAtRecordedEnd)
        XCTAssertTrue(layout.isUnchanged(before: "面包", after: ""), "The host has not moved yet")
        XCTAssertFalse(layout.isUnchanged(before: "面包\n", after: "牛奶"), "Now on the next line")
        XCTAssertFalse(layout.isUnchanged(before: "面包\n", after: ""), "An empty next line")
        layout.endGesture()
    }

    func testCursorLayoutStopsReturningMovesAfterGestureEnds() {
        let layout = KeyboardProxyCursorLayout()
        layout.beginGesture(before: "早餐", after: "面包", width: 200)
        XCTAssertEqual(layout.moveInGesture(horizontal: 1, vertical: 0), 1)
        layout.endGesture()
        XCTAssertEqual(layout.moveInGesture(horizontal: 1, vertical: 0), 0)
    }
}
