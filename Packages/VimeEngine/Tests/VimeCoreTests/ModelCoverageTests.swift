#if canImport(VimeNative)
import Foundation
import XCTest
import VimeNative
@testable import VimeCore

final class ModelCoverageTests: XCTestCase {
    func testMixedConfidenceBoundary() {
        let margin = ChineseSentenceCorrection.leadMargin(partial: true)
        let scores: [Double] = [-10, -10 + margin, -10 + margin + 1, -2]
        XCTAssertEqual(NativeModelRanking.mixedInputScores(scores, corrections: 6, context: ""),
                       [-10, -10, -10, -2])
        XCTAssertEqual(NativeModelRanking.mixedInputScores(scores, corrections: 6, context: "我想买"),
                       [-10, -10, scores[2], -2])
    }

    func testChineseBatchCoverage() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["VIME_TEST_PACK"], let resources = env["VIME_MODEL_BUNDLE"],
              let output = env["VIME_COVERAGE_REPORT"] else {
            throw XCTSkip("Set VIME_TEST_PACK, VIME_MODEL_BUNDLE and VIME_COVERAGE_REPORT")
        }
        let model = try ChineseLanguageModel(bundle: XCTUnwrap(Bundle(path: resources)), preload: true)
        let host = try NativeSession(dictionary: URL(fileURLWithPath: path))
        var counts = [String: Int]()
        for (_, target, mode, keys) in try TypingCorpus.samples() {
            func record(_ metric: String) { counts[mode + "/" + metric, default: 0] += 1 }
            var frame = try host.startInput(allowLearning: true)
            for key in keys { frame = try host.send("type", text: String(key)) }
            record("cases")
            if frame.candidates.first?.text == target { record("lead") }
            guard let batch = try host.beginRanking(frame, budgetMicroseconds: 30_000_000) else {
                record("noBatch")
                continue
            }
            if batch.candidates.contains(target) { record("covered") }
            if Set(batch.candidates).count != batch.candidates.count { record("duplicates") }
            guard let scores = try? model.scores(context: "", candidates: batch.candidates),
                  let costs = NativeModelRanking.adjustments(
                    NativeModelRanking.mixedInputScores(scores, corrections: batch.mixedCorrections, context: ""),
                    placePenalty: ChineseCandidateRanking.placePenalty),
                  let next = try host.finishRanking(batch, costs: costs) else {
                record("unscored")
                continue
            }
            record("scored")
            let was = frame.candidates.first?.text == target
            let now = next.candidates.first?.text == target
            if was && !now {
                record("lost")
                record("loss-" + keys + "-" + String(next.candidates.first?.flags ?? 0))
            }
            if now && !was { record("won") }
        }
        // Hold the keys fixed and vary only the preceding text. Report both
        // intentions even when the target never entered the ranking batch.
        for (keys, context, target) in [
            ("shoujk", "我想给手机换个", "手机壳"), ("shoujk", "刚买了一部新", "手机"),
            ("dianyp", "我买了两张", "电影票"), ("dianyp", "请老师给我的作文写一段", "点评"),
            ("chongdq", "手机没电了，借我一个", "充电器"), ("chongdq", "从成都坐高铁去", "重庆")
        ] {
            var frame = try host.startInput(allowLearning: true)
            for key in keys { frame = try host.send("type", text: String(key)) }
            let batch = try XCTUnwrap(host.beginRanking(frame, budgetMicroseconds: 30_000_000))
            let scores = try model.scores(context: context, candidates: batch.candidates)
            let protected = NativeModelRanking.mixedInputScores(scores, corrections: batch.mixedCorrections, context: context)
            let costs = try XCTUnwrap(NativeModelRanking.adjustments(protected, placePenalty: ChineseCandidateRanking.placePenalty))
            let next = try XCTUnwrap(host.finishRanking(batch, costs: costs))
            let label = "context/" + keys + (frame.candidates.first?.text == target ? "/literal" : "/correction")
            counts[label + "/covered"] = batch.candidates.contains(target) ? 1 : 0
            counts[label + "/won"] = next.candidates.first?.text == target ? 1 : 0
            XCTAssertTrue(next.candidates.first?.text == target, label)
            XCTAssertNotEqual(batch.mixedCorrections, 0, label)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(counts).write(to: URL(fileURLWithPath: output), options: .atomic)
    }
}
#endif
