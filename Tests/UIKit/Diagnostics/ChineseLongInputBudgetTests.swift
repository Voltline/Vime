import XCTest

@MainActor
final class ChineseLongInputBudgetTests: XCTestCase {
    func testTypeAndDeleteLongSentences() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let session = ChineseInputSession(engine: RimeEngine(data: try XCTUnwrap(RimeEngine.bundledData), userDirectory: directory))
        let inputs = ["womenjintianxiawuqukafeitingtantanzhegexiangmudejinzhan",
                      "zhegewentiwomenyijingtaolunlehenjiulekeshihaishimeiyoujieguo"]
        var costs = [[Double](), [Double]()]
        for input in inputs {
            for op in 0...1 {
                for key in input {
                    let start = ProcessInfo.processInfo.systemUptime
                    if op == 0 { _ = session.type(String(key)) } else { _ = session.backspace() }
                    costs[op].append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                    let deadline = Date().addingTimeInterval(5)
                    while !session.candidatesAreCurrent && Date() < deadline {
                        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
                    }
                    XCTAssertTrue(session.candidatesAreCurrent)
                }
                XCTAssertEqual(session.raw, op == 0 ? input : "")
            }
        }
        for (name, values) in zip(["type", "backspace"], costs) {
            let sorted = values.sorted()
            let p95 = sorted[(sorted.count - 1) * 95 / 100]
            print("M2_ZH \(name) n=\(sorted.count) mean=\(sorted.reduce(0, +) / Double(sorted.count)) p95=\(p95) max=\(sorted.last!)")
        }
    }
}
