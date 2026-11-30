/// A Chinese layout whose keys are not pinyin letters (双拼, 注音, 仓颉):
/// Rime gets each key as the schema's own code, and the preedit shows what
/// the keys stand for.
nonisolated protocol ChineseKeyedLayout: Sendable {
    /// The Rime schema, selected in place of pinyin.
    var schema: String { get }
    /// The schema's code for text a key typed, or nil when no key of this
    /// layout types it (it then goes in as it is).
    func rimeKeys(for text: String) -> String?
    /// Rime's preedit (keys, a space after each syllable), one piece a
    /// syllable, as the layout shows them.
    func readings(ofPreedit preedit: String) -> [String]
    /// The pinyin letters of typed keys, which phrases and contacts are
    /// spelled by; nil when they are no pinyin.
    func pinyin(ofKeys keys: String) -> String?
}

extension ShuangpinScheme: ChineseKeyedLayout {
    func rimeKeys(for text: String) -> String? {
        text.unicodeScalars.allSatisfy { ("a"..."z").contains($0) } ? text : nil
    }
}

/// A shape code layout (仓颉, 速成): letter keys in, the schema's own
/// characters out, and no pinyin behind them.
nonisolated struct ChineseShapeLayout: ChineseKeyedLayout, Equatable {
    let schema: String

    func rimeKeys(for text: String) -> String? {
        text.unicodeScalars.allSatisfy { ("a"..."z").contains($0) } ? text : nil
    }

    func readings(ofPreedit preedit: String) -> [String] {
        preedit.split(whereSeparator: { $0 == " " || $0 == "'" }).map { CangjieRadicals.radicals(forCode: String($0)) }
    }

    func pinyin(ofKeys keys: String) -> String? { nil }
}
