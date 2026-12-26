import XCTest
import UIKit

/// A fixed candidate list, so the expanded panel can be checked and captured
/// with long Chinese and Japanese sentences without a conversion engine.
@MainActor
private final class FixedCandidateSession: KeyboardInputSession {
    let id = UUID()
    let inputTraits: KeyboardInputTraits
    var candidatePresentations: [CandidatePresentation]
    init(language: KeyboardInputLanguage, candidates: [String]) {
        inputTraits = KeyboardInputTraits(language: language, modeLabel: language.glyph)
        let id = id
        candidatePresentations = candidates.enumerated().map { index, text in
            var value = CandidatePresentation(text: text, source: .conversion, consumedInputCount: 1, correction: nil)
            value.selectionToken = CandidateSelectionToken(sessionID: id, generation: 1, index: index, kind: .composition)
            return value
        }
    }
    let hostEpoch = 0
    var isComposing: Bool { true }
    var composition = "reading"
    var leadingSyllables: [String] = []
    var currentLeadingSyllable: String?
    var pages: [Range<Int>] = []
    func candidatePage(offset: Int, limit: Int) -> [CandidatePresentation] {
        pages.append(offset..<(offset + limit))
        return Array(candidatePresentations.dropFirst(offset).prefix(limit))
    }
    var markedText: KeyboardPreedit? { KeyboardPreedit(text: composition) }
    var stripPresentations: [CandidatePresentation] { candidatePresentations }
    var showsStrip: Bool { true }
    var candidatesAreCurrent = true
    var selectedIndex: Int? = 0
    var candidateResultReadyAt: TimeInterval? { nil }
    var onCandidatesChange: (() -> Void)?
    var onCommittedEdits: ((KeyboardCommitBatch) -> Void)?
    var leftContextProvider: (() -> String?)?
    var learningContextProvider: (() -> KeyboardLearningContext?)?
    func type(_ text: String) -> [KeyboardEdit] { [] }
    func backspace() -> [KeyboardEdit] { [] }
    func space() -> [KeyboardEdit] { [] }
    func enter() -> [KeyboardEdit] { [] }
    func confirm() -> [KeyboardEdit] { [] }
    func confirmAll() -> [KeyboardEdit] { [] }
    func dismissSuggestions() {}
    func insertLiteral(_ text: String) -> [KeyboardEdit] { [] }
    func chooseCandidate(_ token: CandidateSelectionToken) -> [KeyboardEdit] { [] }
    func activateEnglish() -> [KeyboardEdit] { [] }
    func toggleEnglish() -> [KeyboardEdit] { [] }
    func togglePrimaryVariant() -> [KeyboardEdit] { [] }
    func updateIntelligence(ranking: CandidateRankingMode, suggestionsEnabled: Bool) {}
    func reset(preservingContext: Bool) {}
    func didApplyEdits(_ edits: [KeyboardEdit]) {}
    func invalidateLearningFeedback() {}
    func takeInputTiming() -> TimeInterval? { nil }
}

@MainActor
final class KeyboardCandidatePanelTests: XCTestCase {
    func testPanelAppendsOnlyNewPageAndRebindsOnNewGeneration() throws {
        let session = FixedCandidateSession(language: .chinese, candidates: (0..<98).map { "早餐\($0)" })
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 390, height: 320), session: session)
        keyboard.panel = .candidates
        keyboard.rebuildCandidatePanel()
        let first = try XCTUnwrap(keyboard.panelCandidates.first)
        keyboard.panelLimit = 80
        keyboard.rebuildCandidatePanel(appending: true)
        XCTAssertEqual(session.pages.last, 40..<80)
        XCTAssertTrue(first === keyboard.panelCandidates.first)
        XCTAssertEqual(keyboard.panelCandidates.last?.selectionToken, session.candidatePresentations[79].selectionToken)
        for i in session.candidatePresentations.indices {
            session.candidatePresentations[i].selectionToken = .init(sessionID: session.id, generation: 2,
                                                                    index: i, kind: .composition)
        }
        keyboard.panelLimit = 120
        keyboard.rebuildCandidatePanel(appending: true)
        XCTAssertEqual(session.pages.last, 0..<120)
        XCTAssertEqual(keyboard.panelCandidates.map(\.selectionToken), session.candidatePresentations.map(\.selectionToken))
        session.candidatesAreCurrent = false
        keyboard.rebuildCandidatePanel()
        XCTAssertTrue(keyboard.panelCandidates.allSatisfy { !$0.isUserInteractionEnabled })
    }

    func testPanelScrollRestoresStaleButtonsAndUpdatesSelectionBeforeAppending() throws {
        let session = FixedCandidateSession(language: .chinese, candidates: (0..<120).map { "水果\($0)" })
        let keyboard = KeyboardView(frame: .zero, session: session)
        keyboard.panel = .candidates
        session.candidatesAreCurrent = false
        keyboard.rebuildCandidatePanel()
        XCTAssertFalse(try XCTUnwrap(keyboard.panelCandidates.first).isUserInteractionEnabled)
        session.candidatesAreCurrent = true
        keyboard.panelLimit = 80
        keyboard.rebuildCandidatePanel(appending: true)
        XCTAssertTrue(keyboard.panelCandidates.allSatisfy { $0.isUserInteractionEnabled })
        session.selectedIndex = 2
        keyboard.panelLimit = 120
        keyboard.rebuildCandidatePanel(appending: true)
        XCTAssertEqual(session.pages.last, 0..<120)
    }

    func testSyllablesUpdateSelectionAndAvailabilityWithoutChangingTitles() throws {
        let session = FixedCandidateSession(language: .chinese, candidates: ["早上", "早餐"])
        let keyboard = KeyboardView(frame: .zero, session: session)
        keyboard.panel = .candidates
        session.leadingSyllables = ["zao", "zhao"]
        session.currentLeadingSyllable = "zao"
        keyboard.refreshSyllableColumn()
        let first = try XCTUnwrap(keyboard.syllableButtons.first)
        XCTAssertTrue(first.isSelected)
        session.currentLeadingSyllable = "zhao"
        session.candidatesAreCurrent = false
        keyboard.refreshSyllableColumn()
        XCTAssertFalse(first.isSelected)
        XCTAssertTrue(keyboard.syllableButtons[1].isSelected)
        XCTAssertFalse(first.isUserInteractionEnabled)
        session.candidatesAreCurrent = true
        keyboard.panel = .keyboard
        keyboard.refresh()
        keyboard.panel = .candidates
        keyboard.refresh()
        XCTAssertFalse(keyboard.syllableColumn.isHidden)
        XCTAssertTrue(first.isUserInteractionEnabled)
    }

    func testCandidateUpdateKeepsMarkedTextAndRebuiltLetterCaseCurrent() throws {
        let session = FixedCandidateSession(language: .english, candidates: ["tea"])
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 390, height: 320), session: session)
        keyboard.shifted = false
        keyboard.refresh()
        session.composition = "te"
        session.onCandidatesChange?()
        XCTAssertTrue(keyboard.accessibilityValue?.contains("te") == true)
        func title() throws -> String? {
            try XCTUnwrap(keyboard.letterKeys.first { $0.correctionLetter == "a" }).title(for: .normal)
        }
        XCTAssertEqual(try title(), "a")
        keyboard.shifted = true
        keyboard.refresh()
        XCTAssertEqual(try title(), "A")
        keyboard.rebuildKeys()
        XCTAssertEqual(try title(), "A")
        keyboard.shifted = false
        keyboard.refresh()
        XCTAssertEqual(try title(), "a")
    }

    func testStripRebindsTokensAndPreservesHeldWordUntilRelease() throws {
        let session = FixedCandidateSession(language: .chinese, candidates: ["早", "明天", "晚安"])
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 390, height: 320), session: session)
        keyboard.layoutIfNeeded()
        keyboard.refreshCandidateStrip()
        let first = try XCTUnwrap(keyboard.stripButtons.first)
        let second = keyboard.stripButtons[1]
        let original = first.frame
        let next = CandidateSelectionToken(sessionID: session.id, generation: 2, index: 0, kind: .composition)
        session.candidatePresentations[0].selectionToken = next
        keyboard.refreshCandidateStrip()
        XCTAssertEqual(first.selectionToken, next)
        XCTAssertEqual(first.frame, original)

        first.sendActions(for: .touchDown)
        var replacement = CandidatePresentation(text: "早上好", source: .conversion, consumedInputCount: 3, correction: nil)
        replacement.selectionToken = .init(sessionID: session.id, generation: 3, index: 0, kind: .composition)
        session.candidatePresentations[0] = replacement
        keyboard.refreshCandidateStrip()
        XCTAssertEqual(first.title(for: .normal), "早")
        XCTAssertEqual(first.frame, original)
        XCTAssertEqual(first.takeSelectionToken(), next)
        XCTAssertEqual(first.title(for: .normal), "早上好")
        XCTAssertEqual(first.selectionToken, replacement.selectionToken)
        XCTAssertGreaterThan(first.frame.width, original.width)
        XCTAssertEqual(second.frame.minX, first.frame.maxX + 2)
        XCTAssertEqual(keyboard.candidateScroll.contentSize.width, try XCTUnwrap(keyboard.stripButtons.last).frame.maxX)
    }

    func testStripUpdatesSelectionReadingAndReusedButtons() throws {
        let session = FixedCandidateSession(language: .chinese, candidates: ["早", "明天", "晚安"])
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 390, height: 320), session: session)
        keyboard.layoutIfNeeded()
        keyboard.refreshCandidateStrip()
        let buttons = keyboard.stripButtons
        let frames = buttons.map(\.frame)
        func highlighted(_ i: Int) throws -> Bool {
            let view = try XCTUnwrap(buttons[i].subviews.first { $0.accessibilityIdentifier == "vime.candidate.highlight" })
            return !view.isHidden
        }
        session.selectedIndex = 1
        keyboard.refreshCandidateStrip()
        XCTAssertFalse(try highlighted(0))
        XCTAssertTrue(try highlighted(1))
        XCTAssertEqual(buttons.map(\.frame), frames)
        let last = session.candidatePresentations.removeLast()
        session.candidatePresentations[0].rubyReading = "zao shang hao"
        keyboard.refreshCandidateStrip()
        XCTAssertEqual(keyboard.stripButtons.count, 2)
        XCTAssertGreaterThan(buttons[0].frame.width, frames[0].width)
        XCTAssertEqual(buttons[1].frame.minX, buttons[0].frame.maxX + 2)
        session.candidatePresentations[0].rubyReading = nil
        session.candidatePresentations.append(last)
        keyboard.refreshCandidateStrip()
        XCTAssertEqual(keyboard.stripButtons.map(\.frame), frames)
        XCTAssertEqual(keyboard.stripButtons.last?.selectionToken, last.selectionToken)
    }

    func testStripAppendKeepsScrollAndStaleListCannotBeTapped() {
        let words = (1...16).map { "第\($0)天" }
        let session = FixedCandidateSession(language: .chinese, candidates: words)
        session.selectedIndex = nil
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 390, height: 320), session: session)
        keyboard.layoutIfNeeded()
        let last = session.candidatePresentations.removeLast()
        keyboard.refreshCandidateStrip()
        keyboard.candidateScroll.contentOffset.x = 40
        session.candidatePresentations.append(last)
        keyboard.refreshCandidateStrip()
        XCTAssertEqual(keyboard.candidateScroll.contentOffset.x, 40)
        XCTAssertEqual(keyboard.stripButtons.count, words.count)
        session.candidatesAreCurrent = false
        keyboard.refreshCandidateStrip()
        XCTAssertFalse(keyboard.stripButtons.contains { $0.isUserInteractionEnabled })
        session.candidatesAreCurrent = true
        keyboard.refreshCandidateStrip()
        XCTAssertTrue(keyboard.stripButtons.allSatisfy { $0.isUserInteractionEnabled })
        session.candidatePresentations.swapAt(0, 1)
        keyboard.refreshCandidateStrip()
        XCTAssertEqual(keyboard.candidateScroll.contentOffset.x, 0)
    }

    static let chinese = [
        "我们明天下午三点在学校门口见面然后一起去图书馆复习功课",
        "我们明天下午三点在学校门口见面",
        "我们", "明天", "我们明天", "我", "们", "我们明天下午",
        "如果你周末有空的话我们可以一起去城郊的湖边露营顺便带上相机拍一些日落和星空的照片回来做纪念",
        "我们明", "我门", "沃们", "下午", "三点", "学校门口"]
    static let japanese = [
        "今日はとても良い天気なので近くの公園まで散歩に行きませんか",
        "今日はとても良い天気なので",
        "今日", "京", "きょう", "キョウ", "今日は", "強",
        "明日の会議の資料は昨日の夜に共有フォルダへアップロードしておいたので時間がある時に確認してください",
        "教", "興", "経", "今日はとても", "天気"]

    private var window: UIWindow?
    private var suites: [String] = []

    override func tearDown() {
        window?.isHidden = true
        window = nil
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    private func expandedKeyboard(_ session: FixedCandidateSession, width: CGFloat, pad: Bool = false,
                                  style: UIUserInterfaceStyle = .light) throws -> KeyboardView {
        let suite = "VimeCandidatePanelTests." + UUID().uuidString
        suites.append(suite)
        let preferences = KeyboardPreferences(defaults: UserDefaults(suiteName: suite)!)
        preferences.phraseSuggestions = false
        let keyboard = KeyboardView(frame: .zero, session: session, preferences: preferences)
        if pad { keyboard.pad = true; keyboard.showsFooter = true; keyboard.needsGlobe = true }
        keyboard.frame = CGRect(x: 0, y: 0, width: width, height: keyboard.preferredHeight(for: width))
        let window = UIWindow(frame: CGRect(origin: .zero, size: CGSize(width: max(width, 400), height: 900)))
        window.rootViewController = UIViewController()
        window.overrideUserInterfaceStyle = style
        let input = UIInputView(frame: keyboard.frame, inputViewStyle: .keyboard)
        input.addSubview(keyboard)
        window.rootViewController?.view.addSubview(input)
        window.isHidden = false
        self.window = window
        keyboard.overrideUserInterfaceStyle = style
        session.onCandidatesChange?()
        keyboard.layoutIfNeeded()
        let expand = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.candidates.expand" } as? UIButton)
        expand.sendActions(for: .touchUpInside)
        keyboard.layoutIfNeeded()
        return keyboard
    }

    private func cells(_ keyboard: KeyboardView) throws -> (panel: UIScrollView, cells: [KeyboardCandidateButton]) {
        let panel = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.candidates.panel" } as? UIScrollView)
        XCTAssertFalse(panel.isHidden)
        return (panel, panel.subviews.compactMap { $0 as? KeyboardCandidateButton }.filter { !$0.isHidden })
    }

    private func capture(_ keyboard: KeyboardView, name: String) throws {
        keyboard.layoutIfNeeded()
        descendants(keyboard).forEach { $0.layoutIfNeeded() }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let image = UIGraphicsImageRenderer(bounds: keyboard.bounds, format: format).image { context in
            (keyboard.traitCollection.userInterfaceStyle == .dark ? UIColor.black : UIColor.white).setFill()
            context.fill(keyboard.bounds)
            keyboard.superview?.layer.render(in: context.cgContext)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("VimeCandidatePanel", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent(name + ".png"))
    }

    /// iPhone portrait/landscape, docked iPad and the floating iPad keyboard.
    private let widths: [(name: String, width: CGFloat, pad: Bool)] = [
        ("phone", 390, false), ("phone-landscape", 844, false), ("pad", 1032, true), ("pad-floating", 320, true)]

    func testLongSentencesStayReadableAndShortWordsStayPacked() throws {
        for (language, candidates) in [(KeyboardInputLanguage.chinese, Self.chinese), (.japanese, Self.japanese)] {
            for size in widths {
                let session = FixedCandidateSession(language: language, candidates: candidates)
                let keyboard = try expandedKeyboard(session, width: size.width, pad: size.pad)
                let (panel, cells) = try cells(keyboard)
                let context = "\(language) \(size.name)"
                XCTAssertEqual(cells.map { $0.title(for: .normal) }, candidates, context)
                let left = cells.map(\.frame.minX).min()!, right = cells.map(\.frame.maxX).max()!
                let rowWidth = right - left
                for (index, cell) in cells.enumerated() {
                    let text = candidates[index]
                    XCTAssertTrue(cell.accessibilityLabel?.contains(text) == true,
                        "VoiceOver reads the whole candidate: \(context)")
                    let needed = cell.presentationWidth
                    XCTAssertGreaterThanOrEqual(cell.frame.width + 0.001, min(needed, rowWidth),
                        "\(text) is cut although the row has room: \(context)")
                    if needed > rowWidth {
                        XCTAssertEqual(cell.frame.width, rowWidth, accuracy: 0.001, context)
                        XCTAssertEqual(cell.titleLines, 2, "A sentence wider than the row wraps: \(context)")
                        XCTAssertEqual(cell.titleLabel?.numberOfLines, 2)
                        XCTAssertEqual(cell.titleLabel?.lineBreakMode, .byTruncatingMiddle,
                            "Beyond two lines the sentence keeps its start and end")
                        XCTAssertGreaterThanOrEqual(cell.titleLabel?.frame.height ?? 0,
                            2 * floor(cell.titleLabel?.font.lineHeight ?? 0), context)
                    } else {
                        XCTAssertEqual(cell.titleLines, 1, context)
                    }
                    for other in cells[..<index] {
                        XCTAssertFalse(cell.frame.intersects(other.frame), "Candidates overlap: \(context)")
                    }
                }
                // Several one- and two-character words share a row.
                let wordRow = cells[2].frame.minY
                XCTAssertGreaterThanOrEqual(cells.filter { $0.frame.minY == wordRow }.count, size.width < 400 ? 2 : 4,
                    "Short words stay packed: \(context)")
                XCTAssertEqual(panel.contentSize.height, cells.map(\.frame.maxY).max()! + 5, accuracy: 0.001)
                try capture(keyboard, name: "\(language)-\(size.name)")
                keyboard.stopInteractions()
                window?.isHidden = true
            }
        }
    }

    func testDarkModeKeepsTheLayout() throws {
        let light = try cells(try expandedKeyboard(FixedCandidateSession(language: .chinese, candidates: Self.chinese), width: 390))
            .cells.map(\.frame)
        window?.isHidden = true
        let keyboard = try expandedKeyboard(FixedCandidateSession(language: .chinese, candidates: Self.chinese),
            width: 390, style: .dark)
        XCTAssertEqual(try cells(keyboard).cells.map(\.frame), light)
        try capture(keyboard, name: "chinese-phone-dark")
        keyboard.stopInteractions()
    }
}
