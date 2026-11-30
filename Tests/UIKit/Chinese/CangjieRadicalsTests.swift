import UIKit
import XCTest

final class CangjieRadicalsTests: XCTestCase {
    func testAllTwentySixRadicalsMatchStandardCangjie5() {
        let expected: [(Character, String)] = [
            ("a", "日"), ("b", "月"), ("c", "金"), ("d", "木"), ("e", "水"),
            ("f", "火"), ("g", "土"), ("h", "竹"), ("i", "戈"), ("j", "十"),
            ("k", "大"), ("l", "中"), ("m", "一"), ("n", "弓"), ("o", "人"),
            ("p", "心"), ("q", "手"), ("r", "口"), ("s", "尸"), ("t", "廿"),
            ("u", "山"), ("v", "女"), ("w", "田"), ("x", "難"), ("y", "卜"),
            ("z", "重"),
        ]
        XCTAssertEqual(CangjieRadicals.mapping.count, 26)
        for (letter, radical) in expected {
            XCTAssertEqual(CangjieRadicals.radical(for: letter), radical, "lowercase \(letter)")
            let upper = Character(String(letter).uppercased())
            XCTAssertEqual(CangjieRadicals.radical(for: upper), radical, "uppercase \(upper)")
        }
        for nonLetter: Character in ["1", " ", "'", "~", "日", "-"] {
            XCTAssertNil(CangjieRadicals.radical(for: nonLetter), "non-letter \(nonLetter)")
        }
    }

    func testCodeToRadicalConversion() {
        XCTAssertEqual(CangjieRadicals.radicals(forCode: "a"), "日")
        XCTAssertEqual(CangjieRadicals.radicals(forCode: "ab"), "日月")
        XCTAssertEqual(CangjieRadicals.radicals(forCode: "hda"), "竹木日")
        XCTAssertEqual(CangjieRadicals.radicals(forCode: "etcu"), "水廿金山")
        XCTAssertEqual(CangjieRadicals.radicals(forCode: "hqi"), "竹手戈")
        XCTAssertEqual(CangjieRadicals.radicals(forCode: "ETCU"), "水廿金山")
        XCTAssertEqual(CangjieRadicals.radicals(forCode: "hda etcu"), "竹木日 水廿金山")
        XCTAssertEqual(CangjieRadicals.radicals(forCode: "ab~"), "日月~")
        XCTAssertEqual(CangjieRadicals.radicals(forCode: ""), "")
    }

    func testVoiceOverLabels() {
        XCTAssertEqual(CangjieRadicals.voiceOverLabel(for: "a"), "日，A")
        XCTAssertEqual(CangjieRadicals.voiceOverLabel(for: "A"), "日，A")
        XCTAssertEqual(CangjieRadicals.voiceOverLabel(for: "x"), "難，X")
        XCTAssertEqual(CangjieRadicals.voiceOverLabel(for: "z"), "重，Z")
        XCTAssertNil(CangjieRadicals.voiceOverLabel(for: "5"))
        XCTAssertNil(CangjieRadicals.voiceOverLabel(for: " "))
    }

    @MainActor
    func testKeycapViewAndKeyboardKeyHelper() {
        let keycap = CangjieKeycapView(letter: "e")
        keycap.frame = CGRect(x: 0, y: 0, width: 34, height: 46)
        keycap.applyMetrics(radicalFontSize: 21, scale: 1, compact: false)
        keycap.layoutIfNeeded()
        XCTAssertEqual(keycap.radicalLabel.text, "水")
        XCTAssertEqual(keycap.letterLabel.text, "E")
        XCTAssertFalse(keycap.isUserInteractionEnabled)
        XCTAssertFalse(keycap.isAccessibilityElement)

        let key = KeyboardKey(title: "A")
        key.frame = CGRect(x: 0, y: 0, width: 34, height: 46)
        CangjieKeycapView.configureKey(key, letter: "a")
        CangjieKeycapView.updateMetrics(on: key, scale: 1, compact: false)
        XCTAssertEqual(key.title(for: .normal), "日")
        XCTAssertEqual(key.accessibilityLabel, "日，A")
        XCTAssertEqual(key.correctionLetter, "a")

        CangjieKeycapView.removeBadge(from: key)
    }
}
