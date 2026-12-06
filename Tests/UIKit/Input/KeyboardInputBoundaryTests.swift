import XCTest
import UIKit

@MainActor
final class KeyboardInputBoundaryTests: XCTestCase {
    /// Bilibili's comment box left the caret before 我 when 我在测试 was
    /// inserted after an emptied mark; the commit now replaces the mark.
    func testCommitReplacesTheMarkWithTheCaretAtItsEnd() {
        var calls: [String] = []
        let host = KeyboardHostConnection(
            setMarkedText: { calls.append("mark \($0) \($1.location),\($1.length)") },
            unmarkText: { calls.append("unmark") }, insertText: { calls.append("insert \($0)") },
            deleteBackward: { calls.append("delete") })
        host.updatePreedit(KeyboardPreedit(text: "wo zai ce shi"))
        calls.removeAll()
        host.apply([.insert("我在测试"), .insert(" ")])
        XCTAssertEqual(calls, ["mark 我在测试  5,0", "unmark"], "text typed in the same step joins the commit")
        XCTAssertNil(host.markedText)

        let field = UITextView()
        let real = KeyboardHostConnection(setMarkedText: { field.setMarkedText($0, selectedRange: $1) },
            unmarkText: { field.unmarkText() }, insertText: { field.insertText($0) }, deleteBackward: { field.deleteBackward() })
        field.insertText("前")
        real.updatePreedit(KeyboardPreedit(text: "wozai"))
        real.apply([.insert("我在")])
        XCTAssertEqual(field.text, "前我在")
        XCTAssertNil(field.markedTextRange)
        XCTAssertEqual(field.selectedRange, NSRange(location: 3, length: 0))
    }

    /// A remote proxy can run insertText before a setMarkedText queued ahead
    /// of it: 1 then - typed -1, あ then 、 typed 、あ, in every app.
    func testCommitAndFollowingTextKeepTheirOrderWhenTheProxyDefersMarks() {
        let field = UITextView()
        var deferred: [() -> Void] = []
        let host = KeyboardHostConnection(
            setMarkedText: { text, range in deferred.append { field.setMarkedText(text, selectedRange: range) } },
            unmarkText: { deferred.append { field.unmarkText() } },
            insertText: { field.insertText($0) }, deleteBackward: { field.deleteBackward() },
            adjustInsertionPosition: { offset in
                if let position = field.position(from: field.selectedTextRange!.start, offset: offset) {
                    field.selectedTextRange = field.textRange(from: position, to: position)
                }
            })
        func flush() { let pending = deferred; deferred = []; pending.forEach { $0() } }
        for (preedit, edits, expected) in [("1", [KeyboardEdit.insert("1"), .insert("-")], "1-"),
                                           ("あ", [.insert("あ"), .insert("、")], "あ、"),
                                           ("あ", [.insert("あ"), .insertPair(opening: "「", closing: "」")], "あ「」")] {
            field.text = ""
            host.updatePreedit(KeyboardPreedit(text: preedit)); flush()
            host.apply(edits, preedit: nil); flush()
            XCTAssertEqual(field.text, expected)
            XCTAssertNil(field.markedTextRange)
        }
    }

    func testNativeByteSelectionAndHostCaretUpdates() throws {
        let text = "中😀wen"
        let preedit = try XCTUnwrap(KeyboardPreedit.fromUTF8(text, selectedRange: NSRange(location: 3, length: 4)))
        XCTAssertEqual(preedit.selectedRange, NSRange(location: 1, length: 2))
        XCTAssertNil(KeyboardPreedit.fromUTF8(text, selectedRange: NSRange(location: 1, length: 0)))
        XCTAssertNil(KeyboardPreedit(text: text, selectedRange: NSRange(location: 2, length: 0)))
        XCTAssertNil(KeyboardPreedit.fromUTF8(text, selectedRange: NSRange(location: NSNotFound, length: 1)))
        XCTAssertEqual(KeyboardPreedit(text: text).selectedRange, NSRange(location: 6, length: 0))
        var selections: [NSRange] = []
        var inserted: [String] = []
        let host = KeyboardHostConnection(setMarkedText: { _, range in selections.append(range) },
            unmarkText: {}, insertText: { inserted.append($0) }, deleteBackward: {})
        host.updatePreedit(preedit)
        host.updatePreedit(preedit)
        host.updatePreedit(KeyboardPreedit(text: text))
        XCTAssertEqual(selections, [NSRange(location: 1, length: 2), NSRange(location: 6, length: 0)],
                       "Same text with a new caret must reach the host; identical state is deduplicated")
        host.apply([.insert("中文")])
        XCTAssertNil(host.markedText)
        XCTAssertEqual(inserted, [], "the commit replaces the mark instead of inserting after it")
        XCTAssertEqual(selections.last, NSRange(location: 2, length: 0))
    }

    func testCandidateTokensRejectReorderedListsAndOtherSessions() throws {
        let session = KeyboardSession()
        _ = session.type("nihongo")
        let oldToken = try XCTUnwrap(session.candidatePresentations.first?.selectionToken)
        let revision = session.revision
        session.acceptCandidateUpdate(Array(session.candidateSnapshots.reversed()), revision: revision, supplementary: false)
        XCTAssertEqual(session.revision, revision)
        XCTAssertTrue(session.chooseCandidate(oldToken).isEmpty, "Replacing the primary list must invalidate old UI identities")
        let currentToken = try XCTUnwrap(session.candidatePresentations.first?.selectionToken)
        let other = KeyboardSession()
        _ = other.type("nihongo")
        XCTAssertTrue(other.chooseCandidate(currentToken).isEmpty)
        let text = try XCTUnwrap(session.candidates.first)
        XCTAssertEqual(session.chooseCandidate(currentToken), [.insert(text)])
        session.reset(); _ = session.type("nihongo")
        XCTAssertTrue(session.chooseCandidate(currentToken).isEmpty)
    }

    func testIndependentBackendPresentationAndPanelReuse() throws {
        let session = BoundarySession()
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: session)
        keyboard.layoutIfNeeded()
        var preedit: KeyboardPreedit?
        keyboard.onPreeditChange = { preedit = $0 }
        session.onCandidatesChange?()
        XCTAssertEqual(preedit?.selectedRange, NSRange(location: 1, length: 3))
        XCTAssertEqual(try button("vime.key.language", in: keyboard).accessibilityValue, "中文")
        XCTAssertEqual(try button("vime.key.language", in: keyboard).accessibilityLabel, "中文英文切换")
        XCTAssertFalse(descendants(keyboard).contains { $0.accessibilityIdentifier == "vime.key.prolonged" })
        XCTAssertEqual(try button("vime.key.return", in: keyboard).title(for: .normal), "确认")
        try button("vime.candidates.expand", in: keyboard).sendActions(for: .touchUpInside)
        keyboard.layoutIfNeeded()
        let label = "候选词：中文，zhōng wén"
        let panelButton = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? UIButton }.first {
            $0.accessibilityLabel == label && $0.superview is UIScrollView
        })
        session.onCandidatesChange?()
        XCTAssertTrue(descendants(keyboard).contains { $0 === panelButton }, "Candidate refresh must reuse panel buttons")
        var edits: [KeyboardEdit] = []
        keyboard.onEdit = { edits += $0 }
        panelButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(session.chosenToken?.index, 42, "Native selection identity is not the displayed button's zero-based position")
        XCTAssertEqual(edits, [.insert("中文")])
        XCTAssertNil(preedit)
    }

    func testAsyncCommitsStayOrderedAndRejectOldHostEpoch() {
        let session = BoundarySession()
        let keyboard = KeyboardView(frame: .zero, session: session)
        var edits: [KeyboardEdit] = []
        keyboard.onEdit = { edits += $0 }
        session.onCommittedEdits?(KeyboardCommitBatch(hostEpoch: session.hostEpoch, edits: [.insert("一")]))
        session.onCandidatesChange?()
        session.onCommittedEdits?(KeyboardCommitBatch(hostEpoch: session.hostEpoch, edits: [.insert("二")]))
        let previousEpoch = session.hostEpoch
        keyboard.resetComposition()
        session.onCommittedEdits?(KeyboardCommitBatch(hostEpoch: previousEpoch, edits: [.insert("旧宿主")]))
        session.onCommittedEdits?(KeyboardCommitBatch(hostEpoch: session.hostEpoch, edits: [.insert("三")]))
        XCTAssertEqual(edits, [.insert("一"), .insert("二"), .insert("三")])
    }

    func testEveryPanelExitStopsExpandedCandidateWork() throws {
        let session = BoundarySession()
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: session)
        keyboard.layoutIfNeeded()
        for exit in ["settings", "reset", "commit", "close"] {
            try button("vime.candidates.expand", in: keyboard).sendActions(for: .touchUpInside)
            XCTAssertTrue(session.expandedCandidates)
            switch exit {
            case "settings":
                try button("vime.brand.settings", in: keyboard).sendActions(for: .touchUpInside)
                try button("vime.panel.close", in: keyboard).sendActions(for: .touchUpInside)
            case "reset": keyboard.resetComposition()
            case "commit":
                let candidate = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? UIButton }
                    .first { $0.superview is UIScrollView && $0.accessibilityLabel == "候选词：中文，zhōng wén" })
                candidate.sendActions(for: .touchUpInside)
            default: try button("vime.panel.close", in: keyboard).sendActions(for: .touchUpInside)
            }
            XCTAssertFalse(session.expandedCandidates, exit)
            session.markedText = KeyboardPreedit(text: "中wen")
            session.onCandidatesChange?()
        }
    }

    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
    private func button(_ id: String, in view: UIView) throws -> UIButton {
        try XCTUnwrap(descendants(view).first { $0.accessibilityIdentifier == id } as? UIButton)
    }
}

/// Tests only: proves that UI has no dependency on azooKey state or kana modes.
@MainActor
private final class BoundarySession: KeyboardInputSession {
    var inputTraits = KeyboardInputTraits(language: .chinese, modeLabel: "拼", comma: "，", period: "。")
    var hostEpoch = 0
    var markedText = KeyboardPreedit(text: "中wen", selectedRange: NSRange(location: 1, length: 3))
    var isComposing: Bool { markedText != nil }
    var composition: String { markedText?.text ?? "" }
    let token = CandidateSelectionToken(sessionID: UUID(), generation: 0, index: 42, kind: .composition)
    var candidatePresentations: [CandidatePresentation] {
        isComposing ? [CandidatePresentation(text: "中文", source: .conversion, consumedInputCount: 8,
            correction: nil, selectionToken: token, detailAnnotation: "zhōng wén")] : []
    }
    var stripPresentations: [CandidatePresentation] { candidatePresentations }
    var showsStrip: Bool { isComposing }
    var candidatesAreCurrent = true
    var selectedIndex: Int? = nil
    var candidateResultReadyAt: TimeInterval? = nil
    var onCandidatesChange: (() -> Void)?
    var onCommittedEdits: ((KeyboardCommitBatch) -> Void)?
    var leftContextProvider: (() -> String?)?
    var learningContextProvider: (() -> KeyboardLearningContext?)?
    var chosenToken: CandidateSelectionToken?
    var expandedCandidates = false
    func setExpandedCandidates(_ enabled: Bool) { expandedCandidates = enabled }
    func chooseCandidate(_ token: CandidateSelectionToken) -> [KeyboardEdit] {
        guard isComposing, token == self.token else { return [] }
        chosenToken = token; markedText = nil
        return [.insert("中文")]
    }
    func type(_ text: String) -> [KeyboardEdit] { [] }
    func backspace() -> [KeyboardEdit] { [] }
    func space() -> [KeyboardEdit] { [] }
    func enter() -> [KeyboardEdit] { [] }
    func confirm() -> [KeyboardEdit] { [] }
    func confirmAll() -> [KeyboardEdit] { [] }
    func dismissSuggestions() {}
    func insertLiteral(_ text: String) -> [KeyboardEdit] { [.insert(text)] }
    func activateEnglish() -> [KeyboardEdit] { [] }
    func toggleEnglish() -> [KeyboardEdit] { [] }
    func togglePrimaryVariant() -> [KeyboardEdit] { [] }
    func updateIntelligence(ranking: CandidateRankingMode, suggestionsEnabled: Bool) {}
    func reset(preservingContext: Bool) { if !preservingContext { hostEpoch += 1 }; markedText = nil }
    func didApplyEdits(_ edits: [KeyboardEdit]) {}
    func invalidateLearningFeedback() {}
    func takeInputTiming() -> TimeInterval? { nil }
}
