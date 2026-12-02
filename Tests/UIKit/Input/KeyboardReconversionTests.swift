import XCTest
@testable import Vime

@MainActor
final class KeyboardReconversionTests: XCTestCase {
    func testJapaneseReadings() {
        let cases = [
            "今日は天気がいい": "きょうはてんきがいい", "一人": "ひとり", "大人": "おとな", "東京都": "とうきょうと",
            "生ビール": "なまびーる", "上手": "じょうず", "昨日": "きのう", "新しい携帯電話": "あたらしいけいたいでんわ",
            "取り扱い説明書": "とりあつかいせつめいしょ", "よろしくお願いします": "よろしくおねがいします",
            "雰囲気": "ふんいき", "風邪を引いた": "かぜをひいた", "七夕": "たなばた", "人々": "ひとびと", "北海道": "ほっかいどう",
        ]
        for (text, reading) in cases {
            XCTAssertEqual(KeyboardReconversion.reading(for: text, language: .japanese), [reading], text)
        }
    }

    func testWrittenKanaKeepTheirLongMark() {
        XCTAssertEqual(KeyboardReconversion.keepingWrittenKana("生ビール", reading: "なまびいる"), "なまびーる")
        XCTAssertEqual(KeyboardReconversion.keepingWrittenKana("行った", reading: "いった"), "いった")
        XCTAssertNil(KeyboardReconversion.keepingWrittenKana("行った", reading: "いく"))
    }

    func testChineseReadingsFollowTheirWords() throws {
        try XCTSkipIf(ChinesePinyinLexicon.bundled == nil, "Bundled Rime data unavailable")
        let cases = [
            "银行": "yin hang", "行走": "xing zou", "重庆": "chong qing", "重要": "zhong yao", "长城": "chang cheng",
            "长大": "zhang da", "还是": "hai shi", "觉得": "jue de", "睡觉": "shui jiao", "暖和": "nuan huo",
            "参差": "cen ci", "一模一样": "yi mu yi yang", "西安": "xi an", "女儿": "nv er", "绿色": "lv se",
            "我们明天去银行": "wo men ming tian qu yin hang",
            // Traditional characters read as their simplified forms.
            "銀行": "yin hang", "頭髮": "tou fa", "覺得": "jue de", "著急": "zhao ji",
        ]
        for (text, reading) in cases {
            XCTAssertEqual(KeyboardReconversion.reading(for: text, language: .chinese),
                           reading.split(separator: " ").map(String.init), text)
        }
    }

    func testUnreadableSelectionsOfferNothing() {
        XCTAssertNil(KeyboardReconversion.reading(for: String(repeating: "银", count: 31), language: .chinese))
        XCTAssertNil(KeyboardReconversion.reading(for: String(repeating: "日", count: 31), language: .japanese))
        XCTAssertNil(KeyboardReconversion.reading(for: "用iPhone打字", language: .chinese))
        XCTAssertNil(KeyboardReconversion.reading(for: "你好。", language: .chinese))
        XCTAssertNil(KeyboardReconversion.reading(for: "ひらがな", language: .chinese))
        XCTAssertNil(KeyboardReconversion.reading(for: "银行", language: .korean))
        XCTAssertNil(KeyboardReconversion.reading(for: "银行", language: .english))
        XCTAssertNil(KeyboardReconversion.reading(for: "", language: .japanese))
    }

    func testChineseReconversionTypesPinyinOnAnyLayoutAndRestoresIt() throws {
        guard let session = ChineseInputSession.bundled() else { throw XCTSkip("Bundled Rime data unavailable") }
        session.setChineseLayout(.nineKey)
        _ = session.reconvert(["yin", "hang"], chineseLayout: .nineKey, shuangpin: .flypy)
        XCTAssertTrue(session.isComposing)
        try waitForCandidates(session)
        XCTAssertEqual(session.candidatePresentations.first?.text, "银行")

        // A key of the nine-key pad commits the highlighted candidate, then
        // types on the restored nine-key schema.
        let edits = session.type("4")
        XCTAssertEqual(edits, [.insert("银行")])
        XCTAssertTrue(session.isComposing, "4 composes on the nine-key pad, not as a literal digit")
        XCTAssertNil(session.reconversionLayout)
    }

    func testChineseReconversionEndingWithoutTypingRestoresTheLayout() throws {
        guard let session = ChineseInputSession.bundled() else { throw XCTSkip("Bundled Rime data unavailable") }
        session.setChineseLayout(.nineKey)
        _ = session.reconvert(["xi", "an"], chineseLayout: .nineKey, shuangpin: .flypy)
        try waitForCandidates(session)
        XCTAssertNotNil(session.reconversionLayout)
        session.endReconversion()
        XCTAssertNotNil(session.reconversionLayout, "A composition still open keeps the pinyin schema")
        session.reset(preservingContext: true)
        session.endReconversion()
        XCTAssertNil(session.reconversionLayout)
        _ = session.type("9")
        XCTAssertTrue(session.isComposing)
    }

    func testFullPinyinReconversionKeepsEditingTheReading() throws {
        guard let session = ChineseInputSession.bundled() else { throw XCTSkip("Bundled Rime data unavailable") }
        session.setChineseLayout(.fullPinyin)
        _ = session.reconvert(["yin", "hang"], chineseLayout: .fullPinyin, shuangpin: .flypy)
        XCTAssertNil(session.reconversionLayout)
        try waitForCandidates(session)
        XCTAssertEqual(session.type("x"), [], "More letters extend the reading")
        XCTAssertTrue(session.isComposing)
    }

    private func waitForCandidates(_ session: ChineseInputSession) throws {
        let ready = expectation(description: "candidates")
        func poll() {
            if session.candidatesAreCurrent && !session.candidatePresentations.isEmpty { ready.fulfill() }
            else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: poll) }
        }
        poll()
        wait(for: [ready], timeout: 5)
    }
}
