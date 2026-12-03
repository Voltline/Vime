import Foundation
import XCTest

final class ChineseCangjieSchemaTests: XCTestCase {
    private static let userDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ChineseCangjieSchemaTests-\(UUID().uuidString)")

    private func engine(schema: String) throws -> RimeEngine {
        let engine = RimeEngine(
            data: try XCTUnwrap(RimeEngine.bundledData, "RimeData.bundle is not bundled"),
            userDirectory: Self.userDirectory
        )
        _ = engine.sendAndWait(.setLayoutSchema(schema))
        // 仓颉 and 速成 start in traditional characters, as the keyboard sets them.
        _ = engine.sendAndWait(.setTraditional(true))
        _ = engine.sendAndWait(.clear)
        return engine
    }

    func testSimplifiedOutputConvertsTheTraditionalTables() throws {
        for schema in ["vime_cangjie5", "vime_quick5"] {
            let engine = try engine(schema: schema)
            _ = engine.sendAndWait(.setTraditional(false))
            // 國 = wirm in 仓颉, wm in 速成.
            let state = engine.sendAndWait(.type(schema == "vime_cangjie5" ? "wirm" : "wm"))
            let texts = state.candidates.map(\.text)
            XCTAssertTrue(texts.contains("国"), "\(schema) simplified should offer 国, got \(texts.prefix(10))")
            XCTAssertFalse(texts.contains("國"), "\(schema) simplified should not offer 國")
            _ = engine.sendAndWait(.clear)
            _ = engine.sendAndWait(.setTraditional(true))
            let traditional = engine.sendAndWait(.type(schema == "vime_cangjie5" ? "wirm" : "wm")).candidates.map(\.text)
            XCTAssertTrue(traditional.contains("國"), "\(schema) traditional should offer 國, got \(traditional.prefix(10))")
            _ = engine.sendAndWait(.clear)
        }
    }

    func testCangjie5CommonCharacters() throws {
        let engine = try engine(schema: "vime_cangjie5")
        let cases: [(code: String, expected: String)] = [
            ("a", "日"),
            ("ab", "明"),
            ("hda", "香"),
            ("etcu", "港"),
            ("hqi", "我"),
        ]
        for (code, expected) in cases {
            let state = engine.sendAndWait(.type(code))
            XCTAssertEqual(state.input, code, "input for \(expected)")
            let texts = state.candidates.map(\.text)
            XCTAssertTrue(texts.contains(expected), "vime_cangjie5 '\(code)' should contain '\(expected)', got \(texts.prefix(10))")
            XCTAssertEqual(texts.first, expected, "vime_cangjie5 '\(code)' should rank '\(expected)' first, got \(texts.prefix(5))")
            _ = engine.sendAndWait(.clear)
        }
    }

    func testQuick5CommonCharacters() throws {
        let engine = try engine(schema: "vime_quick5")
        let cases: [(code: String, expected: String)] = [
            ("eu", "港"),
            ("ha", "香"),
            ("hi", "我"),
        ]
        for (code, expected) in cases {
            let state = engine.sendAndWait(.type(code))
            XCTAssertEqual(state.input, code, "input for \(expected)")
            let texts = state.candidates.map(\.text)
            XCTAssertTrue(texts.contains(expected), "vime_quick5 '\(code)' should contain '\(expected)', got \(texts.prefix(15))")
            // Frequency ranking from rime-essay should keep everyday HK characters on page 1 (top 9).
            let rank = try XCTUnwrap(texts.firstIndex(of: expected))
            XCTAssertLessThan(rank, 9, "vime_quick5 '\(code)' should rank '\(expected)' on page 1, got rank \(rank): \(texts.prefix(12))")
            _ = engine.sendAndWait(.clear)
        }
    }

    func testQuick5PutsTheMostFrequentCharacterFirst() throws {
        let engine = try engine(schema: "vime_quick5")
        // One quick code spells many Cangjie codes (你 onf, 儑 oavf → of); the first
        // candidate used to be a rare character ahead of the frequency order.
        let cases: [(code: String, expected: String)] = [
            ("of", "你"), ("vd", "好"), ("hi", "的"), ("ao", "是"), ("nn", "了"),
            ("kg", "在"), ("mf", "不"), ("od", "他"), ("yr", "這"), ("kb", "有"),
            ("on", "們"), ("or", "個"), ("do", "來"),
        ]
        for (code, expected) in cases {
            let texts = engine.sendAndWait(.type(code)).candidates.map(\.text)
            XCTAssertEqual(texts.first, expected, "vime_quick5 '\(code)' should rank '\(expected)' first, got \(texts.prefix(5))")
            _ = engine.sendAndWait(.clear)
        }
    }

    func testCangjie5SelectionAndBackspace() throws {
        let engine = try engine(schema: "vime_cangjie5")
        let typed = engine.sendAndWait(.type("etcu"))
        XCTAssertEqual(typed.candidates.first?.text, "港")

        // Backspace peels off one code letter at a time.
        let back1 = engine.sendAndWait(.backspace)
        XCTAssertEqual(back1.input, "etc")
        XCTAssertTrue(back1.isComposing)

        let back2 = engine.sendAndWait(.backspace)
        XCTAssertEqual(back2.input, "et")

        // Re-type remaining codes and select candidate 0.
        let completed = engine.sendAndWait(.type("cu"))
        XCTAssertEqual(completed.candidates.first?.text, "港")
        let committed = engine.sendAndWait(.select(0))
        XCTAssertEqual(committed.commit, "港")
        XCTAssertFalse(committed.isComposing)
    }

    func testQuick5SelectionAndBackspace() throws {
        let engine = try engine(schema: "vime_quick5")
        let typed = engine.sendAndWait(.type("eu"))
        let index = try XCTUnwrap(typed.candidates.firstIndex { $0.text == "港" })
        let committed = engine.sendAndWait(.select(index))
        XCTAssertEqual(committed.commit, "港")
        XCTAssertFalse(committed.isComposing)

        _ = engine.sendAndWait(.type("ha"))
        let back = engine.sendAndWait(.backspace)
        XCTAssertEqual(back.input, "h")
        let backEmpty = engine.sendAndWait(.backspace)
        XCTAssertFalse(backEmpty.isComposing)
    }

    func testCangjie5FiveCodeLimitAndUniqueAutoCommit() throws {
        let engine = try engine(schema: "vime_cangjie5")
        // 謝 = yrhhi (5 codes, unique candidate in cangjie5.base).
        // With max_code_length: 5 and auto_select_unique_candidate: true,
        // completing the 5th code commits the unique character directly.
        let four = engine.sendAndWait(.type("yrhh"))
        XCTAssertEqual(four.input, "yrhh")
        XCTAssertNil(four.commit)

        let fifth = engine.sendAndWait(.type("i"))
        if let commit = fifth.commit {
            XCTAssertEqual(commit, "謝")
            XCTAssertFalse(fifth.isComposing)
        } else {
            // If another homocode exists, typing a 6th key must push-commit at the 5-code limit.
            XCTAssertEqual(fifth.input.count, 5)
            XCTAssertTrue(fifth.candidates.map(\.text).contains("謝"))
            let sixth = engine.sendAndWait(.type("a"))
            XCTAssertNotNil(sixth.commit, "6th key should trigger 5-code limit commit")
            XCTAssertEqual(sixth.input, "a")
            _ = engine.sendAndWait(.clear)
        }
    }

    func testSwitchingBackToPinyinStillWorks() throws {
        let engine = try engine(schema: "vime_cangjie5")
        XCTAssertEqual(engine.sendAndWait(.type("etcu")).candidates.first?.text, "港")
        _ = engine.sendAndWait(.clear)

        _ = engine.sendAndWait(.setLayoutSchema(nil))
        let pinyin = engine.sendAndWait(.type("nihao"))
        XCTAssertEqual(pinyin.candidates.first?.text, "你好")
        _ = engine.sendAndWait(.clear)
    }
}
