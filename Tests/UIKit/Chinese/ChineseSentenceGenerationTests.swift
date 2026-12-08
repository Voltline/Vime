import XCTest
@testable import Vime

/// Sentence generation on the bundled zh-v2 kvbatch-v4 package and Rime's
/// dictionary — forward only, kept across keystrokes — then rescoring with
/// the same package.
final class ChineseSentenceGenerationTests: XCTestCase {
    typealias Generation = ChineseConstrainedGeneration

    struct Setup {
        let model: ChineseLanguageModel
        let generator: ChineseSentenceGeneration.Storage.Generator
        var lexicon: ChinesePinyinLexicon { generator.lexicon }
        var vocabulary: Generation.Vocabulary { generator.vocabulary }
        var tokenizer: VimeSentenceTokenizer { model.tokenizer }
        /// The prompt in one call, allowed tokens scored only.
        var batched: ChineseKVGenerator { generator.model }
    }
    nonisolated(unsafe) private static var cached: Setup?

    func setup() throws -> Setup {
        if let cached = Self.cached { return cached }
        XCTAssertNotNil(ChinesePinyinLexicon.bundled, "RimeData.bundle is not bundled")
        let model = try ChineseLanguageModel(bundle: Bundle(for: Self.self), version: .v2)
        let setup = Setup(model: model, generator: try XCTUnwrap(ChineseSentenceGeneration.Storage.generator(for: model)))
        Self.cached = setup
        return setup
    }

    private func incremental(context: String = "", beam: Int = 16,
                             count: Int = 10) throws -> ChineseIncrementalGeneration<ChineseKVGenerator> {
        let s = try setup()
        let prompt = try Generation.prompt(.lm, context: context, keys: "", tokenizer: s.tokenizer)
        return try ChineseIncrementalGeneration(model: s.batched, vocabulary: s.vocabulary, lexicon: s.lexicon, prompt: prompt,
                                                parameters: .init(beam: beam, count: count))
    }

    /// All of `keys` at once, on a fresh search.
    func generate(_ keys: String, context: String = "", beam: Int = 16, count: Int = 10) throws -> [Generation.Result] {
        try incremental(context: context, beam: beam, count: count).update(try XCTUnwrap(ChinesePinyinKeys(keys)))
    }

    /// Typed one key at a time; the results after the last.
    private func typed(_ keys: String, on engine: ChineseIncrementalGeneration<ChineseKVGenerator>)
        throws -> [Generation.Result] {
        var results: [Generation.Result] = []
        for end in 1...keys.count {
            guard let prefix = ChinesePinyinKeys(String(keys.prefix(end))) else { continue }
            results = try engine.update(prefix)
        }
        return results
    }

    private func candidates(_ keys: String, context: String = "", scorer: Bool = true,
                            allows: (String) -> Bool = { _ in true },
                            cancelled: () -> Bool = { false }) throws -> [ChineseSentenceGeneration.Candidate]? {
        let s = try setup()
        return ChineseSentenceGeneration.candidates(keys: keys, leftContext: context, generator: s.generator,
            scorer: scorer ? s.model : nil, allows: allows, cancelled: cancelled)
    }

    func testTheDictionaryComesFromRimesTable() throws {
        let s = try setup()
        XCTAssertGreaterThan(s.lexicon.readings.count, 8000)
        XCTAssertEqual(s.lexicon.readings["中"], ["zhong"])
        XCTAssertTrue(s.lexicon.readings["行"]?.isSuperset(of: ["xing", "hang"]) ?? false)
        XCTAssertTrue(s.lexicon.readings["绿"]?.contains("lv") ?? false, "ü is written v, as Rime spells it")
        XCTAssertGreaterThan(s.vocabulary.usableCount, 8000)
        XCTAssertTrue(s.vocabulary.characters[Int(try s.tokenizer.encode("中文")[0])] == ["中", "文"])
        XCTAssertTrue(s.vocabulary.characters[Int(try s.tokenizer.encode("，")[0])].isEmpty)
    }

    func testPromptsForBothModes() throws {
        let tokenizer = try setup().tokenizer
        let context = try tokenizer.encode("今天"), keys = try tokenizer.encode("nihao")
        XCTAssertEqual(try Generation.prompt(.task, context: "今天", keys: "nihao", tokenizer: tokenizer),
                       [2, 4] + context + [5] + keys + [6])
        XCTAssertEqual(try Generation.prompt(.lm, context: "今天", keys: "nihao", tokenizer: tokenizer), [2] + context)
        XCTAssertEqual(try Generation.prompt(.lm, context: "", keys: "nihao", tokenizer: tokenizer), [2])
        XCTAssertEqual(try Generation.prompt(.task, context: "", keys: "nihao", tokenizer: tokenizer), [2, 4, 5] + keys + [6])
    }

    func testEverySentenceSpellsTheKeys() throws {
        let s = try setup()
        for keys in ["nihao", "zhongwenshurufa", "jintiantianqihenhao", "wmmtjm", "xi'an", "zhshm"] {
            let results = try generate(keys)
            XCTAssertFalse(results.isEmpty, keys)
            XCTAssertEqual(Set(results.map(\.text)).count, results.count, "distinct texts")
            XCTAssertEqual(results.map(\.score), results.map(\.score).sorted(by: >))
            let spelling = Generation.Spelling(keys: ChinesePinyinKeys(keys)!, lexicon: s.lexicon, vocabulary: s.vocabulary)
            for result in results {
                let characters = Array(result.text.unicodeScalars)
                XCTAssertTrue(characters.allSatisfy { s.lexicon.contains($0) }, result.text)
                XCTAssertTrue(spelling.ends(of: characters, from: 0).contains(spelling.keys.count), "\(keys) → \(result.text)")
                XCTAssertEqual(result.tokens.flatMap { s.vocabulary.characters[Int($0)] }, characters)
            }
        }
    }

    func testFindsTheObviousSentence() throws {
        for (keys, text) in [("nihao", "你好"), ("zhongwenshurufa", "中文输入法"), ("zwsrf", "中文输入法"),
                             ("jintiantianqihenhao", "今天天气很好"), ("woxiangchifan", "我想吃饭")] {
            let found = try generate(keys).map(\.text)
            XCTAssertEqual(found.first, text, "\(keys): \(found)")
        }
    }

    func testUnreachableKeysFallBack() throws {
        XCTAssertEqual(try generate("iiii"), [])
        XCTAssertNil(try candidates("iiii"))
        XCTAssertNil(try candidates("ni hao"))
        XCTAssertNil(try candidates("nihao", cancelled: { true }))
    }

    func testRescoringUsesTheContextAndKeepsGenerationScores() throws {
        let alone = try XCTUnwrap(try candidates("shiyan", context: "我们明天去", scorer: false))
        let rescored = try XCTUnwrap(try candidates("shiyan", context: "我们明天去"))
        XCTAssertEqual(Set(rescored.map(\.text)), Set(alone.map(\.text)))
        let model = try setup().model.scores(context: "我们明天去", candidates: rescored.map(\.text))
        for (candidate, score) in zip(rescored, model) {
            XCTAssertEqual(try XCTUnwrap(candidate.modelScore), score, accuracy: 1e-9)
            XCTAssertEqual(candidate.score, candidate.generationScore + 1.6 * score, accuracy: 1e-9)
        }
        XCTAssertEqual(rescored.map(\.score), rescored.map(\.score).sorted(by: >))
        XCTAssertTrue(alone.allSatisfy { $0.modelScore == nil })
    }

    func testGeneratedSentencesGoThroughTheExclusions() throws {
        let top = try XCTUnwrap(try generate("nihao").first?.text)
        let list = LearningExclusionList(data: LearningExclusionList.encode(blocked: [top], allowed: []))
        let active = try XCTUnwrap(try candidates("nihao") {
            LearningExclusionPolicy.allowsLearning($0, active: true, list: list)
        })
        XCTAssertFalse(active.contains { $0.text.contains(top) })
        let inactive = try XCTUnwrap(try candidates("nihao") {
            LearningExclusionPolicy.allowsLearning($0, active: false, list: list)
        })
        XCTAssertTrue(inactive.contains { $0.text == top })
        XCTAssertNil(try candidates("nihao") { _ in false }, "nothing left: Rime's candidates stay")
    }

    func testTheRequestDeadlineStopsGeneration() throws {
        let request = ChineseCandidateRanking.Request(deadline: ProcessInfo.processInfo.systemUptime)
        XCTAssertNil(try candidates("zhongwenshurufa", cancelled: { request.isCancelled }))
    }

    // MARK: Forward only, kept across keystrokes

    /// Same texts; scores within what attention over more or fewer cache slots changes.
    private func assertSame(_ a: [Generation.Result], _ b: [Generation.Result], _ message: String,
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(Set(a.map(\.text)), Set(b.map(\.text)), message, file: file, line: line)
        XCTAssertEqual(a.first?.text, b.first?.text, message, file: file, line: line)
        let scores = Dictionary(b.map { ($0.text, $0.score) }, uniquingKeysWith: max)
        for result in a { XCTAssertEqual(result.score, scores[result.text] ?? 0, accuracy: 1e-3, message, file: file, line: line) }
    }

    func testTypingFindsTheObviousSentence() throws {
        let engine = try incremental()
        for (keys, text) in [("nihao", "你好"), ("zhongwenshurufa", "中文输入法"), ("zwsrf", "中文输入法"),
                             ("jintiantianqihenhao", "今天天气很好"), ("woxiangchifan", "我想吃饭")] {
            XCTAssertEqual(try typed(keys, on: engine).first?.text, text, keys)
        }
    }

    /// A hidden keyboard drops the search, with its KV rows; the next one starts over.
    func testHidingForgetsTheSearchButKeepsTheGenerator() throws {
        let s = try setup()
        let storage = ChineseSentenceGeneration.Storage()
        try JapaneseCandidateWorker.modelQueue.sync {
            let first = try XCTUnwrap(storage.session(context: "", model: s.model))
            XCTAssertTrue(first === storage.session(context: "", model: s.model))
            let generator = storage.generator(for: s.model)?.vocabulary.characters.count
            storage.forgetSession()
            XCTAssertFalse(first === storage.session(context: "", model: s.model))
            XCTAssertEqual(storage.generator(for: s.model)?.vocabulary.characters.count, generator)
        }
    }

    func testTypingKeyByKeyMatchesAllAtOnce() throws {
        let s = try setup()
        let typing = try incremental(context: "今天")
        for keys in ["women", "womenqugongyuansanbu", "wmqgy", "xi'an"] {
            let found = try typed(keys, on: typing)
            assertSame(found, try generate(keys, context: "今天"), keys)
        }
        // Backspace and typing the same key again cost no model call.
        _ = try typing.update(XCTUnwrap(ChinesePinyinKeys("womenqugongyuan")))
        let calls = s.batched.batch.predictions
        let short = try typing.update(XCTUnwrap(ChinesePinyinKeys("womenqugongyua")))
        XCTAssertEqual(try typing.update(XCTUnwrap(ChinesePinyinKeys("womenqugongyuan"))).first?.text, "我们去公园")
        XCTAssertFalse(short.isEmpty)
        XCTAssertEqual(s.batched.batch.predictions, calls)
        // A new first letter runs only the prompt again.
        let fresh = try incremental()
        _ = try fresh.update(XCTUnwrap(ChinesePinyinKeys("nihao")))
        let before = s.batched.batch.predictions
        XCTAssertEqual(try fresh.update(XCTUnwrap(ChinesePinyinKeys("w"))).first?.text, try generate("w").first?.text)
        XCTAssertEqual(s.batched.batch.predictions - before, 2, "the prompt again, then the fresh engine's prompt")
    }

    // MARK: Unified pool

    func testFullSyllablesNeedAMarginToTakeRankOne() {
        typealias Generation = ChineseSentenceGeneration
        let margin = Generation.tuning.fullLeadMargin
        XCTAssertGreaterThan(margin, 0)
        let lead = Generation.Pooled(text: "甲", task: -10, model: 0, tokens: 1, generated: false)
        let near = Generation.Pooled(text: "乙", task: -10 + margin / 2, model: 0, tokens: 1)
        let clear = Generation.Pooled(text: "乙", task: -10 + margin + 0.01, model: 0, tokens: 1)
        XCTAssertEqual(Generation.decide(pool: [lead, near], currentLead: "甲", leadProtected: false)?.leads, true,
                       "abbreviated keys: the search's best leads")
        XCTAssertEqual(Generation.decide(pool: [lead, near], currentLead: "甲", leadProtected: false, fullSyllables: true)?.leads, false)
        XCTAssertEqual(Generation.decide(pool: [lead, clear], currentLead: "甲", leadProtected: false, fullSyllables: true)?.leads, true)
        XCTAssertTrue(Generation.tuning.unifiedFullSyllables)
    }

    // MARK: Nine-key pool

    func testNineKeyPoolWeighsRimesPlaceAndAgreement() {
        typealias NineKey = ChineseSentenceGeneration.NineKey
        let pool = NineKey.pool(rime: ["甲", "乙", "丙"], generated: ["丙", "丁"],
                                scores: ["甲": -10, "乙": -9.8, "丙": -11, "丁": -9.5])
        XCTAssertEqual(pool.map(\.text), ["甲", "乙", "丙", "丁"], "Rime's first, then the search's, each once")
        // 丙 is found by both: it pays no place among Rime's and gains the agreement.
        for (total, expected) in zip(pool.map(\.total), [-10.0, -10.3, -11.0 + NineKey.agreement, -9.5] as [Double]) {
            XCTAssertEqual(total, expected, accuracy: 1e-9)
        }
        let decision = NineKey.decide(pool: pool, currentLead: "甲", leadProtected: false)
        XCTAssertEqual(decision?.candidates.first?.text, "丁")
        XCTAssertEqual(decision?.leads, true)
        XCTAssertEqual(NineKey.decide(pool: pool, currentLead: "甲", leadProtected: true)?.leads, false,
                       "a protected lead keeps rank 1")
        XCTAssertNil(NineKey.decide(pool: pool, currentLead: "戊", leadProtected: false), "lead not in the pool")
        XCTAssertTrue(NineKey.wants("94664936"))
        XCTAssertFalse(NineKey.wants("946"))
        XCTAssertFalse(NineKey.wants("9466a"))
        XCTAssertTrue(NineKey.wants("xiong'486"), "digits after a picked syllable")
        XCTAssertTrue(NineKey.wants("xiong'mao'486"))
        XCTAssertFalse(NineKey.wants("xiong'4"), "one digit left is too few")
        XCTAssertFalse(NineKey.wants("xiong'"))
        XCTAssertFalse(NineKey.wants("94'66"), "a break typed between digits")
        // The reading prior adds `reading` times its value; unread sentences pay `unread`.
        let read = NineKey.pool(rime: ["甲", "乙"], generated: [], scores: ["甲": -10, "乙": -10]) { $0 == "甲" ? -2 : nil }
        XCTAssertEqual(read.map(\.total), [-10 + NineKey.reading * -2, -10.5 + NineKey.reading * NineKey.unread])
    }
}
