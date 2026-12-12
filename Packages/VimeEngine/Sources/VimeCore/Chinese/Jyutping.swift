/// Cantonese 粵拼 on the QWERTY letters (schema `vime_jyutping`, from
/// rime-cantonese). Tones are optional: the schema reads v, x and q after a
/// syllable as tones 1, 2 and 3 and doubled as 4, 5 and 6, and the digits 1
/// to 6 typed while composing stand for the same letters. The preedit shows
/// tones as digits (nei5 hou2).
nonisolated struct Jyutping: ChineseKeyedLayout, Equatable {
    static let shared = Jyutping()

    var schema: String { "vime_jyutping" }

    func rimeKeys(for text: String) -> String? {
        text.unicodeScalars.allSatisfy { ("a"..."z").contains($0) } ? text : nil
    }

    /// The schema's letters for a tone digit, or nil for anything else.
    static func toneKeys(for text: String) -> String? {
        switch text {
        case "1": "v"
        case "2": "x"
        case "3": "q"
        case "4": "vv"
        case "5": "xx"
        case "6": "qq"
        default: nil
        }
    }

    func readings(ofPreedit preedit: String) -> [String] {
        preedit.split(whereSeparator: { $0 == " " || $0 == "'" }).map(String.init)
    }

    /// 粵拼 is no Mandarin pinyin, so phrases and contacts spelled by pinyin
    /// do not apply.
    func pinyin(ofKeys keys: String) -> String? { nil }
}
