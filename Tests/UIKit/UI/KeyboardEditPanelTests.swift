import XCTest
import UIKit

@MainActor
final class KeyboardEditPanelTests: XCTestCase {
    // MARK: Planning

    func testASwipeOnASelectionPlacesTheCaretAtTheEndItLeaves() {
        var swipe = KeyboardSelectionSwipe()
        swipe.begin(before: "前", selected: "选中😀", after: "后")
        XCTAssertEqual(swipe.place(horizontal: -1, vertical: 0),
                       .init(selected: "选中😀", backFromEnd: 0, consumesStep: true, before: "前选中😀", after: "后"),
                       "a left swipe shows the caret at the right end first")
        XCTAssertNil(swipe.place(horizontal: -1, vertical: 0), "later steps move as usual")

        swipe.begin(before: "前", selected: "选中😀", after: "后")
        XCTAssertEqual(swipe.place(horizontal: 2, vertical: 0),
                       .init(selected: "选中😀", backFromEnd: 4, consumesStep: true, before: "前", after: "选中😀后"),
                       "a right swipe shows it at the left end, counted in UTF-16 units")

        swipe.begin(before: "前", selected: "选中", after: "后")
        XCTAssertEqual(swipe.place(horizontal: 0, vertical: 1)?.consumesStep, false, "a vertical step moves on from the right end")
        XCTAssertNil(swipe.place(horizontal: 0, vertical: 0))

        swipe.begin(before: "前", selected: "", after: "后")
        XCTAssertNil(swipe.place(horizontal: 1, vertical: 0), "no selection, nothing to place")
        swipe.begin(before: "前", selected: "选中", after: "后")
        swipe.cancel()
        XCTAssertNil(swipe.place(horizontal: 1, vertical: 0))

        // The layout then counts from the placed caret.
        let layout = KeyboardProxyCursorLayout()
        layout.beginGesture(before: "前", after: "选中😀后", width: 300)
        XCTAssertEqual(layout.moveInGesture(horizontal: 1, vertical: 0), 1)
        XCTAssertEqual(layout.moveInGesture(horizontal: -3, vertical: 0), -2, "stops at the document start")
    }

    func testLineStepsStopAtLineBreaksAndCountCharacters() {
        XCTAssertEqual(KeyboardEditCommands.lineStartSteps(before: "first\nsec"), 3)
        XCTAssertEqual(KeyboardEditCommands.lineStartSteps(before: "no break"), 8)
        XCTAssertEqual(KeyboardEditCommands.lineStartSteps(before: "ends\n"), 0)
        XCTAssertEqual(KeyboardEditCommands.lineStartSteps(before: "👩🏽‍💻漢字"), 3, "Steps are characters, not UTF-16 units")
        XCTAssertEqual(KeyboardEditCommands.lineEndSteps(after: "ond\nthird"), 3)
        XCTAssertEqual(KeyboardEditCommands.lineEndSteps(after: "rest"), 4)
        XCTAssertEqual(KeyboardEditCommands.lineEndSteps(after: "\nnext"), 0)
        XCTAssertEqual(KeyboardEditCommands.lineEndSteps(after: ""), 0)
    }

    func testWordStepsPassSpacesAndStopAtLineBreaks() {
        XCTAssertEqual(KeyboardEditCommands.wordLeftSteps(before: "hello world"), 5)
        XCTAssertEqual(KeyboardEditCommands.wordLeftSteps(before: "hello world  "), 7)
        XCTAssertEqual(KeyboardEditCommands.wordLeftSteps(before: "hello, "), 7)
        XCTAssertEqual(KeyboardEditCommands.wordLeftSteps(before: "one\n"), 1, "A line break is its own step")
        XCTAssertEqual(KeyboardEditCommands.wordLeftSteps(before: "one\n   "), 3, "Spaces after a break stop at it")
        XCTAssertEqual(KeyboardEditCommands.wordLeftSteps(before: ""), 0)
        XCTAssertEqual(KeyboardEditCommands.wordRightSteps(after: "hello world"), 5)
        XCTAssertEqual(KeyboardEditCommands.wordRightSteps(after: "  world"), 7)
        XCTAssertEqual(KeyboardEditCommands.wordRightSteps(after: "\nnext"), 1)
        XCTAssertEqual(KeyboardEditCommands.wordRightSteps(after: ""), 0)
        // CJK text follows the system's word boundaries: a step moves at least
        // one character and never past the text.
        let chinese = KeyboardEditCommands.wordLeftSteps(before: "我们今天去公园")
        XCTAssertTrue((1...7).contains(chinese))
        let japanese = KeyboardEditCommands.wordRightSteps(after: "今日は晴れです")
        XCTAssertTrue((1...7).contains(japanese))
    }

    func testMovesStartWithACollapseAndArrowsLeaveASelectionAtItsEdges() {
        let plain = KeyboardEditContext(before: "ab", after: "cd", selection: nil)
        XCTAssertEqual(KeyboardEditCommands.edits(for: .left, context: plain),
                       [.moveCursor(horizontal: 0, vertical: 0), .moveCursor(horizontal: -1, vertical: 0)])
        XCTAssertEqual(KeyboardEditCommands.edits(for: .right, context: plain),
                       [.moveCursor(horizontal: 0, vertical: 0), .moveCursor(horizontal: 1, vertical: 0)])
        XCTAssertEqual(KeyboardEditCommands.edits(for: .up, context: plain),
                       [.moveCursor(horizontal: 0, vertical: 0), .moveCursor(horizontal: 0, vertical: -1)])
        XCTAssertEqual(KeyboardEditCommands.edits(for: .down, context: plain),
                       [.moveCursor(horizontal: 0, vertical: 0), .moveCursor(horizontal: 0, vertical: 1)])
        // At the document edge there is nowhere to go: only the collapse.
        let start = KeyboardEditContext(before: "", after: "cd", selection: nil)
        XCTAssertEqual(KeyboardEditCommands.edits(for: .left, context: start), [.moveCursor(horizontal: 0, vertical: 0)])
        // With a selection, left lands on its start and right on its end.
        let selected = KeyboardEditContext(before: "a", after: "d", selection: "bc")
        XCTAssertEqual(KeyboardEditCommands.edits(for: .left, context: selected),
                       [.moveCursor(horizontal: 0, vertical: 0), .moveCursor(horizontal: -2, vertical: 0)])
        XCTAssertEqual(KeyboardEditCommands.edits(for: .right, context: selected), [.moveCursor(horizontal: 0, vertical: 0)])
        XCTAssertEqual(KeyboardEditCommands.edits(for: .lineStart, context: selected),
                       [.moveCursor(horizontal: 0, vertical: 0), .moveCursor(horizontal: -3, vertical: 0)])
        XCTAssertEqual(KeyboardEditCommands.edits(for: .deleteBackward, context: plain), [.deleteBackward])
        XCTAssertEqual(KeyboardEditCommands.edits(for: .newline, context: plain), [.insert("\n")])
        XCTAssertEqual(KeyboardEditCommands.edits(for: .paste, context: plain), [])
        // A host that hides its context gives nothing to plan from.
        let hidden = KeyboardEditContext(before: nil, after: nil, selection: nil)
        XCTAssertEqual(KeyboardEditCommands.edits(for: .lineEnd, context: hidden), [.moveCursor(horizontal: 0, vertical: 0)])
    }

    func testTransformsOfferOnlyRewritesThatChangeTheText() {
        let convert: KeyboardTextTransform.Converter = { text, config in
            switch config {
            case "s2t.json": text.replacingOccurrences(of: "软件", with: "軟件")
            case "s2twp.json": text.replacingOccurrences(of: "软件", with: "軟體")
            case "t2s.json": text.replacingOccurrences(of: "軟體", with: "软体").replacingOccurrences(of: "漢", with: "汉")
            default: nil
            }
        }
        func offered(_ text: String) -> [KeyboardTextTransform] {
            KeyboardTextTransform.options(for: text, convert: convert).map(\.transform)
        }
        XCTAssertEqual(offered("软件"), [.traditional, .taiwan])
        XCTAssertEqual(offered("軟體"), [.simplified])
        XCTAssertEqual(offered("hello world"), [.fullWidth, .uppercase, .capitalized])
        XCTAssertEqual(offered("ＡＢＣ"), [.halfWidth, .lowercase, .capitalized])
        XCTAssertEqual(KeyboardTextTransform.options(for: "ひらがな", convert: convert).map(\.result), ["ヒラガナ"])
        let katakana = KeyboardTextTransform.options(for: "カーテン", convert: convert)
        XCTAssertEqual(katakana.first { $0.transform == .hiragana }?.result, "かーてん", "The long-vowel mark stays")
        XCTAssertEqual(katakana.first { $0.transform == .halfWidth }?.result, "ｶｰﾃﾝ")
        XCTAssertEqual(offered("漢字とカナ"), [.halfWidth, .katakana, .hiragana],
                       "Japanese text keeps its kanji and offers the kana rewrites")
        XCTAssertEqual(offered("123"), [.fullWidth])
        XCTAssertEqual(offered("。"), [], "Chinese punctuation has no half-width form of its own")
        func result(_ transform: KeyboardTextTransform, _ text: String) -> String? { transform.apply(text, convert: convert) }
        XCTAssertEqual(result(.halfWidth, "你好，世界。「ＡＢ」"), "你好,世界。「AB」")
        XCTAssertEqual(result(.halfWidth, "タワー。「ＡＢ」"), "ﾀﾜｰ｡｢AB｣", "Japanese text turns its marks too")
        XCTAssertEqual(result(.capitalized, "the 3rd iPhone of o'neil"), "The 3rd IPhone Of O'neil")
        XCTAssertEqual(result(.capitalized, "HELLO WORLD"), "Hello World")
        XCTAssertEqual(offered("ABC"), [.fullWidth, .lowercase, .capitalized])
        XCTAssertEqual(offered("Abc"), [.fullWidth, .uppercase, .lowercase], "Capitalized gives Abc again")
        XCTAssertEqual(offered(""), [])
        XCTAssertEqual(offered(String(repeating: "a", count: KeyboardTextTransform.maximumLength + 1)), [],
                       "A selection the host may have cut short is left alone")
        XCTAssertEqual(KeyboardTextTransform.options(for: "软件", convert: { _, _ in nil }).count, 0,
                       "Without OpenCC data there are no Chinese options")
    }

    /// The bundled OpenCC data converts whether or not Chinese input ever
    /// started Rime: an English or Japanese user's selection gets 繁体 and 简体 too.
    func testBundledConversionNeedsNoRunningEngine() {
        XCTAssertEqual(RimeEngine.convertOpenCC("软件", config: "s2t.json"), "軟件")
        XCTAssertEqual(RimeEngine.convertOpenCC("软件", config: "s2twp.json"), "軟體")
        XCTAssertEqual(RimeEngine.convertOpenCC("軟體", config: "t2s.json"), "软体")
        XCTAssertNil(RimeEngine.convertOpenCC("软件", config: "../s2t.json"))
    }

    // MARK: Panel

    func testSettingsOpensThePanelAndTheToolbarArrowReturns() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        try fixture.button("vime.brand.settings").sendActions(for: .touchUpInside)
        try fixture.button("vime.setting.edit").sendActions(for: .touchUpInside)
        fixture.keyboard.layoutIfNeeded()
        XCTAssertEqual(fixture.keyboard.panel, .edit)
        let panel = try XCTUnwrap(fixture.keyboard.editPanel)
        XCTAssertFalse(panel.isHidden)
        XCTAssertTrue(fixture.keyboard.keysContainer.isHidden)
        XCTAssertEqual(fixture.keyboard.panelTitle.text, String(localized: "文本编辑"))
        XCTAssertFalse(fixture.keyboard.panelTitle.isHidden)
        for width in [CGFloat(320), 440, 680] {
            fixture.keyboard.compact = width > 600
            fixture.keyboard.frame.size = CGSize(width: width, height: fixture.keyboard.preferredHeight(for: width))
            fixture.keyboard.layoutIfNeeded()
            for (action, button) in panel.buttons {
                let frame = button.convert(button.bounds, to: fixture.keyboard)
                XCTAssertGreaterThanOrEqual(frame.minX, 0, "\(action) at \(width)")
                XCTAssertLessThanOrEqual(frame.maxX, fixture.keyboard.bounds.width, "\(action) at \(width)")
                XCTAssertGreaterThanOrEqual(frame.height, 36, "\(action) at \(width)")
                XCTAssertGreaterThanOrEqual(frame.width, 44, "\(action) at \(width)")
                XCTAssertFalse(button.accessibilityLabel?.isEmpty ?? true, "\(action) needs a VoiceOver label")
            }
            let image = UIGraphicsImageRenderer(bounds: fixture.keyboard.bounds).image { fixture.keyboard.layer.render(in: $0.cgContext) }
            let attachment = XCTAttachment(image: image)
            attachment.name = "文本编辑-\(Int(width))"; attachment.lifetime = .keepAlways; add(attachment)
        }
        try fixture.button("vime.panel.close").sendActions(for: .touchUpInside)
        XCTAssertEqual(fixture.keyboard.panel, .keyboard)
        XCTAssertTrue(panel.isHidden)
        XCTAssertFalse(fixture.keyboard.keysContainer.isHidden)
    }

    func testOpeningWhileComposingCommitsTheMarkedTextFirst() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        fixture.keyboard.apply(fixture.session.type("nihongo"))
        XCTAssertNotNil(fixture.text.markedTextRange)
        XCTAssertTrue(fixture.session.isComposing)
        fixture.keyboard.openEditPanel()
        XCTAssertFalse(fixture.session.isComposing)
        XCTAssertNil(fixture.host.markedText)
        XCTAssertNil(fixture.text.markedTextRange, "No marked text is left for the caret keys to break")
        let committed = try XCTUnwrap(fixture.text.text)
        XCTAssertFalse(committed.isEmpty)
        try fixture.tap(.left)
        XCTAssertEqual(fixture.text.text, committed)
        XCTAssertEqual(fixture.text.selectedRange, NSRange(location: committed.utf16.count - 1, length: 0))
        XCTAssertNil(fixture.text.markedTextRange)
    }

    /// The keyboard going away stops a held key at once: the hold must not
    /// keep moving the caret or deleting while the keyboard slides down.
    func testStoppingInteractionsEndsAHeldKey() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        fixture.text.text = "hello world"
        fixture.place(11)
        fixture.keyboard.openEditPanel()
        let button = try XCTUnwrap(fixture.keyboard.editPanel?.buttons[.left])
        button.sendActions(for: .touchDown)
        XCTAssertEqual(fixture.caret, 10)
        fixture.keyboard.stopInteractions()
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertEqual(fixture.caret, 10, "No repeat after the keyboard stopped")
    }

    func testCaretKeysMoveByCharacterWordAndLine() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        fixture.text.text = "hello world\nsecond 漢字👩🏽‍💻 line"
        let secondLine = ("hello world\n" as NSString).length
        fixture.place(secondLine + ("second " as NSString).length)
        fixture.keyboard.openEditPanel()
        try fixture.tap(.right)
        XCTAssertEqual(fixture.caret, secondLine + 8)
        try fixture.tap(.right); try fixture.tap(.right)
        XCTAssertEqual(fixture.caret, secondLine + ("second 漢字👩🏽‍💻" as NSString).length, "An emoji is one step")
        try fixture.tap(.left)
        XCTAssertEqual(fixture.caret, secondLine + 9)
        try fixture.tap(.lineEnd)
        XCTAssertEqual(fixture.caret, (fixture.text.text as NSString).length)
        try fixture.tap(.wordLeft)
        XCTAssertEqual(fixture.caret, (fixture.text.text as NSString).length - 4)
        try fixture.tap(.lineStart)
        XCTAssertEqual(fixture.caret, secondLine)
        try fixture.tap(.lineStart)
        XCTAssertEqual(fixture.caret, secondLine, "Already at the line's start")
        try fixture.tap(.up)
        XCTAssertEqual(fixture.caret, 0)
        try fixture.tap(.wordRight)
        XCTAssertEqual(fixture.caret, 5)
        try fixture.tap(.down)
        XCTAssertGreaterThanOrEqual(fixture.caret, secondLine, "Down reaches the next line")
        XCTAssertEqual(fixture.text.text, "hello world\nsecond 漢字👩🏽‍💻 line", "Moving never edits")
    }

    func testCopyAndCutAreOffAndPasteNeedsFullAccess() async throws {
        // Hosts hand a keyboard only part of a selection (on a device, its
        // first sentence): copy took part of it and cut deleted the rest.
        try XCTSkipIf(KeyboardEditPanel.offersCopyAndCut)
        let fixture = try await Fixture()
        defer { fixture.close() }
        fixture.text.text = "keep this text"
        fixture.text.selectedRange = NSRange(location: 5, length: 4)
        fixture.keyboard.openEditPanel()
        let panel = try XCTUnwrap(fixture.keyboard.editPanel)
        XCTAssertNil(panel.buttons[.copy])
        XCTAssertNil(panel.buttons[.cut])
        fixture.keyboard.performEditAction(.cut)
        XCTAssertNil(fixture.pasteboard)
        XCTAssertEqual(fixture.text.text, "keep this text")
        XCTAssertTrue(try XCTUnwrap(panel.buttons[.paste]).isEnabled)
        XCTAssertTrue(try XCTUnwrap(panel.buttons[.deleteBackward]).isEnabled)

        fixture.keyboard.hasFullAccess = false
        XCTAssertFalse(try XCTUnwrap(panel.buttons[.paste]).isEnabled)
        let notice = try XCTUnwrap(fixture.descendants.compactMap { $0 as? UILabel }.first { $0.accessibilityIdentifier == "vime.edit.notice" })
        XCTAssertEqual(notice.text, String(localized: "粘贴需允许完全访问"))
    }

    func testCopyAndCutNeedASelectionAndFullAccess() async throws {
        try XCTSkipUnless(KeyboardEditPanel.offersCopyAndCut, "复制 and 剪切 are off")
        let fixture = try await Fixture()
        defer { fixture.close() }
        fixture.text.text = "keep this text"
        fixture.place(4)
        fixture.keyboard.openEditPanel()
        let panel = try XCTUnwrap(fixture.keyboard.editPanel)
        XCTAssertFalse(try XCTUnwrap(panel.buttons[.copy]).isEnabled, "Nothing selected")
        XCTAssertFalse(try XCTUnwrap(panel.buttons[.cut]).isEnabled)
        XCTAssertTrue(try XCTUnwrap(panel.buttons[.paste]).isEnabled)
        XCTAssertEqual(panel.buttons[.copy]?.accessibilityHint, String(localized: "先在文本中选中文字"))
        fixture.keyboard.performEditAction(.copy)
        XCTAssertNil(fixture.pasteboard, "Copy without a selection does nothing")

        fixture.text.selectedRange = NSRange(location: 5, length: 4)
        fixture.keyboard.hostContextDidChange()
        XCTAssertTrue(try XCTUnwrap(panel.buttons[.copy]).isEnabled)
        XCTAssertNil(panel.buttons[.copy]?.accessibilityHint)
        try fixture.tap(.copy)
        XCTAssertEqual(fixture.pasteboard, "this")
        XCTAssertEqual(fixture.text.text, "keep this text")

        fixture.pasteboard = nil
        try fixture.tap(.cut)
        XCTAssertEqual(fixture.pasteboard, "this")
        XCTAssertEqual(fixture.text.text, "keep  text")
        XCTAssertEqual(fixture.caret, 5)
        XCTAssertFalse(try XCTUnwrap(panel.buttons[.cut]).isEnabled, "The selection went with the cut")

        // Without Full Access the clipboard keys are off and say why.
        fixture.text.selectedRange = NSRange(location: 0, length: 4)
        fixture.keyboard.hasFullAccess = false
        fixture.pasteboard = nil
        for action in [KeyboardEditAction.copy, .cut, .paste] {
            let button = try XCTUnwrap(panel.buttons[action])
            XCTAssertFalse(button.isEnabled, "\(action)")
            XCTAssertEqual(button.accessibilityHint, String(localized: "需要允许键盘完全访问"))
            fixture.keyboard.performEditAction(action)
        }
        XCTAssertNil(fixture.pasteboard)
        XCTAssertEqual(fixture.text.text, "keep  text")
        XCTAssertEqual(fixture.pasteboardReads, 0, "No clipboard read without Full Access")
        let notice = try XCTUnwrap(fixture.descendants.compactMap { $0 as? UILabel }.first { $0.accessibilityIdentifier == "vime.edit.notice" })
        XCTAssertFalse(notice.isHidden)
        XCTAssertEqual(notice.text, String(localized: "复制、剪切和粘贴需允许完全访问"))
        // The caret and editing keys still work.
        XCTAssertTrue(try XCTUnwrap(panel.buttons[.left]).isEnabled)
        XCTAssertTrue(try XCTUnwrap(panel.buttons[.deleteBackward]).isEnabled)
        fixture.keyboard.hasFullAccess = true
        XCTAssertTrue(notice.isHidden)
    }

    func testPasteInsertsLiteralTextAndReplacesASelection() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        fixture.text.text = "ab"
        fixture.place(1)
        fixture.keyboard.openEditPanel()
        fixture.pasteboard = nil
        try fixture.tap(.paste)
        XCTAssertEqual(fixture.text.text, "ab", "An empty clipboard pastes nothing")
        fixture.pasteboard = "(x) 👩🏽‍💻\n二行"
        try fixture.tap(.paste)
        XCTAssertEqual(fixture.text.text, "a(x) 👩🏽‍💻\n二行b")
        XCTAssertEqual(fixture.keyboard.panel, .edit, "The panel stays open for more edits")
        fixture.text.selectedRange = NSRange(location: 0, length: 1)
        fixture.pasteboard = "Z"
        try fixture.tap(.paste)
        XCTAssertEqual(fixture.text.text, "Z(x) 👩🏽‍💻\n二行b")
    }

    func testTransformKeyIsHiddenWhileOff() async throws {
        try XCTSkipIf(KeyboardEditPanel.offersTransforms)
        let fixture = try await Fixture()
        defer { fixture.close() }
        fixture.keyboard.openEditPanel()
        let panel = try XCTUnwrap(fixture.keyboard.editPanel)
        XCTAssertNil(panel.buttons[.transform])
        fixture.keyboard.layoutIfNeeded()
        let paste = try XCTUnwrap(panel.buttons[.paste]), wordRight = try XCTUnwrap(panel.buttons[.wordRight])
        XCTAssertGreaterThan(paste.frame.width, wordRight.frame.width * 2.5, "粘贴 fills the freed cell")
    }

    func testTransformRewritesTheSelectionInPlace() async throws {
        try XCTSkipUnless(KeyboardEditPanel.offersTransforms, "转换 is off")
        let fixture = try await Fixture()
        defer { fixture.close() }
        fixture.keyboard.textTransformConverter = { text, config in config == "s2t.json" ? text.replacingOccurrences(of: "软件", with: "軟件") : nil }
        fixture.text.text = "用 vime 软件"
        fixture.place(0)
        fixture.keyboard.openEditPanel()
        let panel = try XCTUnwrap(fixture.keyboard.editPanel)
        let transform = try XCTUnwrap(panel.buttons[.transform])
        XCTAssertFalse(transform.isEnabled, "Nothing selected")
        XCTAssertEqual(transform.accessibilityHint, String(localized: "先在文本中选中文字"))

        fixture.text.selectedRange = NSRange(location: 2, length: 4)
        fixture.keyboard.hostContextDidChange()
        XCTAssertTrue(transform.isEnabled)
        try fixture.tap(.transform)
        XCTAssertTrue(panel.showsTransforms)
        XCTAssertTrue(transform.isHidden, "The choices take the keys' place")
        fixture.keyboard.layoutIfNeeded()
        XCTAssertEqual(panel.transformButtons.map(\.accessibilityIdentifier),
                       ["vime.edit.transform.fullWidth", "vime.edit.transform.uppercase", "vime.edit.transform.capitalized"])
        XCTAssertEqual(panel.transformButtons[1].accessibilityValue, "VIME")
        let image = UIGraphicsImageRenderer(bounds: fixture.keyboard.bounds).image { fixture.keyboard.layer.render(in: $0.cgContext) }
        let attachment = XCTAttachment(image: image)
        attachment.name = "文本编辑-转换"; attachment.lifetime = .keepAlways; add(attachment)
        for button in panel.transformButtons + [panel.transformBack] {
            XCTAssertTrue(fixture.keyboard.bounds.contains(button.convert(button.bounds, to: fixture.keyboard)))
            XCTAssertGreaterThanOrEqual(button.bounds.height, 36)
        }
        panel.transformBack.sendActions(for: .touchUpInside)
        XCTAssertFalse(panel.showsTransforms)
        XCTAssertFalse(transform.isHidden)
        XCTAssertEqual(fixture.text.text, "用 vime 软件", "返回 changes nothing")

        try fixture.tap(.transform)
        panel.transformButtons[1].sendActions(for: .touchUpInside)
        XCTAssertEqual(fixture.text.text, "用 VIME 软件")
        XCTAssertFalse(panel.showsTransforms)
        XCTAssertEqual(fixture.keyboard.panel, .edit, "The panel stays open")

        // Chinese script, through the converter.
        fixture.text.selectedRange = NSRange(location: 7, length: 2)
        fixture.keyboard.hostContextDidChange()
        try fixture.tap(.transform)
        let traditional = try XCTUnwrap(panel.transformButtons.first { $0.accessibilityIdentifier == "vime.edit.transform.traditional" })
        traditional.sendActions(for: .touchUpInside)
        XCTAssertEqual(fixture.text.text, "用 VIME 軟件")

        // Losing the selection while choosing puts the keys back.
        fixture.text.selectedRange = NSRange(location: 2, length: 4)
        fixture.keyboard.hostContextDidChange()
        try fixture.tap(.transform)
        XCTAssertTrue(panel.showsTransforms)
        fixture.place(0)
        fixture.keyboard.hostContextDidChange()
        XCTAssertFalse(panel.showsTransforms)
        XCTAssertEqual(fixture.text.text, "用 VIME 軟件")
    }

    func testBackspaceAndNewlineEditAtTheCaret() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        fixture.text.text = "abc"
        fixture.place(2)
        fixture.keyboard.openEditPanel()
        try fixture.tap(.deleteBackward)
        XCTAssertEqual(fixture.text.text, "ac")
        try fixture.tap(.newline)
        XCTAssertEqual(fixture.text.text, "a\nc")
        XCTAssertEqual(fixture.caret, 2)
        fixture.keyboard.headerArrow()
        XCTAssertEqual(fixture.keyboard.panel, .keyboard)
        fixture.keyboard.performEditAction(.deleteBackward)
        XCTAssertEqual(fixture.text.text, "a\nc", "A closed panel ignores late actions")
    }

    func testHeldKeysRepeatUntilReleased() async throws {
        let panel = KeyboardEditPanel(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        var actions: [KeyboardEditAction] = []
        panel.onAction = { actions.append($0) }
        let left = try XCTUnwrap(panel.buttons[.left])
        left.sendActions(for: .touchDown)
        XCTAssertEqual(actions, [.left])
        XCTAssertFalse(panel.isRepeating, "The press itself is no repeat")
        try await Task.sleep(for: .seconds(KeyboardEditPanel.repeatDelay + KeyboardEditPanel.repeatInterval * 4))
        XCTAssertGreaterThan(actions.count, 2, "Holding repeats")
        XCTAssertTrue(panel.isRepeating)
        left.sendActions(for: .touchUpInside)
        XCTAssertFalse(panel.isRepeating)
        let held = actions.count
        try await Task.sleep(for: .seconds(KeyboardEditPanel.repeatInterval * 3))
        XCTAssertEqual(actions.count, held, "Releasing stops the repeat and does not add a tap")
        // An activation without a touch-down (VoiceOver) acts once.
        actions = []
        try XCTUnwrap(panel.buttons[.right]).sendActions(for: .touchUpInside)
        XCTAssertEqual(actions, [.right])
        try XCTUnwrap(panel.buttons[.paste]).sendActions(for: .touchUpInside)
        XCTAssertEqual(actions, [.right, .paste])
        // A press that slides off and back acts on its touch-down only.
        actions = []
        let delete = try XCTUnwrap(panel.buttons[.deleteBackward])
        delete.sendActions(for: .touchDown)
        delete.sendActions(for: .touchDragExit)
        delete.sendActions(for: .touchUpInside)
        XCTAssertEqual(actions, [.deleteBackward])
    }

    // MARK: Fixture

    @MainActor private final class Fixture {
        let keyboard: KeyboardView
        let session = KeyboardSession()
        let text = UITextView()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 900))
        let preferences: KeyboardPreferences
        let host: KeyboardHostConnection
        let layout = KeyboardProxyCursorLayout()
        var pasteboard: String?
        var pasteboardReads = 0
        private let suite: String
        var descendants: [UIView] {
            func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
            return all(keyboard)
        }
        var caret: Int { text.selectedRange.location }

        init() async throws {
            suite = "vime.edit.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            preferences = KeyboardPreferences(defaults: defaults)
            preferences.candidateRanking = .engine; preferences.phraseSuggestions = false
            preferences.sound = false; preferences.hapticIntensity = 0
            preferences.clipboardSuggestions = false
            let clipboard = KeyboardClipboard(changeCount: { 1 }, readText: { nil }, history: ClipboardHistoryStore(inMemory: true))
            keyboard = KeyboardView(frame: CGRect(x: 0, y: 400, width: 440, height: 350), session: session,
                preferences: preferences, clipboard: clipboard)
            let text = text, layout = layout
            let width = keyboard.bounds.width
            // The extension's proxy moves: a zero move collapses the selection
            // to its end and records the context; later moves step over it.
            host = KeyboardHostConnection(setMarkedText: { text.setMarkedText($0, selectedRange: $1) },
                unmarkText: { text.unmarkText() }, insertText: { text.insertText($0) }, deleteBackward: { text.deleteBackward() },
                moveCursor: { horizontal, vertical in
                    let value = text.text! as NSString
                    if horizontal == 0 && vertical == 0 {
                        let end = NSMaxRange(text.selectedRange)
                        text.selectedRange = NSRange(location: end, length: 0)
                        layout.beginGesture(before: value.substring(to: end), after: value.substring(from: end), width: width - 48)
                        return
                    }
                    let offset = layout.moveInGesture(horizontal: horizontal, vertical: vertical)
                    text.selectedRange = NSRange(location: text.selectedRange.location + offset, length: 0)
                })
            let host = host
            keyboard.onEditsAndPreeditChange = { host.apply($0, preedit: $1) }
            keyboard.onPreeditChange = { host.updatePreedit($0) }
            keyboard.learningContextProvider = {
                let value = text.text! as NSString, range = text.selectedRange
                let before = value.substring(to: range.location), mark = host.markedText ?? ""
                return .init(document: "edit-fixture", before: !mark.isEmpty && before.hasSuffix(mark)
                    ? String(before.dropLast(mark.count)) : before,
                    after: value.substring(from: NSMaxRange(range)), hasSelection: range.length > 0)
            }
            keyboard.selectedTextProvider = {
                let range = text.selectedRange
                return range.length == 0 ? nil : (text.text! as NSString).substring(with: range)
            }
            keyboard.editPasteboard = KeyboardEditPasteboard(
                readText: { [unowned self] in self.pasteboardReads += 1; return self.pasteboard },
                writeText: { [unowned self] in self.pasteboard = $0 })
            window.rootViewController = UIViewController()
            window.rootViewController?.view.addSubview(text)
            window.rootViewController?.view.addSubview(keyboard)
            window.isHidden = false
            text.becomeFirstResponder()
            keyboard.layoutIfNeeded()
            let deadline = Date().addingTimeInterval(3)
            while clipboard.isLoading, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        }

        func place(_ location: Int) { text.selectedRange = NSRange(location: location, length: 0) }

        func button(_ id: String) throws -> UIButton {
            try XCTUnwrap(descendants.compactMap { $0 as? UIButton }.first { $0.accessibilityIdentifier == id }, id)
        }

        /// A tap as UIKit delivers it: repeating keys act on touch-down.
        func tap(_ action: KeyboardEditAction) throws {
            let button = try XCTUnwrap(keyboard.editPanel?.buttons[action])
            XCTAssertTrue(button.isEnabled, "\(action)")
            if action.repeats {
                button.sendActions(for: .touchDown)
                button.sendActions(for: .touchUpInside)
            } else {
                button.sendActions(for: .touchUpInside)
            }
        }

        func close() {
            keyboard.stopInteractions(); keyboard.setClipboardActive(false); window.isHidden = true
            preferences.store.removePersistentDomain(forName: suite)
        }
    }
}
