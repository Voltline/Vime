#if os(Android)
import Foundation

import CRime

/// Readings for the selected text only. Run on the selection worker.
public nonisolated enum AndroidHanReading {
    public static func resolve(_ text: String) -> String {
        guard (1...KeyboardReconversion.maximumLength).contains(text.count),
              let lexicon = ChinesePinyinLexicon.bundled,
              let directory = RimeEngine.bundledData else { return "" }
        let simplified = RimeEngine.convertOpenCC(text, config: "t2s.json") ?? text
        guard simplified.unicodeScalars.count == text.unicodeScalars.count else { return "" }
        // Taiwan uses 著 for both 著 and 着. Use the same segmentation
        // and word weights for both forms. Preserve isolated characters on ties.
        var surface = simplified
        var best = phrase(surface, lexicon: lexicon, directory: directory)
        for i in simplified.indices where simplified[i] == "著" {
            var alternate = surface
            alternate.replaceSubrange(i...i, with: "着")
            if let other = phrase(alternate, lexicon: lexicon, directory: directory),
               other.words < (best?.words ?? Int.max) ||
                (other.words == best?.words && other.words < surface.count && other.score > (best?.score ?? 0)) {
                surface = alternate
                best = other
            }
        }
        return best.map { surface + "\n" + $0.latin } ?? ""
    }

    private static func phrase(_ simplified: String, lexicon: ChinesePinyinLexicon, directory: URL) -> (words: Int, score: Double, latin: String)? {
        var rows = [String]()
        for scalar in simplified.unicodeScalars {
            guard let choices = lexicon.readings[scalar], !choices.isEmpty else { return nil }
            rows.append(choices.sorted().joined(separator: " "))
        }
        let table = directory.appendingPathComponent("vime_pinyin.table.bin")
        guard let latin = vime_phrase_reading(table.path, simplified, rows.joined(separator: "\n")) else { return nil }
        defer { vime_rime_string_free(latin) }
        let fields = String(cString: latin).split(separator: ":", maxSplits: 2)
        guard fields.count == 3, let words = Int(fields[0]), let score = Double(fields[1]) else { return nil }
        return (words, score, String(fields[2]))
    }
}

/// Binary-search azooKey surface forms in the mapped file. No tokenizer or
/// generation model needs to load just to offer the reconversion button.
public nonisolated enum AndroidKanaReading {
    private static let index = VimePlatform.resourcesURL.flatMap {
        try? Data(contentsOf: $0.appendingPathComponent("KanaReading.bin"), options: .mappedIfSafe)
    }

    private static func lookup(_ surface: String) -> String? {
        guard let data = index, data.count >= 8 else { return nil }
        let target = Array(surface.utf8)
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> String? in
            func number(_ i: Int) -> Int {
                Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)))
            }
            var lo = 0, hi = number(0)
            let base = (hi + 2) * 4
            guard base <= bytes.count else { return nil }
            while lo < hi {
                let mid = (lo + hi) / 2
                let start = base + number(mid + 1), end = base + number(mid + 2)
                guard start < end, end <= bytes.count, let tab = bytes[start..<end].firstIndex(of: 9) else { return nil }
                let word = bytes[start..<tab]
                if word.elementsEqual(target) {
                    let kana = String(decoding: bytes[(tab + 1)..<end], as: UTF8.self)
                    guard let reading = KeyboardReconversion.reading(for: kana) else { return nil }
                    return KeyboardReconversion.keepingWrittenKana(surface, reading: reading) ?? reading
                }
                if word.lexicographicallyPrecedes(target) { lo = mid + 1 } else { hi = mid }
            }
            return nil
        }
    }

    public static func resolve(_ text: String) -> String {
        guard (1...KeyboardReconversion.maximumLength).contains(text.count) else { return "" }
        if let kana = KeyboardReconversion.reading(for: text) { return kana }
        let chars = Array(text)
        var tails = [Int: String]()
        tails[chars.count] = ""
        for start in chars.indices.reversed() {
            for end in stride(from: chars.count, through: start + 1, by: -1) {
                guard let tail = tails[end] else { continue }
                let part = String(chars[start..<end])
                if let reading = KeyboardReconversion.reading(for: part) ?? lookup(part) {
                    tails[start] = reading + tail
                    break
                }
            }
        }
        return tails[0] ?? ""
    }
}
#endif
