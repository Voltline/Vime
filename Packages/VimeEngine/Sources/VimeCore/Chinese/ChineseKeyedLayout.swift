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
    /// Letters, and the semicolon in the schemes that type ing on it.
    func rimeKeys(for text: String) -> String? {
        text.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || (usesSemicolon && $0 == ";") } ? text : nil
    }
}

/// A shape code layout (仓颉, 速成, 五笔): letter keys in, the schema's own
/// characters out, and no pinyin behind them.
public nonisolated struct ChineseShapeLayout: ChineseKeyedLayout, Equatable {

    public init(schema: String) {
        self.schema = schema
    }

    static let wubiSchema = "vime_wubi86"

    public let schema: String

    /// 仓颉 and 速成 show typed codes as the radicals their keys stand for.
    /// A 五笔 key holds several roots, so its codes stay letters, as 五笔
    /// users read them.
    var showsRadicals: Bool { schema != Self.wubiSchema }

    /// The keys' roots shown on the letter keys.
    public var keyRoots: [Character: String] { showsRadicals ? CangjieRadicals.mapping : WubiRoots.mapping }

    func rimeKeys(for text: String) -> String? {
        text.unicodeScalars.allSatisfy { ("a"..."z").contains($0) } ? text : nil
    }

    /// Typed codes, or a candidate's code comment, as this layout shows them.
    func display(code: String) -> String {
        showsRadicals ? CangjieRadicals.radicals(forCode: code) : code
    }

    func readings(ofPreedit preedit: String) -> [String] {
        preedit.split(whereSeparator: { $0 == " " || $0 == "'" }).map { display(code: String($0)) }
    }

    func pinyin(ofKeys keys: String) -> String? { nil }
}
