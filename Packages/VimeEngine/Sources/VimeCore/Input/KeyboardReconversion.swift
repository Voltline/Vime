import Foundation

/// Reconversion (再変換): selected text returns to its reading, which
/// replaces the selection as marked text and is converted again.
public enum KeyboardReconversion {
    static let maximumLength = 30

    /// What types `text` back in `language`: one hiragana reading for
    /// Japanese, toneless pinyin syllables for Chinese; nil when the text is
    /// not short enough or has characters the reading cannot spell.
    public static func reading(for text: String, language: KeyboardInputLanguage) -> [String]? {
        guard (1...maximumLength).contains(text.count) else { return nil }
        switch language {
        case .japanese: return reading(for: text).map { [$0] }
        case .chinese: return ChineseReconversion.syllables(for: text)
        case .korean, .english: return nil
        }
    }

    /// The hiragana reading of `text`, or nil when it is not short Japanese
    /// text the keyboard can type back.
    static func reading(for text: String) -> String? {
        guard (1...maximumLength).contains(text.count), text.contains(where: isJapanese),
              text.allSatisfy({ isJapanese($0) || isKana($0) }) else { return nil }
        if text.allSatisfy(isKana) { return RomajiConverter.hiragana(text) }
        #if os(Android)
        // No CFStringTokenizer transcription on Android: kana text only.
        return nil
        #else
        let tokenizer = CFStringTokenizerCreate(nil, text as CFString, CFRange(location: 0, length: (text as NSString).length),
            kCFStringTokenizerUnitWord, Locale(identifier: "ja_JP") as CFLocale)
        var reading = ""
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let token = (text as NSString).substring(with: NSRange(location: range.location, length: range.length))
            if token.allSatisfy(isKana) { reading += RomajiConverter.hiragana(token); continue }
            guard let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String,
                  let kana = latin.applyingTransform(.latinToHiragana, reverse: false) else { return nil }
            reading += keepingWrittenKana(token, reading: kana) ?? kana
        }
        return !reading.isEmpty && reading.allSatisfy(isKana) ? reading : nil
        #endif
    }

    /// `reading` with the kana `surface` writes taken as written, so a long
    /// mark stays ー rather than the vowel the transcription spells.
    /// Nil when the written kana cannot be found in the reading.
    static func keepingWrittenKana(_ surface: String, reading: String) -> String? {
        var runs: [(kana: Bool, text: [Character])] = []
        for character in surface {
            if let last = runs.last, last.kana == isKana(character) { runs[runs.count - 1].text.append(character) }
            else { runs.append((isKana(character), [character])) }
        }
        guard runs.contains(where: \.kana) else { return nil }
        let spoken = Array(reading)
        func matches(_ written: Character, _ said: Character) -> Bool {
            written == said || (written == "ー" && "あいうえおぁぃぅぇぉ".contains(said))
        }
        func align(_ run: Int, _ position: Int) -> String? {
            guard run < runs.count else { return position == spoken.count ? "" : nil }
            if runs[run].kana {
                let written = Array(RomajiConverter.hiragana(String(runs[run].text)))
                guard position + written.count <= spoken.count,
                      written.indices.allSatisfy({ matches(written[$0], spoken[position + $0]) }) else { return nil }
                return align(run + 1, position + written.count).map { String(written) + $0 }
            }
            // A kanji run reads as at least one kana; the shortest that fits wins.
            for end in stride(from: position + 1, through: spoken.count, by: 1) {
                if let rest = align(run + 1, end) { return String(spoken[position..<end]) + rest }
            }
            return nil
        }
        return align(0, 0)
    }

    private static func isKana(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { (0x3041...0x3096).contains($0.value) || (0x30A1...0x30FA).contains($0.value) || $0 == "ー" }
    }
    /// Kanji and the iteration mark; kana are checked separately.
    private static func isJapanese(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) || $0 == "々" }
            || isKana(character)
    }
}
