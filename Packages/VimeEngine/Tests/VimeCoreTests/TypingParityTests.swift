#if canImport(VimeNative)
import Foundation
import XCTest
@testable import VimeCore

enum TypingCorpus {
    typealias Sample = (split: String, target: String, mode: String, keys: String)

    static func samples() throws -> [Sample] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Native/evaluation")
        var samples: [Sample] = []
        for file in ["typing.tsv", "control.tsv"] {
            let input = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            for line in input.split(separator: "\n") {
                let fields = line.components(separatedBy: "\t")
                guard fields.count == 3 else { throw CocoaError(.fileReadCorruptFile) }
                let parts = fields[2].components(separatedBy: " ")
                guard !parts.contains("") else { throw CocoaError(.fileReadCorruptFile) }
                let initials = parts.map { String($0.prefix(1)) }
                samples.append((fields[0], fields[1], "full", parts.joined()))
                samples.append((fields[0], fields[1], "initials", initials.joined()))
                samples.append((fields[0], fields[1], "mixed", parts[0] + initials.dropFirst().joined()))
            }
        }
        return samples
    }
}

@MainActor
final class TypingParityTests: XCTestCase {
    struct Step: Encodable {
        let layout, keys: String
        let index: Int
        let final, sameLead, sameMarked, sameSyllables: Bool
        let oldRank, newRank, overlap: Int
        let oldCount, newCount: Int
        let oldGaps, newGaps: [Int]
    }

    func testTypingParity() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["VIME_TEST_PACK"], let data = env["VIME_RIME_DATA"],
              let output = env["VIME_TYPING_REPORT"] else {
            throw XCTSkip("Set VIME_TEST_PACK, VIME_RIME_DATA and VIME_TYPING_REPORT")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = ChineseInputSession(engine: RimeEngine(data: URL(fileURLWithPath: data),
            userDirectory: folder.appendingPathComponent("rime"), permitsLearning: false))
        let engine = try NativeEngine(dictionary: URL(fileURLWithPath: path), privateCache: folder, eventIDs: { 1 })
        let new = NativeInputSession(language: .chinese, engine: engine)
        let sessions: [any KeyboardInputSession] = [old, new]
        for session in sessions {
            session.updateIntelligence(ranking: .engine, suggestionsEnabled: true)
            session.setChineseLanguageModel(false)
        }
        var rows: [Step] = []
        func gaps(_ text: String) -> [Int] {
            text.enumerated().compactMap { $0.element.isWhitespace ? $0.offset : nil }
        }
        for (split, target, mode, keys) in try TypingCorpus.samples() {
            for session in sessions { session.reset(preservingContext: false) }
            for (i, letter) in keys.enumerated() {
                for session in sessions {
                    let edits = session.type(String(letter))
                    XCTAssertTrue(edits.isEmpty)
                    session.didApplyEdits(edits)
                }
                let deadline = Date().addingTimeInterval(3)
                while !old.candidatesAreCurrent || !new.candidatesAreCurrent {
                    guard Date() < deadline else { return XCTFail("timeout \(keys) step \(i)") }
                    try await Task.sleep(nanoseconds: 1_000_000)
                }
                let final = i + 1 == keys.count
                if final { try await Task.sleep(nanoseconds: 150_000_000) }
                let a = old.stripPresentations.prefix(5).map(\.text)
                let b = new.stripPresentations.prefix(5).map(\.text)
                let x = old.markedText?.text ?? "", y = new.markedText?.text ?? ""
                rows.append(Step(layout: split + "/" + mode, keys: keys, index: i + 1, final: final,
                    sameLead: a.first == b.first, sameMarked: x == y, sameSyllables: old.leadingSyllables == new.leadingSyllables,
                    oldRank: (a.firstIndex(of: target) ?? -1) + 1, newRank: (b.firstIndex(of: target) ?? -1) + 1,
                    overlap: Set(a).intersection(b).count, oldCount: a.count, newCount: b.count,
                    oldGaps: gaps(x), newGaps: gaps(y)))
            }
        }
        XCTAssertFalse(rows.isEmpty)
        try JSONEncoder().encode(rows).write(to: URL(fileURLWithPath: output), options: .atomic)
    }
}
#endif
