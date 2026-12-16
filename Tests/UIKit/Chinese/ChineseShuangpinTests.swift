import XCTest

final class ShuangpinSchemeTests: XCTestCase {
    func testCodes() {
        let flypy = ShuangpinScheme.flypy
        XCTAssertEqual(flypy.code(for: "ni"), "ni")
        XCTAssertEqual(flypy.code(for: "hao"), "hc")
        XCTAssertEqual(flypy.code(for: "zhuang"), "vl")
        XCTAssertEqual(flypy.code(for: "shi"), "ui")
        XCTAssertEqual(flypy.code(for: "lve"), "lt")
        XCTAssertEqual(flypy.code(for: "a"), "aa")
        XCTAssertEqual(flypy.code(for: "ang"), "ah")
        XCTAssertEqual(flypy.code(for: "ou"), "ou")
        XCTAssertEqual(ShuangpinScheme.ziranma.code(for: "hao"), "hk")
        XCTAssertEqual(ShuangpinScheme.ziranma.code(for: "xiang"), "xd")
    }

    func testOtherSchemes() {
        let mspy = ShuangpinScheme.mspy
        XCTAssertEqual(mspy.code(for: "ying"), "y;", "微软 ing is on the semicolon")
        XCTAssertEqual(mspy.code(for: "lv"), "ly")
        XCTAssertEqual(mspy.code(for: "lve"), "lt")
        XCTAssertEqual(mspy.syllable(for: "lv"), "lve", "微软 takes üe on v too")
        XCTAssertEqual(mspy.code(for: "ang"), "oh", "o starts a syllable without an initial")
        XCTAssertEqual(mspy.code(for: "a"), "oa")
        XCTAssertEqual(mspy.code(for: "er"), "or")
        XCTAssertTrue(mspy.usesSemicolon)
        XCTAssertEqual(ShuangpinScheme.sogou.code(for: "ying"), "y;")
        XCTAssertNil(ShuangpinScheme.sogou.syllable(for: "lv"), "搜狗 has no v for üe")
        let abc = ShuangpinScheme.abc
        XCTAssertEqual(abc.code(for: "zhang"), "ah", "智能 ABC types zh on a")
        XCTAssertEqual(abc.code(for: "chi"), "ei")
        XCTAssertEqual(abc.code(for: "shi"), "vi")
        XCTAssertEqual(abc.reading(of: "a"), "zh")
        XCTAssertFalse(abc.usesSemicolon)
        let pyjj = ShuangpinScheme.pyjj
        XCTAssertEqual(pyjj.code(for: "chi"), "ui", "拼音加加 types ch on u")
        XCTAssertEqual(pyjj.code(for: "shi"), "ii")
        XCTAssertEqual(pyjj.code(for: "hao"), "hd")
        XCTAssertEqual(pyjj.code(for: "an"), "of")
        // Rime's 拼音加加 also takes a and e doubled: an -> af, e -> ee, er -> eq.
        XCTAssertEqual(pyjj.syllable(for: "af"), "an")
        XCTAssertEqual(pyjj.syllable(for: "of"), "an")
        XCTAssertEqual(pyjj.syllable(for: "ee"), "e")
        XCTAssertEqual(pyjj.syllable(for: "eq"), "er")
        XCTAssertEqual(pyjj.syllable(for: "aa"), "a")
        XCTAssertNil(ShuangpinScheme.mspy.syllable(for: "af"), "only 拼音加加 doubles the vowel")
        XCTAssertEqual(ShuangpinScheme.mspy.keyHints[";"], "ing")
    }

    func testEverySyllableHasItsOwnCode() {
        for scheme in ShuangpinScheme.allCases {
            for syllable in PinyinSpellingCorrection.syllables where syllable.contains(where: { "aeiouv".contains($0) }) {
                let code = scheme.code(for: syllable)
                XCTAssertEqual(code?.count, 2, "\(scheme) \(syllable)")
                if let code, syllable != "lo" { XCTAssertEqual(scheme.syllable(for: code), syllable, "\(scheme) \(code)") }
            }
        }
    }

    func testReadings() {
        let flypy = ShuangpinScheme.flypy
        XCTAssertEqual(flypy.readings(ofPreedit: "ni hc"), ["ni", "hao"])
        XCTAssertEqual(flypy.readings(ofPreedit: "vs g"), ["zhong", "g"])
        XCTAssertEqual(flypy.readings(ofPreedit: "u"), ["sh"])
        XCTAssertEqual(flypy.pinyin(ofKeys: "nihc"), "nihao")
        XCTAssertEqual(flypy.pinyin(ofKeys: "nih"), "nih")
        XCTAssertNil(flypy.pinyin(ofKeys: "bz"), "no syllable")
        XCTAssertEqual(flypy.separatedPinyin(ofKeys: "nihc"), "ni'hao")
        XCTAssertEqual(flypy.separatedPinyin(ofKeys: "nihcu"), "ni'hao'sh")
        XCTAssertEqual(flypy.separatedPinyin(ofKeys: "ni'hc"), "ni'hao")
        XCTAssertNil(flypy.separatedPinyin(ofKeys: "bz"))
    }

    func testKeyHints() {
        let hints = ShuangpinScheme.flypy.keyHints
        XCTAssertEqual(hints["v"], "zh ui")
        XCTAssertEqual(hints["k"], "ing uai")
        XCTAssertEqual(hints["t"], "ue")
        XCTAssertNil(hints["a"])
        XCTAssertEqual(ShuangpinScheme.ziranma.keyHints["d"], "iang uang")
        XCTAssertEqual(hints["s"], "ong iong")
    }
}

@MainActor
final class ChineseShuangpinSessionTests: XCTestCase {
    private static let user = FileManager.default.temporaryDirectory
        .appendingPathComponent("ChineseShuangpinSessionTests-\(UUID().uuidString)")

    private func session(_ scheme: ShuangpinScheme = .flypy) throws -> ChineseInputSession {
        let data = try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled")
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: Self.user))
        session.setChineseLanguageModel(false)
        session.setChineseLayout(.shuangpin, shuangpin: scheme)
        return session
    }

    private func waitUntilCurrent(_ session: ChineseInputSession, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(10)
        while !session.candidatesAreCurrent && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        XCTAssertTrue(session.candidatesAreCurrent, "Rime did not answer", file: file, line: line)
    }

    func testKeysComposeAndShowPinyin() throws {
        let session = try session()
        _ = session.type("nihc")
        waitUntilCurrent(session)
        XCTAssertEqual(session.candidatePresentations.first?.text, "你好")
        XCTAssertEqual(session.markedText?.text, "ni" + ChineseInputSession.syllableGap + "hao")
        XCTAssertEqual(session.leadingSyllables, [], "no syllable column")
        XCTAssertEqual(session.enter(), [.insert("nihc")], "Return commits the keys as typed")
        XCTAssertFalse(session.isComposing)
    }

    func testKeysThatSpellNoSyllablesShowAsTyped() throws {
        let session = try session()
        _ = session.type("github")
        waitUntilCurrent(session)
        // gi is no 小鹤 syllable, so the keys show as typed.
        XCTAssertEqual(session.markedText?.text, "github")
        XCTAssertEqual(session.enter(), [.insert("github")])
    }

    func testEnglishWordsMixIn() throws {
        let session = try session()
        _ = session.type("github")
        waitUntilCurrent(session)
        XCTAssertEqual(session.candidatePresentations.first?.text, "GitHub", "no syllables: the word leads")
        session.reset(preservingContext: false)
        _ = session.type("nihc")
        waitUntilCurrent(session)
        XCTAssertEqual(session.candidatePresentations.first?.text, "你好", "keys that spell syllables stay Chinese first")
    }

    func testALoneKeyShowsItsInitial() throws {
        let session = try session()
        _ = session.type("vsu")
        waitUntilCurrent(session)
        XCTAssertEqual(session.markedText?.text, "zhong" + ChineseInputSession.syllableGap + "sh")
    }

    func testVTypesZhNotNumbers() throws {
        let session = try session()
        _ = session.type("v")
        waitUntilCurrent(session)
        _ = session.type("1")
        // v is zh here, so a digit joins the literal tail instead of opening the 人民币 buffer.
        XCTAssertEqual(session.markedText?.text, "v1")
        session.reset(preservingContext: false)
        _ = session.type("vsgo")
        waitUntilCurrent(session)
        XCTAssertTrue(session.candidatePresentations.prefix(3).contains { $0.text == "中国" })
    }

    func testZiranma() throws {
        let session = try session(.ziranma)
        _ = session.type("nihk")
        waitUntilCurrent(session)
        XCTAssertEqual(session.candidatePresentations.first?.text, "你好")
        XCTAssertEqual(session.markedText?.text, "ni" + ChineseInputSession.syllableGap + "hao")
    }

    func testMicrosoftTypesIngOnTheSemicolon() throws {
        let session = try session(.mspy)
        _ = session.type("bz")
        _ = session.type("j")
        _ = session.type(";")
        waitUntilCurrent(session)
        XCTAssertTrue(session.candidatePresentations.prefix(3).contains { $0.text == "北京" })
        XCTAssertEqual(session.markedText?.text, "bei" + ChineseInputSession.syllableGap + "jing")
        session.reset(preservingContext: false)
        let edits = session.type(";")
        XCTAssertFalse(session.isComposing, "a semicolon starts no syllable")
        XCTAssertFalse(edits.isEmpty, "it goes in as punctuation")
    }

    func testOtherSchemesType() throws {
        for (scheme, keys) in [(ShuangpinScheme.sogou, "nihk"), (.abc, "nihk"), (.pyjj, "nihd")] {
            let session = try session(scheme)
            _ = session.type(keys)
            waitUntilCurrent(session)
            XCTAssertEqual(session.candidatePresentations.first?.text, "你好", "\(scheme)")
        }
        let abc = try session(.abc)
        _ = abc.type("asgo")
        waitUntilCurrent(abc)
        XCTAssertTrue(abc.candidatePresentations.prefix(3).contains { $0.text == "中国" }, "zh on a")
        // 拼音加加 types 安全 as af + qc (an doubled) as well as of + qc.
        for keys in ["afqc", "ofqc"] {
            let pyjj = try session(.pyjj)
            _ = pyjj.type(keys)
            waitUntilCurrent(pyjj)
            XCTAssertTrue(pyjj.candidatePresentations.prefix(3).contains { $0.text == "安全" }, keys)
            XCTAssertEqual(pyjj.markedText?.text, "an" + ChineseInputSession.syllableGap + "quan", keys)
        }
    }

    func testJuQuXuYuAlsoGoOnTheUmlautKey() throws {
        // ju, qu, xu and yu are ü under the hood, so like Rime's schemes
        // every scheme takes them on its ü key as well as on u.
        for scheme in ShuangpinScheme.allCases {
            let key = try XCTUnwrap(scheme.code(for: "lv")?.last, "\(scheme)")
            for initial in "jqxy" {
                XCTAssertEqual(scheme.syllable(for: "\(initial)\(key)"), "\(initial)u", "\(scheme)")
                XCTAssertEqual(scheme.syllable(for: "\(initial)u"), "\(initial)u", "\(scheme) keeps u")
            }
        }
        for (scheme, keys) in [(ShuangpinScheme.flypy, "jvzi"), (.mspy, "jyzi"), (.abc, "jvzi")] {
            let session = try session(scheme)
            _ = session.type(keys)
            waitUntilCurrent(session)
            XCTAssertTrue(session.candidatePresentations.prefix(3).contains { $0.text == "句子" }, "\(scheme)")
            XCTAssertEqual(session.markedText?.text, "ju" + ChineseInputSession.syllableGap + "zi", "\(scheme)")
        }
        let flypy = try session(.flypy)
        _ = flypy.type("yvyj")
        waitUntilCurrent(flypy)
        XCTAssertTrue(flypy.candidatePresentations.prefix(3).contains { $0.text == "语言" })
    }

    func testFullPinyinAgain() throws {
        let session = try session()
        session.setChineseLayout(.fullPinyin)
        _ = session.type("nihao")
        waitUntilCurrent(session)
        XCTAssertEqual(session.candidatePresentations.first?.text, "你好")
    }
}
