import XCTest
@testable import Vime

final class AppPracticeStatsTests: XCTestCase {
    func testSpeedIsCharactersPerMinuteAndComparesWithTheBest() throws {
        let first = try XCTUnwrap(TypingPractice.result(characters: 10, seconds: 7.5, best: nil))
        XCTAssertEqual(first.speed, 80)
        XCTAssertTrue(first.isRecord, "The first finished sentence sets the best")
        let slower = try XCTUnwrap(TypingPractice.result(characters: 10, seconds: 12, best: 80))
        XCTAssertEqual(slower.speed, 50)
        XCTAssertFalse(slower.isRecord)
        XCTAssertTrue(try XCTUnwrap(TypingPractice.result(characters: 10, seconds: 6, best: 80)).isRecord)
    }

    func testTextThatArrivedAtOnceHasNoSpeed() {
        XCTAssertNil(TypingPractice.result(characters: 10, seconds: 0.4, best: nil), "Pasted or handed over")
        XCTAssertNil(TypingPractice.result(characters: 0, seconds: 5, best: nil))
    }

    func testBestSpeedsReadBackAndTolerateDamage() throws {
        let data = try JSONEncoder().encode(["japanese": 80, "chinese": 120])
        XCTAssertEqual(TypingPractice.bestSpeeds(from: data), ["japanese": 80, "chinese": 120])
        XCTAssertEqual(TypingPractice.bestSpeeds(from: Data("x".utf8)), [:])
        XCTAssertEqual(TypingPractice.bestSpeeds(from: Data()), [:])
    }
}
