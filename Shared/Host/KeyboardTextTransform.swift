import Foundation

/// Rewrites of the text selected in the field, offered by the editing panel:
/// Chinese script, character width, letter case and kana. Only the ones that
/// change the selection are offered.
nonisolated enum KeyboardTextTransform: String, CaseIterable, Sendable {
    case traditional, taiwan, simplified
    case halfWidth, fullWidth
    case uppercase, lowercase, capitalized
    case katakana, hiragana

    /// Longer selections are left alone: some hosts hand the keyboard only
    /// part of a long selection, and replacing it would lose the rest.
    static let maximumLength = 1000

    /// Converts with an OpenCC configuration; nil when it is unavailable.
    typealias Converter = @Sendable (_ text: String, _ config: String) -> String?

    var title: String {
        switch self {
        case .traditional: String(localized: "繁体")
        case .taiwan: String(localized: "台湾正体")
        case .simplified: String(localized: "简体")
        case .halfWidth: String(localized: "半角")
        case .fullWidth: String(localized: "全角")
        case .uppercase: String(localized: "大写")
        case .lowercase: String(localized: "小写")
        case .capitalized: String(localized: "首字母大写")
        case .katakana: String(localized: "片假名")
        case .hiragana: String(localized: "平假名")
        }
    }

    func apply(_ text: String, convert: Converter) -> String? {
        switch self {
        case .traditional: convert(text, "s2t.json")
        case .taiwan: convert(text, "s2twp.json")
        case .simplified: convert(text, "t2s.json")
        case .halfWidth: text.applyingTransform(.fullwidthToHalfwidth, reverse: false)
        case .fullWidth: text.applyingTransform(.fullwidthToHalfwidth, reverse: true)
        case .uppercase: text.uppercased()
        case .lowercase: text.lowercased()
        case .capitalized: text.capitalized
        case .katakana: text.applyingTransform(.hiraganaToKatakana, reverse: false)
        case .hiragana: Self.hiragana(text)
        }
    }

    /// The transforms that change `text`, each with its result, in order.
    /// Two that give the same text are offered once.
    static func options(for text: String, convert: Converter) -> [(transform: KeyboardTextTransform, result: String)] {
        guard !text.isEmpty, text.count <= maximumLength else { return [] }
        var seen: Set<String> = [text]
        return allCases.compactMap { transform in
            guard let result = transform.apply(text, convert: convert), !result.isEmpty, seen.insert(result).inserted
            else { return nil }
            return (transform, result)
        }
    }

    /// Katakana to hiragana one letter at a time. The system transform
    /// spells the long-vowel mark out (カー → かあ); this keeps ー, and
    /// letters with no hiragana form (ヷ, half-width kana) stay as they are.
    private static func hiragana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            guard (0x30A1...0x30F6).contains(scalar.value), let shifted = Unicode.Scalar(scalar.value - 0x60) else { return scalar }
            return shifted
        }))
    }
}
