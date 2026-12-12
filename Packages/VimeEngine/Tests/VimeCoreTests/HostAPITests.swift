import VimeCore
import XCTest

/// Exercise the same public surface as a host without UIKit, a shared container or dictionaries.
final class HostAPITests: XCTestCase {
    func testKeyboardFilePreservesActionsAndAllocatesFreshIDs() throws {
        var layout = KeyboardCustomKeyboard.qwerty(name: "Test")
        layout.engine = .chinese
        layout.rows[0][0].swipeUp = "！"
        let data = try XCTUnwrap(layout.fileData())
        let imported = try XCTUnwrap(KeyboardCustomKeyboard.importing(data))
        XCTAssertNotEqual(imported.id, layout.id)
        XCTAssertNotEqual(imported.rows[0][0].id, layout.rows[0][0].id)
        XCTAssertEqual(imported.rows[0][0].output, layout.rows[0][0].output)
        XCTAssertEqual(imported.rows[0][0].swipeUp, "！")
        XCTAssertEqual(imported.engine, .chinese)
        XCTAssertNil(KeyboardCustomKeyboard.importing(Data("{}".utf8)))
    }

    func testLanguageSpecificSymbols() {
        XCTAssertEqual(KeyboardCalculation.symbols(nineKey: true, language: .japanese)[4], "「")
        XCTAssertEqual(KeyboardCalculation.symbols(nineKey: true, language: .chinese)[4], "-")
        XCTAssertEqual(KeyboardCalculation.symbols(nineKey: true, language: .english).first, ".")
    }

    func testCalculationAtCaret() {
        XCTAssertEqual(KeyboardCalculation.trailing(in: "合计 2+3×4")?.result, "14")
        XCTAssertNil(KeyboardCalculation.trailing(in: "1÷0"))
    }
}
