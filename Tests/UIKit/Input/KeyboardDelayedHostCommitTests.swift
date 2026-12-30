import XCTest
import UIKit

@MainActor
final class KeyboardDelayedHostCommitTests: XCTestCase {
    func testRepeatedPreeditDoesNotReadBackOrHideExternalChanges() throws {
        let controller = DelayedHostController()
        controller.loadViewIfNeeded(); controller.viewWillAppear(false)
        defer { controller.viewWillDisappear(false); controller.viewDidDisappear(false) }
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        let keyboard = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? KeyboardView }.first)
        let proxy = controller.proxy
        let mark = KeyboardPreedit(text: "zaoshang")
        keyboard.onPreeditChange?(mark)
        proxy.reads = 0
        keyboard.onPreeditChange?(mark)
        XCTAssertEqual(proxy.reads, 0)
        let moved = try XCTUnwrap(KeyboardPreedit(text: mark.text, selectedRange: NSRange(location: 3, length: 0)))
        keyboard.onPreeditChange?(moved)
        XCTAssertEqual(proxy.text.selectedRange.location, 3)
        XCTAssertGreaterThan(proxy.reads, 0)
        // A late publication must not adopt an unrelated edit as our own.
        proxy.publish(before: "teazaoshang", after: "")
        keyboard.onPreeditChange?(moved)
        controller.selectionDidChange(nil)
        XCTAssertEqual(keyboard.learningContextProvider?()?.before, "teazaoshang")
        keyboard.onPreeditChange?(nil)
        proxy.publish(before: "coffee", after: " cake")
        XCTAssertEqual(keyboard.learningContextProvider?()?.before, "coffee")
        XCTAssertEqual(keyboard.learningContextProvider?()?.after, " cake")
    }

    func testCalculationReplacementReceiptsPreserveNewInputAcrossQueuedHostStages() throws {
        let preferences = KeyboardPreferences(), previousLayout = preferences.nineKeyNumbers
        let previousSymbols = preferences.numberSymbols
        preferences.nineKeyNumbers = true
        preferences.numberSymbols = ["+"]
        defer { preferences.nineKeyNumbers = previousLayout; preferences.numberSymbols = previousSymbols }
        let controller = DelayedHostController()
        controller.loadViewIfNeeded(); controller.viewWillAppear(false)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIViewController()
        controller.view.frame = CGRect(x: 0, y: 240, width: 440, height: 350)
        window.rootViewController?.view.addSubview(controller.view); window.isHidden = false
        defer { controller.viewWillDisappear(false); window.isHidden = true }
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        let keyboard = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? KeyboardView }.first)
        func key(title: String) throws -> KeyboardKey {
            try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardKey }.first { $0.title(for: .normal) == title })
        }
        try key(title: "123").action?()
        for value in ["1", "+", "1"] {
            if value == "+" {
                let symbol = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? UIButton }.first {
                    $0.accessibilityIdentifier == "vime.number.+"
                })
                symbol.sendActions(for: .touchUpInside)
            } else { try key(title: value).action?() }
            controller.proxy.acknowledge()
        }
        keyboard.hostContextDidChange()
        let result = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? UIButton }.first {
            $0.accessibilityIdentifier == "vime.calculation.0"
        })
        controller.proxy.captureStages = true
        result.sendActions(for: .touchUpInside)
        XCTAssertEqual(controller.proxy.text.text, "2")
        let replacementStages = controller.proxy.stages
        try key(title: "ABC").action?()
        try key(title: "W").action?()
        controller.proxy.acknowledge()
        controller.textDidChange(nil)
        XCTAssertEqual(keyboard.accessibilityValue, "输入中：w")
        for (before, after) in replacementStages {
            controller.proxy.publish(before: before, after: after)
            controller.textDidChange(nil); controller.selectionDidChange(nil)
            XCTAssertEqual(keyboard.accessibilityValue, "输入中：w", "Late replacement state must not clear the next reading")
        }
        controller.proxy.acknowledge(); controller.textDidChange(nil)
        XCTAssertEqual(controller.proxy.text.text, "2w")
    }

    func testEmptyFieldCommitReceiptWithNilContextExcludingOwnedMark() throws {
        let receipt = try XCTUnwrap(KeyboardPartialCommitReceipt(document: "A", before: nil, after: nil,
            selection: nil, ownedMark: "とうきょう", edits: [.insert("東京")], preedit: nil))
        XCTAssertTrue(receipt.acknowledges(document: "A", before: "東京", after: nil, selection: nil))
        XCTAssertTrue(receipt.acknowledges(document: "A", before: "東京", after: "", selection: nil))
        XCTAssertFalse(receipt.acknowledges(document: "A", before: nil, after: nil, selection: nil))
        XCTAssertFalse(receipt.acknowledges(document: "B", before: "東京", after: nil, selection: nil))
    }

    func testSuggestionCommitWithoutMarkedTextRecognizesDelayedReceipt() throws {
        let receipt = try XCTUnwrap(KeyboardPartialCommitReceipt(document: "A",
            before: "コーヒーを", after: "", selection: nil, ownedMark: nil,
            edits: [.insert("飲む")], preedit: nil))
        XCTAssertTrue(receipt.acknowledges(document: "A", before: "コーヒーを飲む", after: "", selection: nil))
        XCTAssertFalse(receipt.acknowledges(document: "B", before: "コーヒーを飲む", after: "", selection: nil))
        XCTAssertFalse(receipt.acknowledges(document: "A", before: "コーヒーを買う", after: "", selection: nil))
    }

    func testFullCommitReceiptRecognizesDelayedNotificationsAndNewPreedit() throws {
        var receipt = try XCTUnwrap(KeyboardPartialCommitReceipt(document: "A",
            before: "昨日はし", after: "。", selection: nil, ownedMark: "はし",
            edits: [.insert("箸")], preedit: nil))
        for before in ["昨日はし", "昨日", "昨日箸"] {
            XCTAssertTrue(receipt.acknowledges(document: "A", before: before, after: "。", selection: nil))
        }
        receipt.updatePreedit(KeyboardPreedit(text: "を"))
        XCTAssertTrue(receipt.acknowledges(document: "A", before: "昨日箸を", after: "。", selection: nil))
        XCTAssertFalse(receipt.acknowledges(document: "B", before: "昨日箸", after: "。", selection: nil))
        XCTAssertFalse(receipt.acknowledges(document: "A", before: "昨日", after: "箸。", selection: nil))
        XCTAssertFalse(receipt.acknowledges(document: "A", before: "昨日別の文章", after: "。", selection: nil))
    }

    func testFullCommitNotificationPreservesTheNextComposition() async throws {
        let controller = DelayedHostController()
        controller.loadViewIfNeeded(); controller.viewWillAppear(false)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIViewController()
        controller.view.frame = CGRect(x: 0, y: 240, width: 440, height: 350)
        window.rootViewController?.view.addSubview(controller.view); window.isHidden = false
        defer { controller.viewWillDisappear(false); window.isHidden = true }
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        let keyboard = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? KeyboardView }.first)
        keyboard.layoutIfNeeded()
        func key(_ id: String) throws -> KeyboardKey {
            try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.key." + id } as? KeyboardKey)
        }
        for c in "hashi" { try key(String(c)).action?() }
        let deadline = Date().addingTimeInterval(10)
        var candidate: UIButton?
        while candidate == nil && Date() < deadline {
            candidate = descendants(keyboard).compactMap { $0 as? UIButton }.first {
                $0.title(for: .normal) == "箸" && $0.isUserInteractionEnabled
            }
            if candidate == nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        try XCTUnwrap(candidate).sendActions(for: .touchUpInside)
        try key("w").action?()
        controller.proxy.acknowledge()
        controller.textDidChange(nil); controller.selectionDidChange(nil)
        XCTAssertEqual(controller.proxy.text.text, "箸w")
        XCTAssertEqual(keyboard.accessibilityValue, "输入中：w")
    }

    func testPartialReceiptRejectsCaretFieldAndExternalTextChanges() throws {
        var receipt = try XCTUnwrap(KeyboardPartialCommitReceipt(document: "document-A",
            before: "昨日てんあんはんてん", after: "。", selection: nil,
            ownedMark: "てんあんはんてん", edits: [.insert("天")], preedit: KeyboardPreedit(text: "あんはんてん")))
        XCTAssertTrue(receipt.acknowledges(document: "document-A", before: "昨日天", after: "。", selection: nil))
        XCTAssertTrue(receipt.acknowledges(document: "document-A", before: "昨日天あんはんてん", after: "。", selection: nil))
        XCTAssertFalse(receipt.acknowledges(document: "document-B", before: "昨日天あんはんてん", after: "。", selection: nil))
        XCTAssertFalse(receipt.acknowledges(document: "document-A", before: "昨日天", after: "あんはんてん。", selection: nil))
        XCTAssertFalse(receipt.acknowledges(document: "document-A", before: "昨日天改写", after: "。", selection: nil))
        XCTAssertFalse(receipt.acknowledges(document: "document-A", before: "昨日天あんはんてん", after: "。", selection: "天"))
        XCTAssertFalse(receipt.acknowledges(document: "document-A", before: nil, after: "。", selection: nil))
        receipt.updatePreedit(KeyboardPreedit(text: "あんはんて"))
        XCTAssertTrue(receipt.acknowledges(document: "document-A", before: "昨日天あんはんて", after: "。", selection: nil))
    }

    func testReceiptHandlesContextWindowChangingAfterPartialCommit() throws {
        let receipt = try XCTUnwrap(KeyboardPartialCommitReceipt(document: "A",
            before: String(repeating: "旧", count: 8) + "てんあんはんてん", after: "。", selection: nil,
            ownedMark: "てんあんはんてん", edits: [.insert("天")], preedit: KeyboardPreedit(text: "あんはんてん")))
        // A shorter replacement reveals an extra older character in a 16-kana window.
        XCTAssertTrue(receipt.acknowledges(document: "A", before: String(repeating: "旧", count: 9) + "天あんはんてん",
            after: "。", selection: nil))
        XCTAssertTrue(receipt.acknowledges(document: "A", before: "旧天あんはんてん", after: "。", selection: nil))
        XCTAssertFalse(receipt.acknowledges(document: "A", before: "旧天別の文章", after: "。", selection: nil))
        XCTAssertFalse(receipt.acknowledges(document: "A", before: "", after: "。", selection: nil))
    }

    func testExpandedTianCandidateSurvivesDelayedHostAcknowledgement() async throws {
        try await exerciseHost()
    }

    func testExpandedTianCandidateSurvivesEveryQueuedWriteStage() async throws {
        try await exerciseHost(replayStages: true)
    }

    func testPartialCommitWithContextExcludingMarkedText() async throws {
        try await exerciseHost(excludesMark: true)
    }

    func testPartialCommitNeverQueuesUnmarkAfterNewSuffix() async throws {
        try await exerciseHost(delaysUnmark: true)
    }

    private func exerciseHost(replayStages: Bool = false, excludesMark: Bool = false,
                              delaysUnmark: Bool = false) async throws {
        let controller = DelayedHostController()
        controller.proxy.excludesMark = excludesMark
        controller.proxy.delaysUnmark = delaysUnmark
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIViewController()
        controller.view.frame = CGRect(x: 0, y: 240, width: 440, height: 350)
        window.rootViewController?.view.addSubview(controller.view)
        window.isHidden = false
        defer { controller.viewWillDisappear(false); window.isHidden = true }
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        let keyboard = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? KeyboardView }.first)
        keyboard.layoutIfNeeded()
        func button(_ id: String) throws -> UIButton {
            try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == id } as? UIButton)
        }
        for c in "tennanhantenn" { (try button("vime.key.\(c)") as? KeyboardKey)?.action?() }
        try button("vime.candidates.expand").sendActions(for: .touchUpInside)
        let deadline = Date().addingTimeInterval(10)
        var prefix: UIButton?
        while prefix == nil && Date() < deadline {
            prefix = descendants(keyboard).compactMap { $0 as? UIButton }.first {
                $0.title(for: .normal) == "天" && $0.superview is UIScrollView && $0.isUserInteractionEnabled
            }
            if prefix == nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        controller.proxy.captureStages = replayStages
        try XCTUnwrap(prefix).sendActions(for: .touchUpInside)
        controller.proxy.deliverQueuedUnmark()
        XCTAssertEqual(controller.proxy.text.text, "天あんはんてん")
        XCTAssertEqual(keyboard.accessibilityValue, "输入中：あんはんてん")
        // The proxy returns the pre-insertion context during the write, then
        // publishes the new text through textDidChange after the write returns.
        if replayStages {
            let stages = controller.proxy.stages
            controller.proxy.acknowledge()
            controller.textDidChange(nil)
            for (before, after) in stages {
                controller.proxy.publish(before: before, after: after)
                controller.textDidChange(nil)
                controller.selectionDidChange(nil)
                XCTAssertEqual(keyboard.accessibilityValue, "输入中：あんはんてん", "Queued own-write stage must not reset")
            }
        }
        controller.proxy.acknowledge()
        controller.textDidChange(nil)
        controller.selectionDidChange(nil)
        XCTAssertEqual(keyboard.accessibilityValue, "输入中：あんはんてん")
        XCTAssertEqual(controller.proxy.text.text(in: try XCTUnwrap(controller.proxy.text.markedTextRange)), "あんはんてん")
        // Genuine caret movement must still reset, even immediately after a
        // partial commit. Do not mask host changes with a timer or grace period.
        controller.proxy.text.unmarkText()
        controller.proxy.text.selectedRange = NSRange(location: 0, length: 0)
        controller.proxy.acknowledge()
        controller.selectionDidChange(nil)
        XCTAssertFalse(keyboard.accessibilityValue?.hasPrefix("输入中：") ?? true)
        XCTAssertEqual(controller.proxy.text.text, "天あんはんてん")
    }
}

@MainActor
private final class DelayedHostController: KeyboardViewController {
    let proxy = DelayedDocumentProxy()
    override var textDocumentProxy: any UITextDocumentProxy { proxy }
}

/// Exercises the actual extension controller, not a parallel copy of its logic.
@MainActor
private final class DelayedDocumentProxy: NSObject, UITextDocumentProxy {
    let text = UITextView()
    let documentIdentifier = UUID()
    var documentInputMode: UITextInputMode? { nil }
    var hasText: Bool { text.hasText }
    var keyboardType: UIKeyboardType = .default
    var returnKeyType: UIReturnKeyType = .default
    private var publishedBefore: String? = ""
    private var publishedAfter: String? = ""
    private var delayed = false
    var excludesMark = false
    var captureStages = false
    var delaysUnmark = false
    private var queuedUnmark = false
    var stages: [(String?, String?)] = []
    func publish(before: String?, after: String?) {
        publishedBefore = before; publishedAfter = after
    }
    private func context() -> (String?, String?) {
        if excludesMark, let mark = text.markedTextRange {
            let start = text.offset(from: text.beginningOfDocument, to: mark.start)
            let end = text.offset(from: text.beginningOfDocument, to: mark.end)
            return ((text.text as NSString).substring(to: start), (text.text as NSString).substring(from: end))
        }
        return ((text.text as NSString).substring(to: text.selectedRange.location),
                (text.text as NSString).substring(from: NSMaxRange(text.selectedRange)))
    }
    private func capture() { if captureStages { stages.append(context()) } }
    var reads = 0
    var documentContextBeforeInput: String? { reads += 1; return publishedBefore }
    var documentContextAfterInput: String? { publishedAfter }
    var selectedText: String? {
        text.selectedRange.length == 0 ? nil : (text.text as NSString).substring(with: text.selectedRange)
    }
    func acknowledge() {
        delayed = false
        (publishedBefore, publishedAfter) = context()
    }
    func insertText(_ value: String) { delayed = true; text.insertText(value); capture() }
    func deleteBackward() { text.deleteBackward(); capture(); if !delayed { acknowledge() } }
    func adjustTextPosition(byCharacterOffset offset: Int) {
        text.selectedRange = NSRange(location: text.selectedRange.location + offset, length: 0)
        if !delayed { acknowledge() }
    }
    func setMarkedText(_ value: String, selectedRange: NSRange) {
        text.setMarkedText(value, selectedRange: selectedRange)
        capture()
        if !delayed { acknowledge() }
    }
    func unmarkText() {
        if delaysUnmark { queuedUnmark = true; return }
        text.unmarkText(); capture(); if !delayed { acknowledge() }
    }
    func deliverQueuedUnmark() {
        if queuedUnmark { text.unmarkText(); capture(); queuedUnmark = false }
    }
}

extension KeyboardDelayedHostCommitTests {
    func testDismissalRejectsLateCallbacksBeforeDidDisappear() {
        let controller = DelayedHostController()
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)
        controller.viewWillDisappear(false)
        defer { controller.viewDidDisappear(false) }
        controller.proxy.reads = 0
        controller.selectionDidChange(nil)
        controller.textDidChange(nil)
        XCTAssertEqual(controller.proxy.reads, 0)
    }

    func testSelectionIsNotAnEmptySentMessage() {
        let controller = DelayedHostController()
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)
        defer { controller.viewWillDisappear(false); controller.viewDidDisappear(false) }
        let proxy = controller.proxy
        proxy.text.text = "下午茶"
        proxy.text.selectedRange = NSRange(location: 3, length: 0)
        proxy.acknowledge()
        controller.textDidChange(nil)
        proxy.text.selectedRange = NSRange(location: 0, length: 3)
        proxy.acknowledge()
        controller.selectionDidChange(nil)
        XCTAssertNil(KeyboardSentMessage.shared.text())
    }
}
