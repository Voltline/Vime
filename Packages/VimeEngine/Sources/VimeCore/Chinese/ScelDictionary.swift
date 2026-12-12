import Foundation

/// Reads a .scel cell dictionary (细胞词库) the user picked: its name and its
/// words with their pinyin. The layout follows the format as tools describe
/// it, not an official specification: UTF-16LE text, a pinyin table at
/// 0x1540 and the words from 0x2628 (0x26C4 in the newer files):
///
///     pinyin table: count u16, then per syllable: index u16, byte length u16, text
///     words: per group: word count u16, index bytes u16, syllable indexes u16…,
///            then per word: byte length u16, text, extra bytes u16, extra
///
/// Nothing is bundled or downloaded: only the user's own file is read.
public nonisolated enum ScelDictionary {
    struct Word: Equatable, Sendable {
        var text: String
        /// Syllables separated by spaces.
        var pinyin: String
    }

    struct Contents: Equatable, Sendable {
        var name: String
        var words: [Word]
    }

    enum Failure: Error { case notCellDictionary }

    public static let fileExtension = "scel"
    private static let magic: [UInt8] = [0x40, 0x15, 0x00, 0x00]
    private static let nameRange = 0x130..<0x338
    private static let pinyinTable = 0x1540

    static func read(_ data: Data, limit: Int = .max) throws -> Contents {
        let bytes = [UInt8](data)
        guard bytes.count > 0x2628, Array(bytes[0..<4]) == magic else { throw Failure.notCellDictionary }
        var reader = Reader(bytes: bytes)
        let name = reader.string(in: nameRange)
        // The pinyin table: a syllable for each index.
        reader.offset = pinyinTable
        guard let count = reader.u16() else { throw Failure.notCellDictionary }
        reader.offset += 2
        var syllables: [Int: String] = [:]
        for _ in 0..<count {
            guard let index = reader.u16(), let length = reader.u16(), let text = reader.text(bytes: length) else {
                throw Failure.notCellDictionary
            }
            syllables[index] = text
        }
        guard !syllables.isEmpty else { throw Failure.notCellDictionary }
        reader.offset = bytes[4] == 0x45 ? 0x26C4 : 0x2628
        var words: [Word] = []
        while words.count < limit, let same = reader.u16(), let indexBytes = reader.u16() {
            var pinyin: [String] = []
            for _ in 0..<(indexBytes / 2) {
                guard let index = reader.u16() else { return Contents(name: name, words: words) }
                pinyin.append(syllables[index] ?? "")
            }
            for _ in 0..<same {
                guard let length = reader.u16(), let text = reader.text(bytes: length),
                      let extra = reader.u16(), reader.skip(extra) else { return Contents(name: name, words: words) }
                // A word whose syllables are all known and match its length.
                if !pinyin.contains(""), pinyin.count == text.count, words.count < limit {
                    words.append(Word(text: text, pinyin: pinyin.joined(separator: " ")))
                }
            }
        }
        return Contents(name: name, words: words)
    }

    private struct Reader {
        let bytes: [UInt8]
        var offset = 0

        mutating func u16() -> Int? {
            guard offset + 2 <= bytes.count else { return nil }
            defer { offset += 2 }
            return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
        }

        mutating func skip(_ count: Int) -> Bool {
            guard offset + count <= bytes.count else { return false }
            offset += count
            return true
        }

        mutating func text(bytes count: Int) -> String? {
            guard count % 2 == 0, offset + count <= bytes.count else { return nil }
            defer { offset += count }
            return String(data: Data(bytes[offset..<offset + count]), encoding: .utf16LittleEndian)
        }

        /// A zero-terminated field.
        func string(in range: Range<Int>) -> String {
            guard range.upperBound <= bytes.count else { return "" }
            var units: [UInt16] = []
            var index = range.lowerBound
            while index + 1 < range.upperBound {
                let unit = UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
                if unit == 0 { break }
                units.append(unit)
                index += 2
            }
            return String(decoding: units, as: UTF16.self)
        }
    }
}
