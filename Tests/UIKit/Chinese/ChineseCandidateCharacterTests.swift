import XCTest

/// 以词定字: a long press on a candidate word types one of its characters.
@MainActor
final class ChineseCandidateCharacterTests: XCTestCase {
    private static let user = FileManager.default.temporaryDirectory
        .appendingPathComponent("ChineseCandidateCharacterTests-\(UUID().uuidString)")

    private func session() throws -> ChineseInputSession {
        let data = try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled")
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: Self.user))
        session.setChineseLanguageModel(false)
        return session
    }

    private func waitUntilCurrent(_ session: ChineseInputSession) {
        let deadline = Date().addingTimeInterval(10)
        while !session.candidatesAreCurrent && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        XCTAssertTrue(session.candidatesAreCurrent, "Rime did not answer")
    }

    func testAWordOffersItsCharacters() throws {
        let session = try session()
        _ = session.type("shiyan")
        waitUntilCurrent(session)
        let word = try XCTUnwrap(session.candidatePresentations.first { $0.text == "实验" })
        let token = try XCTUnwrap(word.selectionToken)
        XCTAssertEqual(session.candidateCharacters(token), ["实", "验"])
        XCTAssertEqual(session.chooseCharacter(token, at: 1).last, .insert("验"))
        XCTAssertFalse(session.isComposing)
        XCTAssertEqual(session.chooseCharacter(token, at: 0), [], "an old list offers nothing")
    }

    func testOnlyWordsCoveringTheInputOfferThem() throws {
        let session = try session()
        _ = session.type("shi")
        waitUntilCurrent(session)
        let single = try XCTUnwrap(session.candidatePresentations.first?.selectionToken)
        XCTAssertNil(session.candidateCharacters(single), "one character has nothing to pick")
        _ = session.type("yanshi")
        waitUntilCurrent(session)
        for presentation in session.candidatePresentations.prefix(10) {
            guard let token = presentation.selectionToken, let characters = session.candidateCharacters(token) else { continue }
            XCTAssertEqual(characters.joined(), presentation.text)
            XCTAssertGreaterThanOrEqual(characters.count, 2)
        }
    }

    func testTheKeyboardOffersThemOnALongPress() throws {
        let session = try session()
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 390, height: 300), session: session, preferences: {
            let suite = "ChineseCandidateCharacterTests." + UUID().uuidString
            let preferences = KeyboardPreferences(defaults: UserDefaults(suiteName: suite)!)
            preferences.chineseLanguageModel = false
            return preferences
        }())
        defer { keyboard.stopInteractions() }
        keyboard.frame.size.height = keyboard.preferredHeight(for: 390)
        keyboard.layoutIfNeeded()
        keyboard.apply(session.type("shiyan"))
        waitUntilCurrent(session)
        keyboard.refresh(); keyboard.layoutIfNeeded()
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        let button = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardCandidateButton }
            .first { $0.title(for: .normal) == "实验" || $0.accessibilityLabel == "实验" })
        XCTAssertTrue(button.gestureRecognizers?.contains { $0 is UILongPressGestureRecognizer && $0.isEnabled } ?? false)
        keyboard.promptForget(button)
        let pick = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.candidate.character.0" } as? UIButton)
        XCTAssertEqual(pick.title(for: .normal), "实")
        XCTAssertTrue(try XCTUnwrap(keyboard.forgetPrompt).confirm.isHidden, "nothing learned to forget")
        pick.sendActions(for: .touchUpInside)
        XCTAssertFalse(session.isComposing)
        XCTAssertTrue(keyboard.forgetPrompt?.isHidden ?? true)
    }

    /// VoiceOver gets the bubble's choices as actions on the candidate.
    func testVoiceOverOffersThemAsActions() throws {
        let session = try session()
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 390, height: 300), session: session, preferences: {
            let preferences = KeyboardPreferences(defaults: UserDefaults(suiteName: "ChineseCandidateCharacterTests." + UUID().uuidString)!)
            preferences.chineseLanguageModel = false
            return preferences
        }())
        defer { keyboard.stopInteractions() }
        keyboard.apply(session.type("shiyan"))
        waitUntilCurrent(session)
        let token = try XCTUnwrap(session.candidatePresentations.first { $0.text == "实验" }?.selectionToken)
        let actions = keyboard.candidateAccessibilityActions(token)
        XCTAssertEqual(actions.map(\.name), ["只输入「实」", "只输入「验」"], "nothing learned to forget")
        _ = actions[1].actionHandler?(actions[1])
        XCTAssertFalse(session.isComposing)
    }

    /// Eight characters and the confirm button fit a phone-wide prompt: the
    /// characters narrow instead of squeezing the button out.
    func testALongLearnedWordKeepsTheConfirmButtonUsable() throws {
        let prompt = KeyboardForgetPrompt(frame: CGRect(x: 0, y: 0, width: 390, height: 300))
        prompt.present(forgetting: "中华人民共和国成立", characters: Array("中华人民共和国成").map(String.init),
                       token: CandidateSelectionToken(sessionID: UUID(), generation: 0, index: 0, kind: .composition),
                       anchor: CGRect(x: 20, y: 0, width: 200, height: 44))
        prompt.layoutIfNeeded()
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        let characters = (0..<8).compactMap { offset in
            descendants(prompt).first { $0.accessibilityIdentifier == "vime.candidate.character.\(offset)" }
        }
        XCTAssertEqual(characters.count, 8)
        let confirm = prompt.confirm
        XCTAssertGreaterThanOrEqual(confirm.frame.width, confirm.intrinsicContentSize.width, "\(confirm.frame)")
        let bubble = try XCTUnwrap(confirm.superview)
        for view in characters + [confirm] {
            XCTAssertTrue(bubble.bounds.insetBy(dx: -0.5, dy: -0.5).contains(view.frame), "\(view.frame) in \(bubble.bounds)")
        }
        XCTAssertGreaterThanOrEqual(characters[0].frame.width, 30)
    }
}

@_spi(Personalization) @testable import VimeCore

extension ChineseCandidateCharacterTests {
    func testPersonalizationSettingsAndRollback() throws {
        let store = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let prefs = KeyboardPreferences(defaults: store)
        let input = try session()
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 390, height: 260),
                                    session: input, preferences: prefs)
        keyboard.correctionVisibility.allowedField = { "session" }
        keyboard.reloadPreferences()
        XCTAssertFalse(input.watchesCorrections)
        store.set(true, forKey: KeyboardPreferences.personalizationCorrectionsKey)
        keyboard.reloadPreferences()
        XCTAssertTrue(input.watchesCorrections)
        store.set(false, forKey: KeyboardPreferences.personalizationCorrectionsKey)
        keyboard.reloadPreferences()
        XCTAssertFalse(input.watchesCorrections)
    }

    func testInterestSwitchAndClearKeepOtherLearning() throws {
        let store = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let prefs = KeyboardPreferences(defaults: store)
        let input = try session()
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 390, height: 260),
                                    session: input, preferences: prefs)
        keyboard.correctionVisibility.allowedField = { "session" }
        keyboard.reloadPreferences()
        XCTAssertFalse(input.semanticOption.on)
        store.set(true, forKey: KeyboardPreferences.personalizationSemanticKey)
        keyboard.reloadPreferences()
        XCTAssertTrue(input.semanticOption.on)
        // The clear button removes the profile alone and reaches a running keyboard.
        store.set(Data([1]), forKey: "m8.semantic.profile.v1")
        store.set(Data([2]), forKey: "m8.active.forms.v1")
        ChineseInputSession.clearSemanticProfile(in: store)
        XCTAssertNil(store.data(forKey: "m8.semantic.profile.v1"))
        XCTAssertEqual(store.data(forKey: "m8.active.forms.v1"), Data([2]))
        keyboard.reloadPreferences()
        XCTAssertNotNil(input.semanticOption.clearID)
        XCTAssertEqual(input.semanticOption.clearID, store.string(forKey: ChineseInputSession.semanticClearKey))
        store.set(false, forKey: KeyboardPreferences.personalizationSemanticKey)
        keyboard.reloadPreferences()
        XCTAssertFalse(input.semanticOption.on)
    }
}
