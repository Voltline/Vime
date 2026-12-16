import Foundation
import XCTest
import VimeNative

final class SessionTests: XCTestCase {
    @MainActor
    func testAsynchronousRanking() async throws {
        guard let path = ProcessInfo.processInfo.environment["VIME_TEST_PACK"] else {
            throw XCTSkip("Set VIME_TEST_PACK to a compiled demo or full dictionary")
        }
        let session = try NativeSession(dictionary: URL(fileURLWithPath: path))
        let secret = try session.send("type", text: "ni")
        XCTAssertNil(try session.beginRanking(secret, budgetMicroseconds: 1_000_000))
        _ = try session.startInput(allowLearning: true)
        let initial = try session.send("type", text: "ni")
        let ranked = try await session.rerank(initial, budgetMicroseconds: 1_000_000) { job in
            var costs = Array(repeating: Int32(0), count: job.candidates.count)
            costs[1] = -50000
            return costs
        }
        let changed = try XCTUnwrap(ranked)
        XCTAssertEqual(changed.candidates.first?.text, initial.candidates[1].text)
        XCTAssertTrue(changed.edits.isEmpty)
        XCTAssertThrowsError(try session.select(0, in: initial))
        let frame = try session.send("type", text: "hao")
        XCTAssertNil(try session.beginRanking(initial, budgetMicroseconds: 1_000_000))
        let job = try XCTUnwrap(session.beginRanking(frame, budgetMicroseconds: 1_000_000))
        try session.freezeRanking(frame)
        XCTAssertNil(try session.finishRanking(job, costs: job.candidates.map { _ in 0 }))
        _ = try session.startInput(allowLearning: true)
        let plain = try session.send("type", text: "ni")
        let old = try XCTUnwrap(session.beginRanking(plain, budgetMicroseconds: 1_000_000))
        _ = try session.startInput()
        _ = try session.send("type", text: "ni")
        XCTAssertNil(try session.finishRanking(old, costs: old.candidates.map { _ in 0 }))
    }

    func testRankingIncludesAndPromotesKatakanaOverlay() throws {
        guard let path = ProcessInfo.processInfo.environment["VIME_TEST_PACK"] else {
            throw XCTSkip("Set VIME_TEST_PACK to a compiled demo or full dictionary")
        }
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let pack = folder.appendingPathComponent("native.vdict")
        try files.createSymbolicLink(at: pack, withDestinationURL: URL(fileURLWithPath: path))
        try "T\tkyou\tキョウ追加\n".write(to: folder.appendingPathComponent("KatakanaEnglish.tsv"),
                                       atomically: true, encoding: .utf8)
        let session = try NativeSession(dictionary: pack)
        _ = try session.startInput(allowLearning: true)
        _ = try session.send("setMode", value: 1)
        _ = try session.configure([.katakanaEnglish])
        let frame = try session.send("type", text: "kyou")
        let job = try XCTUnwrap(session.beginRanking(frame, budgetMicroseconds: 1_000_000))
        XCTAssertTrue(frame.candidates.contains { $0.text == "キョウ追加" })
        XCTAssertEqual(job.candidates.last, "キョウ追加")
        let index = try XCTUnwrap(job.candidates.firstIndex(of: "キョウ追加"))
        var costs = Array(repeating: Int32(0), count: job.candidates.count)
        costs[index] = -50000
        let ranked = try XCTUnwrap(session.finishRanking(job, costs: costs))
        XCTAssertEqual(ranked.candidates.first?.text, "キョウ追加")
        XCTAssertEqual(ranked.candidates.filter { $0.text == "キョウ追加" }.count, 1)
        XCTAssertEqual(ranked.candidates.firstIndex { $0.text.contains("/") },
                       frame.candidates.firstIndex { $0.text.contains("/") })
    }

    func testCalendarFormatAndPresentation() throws {
        guard let path = ProcessInfo.processInfo.environment["VIME_TEST_PACK"] else {
            throw XCTSkip("Set VIME_TEST_PACK to a compiled demo or full dictionary")
        }
        let s = try NativeSession(dictionary: URL(fileURLWithPath: path))
        _ = try s.send("setDate", value: 20261214)
        let old = try s.send("type", text: "rq")
        XCTAssertTrue(old.strip)
        XCTAssertEqual(old.chineseLayout, "fullPinyin")
        XCTAssertTrue(old.candidates.contains { $0.text == "2026年12月14日" })
        let changed = try s.setCalendarFormat(date: .slash, time: .chinese, offsetSeconds: 28800)
        XCTAssertThrowsError(try s.select(0, in: old))
        XCTAssertTrue(changed.candidates.contains { $0.text == "2026/12/14" })
        let current = try s.setCalendarFormat(date: .hyphen, time: .colon)
        let row = try XCTUnwrap(current.candidates.firstIndex { $0.text == "2026-12-14" })
        XCTAssertEqual(try s.select(row, in: current).edits.first?.insert, "2026-12-14")
    }

    func testMissingPack() {
        XCTAssertThrowsError(try NativeSession(dictionary: URL(fileURLWithPath: "/missing-pack.vdict")))
    }

    func testLearningRequiresFieldOptInAndAppliedSelection() throws {
        guard let path = ProcessInfo.processInfo.environment["VIME_TEST_PACK"] else {
            throw XCTSkip("Set VIME_TEST_PACK to a compiled demo or full dictionary")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = folder.appendingPathComponent("native.vusr")
        let broken = Data("truncated".utf8)
        try broken.write(to: store)
        let s = try NativeSession(dictionary: URL(fileURLWithPath: path), personalStore: store)
        _ = try s.startInput()
        func choose() throws -> NativeFrame {
            let frame = try s.send("type", text: "nihao")
            return try s.select(XCTUnwrap(frame.candidates.firstIndex { $0.text == "你好" }), in: frame)
        }
        XCTAssertNil(try choose().learningRevision)
        XCTAssertThrowsError(try s.startInput(allowLearning: true)) { error in
            guard case NativeSession.Failure.engine(9) = error else { return XCTFail("Expected corrupt store") }
        }
        XCTAssertNil(try choose().learningRevision)
        XCTAssertEqual(try Data(contentsOf: store), broken)
        try FileManager.default.removeItem(at: store)
        _ = try s.startInput(allowLearning: true)
        let stale = try choose()
        XCTAssertNotNil(stale.learningRevision)
        _ = try s.startInput(allowLearning: true)
        XCTAssertThrowsError(try s.acknowledge(stale, eventID: 1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.path))
        let rejected = try choose()
        try s.didApply(rejected, accepted: false, eventID: 1)
        XCTAssertThrowsError(try s.acknowledge(rejected, eventID: 2))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.path))
        let applied = try choose()
        _ = try s.acknowledge(applied, eventID: .max)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.path))
        XCTAssertThrowsError(try s.acknowledge(applied, eventID: 2))
        _ = try s.startInput()
        XCTAssertNil(try choose().learningRevision)
    }

    func testFieldAndSelection() throws {
        guard let path = ProcessInfo.processInfo.environment["VIME_TEST_PACK"] else {
            throw XCTSkip("Set VIME_TEST_PACK to a compiled demo or full dictionary")
        }
        let s = try NativeSession(dictionary: URL(fileURLWithPath: path))
        let original = try s.send("type", text: "nihaoshijie")
        XCTAssertEqual(original.selectedRange.location, original.preedit.utf16.count)
        let gap = "\u{2006}"
        XCTAssertEqual(original.preedit, "ni\(gap)hao\(gap)shi\(gap)jie")
        let moved = try s.moveCaret(toPreeditOffset: 6)
        XCTAssertEqual(moved.preedit, original.preedit)
        XCTAssertEqual(moved.caret, 6)
        XCTAssertEqual(try s.send("backspace").preedit.replacingOccurrences(of: gap, with: ""), "nihashijie")
        let corrected = try s.send("type", text: "i")
        XCTAssertThrowsError(try s.select(0, in: original))
        let prefix = try s.select(XCTUnwrap(corrected.candidates.firstIndex { $0.text == "你还" }), in: corrected)
        XCTAssertEqual(prefix.preedit, "你还shi\(gap)jie")
        XCTAssertEqual(prefix.caret, prefix.preedit.utf16.count)
        XCTAssertTrue(prefix.edits.isEmpty)
        XCTAssertEqual(try s.moveCaret(toPreeditOffset: 0).caret, 2)
        let end = try s.moveCaret(toPreeditOffset: Int.max)
        let result = try s.select(XCTUnwrap(end.candidates.firstIndex { $0.text == "世界" }), in: end)
        XCTAssertEqual(result.edits.compactMap(\.insert), ["你还世界"])
        XCTAssertFalse(result.composing)
        let old = try s.send("type", text: "ni")
        XCTAssertTrue(try s.send("startInput").preedit.isEmpty)
        _ = try s.send("type", text: "ni")
        XCTAssertThrowsError(try s.select(0, in: old))
        XCTAssertThrowsError(try s.send("type", text: "a\0b"))
    }
}
