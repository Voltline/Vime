import Foundation
import XCTest
@testable import VimeCore

final class WordCorrectionBoundaryTests: XCTestCase {
    // The standalone C++ replay consumes this same fixture with a synthetic dictionary.
    func testLegacyWordCorrectionGate() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = root.appendingPathComponent("Native/evaluation/word_correction.tsv")
        let lines = try String(contentsOf: fixture, encoding: .utf8).split(separator: "\n")
        XCTAssertFalse(lines.isEmpty)
        for line in lines {
            let fields = line.components(separatedBy: "\t")
            guard fields.count == 5 else { return XCTFail("Malformed correction fixture") }
            let input = fields[0].replacingOccurrences(of: " ", with: "")
            let literal = fields[1].replacingOccurrences(of: " ", with: "")
            let spelling = fields[2].replacingOccurrences(of: " ", with: "")
            let top = RimeCandidate(text: literal, comment: nil, sentence: true)
            XCTAssertEqual(PinyinSpellingCorrection.wantsCorrection(input, top: top), fields[4] == "1", input)
            XCTAssertTrue(PinyinSpellingCorrection.spellings(for: input).contains(spelling), input)
            let exact = RimeCandidate(text: literal, comment: nil)
            XCTAssertFalse(PinyinSpellingCorrection.wantsCorrection(input, top: exact), input)
        }
    }
}
