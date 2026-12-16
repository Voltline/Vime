#if canImport(VimeNative)
import Foundation
import VimeNative
import XCTest
@testable import VimeCore

final class LegacyLearningMigrationTests: XCTestCase {

    func testMatchesMigratePyByteForByte() throws {
        let zhExport = "# Rime user dictionary export\n行\txing\t8\n绿茶\tlu: cha\t4\n绿茶\tlü’cha\t7\n"
        let jaV2 = """
        {
          "version": 2,
          "entries": {
            "a": {"scope": "conversion", "reading": "ニホン", "context": "", "surface": "日本", "evidence": 2.0, "confirmations": 2, "selectedAt": 100.0},
            "b": {"scope": "conversion", "reading": "ニホン", "context": "ctx", "surface": "日本", "evidence": 5.0, "confirmations": 5, "selectedAt": 200.0},
            "c": {"scope": "conversion", "reading": "トウキョウ", "context": "", "surface": "東京", "evidence": 3.0, "confirmations": 3, "selectedAt": 150.0},
            "d": {"scope": "nextWord", "reading": "", "context": "ctx", "surface": "行く", "evidence": 4.0, "confirmations": 4, "selectedAt": 150.0}
          }
        }
        """
        let koArchive = """
        {
          "version": 1,
          "words": [
            {"surface": "한글", "jamo": "ㅎㅏㄴㄱㅡㄹ", "count": 2, "updatedAt": 100.0},
            {"surface": "한글", "jamo": "ㅎㅏㄴㄱㅡㄹ", "count": 5, "updatedAt": 200.0},
            {"surface": "가을", "jamo": "ㄱㅏㅇㅡㄹ", "count": 3, "updatedAt": 150.0}
          ],
          "bigrams": [{"prevHash": 20, "next": "한글", "count": 1, "updatedAt": 150.0}]
        }
        """

        let built = try LegacyLearningMigrator.buildEventStream(
            chineseExport: zhExport,
            japaneseMemoryData: Data(jaV2.utf8),
            koreanArchiveData: Data(koArchive.utf8)
        )
        XCTAssertEqual(built.eventCount, 7)

        // Compare directly against Native/tools/migrate.py in this repository.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let migratePy = repoRoot.appendingPathComponent("Native/tools/migrate.py")
        guard FileManager.default.fileExists(atPath: migratePy.path) else { return }

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("mig-parity-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let zhFile = temp.appendingPathComponent("zh.tsv")
        let jaFile = temp.appendingPathComponent("ja.json")
        let koFile = temp.appendingPathComponent("ko.json")
        try zhExport.write(to: zhFile, atomically: true, encoding: .utf8)
        try jaV2.write(to: jaFile, atomically: true, encoding: .utf8)
        try koArchive.write(to: koFile, atomically: true, encoding: .utf8)

        let script = """
        import sys
        from pathlib import Path
        sys.path.insert(0, sys.argv[1])
        from migrate import encode_events
        sources = [
            ("learned", Path(sys.argv[2]).read_text(encoding="utf-8-sig")),
            ("ja_learned", Path(sys.argv[3]).read_text(encoding="utf-8-sig")),
            ("ko", Path(sys.argv[4]).read_text(encoding="utf-8-sig")),
        ]
        lines, _ = encode_events(sources)
        sys.stdout.write("\\n".join(lines) + "\\n")
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [
            "python3", "-c", script,
            migratePy.deletingLastPathComponent().path,
            zhFile.path, jaFile.path, koFile.path,
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let pyStream = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
        XCTAssertEqual(built.stream, pyStream)
    }

    func testJapaneseLegacyV1Archive() throws {
        let v1 = """
        {"version": 1, "entries": {"a": {"scope": "conversion", "context": "キョウト", "surface": "京都", "count": 4, "selectedAt": 50.0}}}
        """
        let rows = try LegacyLearningMigrator.japaneseRows(fromMemoryData: Data(v1.utf8))
        XCTAssertEqual(rows, [
            LegacyLearningMigrator.EventRow(language: 2, kind: 2048, count: 4, keys: "きょうと", reading: "きょうと", text: "京都")
        ])
    }

    @MainActor
    func testImportEventsIsIdempotentAndBoostsRanking() throws {
        guard let rawPack = ProcessInfo.processInfo.environment["VIME_TEST_PACK"], !rawPack.isEmpty else {
            throw XCTSkip("Set VIME_TEST_PACK to a compiled all-language dictionary")
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("mig-engine-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        let storeURL = temp.appendingPathComponent("personal.vusr")
        let engine = try NativeEngine(dictionary: URL(fileURLWithPath: rawPack), personalStore: storeURL)
        let built = try LegacyLearningMigrator.buildEventStream(
            chineseExport: "微脉测试词\twei mai ce shi ci\t9\n",
            japaneseMemoryData: Data("""
            {"version":2,"entries":{"k":{"scope":"conversion","reading":"キョウ","context":"","surface":"京","evidence":8,"confirmations":8,"selectedAt":100}}}
            """.utf8),
            koreanArchiveData: Data("""
            {"version":1,"words":[{"surface":"한글테스트","jamo":"ㅎㅏㄴㄱㅡㄹㅌㅔㅅㅡㅌㅡ","count":6,"updatedAt":100}],"bigrams":[]}
            """.utf8)
        )
        let first = try engine.host.send("importEvents", value: 0, text: built.stream)
        XCTAssertEqual(first.imported, 3)
        XCTAssertEqual(first.skipped, 0)

        let replay = try engine.host.send("importEvents", value: 0, text: built.stream)
        XCTAssertEqual(replay.imported, 0)
        XCTAssertEqual(replay.skipped, 3)

        // Imported Chinese word now surfaces when typing its pinyin.
        let zh = NativeInputSession(language: .chinese, engine: engine)
        _ = zh.type("weimaiceshici")
        XCTAssertTrue(zh.candidatePresentations.map(\.text).contains("微脉测试词"))
    }

    @MainActor
    func testImportIfNeededRespectsResetRequests() throws {
        guard let rawPack = ProcessInfo.processInfo.environment["VIME_TEST_PACK"], !rawPack.isEmpty else {
            throw XCTSkip("Set VIME_TEST_PACK to a compiled all-language dictionary")
        }
        let suiteName = "vime.test.migration." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let resets = KeyboardLearningResetRequests(defaults: defaults)
        resets.request()

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("mig-reset-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        let engine = try NativeEngine(dictionary: URL(fileURLWithPath: rawPack),
                                      personalStore: temp.appendingPathComponent("personal.vusr"))
        LegacyLearningMigrator.importIfNeeded(into: engine, defaults: defaults, allowsLearning: true)
        XCTAssertTrue(defaults.bool(forKey: LegacyLearningMigrator.importedKey))
        XCTAssertEqual(defaults.integer(forKey: LegacyLearningMigrator.importVersionKey),
                       LegacyLearningMigrator.currentVersion)
    }

    func testCompletedResetIsNotPendingForMigrationOrSync() {
        let suiteName = "vime.test.reset.completed." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let resets = KeyboardLearningResetRequests(defaults: defaults)
        resets.request()
        XCTAssertTrue(resets.isPending)
        guard let reqID = resets.pendingID(for: "native") else {
            return XCTFail("Expected pending reset ID")
        }
        resets.complete(reqID)
        XCTAssertFalse(resets.isPending)
        XCTAssertNotNil(resets.pendingID(for: "native"))
        resets.complete(reqID, for: "native")
        XCTAssertNil(resets.pendingID(for: "native"))
    }

    func testChoiceAndWordChoiceScopesAndExportFormats() throws {
        let rows = try LegacyLearningMigrator.japaneseRows(fromMemoryData: Data("""
        {
          "version": 2,
          "entries": {
            "a": {"scope": "choice", "reading": "トウキョウ", "surface": "東京", "confirmations": 3},
            "b": {"scope": "wordChoice", "reading": "オオサカ", "surface": "大阪", "confirmations": 2},
            "c": {"scope": "nextWord", "reading": "イク", "surface": "行く", "confirmations": 4}
          }
        }
        """.utf8))
        XCTAssertEqual(rows, [
            LegacyLearningMigrator.EventRow(language: 2, kind: 2048, count: 2, keys: "おおさか", reading: "おおさか", text: "大阪"),
            LegacyLearningMigrator.EventRow(language: 2, kind: 2048, count: 3, keys: "とうきょう", reading: "とうきょう", text: "東京"),
        ])

        let zh = try LegacyLearningMigrator.chineseRows(fromExport: "ni hao\t你好\tc=6\n旧\tjiu\tc=0\n")
        XCTAssertEqual(zh, [
            LegacyLearningMigrator.EventRow(language: 1, kind: 2048, count: 6, keys: "nihao", reading: "ni hao", text: "你好"),
        ])
    }
}
#endif
