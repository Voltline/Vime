import Foundation

/// Rewrites of the text selected in the field, offered by the editing panel:
/// Chinese script, character width, letter case and kana. Only the ones that
/// change the selection are offered.
public nonisolated enum KeyboardTextTransform: String, CaseIterable, Sendable {
    case traditional, taiwan, simplified
    case halfWidth, fullWidth
    case uppercase, lowercase, capitalized
    case katakana, hiragana

    /// Longer selections are left alone: some hosts hand the keyboard only
    /// part of a long selection, and replacing it would lose the rest.
    public static let maximumLength = 1000

    /// Converts with an OpenCC configuration; nil when it is unavailable.
    public typealias Converter = @Sendable (_ text: String, _ config: String) -> String?

    public var title: String {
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

    public func apply(_ text: String, convert: Converter) -> String? {
        switch self {
        case .traditional: convert(text, "s2t.json")
        case .taiwan: convert(text, "s2twp.json")
        case .simplified: convert(text, "t2s.json")
        case .halfWidth: Self.halfWidth(text)
        case .fullWidth: text.applyingTransform(.fullwidthToHalfwidth, reverse: true)
        case .uppercase: text.uppercased()
        case .lowercase: text.lowercased()
        case .capitalized: Self.capitalized(text)
        case .katakana: text.applyingTransform(.hiraganaToKatakana, reverse: false)
        case .hiragana: Self.hiragana(text)
        }
    }

    var isChineseScript: Bool { self == .traditional || self == .taiwan || self == .simplified }

    /// The transforms that change `text`, each with its result, in order.
    /// Two that give the same text are offered once.
    public static func options(for text: String, convert: Converter) -> [(transform: KeyboardTextTransform, result: String)] {
        guard !text.isEmpty, text.count <= maximumLength else { return [] }
        var seen: Set<String> = [text]
        // Text with kana is Japanese: a Chinese script rewrite would turn its
        // kanji into Chinese forms (漢字 → 汉字) and push the kana rewrites
        // past the five the panel shows.
        let japanese = text.unicodeScalars.contains { (0x3041...0x30FA).contains($0.value) }
        return allCases.compactMap { transform in
            if japanese, transform.isChineseScript { return nil }
            guard let result = transform.apply(text, convert: convert), !result.isEmpty, seen.insert(result).inserted
            else { return nil }
            return (transform, result)
        }
    }

    /// Chinese text keeps 。、「」 and ・: the half-width forms are
    /// Japanese (｡､｢｣･). Text with kana, Japanese, turns them too.
    private static func halfWidth(_ text: String) -> String? {
        let hasKana = text.unicodeScalars.contains { (0x3041...0x30FA).contains($0.value) }
        if hasKana { return text.applyingTransform(.fullwidthToHalfwidth, reverse: false) }
        var result = "", run = ""
        func flush() {
            result += run.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? run
            run = ""
        }
        for character in text {
            if "。、「」『』・".contains(character) { flush(); result.append(character) } else { run.append(character) }
        }
        flush()
        return result
    }

    /// The first letter of each word in capitals and the rest as typed:
    /// 3rd and iPhone keep their letters; a word in all capitals is lowered.
    private static func capitalized(_ text: String) -> String {
        var result = "", word = ""
        func flush() {
            guard let first = word.first else { return }
            let rest = word.dropFirst()
            let shouting = rest.contains(where: \.isLetter) && word.allSatisfy { !$0.isLowercase }
            result += (first.isLetter ? first.uppercased() : String(first)) + (shouting ? rest.lowercased() : String(rest))
            word = ""
        }
        for character in text {
            if character.isLetter || character.isNumber || character == "'" || character == "’" { word.append(character) }
            else { flush(); result.append(character) }
        }
        flush()
        return result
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
