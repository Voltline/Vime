import Foundation

/// The pinyin of selected Chinese text, for reconversion.
///
/// The system tokenizer transcribes whole words, so a polyphone reads as its
/// word does (银行 yin hang, 行走 xing zou). Its pinyin carries no syllable
/// breaks, so each word is split back into one syllable per character from
/// the readings in Rime's own dictionary (西安 xi'an, not xian).
enum ChineseReconversion {
    private static let cache = NSCache<NSString, NSArray>()

    /// Toneless syllables (ü written v), one per character; nil unless every
    /// character is a Han character the pinyin dictionary knows.
    static func syllables(for text: String, lexicon: ChinesePinyinLexicon? = .bundled) -> [String]? {
        guard !text.isEmpty, text.unicodeScalars.allSatisfy(isHan), let lexicon else { return nil }
        if let cached = cache.object(forKey: text as NSString) as? [String] { return cached.isEmpty ? nil : cached }
        let found = read(text, lexicon: lexicon)
        cache.setObject((found ?? []) as NSArray, forKey: text as NSString)
        return found
    }

    private static func read(_ text: String, lexicon: ChinesePinyinLexicon) -> [String]? {
        #if os(Android)
        // No CFStringTokenizer transcription on Android.
        return nil
        #else
        // The dictionary holds simplified characters; the transform keeps
        // one character for one.
        let simplified = text.applyingTransform(StringTransform("Hant-Hans"), reverse: false)
            .flatMap { $0.unicodeScalars.count == text.unicodeScalars.count ? $0 : nil } ?? text
        let string = simplified as NSString
        let tokenizer = CFStringTokenizerCreate(nil, simplified as CFString, CFRange(location: 0, length: string.length),
            kCFStringTokenizerUnitWord, Locale(identifier: "zh-Hans") as CFLocale)
        var syllables: [String] = []
        var covered = 0
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            guard range.location == covered,
                  let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String
            else { return nil }
            covered = range.location + range.length
            let word = Array(string.substring(with: NSRange(location: range.location, length: range.length)).unicodeScalars)
            guard let split = split(letters(of: latin), into: word, lexicon: lexicon) else { return nil }
            syllables += split
        }
        return covered == string.length && !syllables.isEmpty ? syllables : nil
        #endif
    }

    /// Lowercase a–z, with ü as v and tone marks dropped.
    static func letters(of latin: String) -> [UInt8] {
        let decomposed = latin.lowercased().decomposedStringWithCanonicalMapping.unicodeScalars
        var letters: [UInt8] = []
        var previous: Unicode.Scalar?
        for scalar in decomposed {
            if scalar == "\u{308}", previous == "u" { letters[letters.count - 1] = UInt8(ascii: "v") }
            else if ("a"..."z").contains(scalar) { letters.append(UInt8(scalar.value)) }
            previous = scalar
        }
        return letters
    }

    /// One syllable per character, each a reading of its character, together
    /// spelling `letters`. A reading the dictionary lacks keeps the word whole.
    static func split(_ letters: [UInt8], into characters: [Unicode.Scalar], lexicon: ChinesePinyinLexicon) -> [String]? {
        guard !letters.isEmpty else { return nil }
        var failed = Set<[Int]>()
        func search(_ character: Int, _ position: Int) -> [String]? {
            if character == characters.count { return position == letters.count ? [] : nil }
            guard !failed.contains([character, position]) else { return nil }
            let readings = (lexicon.readings[characters[character]] ?? []).sorted { $0.count > $1.count }
            for reading in readings {
                let bytes = Array(reading.utf8)
                guard position + bytes.count <= letters.count,
                      letters[position..<(position + bytes.count)].elementsEqual(bytes),
                      let rest = search(character + 1, position + bytes.count) else { continue }
                return [reading] + rest
            }
            failed.insert([character, position])
            return nil
        }
        if let split = search(0, 0) { return split }
        // Every character must still be one the dictionary types.
        guard characters.allSatisfy({ lexicon.readings[$0] != nil }) else { return nil }
        return [String(decoding: letters, as: UTF8.self)]
    }

    private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
            || (0x20000...0x2EBEF).contains(scalar.value) || (0xF900...0xFAFF).contains(scalar.value) || scalar == "〇"
    }
}
