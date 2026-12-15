#if canImport(VimeNative)
import Foundation
import XCTest
@testable import VimeCore

/// Cross-layer exclusion, privacy, region policy, and expanded-strip token tests
/// for NativeInputSession. Compile and run on macOS with VIME_TEST_PACK set.
@MainActor
final class NativeExclusionParityTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("native-excl-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func engine(store: Bool = true) throws -> NativeEngine {
        guard let path = ProcessInfo.processInfo.environment["VIME_TEST_PACK"] else {
            throw XCTSkip("Set VIME_TEST_PACK to a compiled all-language dictionary")
        }
        var next: UInt64 = 0
        return try NativeEngine(dictionary: URL(fileURLWithPath: path), privateCache: folder,
                                personalStore: store ? folder.appendingPathComponent("user.vusr") : nil,
                                eventIDs: { next += 1; return next })
    }

    private func table(_ words: [String]) -> LearningExclusionList {
        LearningExclusionList(data: LearningExclusionList.encode(blocked: words, allowed: []))
    }

    func testChineseRegionExclusionsAndBlocklist() throws {
        // Stage a temp dir with a symlink to VIME_TEST_PACK + placeholder VLX1 tables
        // so both C++ host.cpp and Swift NativeInputSession exercise the same tables.
        let pack = try XCTUnwrap(ProcessInfo.processInfo.environment["VIME_TEST_PACK"],
                                 "Set VIME_TEST_PACK to a compiled all-language dictionary")
        let packDir = folder.appendingPathComponent("pack", isDirectory: true)
        try FileManager.default.createDirectory(at: packDir, withIntermediateDirectories: true)
        let linkedDict = packDir.appendingPathComponent("native.vdict")
        try FileManager.default.createSymbolicLink(at: linkedDict, withDestinationURL: URL(fileURLWithPath: pack))
        let exclusionData = LearningExclusionList.encode(blocked: ["你好"], allowed: [])
        let blocklistData = LearningExclusionList.encode(blocked: ["世界"], allowed: [])
        try exclusionData.write(to: packDir.appendingPathComponent("LearningExclusions.bin"))
        try blocklistData.write(to: packDir.appendingPathComponent("PredictionBlocklist.bin"))
        var next: UInt64 = 0
        let eng = try NativeEngine(dictionary: linkedDict, privateCache: folder,
                                   personalStore: folder.appendingPathComponent("user.vusr"),
                                   eventIDs: { next += 1; return next })
        let session = NativeInputSession(language: .chinese, engine: eng)
        session.exclusionList = LearningExclusionList(data: exclusionData)
        session.chineseBlocklist = LearningExclusionList(data: blocklistData)
        var regionCN = false
        session.regionPolicyOverride = { regionCN }
        session.prepareForInput()

        // RegionCN off: "你好" (only in LearningExclusions) still gets suggestions.
        _ = session.type("nihao")
        let token = try XCTUnwrap(session.stripPresentations.first { $0.text == "你好" }?.selectionToken)
        _ = session.chooseCandidate(token)
        XCTAssertTrue(session.stripPresentations.contains { !$0.text.isEmpty })

        // PredictionBlocklist blocks suggestions after "世界" even when regionCN is false,
        // while still allowing "世界" itself to be typed and committed.
        session.reset(preservingContext: false)
        _ = session.type("shijie")
        let blockedToken = try XCTUnwrap(session.stripPresentations.first { $0.text == "世界" }?.selectionToken)
        _ = session.chooseCandidate(blockedToken)
        XCTAssertTrue(session.stripPresentations.isEmpty)

        // Dynamic regionCN update picked up by prepareForInput() blocks suggestions after "你好".
        session.reset(preservingContext: false)
        regionCN = true
        session.prepareForInput()
        _ = session.type("nihao")
        let excludedToken = try XCTUnwrap(session.stripPresentations.first { $0.text == "你好" }?.selectionToken)
        _ = session.chooseCandidate(excludedToken)
        XCTAssertTrue(session.stripPresentations.isEmpty)
    }

    func testPrivacyModeDisablesLearningAndReconversion() throws {
        let session = NativeInputSession(language: .chinese, engine: try engine())
        session.allowsLearning = false
        session.prepareForInput()
        XCTAssertEqual(session.reconvert(["ni", "hao"], chineseLayout: .fullPinyin, shuangpin: .flypy), [])
        _ = session.type("nihao")
        let token = try XCTUnwrap(session.stripPresentations.first { $0.text == "你好" }?.selectionToken)
        let edits = session.chooseCandidate(token)
        session.didApplyEdits(edits)
        XCTAssertFalse(session.hasPendingLearning)
        XCTAssertTrue(session.stripPresentations.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("user.vusr").path))
    }

    func testExpandedPanelKeepsStripTokenValid() throws {
        let session = NativeInputSession(language: .chinese, engine: try engine(store: false))
        session.reset(preservingContext: false)
        _ = session.type("nihao")
        let stripToken = try XCTUnwrap(session.stripPresentations.first?.selectionToken)
        session.setExpandedCandidates(true)
        let expandedText = session.candidatePage(offset: 0, limit: 1).first?.text
        session.setExpandedCandidates(false)
        let edits = session.chooseCandidate(stripToken)
        XCTAssertFalse(edits.isEmpty)
        XCTAssertEqual(edits, [.insert(expandedText ?? "")])
    }
}
#endif
