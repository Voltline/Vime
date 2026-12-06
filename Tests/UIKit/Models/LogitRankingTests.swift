import XCTest

final class LogitRankingTests: XCTestCase {
    func testTopMatchesAFullSort() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<20 {
            // Few distinct values, so ties are common.
            let logits = (0..<500).map { _ in Float(Int.random(in: -20...20, using: &generator)) / 2 }
            let expected = logits.indices.filter { $0 > 6 }
                .sorted { logits[$0] == logits[$1] ? $0 < $1 : logits[$0] > logits[$1] }.prefix(40)
            XCTAssertEqual(LogitRanking.top(logits, count: 40) { $0 > 6 }, Array(expected))
        }
    }

    func testEdges() {
        XCTAssertEqual(LogitRanking.top([], count: 3), [])
        XCTAssertEqual(LogitRanking.top([1, 2], count: 0), [])
        XCTAssertEqual(LogitRanking.top([1, 3, 2], count: 5), [1, 2, 0], "Fewer tokens than asked for")
        XCTAssertEqual(LogitRanking.top([5, 5, 5], count: 2), [0, 1], "Ties keep index order")
        XCTAssertEqual(LogitRanking.top([9, 1, 8], count: 2) { $0 != 0 }, [2, 1])
    }
}
