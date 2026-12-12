import CRime
import Foundation
import XCTest

/// The 粵拼 schema: Jyutping from rime-cantonese, tones optional as letters,
/// Hong Kong character forms unless simplified.
final class JyutpingTests: XCTestCase {
    override class func setUp() { RimeSmokeTests.setUp() }

    private let schema = "vime_jyutping"

    private func candidates(_ input: String, simplified: Bool = false) -> (preedit: String?, texts: [String]) {
        let session = vime_rime_create_session()
        defer { vime_rime_destroy_session(session) }
        XCTAssertTrue(vime_rime_select_schema(session, schema))
        vime_rime_set_option(session, "simplification", simplified)
        for scalar in input.unicodeScalars { _ = vime_rime_process_key(session, Int32(scalar.value), 0) }
        var raw = vime_rime_snapshot(session, 20)
        defer { vime_rime_snapshot_free(&raw) }
        let texts = (0..<Int(raw.candidateCount)).map { String(cString: raw.candidates[$0].text) }
        return (raw.preedit.map { String(cString: $0) }, texts)
    }

    func testCommonWordsWithAndWithoutTones() {
        XCTAssertEqual(candidates("neihou").texts.first, "你好")
        XCTAssertEqual(candidates("mgoi").texts.first, "唔該")
        XCTAssertEqual(candidates("dimgaai").texts.first, "點解")
        XCTAssertEqual(candidates("gamjat").texts.first, "今日")
        // Tones as letters: 5 xx, 2 x, 4 vv, 1 v.
        XCTAssertEqual(candidates("neixxhoux").texts.first, "你好")
        XCTAssertEqual(candidates("mvvgoiv").texts.first, "唔該")
        XCTAssertTrue(candidates("ngodei").texts.prefix(2).contains("我哋"))
        XCTAssertTrue(candidates("hkyy").texts.prefix(3).contains("後勤人員"), "initials alone are an abbreviation")
    }

    func testThePreeditShowsTonesAsDigits() {
        XCTAssertEqual(candidates("neixxhoux").preedit, "nei5 hou2")
    }

    func testHongKongFormsUnlessSimplified() {
        // The dictionary writes 爲; Hong Kong writes 為, simplified 为.
        let traditional = candidates("janwai").texts
        XCTAssertTrue(traditional.prefix(3).contains("因為"), "\(traditional)")
        XCTAssertFalse(traditional.contains("因爲"), "\(traditional)")
        let simplified = candidates("janwai", simplified: true).texts
        XCTAssertTrue(simplified.prefix(3).contains("因为"), "\(simplified)")
        XCTAssertEqual(candidates("mgoi", simplified: true).texts.first, "唔该")
    }
}
