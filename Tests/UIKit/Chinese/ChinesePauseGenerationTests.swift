import XCTest
@testable import Vime

@MainActor
final class ChinesePauseGenerationTests: XCTestCase {
    private static let userDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ChinesePauseGenerationTests-\(UUID().uuidString)")

    private func makeSession(phrases: [ChineseUserPhrase] = []) throws -> ChineseInputSession {
        let data = try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled")
        let dir = Self.userDir.appendingPathComponent("dict-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: "ChinesePauseGenerationTests.\(UUID().uuidString)")!
        let store = ChineseUserDictionaryStore(directory: dir, defaults: defaults)
        if !phrases.isEmpty {
            try store.save(phrases)
        }
        let session = ChineseInputSession(
            engine: RimeEngine(data: data, userDirectory: Self.userDir),
            userDictionary: store
        )
        // Avoid Debug Simulator model latency flaking against real-time windows.
        session.rankingWindow = 5.0
        session.generationWindow = TimeInterval.infinity
        session.stabilityWindowOverride = .infinity
        return session
    }

    private func injectV2Model() throws {
        let model = try ChineseLanguageModel(bundle: Bundle(for: Self.self), version: .v3, preload: true)
        JapaneseCandidateWorker.modelQueue.sync {
            JapaneseCandidateWorker.LanguageModelStorage.shared.useChinese(model)
        }
    }

    private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 15,
                           file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(condition(), "Timed out waiting for condition", file: file, line: line)
    }

    // MARK: Pure decision & eligibility rules

    func testDecideReplacesLeadWhenMarginMeetsThreshold() {
        let cand = ChineseSentenceGeneration.Candidate(
            text: "怎么搞的", generationScore: -4.0, modelScore: -6.0, score: -13.6)
        let decision = ChineseSentenceGeneration.decide(
            generated: cand, currentLead: "在美国的",
            currentScore: -10.0, generatedScore: -6.5, leadProtected: false)
        XCTAssertEqual(decision, .init(candidate: cand, leads: true))
    }

    func testDecidePlacesSecondWhenMarginBelowLeadThreshold() {
        let cand = ChineseSentenceGeneration.Candidate(
            text: "怎么搞的", generationScore: -4.0, modelScore: -8.5, score: -17.6)
        let decision = ChineseSentenceGeneration.decide(
            generated: cand, currentLead: "在美国的",
            currentScore: -10.0, generatedScore: -8.5, leadProtected: false)
        XCTAssertEqual(decision, .init(candidate: cand, leads: false))
    }

    func testDecideDropsWhenIdenticalOrWorseThanLead() {
        let same = ChineseSentenceGeneration.Candidate(
            text: "今天天气很好", generationScore: -2.0, modelScore: -5.0, score: -10.0)
        XCTAssertNil(ChineseSentenceGeneration.decide(
            generated: same, currentLead: "今天天气很好",
            currentScore: -10.0, generatedScore: -5.0, leadProtected: false))

        let worse = ChineseSentenceGeneration.Candidate(
            text: "今天天起很好", generationScore: -5.0, modelScore: -12.0, score: -24.2)
        XCTAssertNil(ChineseSentenceGeneration.decide(
            generated: worse, currentLead: "今天天气很好",
            currentScore: -8.0, generatedScore: -12.0, leadProtected: false))
    }

    func testDecideNeverReplacesProtectedLead() {
        let cand = ChineseSentenceGeneration.Candidate(
            text: "去杭州玩", generationScore: -3.0, modelScore: -5.0, score: -11.0)
        // Even with a +10.0 LM margin, a protected lead (user phrase / learned / Rime whole word) stays rank 1.
        let decision = ChineseSentenceGeneration.decide(
            generated: cand, currentLead: "去杭州湾",
            currentScore: -15.0, generatedScore: -5.0, leadProtected: true)
        XCTAssertEqual(decision, .init(candidate: cand, leads: false))
    }

    func testDecideRankedSurfacesSecondCandidateWhenFirstMatchesLead() {
        let first = ChineseSentenceGeneration.Candidate(
            text: "今天天气很好", generationScore: -1.0, modelScore: -8.0, score: -13.8)
        let second = ChineseSentenceGeneration.Candidate(
            text: "今天天气真好", generationScore: -2.0, modelScore: -10.5, score: -18.8)
        let third = ChineseSentenceGeneration.Candidate(
            text: "今天天气太好", generationScore: -3.0, modelScore: -11.0, score: -20.6)
        let tooWeak = ChineseSentenceGeneration.Candidate(
            text: "今天天起很好", generationScore: -6.0, modelScore: -15.0, score: -30.0)
        let decision = ChineseSentenceGeneration.decide(
            ranked: [first, second, third, tooWeak],
            currentLead: "今天天气很好",
            currentScore: -8.0,
            leadProtected: false
        )
        XCTAssertEqual(decision, .init(candidates: [second, third], leads: false))
    }

    func testDecideRankedFiltersWeakSecondaryCandidates() {
        let first = ChineseSentenceGeneration.Candidate(
            text: "今天天气很好", generationScore: -1.0, modelScore: -8.0, score: -13.8)
        let weak = ChineseSentenceGeneration.Candidate(
            text: "今天天起很好", generationScore: -6.0, modelScore: -12.0, score: -25.2)
        // -12.0 - (-8.0) = -4.0 < secondaryMargin (-3.5)
        XCTAssertNil(ChineseSentenceGeneration.decide(
            ranked: [first, weak],
            currentLead: "今天天气很好",
            currentScore: -8.0,
            leadProtected: false
        ))
    }

    func testDecideRankedHandlesIncompleteRimeLeadFallback() {
        let first = ChineseSentenceGeneration.Candidate(
            text: "怎么搞的", generationScore: -2.0, modelScore: -6.0, score: -11.6)
        let second = ChineseSentenceGeneration.Candidate(
            text: "怎么干的", generationScore: -3.0, modelScore: -8.0, score: -15.8)
        let third = ChineseSentenceGeneration.Candidate(
            text: "怎么改的", generationScore: -4.0, modelScore: -9.0, score: -18.4)
        let decision = ChineseSentenceGeneration.decide(
            ranked: [first, second, third],
            currentLead: nil,
            currentScore: nil,
            leadProtected: false
        )
        XCTAssertEqual(decision, .init(candidates: [first, second], leads: true))

        let protectedDecision = ChineseSentenceGeneration.decide(
            ranked: [first, second],
            currentLead: nil,
            currentScore: nil,
            leadProtected: true
        )
        XCTAssertEqual(protectedDecision, .init(candidates: [first, second], leads: false))
    }

    func testWantsAcceptsOnlyPlainLowercaseWithinLengthRange() {
        XCTAssertFalse(ChineseSentenceGeneration.wants("abc"))
        XCTAssertTrue(ChineseSentenceGeneration.wants("abcd"))
        XCTAssertTrue(ChineseSentenceGeneration.wants(String(repeating: "a", count: 48)))
        XCTAssertFalse(ChineseSentenceGeneration.wants(String(repeating: "a", count: 49)))
        XCTAssertFalse(ChineseSentenceGeneration.wants("Abcd"))
        XCTAssertTrue(ChineseSentenceGeneration.wants("ni'hao"), "apostrophes split syllables and do not count")
        XCTAssertFalse(ChineseSentenceGeneration.wants("a'b'c"), "three letters")
        XCTAssertFalse(ChineseSentenceGeneration.wants("'abcd"))
        XCTAssertFalse(ChineseSentenceGeneration.wants("2345"))
    }

    // MARK: End-to-end session integration

    func testFullSyllablesSearchOnlyWholeSyllables() throws {
        XCTAssertEqual(ChineseSentenceGeneration.plainKeys("xi'an'shi"), "xianshi")
        XCTAssertTrue(ChineseSentenceGeneration.isFullSyllables("woxiangqu"))
        XCTAssertTrue(ChineseSentenceGeneration.isFullSyllables("xi'an"))
        XCTAssertFalse(ChineseSentenceGeneration.isFullSyllables("wxq"))
        let lexicon = try XCTUnwrap(ChinesePinyinLexicon.bundled)
        let whole = try XCTUnwrap(ChinesePinyinKeys("zhongguo", wholeSyllables: true))
        let loose = try XCTUnwrap(ChinesePinyinKeys("zhongguo"))
        XCTAssertTrue(lexicon.types(Array("zhong".utf8), in: whole, at: 0))
        XCTAssertFalse(lexicon.types(Array("zh".utf8), in: whole, at: 0), "no initials when every syllable is whole")
        XCTAssertTrue(lexicon.types(Array("zh".utf8), in: loose, at: 0))
    }

    func testPauseGenerationSurfacesAndCommitsGeneratedCandidate() throws {
        try injectV2Model()
        let session = try makeSession()
        defer { session.reset(preservingContext: false) }

        var commits: [KeyboardCommitBatch] = []
        session.onCommittedEdits = { commits.append($0) }

        // Rime produces "我们下个月底打算去杭州湾"; v3 task mode generates sentences ending in "打算去杭州玩".
        _ = session.type("womenxiageyuedidasuanquhangzhouwan")
        waitUntil { session.candidatesAreCurrent && session.hasGeneratedCandidate }

        let generatedIdx = try XCTUnwrap(
            session.candidatePresentations.firstIndex {
                $0.text.hasPrefix("我们下个月") && $0.text.hasSuffix("打算去杭州玩")
            },
            "Expected generated sentence in \(session.candidatePresentations.map(\.text))")
        let expectedText = session.candidatePresentations[generatedIdx].text
        XCTAssertLessThanOrEqual(generatedIdx, 1, "Generated sentence should be at rank 1 or 2")
        // One changed character is below LateCorrectionMark.minimumChanges.
        XCTAssertTrue(session.candidatePresentations.allSatisfy { $0.lateCorrection == nil })

        let token = try XCTUnwrap(session.candidatePresentations[generatedIdx].selectionToken)
        let edits = session.chooseCandidate(token)
        let committedText = (edits + commits.flatMap(\.edits)).compactMap { edit -> String? in
            if case .insert(let s) = edit { return s } else { return nil }
        }.joined()
        XCTAssertEqual(committedText, expectedText)
        XCTAssertFalse(session.isComposing)
    }

    func testNewKeystrokeCancelsPendingGeneration() throws {
        try injectV2Model()
        let session = try makeSession()
        defer { session.reset(preservingContext: false) }

        _ = session.type("womenxiageyuedi")
        waitUntil { session.candidatesAreCurrent && session.hasPendingGeneration }
        // Typing a new key immediately cancels the pending generation request.
        _ = session.type("d")
        XCTAssertFalse(session.hasPendingGeneration, "New keystroke must immediately cancel pending generation")
        waitUntil { session.candidatesAreCurrent }
        XCTAssertEqual(session.raw, "womenxiageyuedid")
    }

    func testAShuangpinKeySlipThatBreaksASyllableIsCorrected() throws {
        try injectV2Model()
        let flypy = ShuangpinScheme.flypy
        let syllables = ["wo", "men", "xia", "ge", "yue", "qu", "hang", "zhou", "wan"]
        let meant = try syllables.map { try XCTUnwrap(flypy.code(for: $0)) }.joined()
        // A neighbour on a key of hang that leaves no syllable there.
        var typed = Array(meant)
        let index = 2 * syllables.firstIndex(of: "hang")! + 1
        typed[index] = try XCTUnwrap(PinyinSpellingCorrection.neighbours(of: typed[index]).first {
            var slipped = Array(meant); slipped[index] = $0
            return flypy.syllables(ofKeys: String(slipped)) == nil
        })
        let session = try makeSession()
        defer { session.reset(preservingContext: false) }
        session.setChineseLayout(.shuangpin, shuangpin: .flypy)
        _ = session.type(String(typed))
        waitUntil { session.candidatesAreCurrent && session.candidatePresentations.first?.source == .correction }
        let first = try XCTUnwrap(session.candidatePresentations.first)
        XCTAssertEqual(first.source, .correction, "\(session.candidatePresentations.map(\.text))")
        // Which reading of the slipped key wins is the model's call; the sentence is whole.
        XCTAssertTrue(first.text.hasPrefix("我们下个月") && first.text.hasSuffix("州玩"), first.text)
        let token = try XCTUnwrap(first.selectionToken)
        let edits = session.chooseCandidate(token)
        XCTAssertTrue(edits.contains(.insert(first.text)), "\(edits)")
        XCTAssertFalse(session.isComposing)
    }

    func testABopomofoKeySlipThatBreaksASyllableIsCorrected() throws {
        try injectV2Model()
        let layout = Bopomofo.shared
        let syllables = ["wo", "men", "xia", "ge", "yue", "qu", "hang", "zhou", "wan"]
        let meant = try syllables.map { try XCTUnwrap(Bopomofo.code(of: $0)) }.joined()
        // A neighbour on a key of hang that leaves no syllable there.
        let spans = try XCTUnwrap(layout.syllableSpans(ofKeys: meant))
        var typed = Array(meant)
        let index = try XCTUnwrap(spans[6].first { at in
            Bopomofo.neighbours(of: typed[at]).contains { var s = Array(meant); s[at] = $0; return layout.syllables(ofKeys: String(s)) == nil }
        })
        typed[index] = try XCTUnwrap(Bopomofo.neighbours(of: typed[index]).first {
            var slipped = Array(meant); slipped[index] = $0
            return layout.syllables(ofKeys: String(slipped)) == nil
        })
        let session = try makeSession()
        defer { session.reset(preservingContext: false) }
        session.setChineseLayout(.bopomofo)
        _ = session.type(Bopomofo.display(String(typed)))
        waitUntil { session.candidatesAreCurrent && session.candidatePresentations.first?.source == .correction }
        let first = try XCTUnwrap(session.candidatePresentations.first)
        XCTAssertEqual(first.source, .correction, "\(session.candidatePresentations.map(\.text))")
        // The slipped ㄏ (杭) is mended; the last 玩/万 is Rime's and the model's call.
        XCTAssertTrue(first.text.hasPrefix("我们下个月") && first.text.contains("杭州"), first.text)
    }

    func testNineKeyKeepsGeneratingAfterASyllableIsPicked() throws {
        try injectV2Model()
        let session = try makeSession()
        defer { session.reset(preservingContext: false) }
        session.setChineseLayout(.nineKey)
        _ = session.type(NineKeyPinyin.digits(for: "womenxiageyuequhangzhou"))
        waitUntil { session.candidatesAreCurrent }
        XCTAssertTrue(session.hasPendingGeneration)
        _ = session.chooseLeadingSyllable("wo")
        waitUntil { session.candidatesAreCurrent && session.raw.hasPrefix("wo'") }
        XCTAssertTrue(session.hasPendingGeneration, "A pick tells the search more; it goes on")
    }

    func testShortNineKeyAndShapeLayoutsDoNotTriggerGeneration() throws {
        try injectV2Model()

        // 1. Nine-key (T9) generates at a pause only from four digits.
        let t9Session = try makeSession()
        defer { t9Session.reset(preservingContext: false) }
        t9Session.setChineseLayout(.nineKey)
        _ = t9Session.type("964")
        waitUntil { t9Session.candidatesAreCurrent }
        XCTAssertFalse(t9Session.hasPendingGeneration)
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        XCTAssertFalse(t9Session.hasGeneratedCandidate)

        // 2. Cangjie 5 (ChineseShapeLayout)
        let cjSession = try makeSession()
        defer { cjSession.reset(preservingContext: false) }
        cjSession.setChineseLayout(.cangjie)
        _ = cjSession.type("oiar")
        waitUntil { cjSession.candidatesAreCurrent }
        XCTAssertFalse(cjSession.hasPendingGeneration)
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        XCTAssertFalse(cjSession.hasGeneratedCandidate)

        // 3. Quick 5 (ChineseShapeLayout)
        let qkSession = try makeSession()
        defer { qkSession.reset(preservingContext: false) }
        qkSession.setChineseLayout(.quick)
        _ = qkSession.type("oi")
        waitUntil { qkSession.candidatesAreCurrent }
        XCTAssertFalse(qkSession.hasPendingGeneration)
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        XCTAssertFalse(qkSession.hasGeneratedCandidate)
    }

    func testShuangpinGeneratesOnCompleteSyllablesAndOnALastLoneInitial() throws {
        try injectV2Model()
        let flypy = ShuangpinScheme.flypy
        // Verify trailing single key behavior: pinyin(ofKeys:) maps trailing key to initial,
        // while completePinyin(ofKeys:) rejects odd/half syllables.
        XCTAssertEqual(flypy.pinyin(ofKeys: "jbt"), "jint")
        XCTAssertNil(flypy.completePinyin(ofKeys: "jbt"))
        let syllables = ["wo", "men", "xia", "ge", "yue", "di", "da", "suan", "qu", "hang", "zhou", "wan"]
        let fullKeys = syllables.compactMap(flypy.code(for:)).joined()
        XCTAssertEqual(fullKeys.count, syllables.count * 2)
        XCTAssertEqual(flypy.completePinyin(ofKeys: fullKeys), syllables.joined())
        XCTAssertNil(flypy.completePinyin(ofKeys: String(fullKeys.dropLast())))

        let session = try makeSession()
        defer { session.reset(preservingContext: false) }
        session.setChineseLayout(.shuangpin, shuangpin: .flypy)
        var commits: [KeyboardCommitBatch] = []
        session.onCommittedEdits = { commits.append($0) }

        // A last lone key reads as its initial, like a full-pinyin pause.
        _ = session.type(String(fullKeys.dropLast()))
        waitUntil { session.candidatesAreCurrent && session.hasGeneratedCandidate }
        XCTAssertTrue(session.hasGeneratedCandidate)

        // Completing the last syllable generates again and commits cleanly.
        _ = session.type(String(fullKeys.last!))
        waitUntil { session.candidatesAreCurrent && session.hasGeneratedCandidate }
        let idx = try XCTUnwrap(
            session.candidatePresentations.firstIndex { $0.text == "我们下个月底打算去杭州玩" },
            "Expected generated sentence in \(session.candidatePresentations.map(\.text))")
        let token = try XCTUnwrap(session.candidatePresentations[idx].selectionToken)
        let edits = session.chooseCandidate(token)
        let committedText = (edits + commits.flatMap(\.edits)).compactMap { edit -> String? in
            if case .insert(let s) = edit { return s } else { return nil }
        }.joined()
        XCTAssertEqual(committedText, "我们下个月底打算去杭州玩")
        XCTAssertFalse(session.isComposing)
    }

    func testBopomofoWithTonesTriggersGenerationAndOutputsTraditional() throws {
        try injectV2Model()
        let syllables = ["wo", "men", "xia", "ge", "yue", "di", "da", "suan", "qu", "hang", "zhou", "wan"]
        let tones = ["3", "", "4", "", "4", "3", "3", "4", "4", "6", "", "6"]
        let codedWithTones = zip(syllables, tones).map { syl, tone in
            (Bopomofo.code(of: syl) ?? "") + tone
        }.joined()
        XCTAssertEqual(Bopomofo.shared.pinyin(ofKeys: codedWithTones), syllables.joined(),
                       "Bopomofo.pinyin(ofKeys:) must ignore tone keys")
        // Incomplete lone initial (ㄅ -> "1") returns nil.
        XCTAssertNil(Bopomofo.shared.pinyin(ofKeys: codedWithTones + "1"))

        let session = try makeSession()
        defer { session.reset(preservingContext: false) }
        session.setChineseLayout(.bopomofo)
        session.setTraditionalChinese(true)
        var commits: [KeyboardCommitBatch] = []
        session.onCommittedEdits = { commits.append($0) }

        let typedSymbols = Bopomofo.display(codedWithTones)
        _ = session.type(typedSymbols)
        waitUntil { session.candidatesAreCurrent && session.hasGeneratedCandidate }

        let texts = session.candidatePresentations.map(\.text)
        XCTAssertEqual(Set(texts).count, texts.count, "No duplicate candidates in traditional mode: \(texts)")
        let idx = try XCTUnwrap(
            session.candidatePresentations.firstIndex {
                $0.text.hasPrefix("我們下個月") && $0.text.hasSuffix("打算去杭州玩")
            },
            "Expected traditional generated sentence in \(texts)")
        let expectedText = session.candidatePresentations[idx].text
        let token = try XCTUnwrap(session.candidatePresentations[idx].selectionToken)
        let edits = session.chooseCandidate(token)
        let committedText = (edits + commits.flatMap(\.edits)).compactMap { edit -> String? in
            if case .insert(let s) = edit { return s } else { return nil }
        }.joined()
        XCTAssertEqual(committedText, expectedText)
        XCTAssertFalse(session.isComposing)
    }

    func testTraditionalFullPinyinGenerationDisplaysAndCommitsTraditional() throws {
        try injectV2Model()
        let session = try makeSession()
        defer { session.reset(preservingContext: false) }
        session.setTraditionalChinese(true)
        var commits: [KeyboardCommitBatch] = []
        session.onCommittedEdits = { commits.append($0) }

        _ = session.type("womenxiageyuedidasuanquhangzhouwan")
        waitUntil { session.candidatesAreCurrent && session.hasGeneratedCandidate }

        let texts = session.candidatePresentations.map(\.text)
        XCTAssertEqual(Set(texts).count, texts.count, "Generated traditional candidate must not duplicate lead: \(texts)")
        let idx = try XCTUnwrap(
            session.candidatePresentations.firstIndex {
                $0.text.hasPrefix("我們下個月") && $0.text.hasSuffix("打算去杭州玩")
            },
            "Expected traditional generated sentence in \(texts)")
        let expectedText = session.candidatePresentations[idx].text
        XCTAssertTrue(texts.allSatisfy { !$0.contains("我们") && !$0.contains("个月") },
                      "Simplified text must never appear in traditional mode: \(texts)")
        let token = try XCTUnwrap(session.candidatePresentations[idx].selectionToken)
        let edits = session.chooseCandidate(token)
        let committedText = (edits + commits.flatMap(\.edits)).compactMap { edit -> String? in
            if case .insert(let s) = edit { return s } else { return nil }
        }.joined()
        XCTAssertEqual(committedText, expectedText)
        XCTAssertFalse(session.isComposing)
    }

    func testApplyTransformDropsFailedConversionAndDeduplicatesSameTraditionalLead() {
        let first = ChineseSentenceGeneration.Candidate(
            text: "我们在台面", generationScore: -1.0, modelScore: -6.0, score: -10.6)
        let second = ChineseSentenceGeneration.Candidate(
            text: "我们在里面", generationScore: -2.0, modelScore: -7.0, score: -13.2)
        let decision = ChineseSentenceGeneration.Decision(candidates: [first, second], leads: true)

        // Conversion failure (returns nil) must drop the entire generation rather than leaking simplified text.
        XCTAssertNil(ChineseSentenceGeneration.applyTransform(
            decision, currentLeadDisplay: "我們在檯面", transform: { _ in nil }))

        // When the first simplified candidate converts to the same traditional string as the current
        // traditional lead, it is deduplicated and leads drops to false; the distinct second stays at rank 2.
        let deduped = ChineseSentenceGeneration.applyTransform(
            decision,
            currentLeadDisplay: "我們在檯面",
            transform: { text in
                switch text {
                case "我们在台面": return "我們在檯面"
                case "我们在里面": return "我們在裡面"
                default: return nil
                }
            }
        )
        XCTAssertEqual(deduped?.candidates.map(\.text), ["我們在裡面"])
        XCTAssertEqual(deduped?.leads, false)
    }

    func testActiveOpenCCConfigMatchesBundledSchemaYaml() throws {
        let data = try XCTUnwrap(RimeEngine.bundledData)
        let engine = RimeEngine(data: data, userDirectory: Self.userDir)

        _ = engine.sendAndWait(.setLayoutSchema(nil))
        XCTAssertEqual(engine.activeOpenCCConfig, "s2t.json")

        _ = engine.sendAndWait(.setLayoutSchema(ShuangpinScheme.flypy.schema))
        XCTAssertEqual(engine.activeOpenCCConfig, "s2t.json")

        _ = engine.sendAndWait(.setLayoutSchema(Bopomofo.shared.schema))
        XCTAssertEqual(engine.activeOpenCCConfig, "s2twp.json")

        XCTAssertEqual(RimeEngine.convertOpenCC("我们下个月底", config: "s2t.json"), "我們下個月底")
        XCTAssertEqual(RimeEngine.convertOpenCC("台湾软件", config: "s2tw.json"), "臺灣軟件")
        XCTAssertEqual(RimeEngine.convertOpenCC("台湾软件", config: "s2twp.json"), "臺灣軟體")
        XCTAssertNil(RimeEngine.convertOpenCC("我们", config: "../bad.json"))
        XCTAssertNil(RimeEngine.convertOpenCC("我们", config: "nonexistent.json"))
    }

    func testUserPhraseLeadIsNeverDisplacedByGeneration() throws {
        try injectV2Model()
        let session = try makeSession(phrases: [ChineseUserPhrase(pinyin: "zen me gao de", text: "自定义词")])
        defer { session.reset(preservingContext: false) }

        _ = session.type("zmgd")
        waitUntil { session.candidatesAreCurrent }
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertEqual(session.candidatePresentations.first?.text, "自定义词",
                       "User dictionary phrase at rank 1 must never be displaced by pause generation")
        XCTAssertEqual(session.shownSentenceAnchorText, "自定义词",
                       "Continuity anchor must align with the displayed user phrase lead")
    }

    /// Regression test for anchor mismatch (A -> B -> A flicker):
    /// When pause generation replaces rank 1, `shownSentence` must immediately update
    /// to the displayed generated lead instead of staying on the old Rime lead, and
    /// typing the next syllable must continue from the generated lead's prefix.
    func testPauseGeneratedLeadUpdatesContinuityAnchorAndAvoidsSnapBack() throws {
        try injectV2Model()
        let session = try makeSession()
        defer { session.reset(preservingContext: false) }

        // Pause generation produces "我们下个月底打算去杭州玩" over Rime's "我们下个月底打算去杭州湾".
        _ = session.type("womenxiageyuedidasuanquhangzhouwan")
        waitUntil { session.candidatesAreCurrent && session.hasGeneratedCandidate }
        let displayedLead = try XCTUnwrap(session.candidatePresentations.first?.text)
        XCTAssertEqual(session.shownSentenceAnchorText, displayedLead,
                       "Continuity anchor must match the actual displayed rank-1 lead")

        // Continue typing the next syllable ("ba"): the anchor must have followed the
        // displayed lead rather than snapping back to an outdated Rime candidate.
        _ = session.type("ba")
        waitUntil { session.candidatesAreCurrent }
        let nextLead = try XCTUnwrap(session.candidatePresentations.first?.text)
        XCTAssertEqual(session.shownSentenceAnchorText, nextLead,
                       "Continuity anchor must stay aligned with displayed lead after continuing input")
        if displayedLead == "我们下个月底打算去杭州玩" {
            XCTAssertTrue(nextLead.hasPrefix("我们下个月底打算去杭州玩"),
                          "Expected continuation to keep generated prefix, got \(nextLead)")
        }
    }
}
