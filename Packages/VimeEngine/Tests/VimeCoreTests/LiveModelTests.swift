#if canImport(VimeNative)
import Foundation
import XCTest
@testable import VimeCore

/// Run one engine per process so the two sessions never compete for the model queue.
@MainActor
final class LiveModelTests: XCTestCase {
    struct Sample: Encodable {
        let group, mode, keys: String
        let rank, earlyRank: Int
        let changed: Bool
        let keyMS: [Double]
        let probe: Probe?
    }

    struct Probe: Encodable {
        let ms: Double
        let accepted, generated, inPool, changed: Bool
        let single, joint, fixed: Int
    }

    func testSessionWithModel() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let name = env["VIME_LIVE_ENGINE"], let output = env["VIME_LIVE_REPORT"],
              let resources = env["VIME_TEST_KEYBOARD_RESOURCES"], let path = env["VIME_TEST_PACK"] else {
            throw XCTSkip("Set the live session and resource paths")
        }
        let root = try XCTUnwrap(Bundle(path: resources))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        try JapaneseCandidateWorker.modelQueue.sync {
            storage.useChinese(try ChineseLanguageModel(bundle: root, preload: true))
        }
        defer { JapaneseCandidateWorker.modelQueue.sync { storage.release() } }
        XCTAssertTrue(storage.isReady(for: .chinese))
        _ = try XCTUnwrap(ChinesePinyinLexicon.bundled)
        let session: any KeyboardInputSession
        var native: NativeEngine?
        var search: GuidedSearch?
        switch name {
        case "old":
            XCTAssertTrue(ChineseSentenceGeneration.isEnabled)
            session = ChineseInputSession(engine: RimeEngine(data: try XCTUnwrap(RimeEngine.bundledData),
                userDirectory: folder.appendingPathComponent("rime"), permitsLearning: false))
        case "new", "search":
            let engine = try NativeEngine(dictionary: URL(fileURLWithPath: path), privateCache: folder, eventIDs: { 1 })
            if name == "search" {
                native = engine
                let lines = try XCTUnwrap(engine.host.send("chineseCharacterReadings").reading)
                let lexicon = try XCTUnwrap(ChinesePinyinLexicon(lines: lines))
                search = try JapaneseCandidateWorker.modelQueue.sync {
                    try XCTUnwrap(GuidedSearch(lexicon: lexicon))
                }
            }
            session = NativeInputSession(language: .chinese, engine: engine)
        default: return XCTFail("Unknown engine")
        }
        session.updateIntelligence(ranking: .engine, suggestionsEnabled: true)
        session.setChineseLanguageModel(true)
        var rows: [Sample] = []
        let clock = ContinuousClock()
        for (group, target, mode, keys) in try TypingCorpus.samples() {
            session.reset(preservingContext: false)
            var times: [Double] = []
            var last = clock.now
            for (index, key) in keys.enumerated() {
                if index > 0 { try await clock.sleep(until: last + .milliseconds(40)) }
                last = clock.now
                let edits = session.type(String(key))
                XCTAssertTrue(edits.isEmpty)
                session.didApplyEdits(edits)
                let elapsed = last.duration(to: clock.now).components
                times.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
            }
            func top() -> [String] { session.stripPresentations.prefix(5).map(\.text) }
            func rank(_ candidates: [String]) -> Int { (candidates.firstIndex(of: target) ?? -1) + 1 }
            try await clock.sleep(until: last + .milliseconds(60))
            let early = top()
            var proposed: GuidedSearch.Output?
            var original = [String]()
            var snapshot = [String]()
            var elapsedMS: Double?
            if let search, let native, ChineseSentenceGeneration.wants(keys) {
                try await clock.sleep(until: last + .milliseconds(80))
                let start = ProcessInfo.processInfo.systemUptime
                snapshot = top()
                let frame = try native.host.send("state")
                let whole = frame.candidates.filter { item in
                    item.consumed == keys.count && item.text.unicodeScalars.contains { $0.properties.isIdeographic }
                }
                if let lead = snapshot.first, let first = whole.first(where: { $0.text == lead }) {
                    original = whole.prefix(8).map(\.text)
                    let protect = first.userPhrase == true || first.sentence != true || first.correction == true
                    let deadline = start + ChineseCandidateRanking.lateWindow
                    proposed = try await search.decode(keys: keys, lead: lead, protected: protect,
                                                       originals: original, deadline: deadline)
                    let end = ProcessInfo.processInfo.systemUptime
                    elapsedMS = (end - start) * 1000
                    if end > deadline || clock.now > last + .milliseconds(400) { proposed = nil }
                }
            }
            try await clock.sleep(until: last + .milliseconds(400))
            let final = top()
            if snapshot != final { proposed = nil }
            func merge(_ decision: ChineseSentenceGeneration.Decision?) -> [String] {
                guard let decision else { return final }
                let extra = decision.candidates.map(\.text)
                var result = final.filter { !extra.contains($0) }
                result.insert(contentsOf: extra, at: decision.leads ? 0 : min(1, result.count))
                return Array(result.prefix(5))
            }
            let joint = merge(proposed?.joint)
            let probe = elapsedMS.map {
                Probe(ms: $0, accepted: proposed != nil, generated: proposed?.generated.contains(target) == true,
                      inPool: original.contains(target), changed: joint.first != final.first,
                      single: rank(merge(proposed?.single)), joint: rank(joint), fixed: rank(merge(proposed?.fixed)))
            }
            XCTAssertTrue(storage.isReady(for: .chinese) && !storage.isSuspended)
            rows.append(Sample(group: group, mode: mode, keys: keys, rank: rank(final), earlyRank: rank(early),
                               changed: early.first != final.first, keyMS: times, probe: probe))
            if rows.count % 30 == 0 { try JSONEncoder().encode(rows).write(to: URL(fileURLWithPath: output), options: .atomic) }
        }
        if name == "search" { XCTAssertTrue(rows.contains { $0.probe?.accepted == true }) }
        try JSONEncoder().encode(rows).write(to: URL(fileURLWithPath: output), options: .atomic)
    }
}
#endif
