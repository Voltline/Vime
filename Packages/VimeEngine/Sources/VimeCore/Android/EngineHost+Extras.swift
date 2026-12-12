#if os(Android)
import CoreGraphics
import Foundation

/// The parts of the iOS keyboard that sit outside the key presses: the
/// Korean 천지인 pad, English words (contractions, completions, glide) and
/// the user dictionaries the app edits.
extension EngineHost {
    // MARK: Korean 천지인 (KeyboardView+Cheonjiin)

    /// A stroke key: ㅣ ㆍ ㅡ, or a consonant key's first consonant, which
    /// further taps cycle.
    public func cheonjiin(_ key: String) -> String {
        guard let korean = session as? KoreanInputSession, let stroke = key.first else { return state([]) }
        return run(korean.typeCheonjiin(stroke))
    }

    /// The punctuation key's tap, which cycles . , ? ! like a consonant key.
    public func cheonjiinPunctuation() -> String {
        guard let korean = session as? KoreanInputSession else { return state([]) }
        return run(korean.typeCheonjiinPunctuation())
    }

    /// →: ends a cycle so the same key starts a new letter; with nothing to
    /// end and nothing typed, moves the caret right.
    public func cheonjiinNext() -> String {
        guard let korean = session as? KoreanInputSession else { return state([]) }
        if !korean.endCheonjiinCycle() && !korean.isComposing { return run([.moveCursor(horizontal: 1, vertical: 0)]) }
        return state([])
    }

    // MARK: English words (KeyboardView+English, KeyboardView+Glide)

    /// `{"word"}` → `{"contraction"?, "completions": [..], "emoji": [..]}`:
    /// what Space fixes the word to (dont → don't), up to three spelling
    /// completions in the word's case, and the emoji the word names. iOS asks
    /// UITextChecker for completions; here they come from the glide word list,
    /// most frequent first.
    public func englishWord(_ word: String) -> String {
        var value: [String: Any] = ["completions": Self.completions(for: word)]
        if let fixed = EnglishContractions.fix(word) { value["contraction"] = fixed }
        value["emoji"] = KeyboardEmojiSearch.english(word, tones: KeyboardPreferences().emojiTones).filter { !Self.isGloballyHidden($0) }
        return Self.json(value)
    }

    public func contraction(_ word: String) -> String {
        EnglishContractions.fix(word) ?? ""
    }

    public func calculation(_ before: String) -> String {
        guard let value = KeyboardCalculation.trailing(in: before) else { return "{}" }
        return Self.json(["expression": value.expression, "result": value.result, "equation": value.equation])
    }

    /// GlideLexicon.shared looks in Bundle.main, which on Android is not
    /// the resource folder the engine unpacked.
    nonisolated static let glideLexicon = GlideLexicon(bundle: .keyboardResources)

    static func completions(for word: String) -> [String] {
        guard word.count >= 2, word.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "'") }) else { return [] }
        let lower = word.lowercased()
        let letters = GlideLexicon.letters(of: lower)
        guard let first = letters.first.map(Int.init) else { return [] }
        var found: [GlideLexicon.Word] = []
        for last in 0..<26 {
            found += glideLexicon.words(first: first, last: last).filter { $0.text.hasPrefix(lower) && $0.text != lower }
        }
        return found.sorted { $0.logFrequency > $1.logFrequency }.prefix(3).map { value in
            if word.filter(\.isLetter).count >= 2, word.allSatisfy({ !$0.isLetter || $0.isUppercase }) { return value.text.uppercased() }
            if word.first?.isUppercase == true { return value.text.prefix(1).uppercased() + value.text.dropFirst() }
            return value.text
        }
    }

    /// `{"keys": {"a": [x, y], ..}, "size": [w, h], "points": [[x, y], ..]}`
    /// → `{"words": [..]}`, best first: GlideTypingClassifier on the letter
    /// keys' centres, as KeyboardView.finishGlide.
    public func glide(_ json: String) -> String {
        guard let data = json.data(using: .utf8),
              let input = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let keys = input["keys"] as? [String: [Any]], let size = input["size"] as? [Any], size.count == 2,
              let points = input["points"] as? [[Any]] else { return Self.json(["words": []]) }
        var centers: [Character: CGPoint] = [:]
        for (letter, point) in keys where point.count == 2 {
            if let character = letter.lowercased().first { centers[character] = CGPoint(x: Self.number(point[0]), y: Self.number(point[1])) }
        }
        guard centers.count >= 26 else { return Self.json(["words": []]) }
        let layout = GlideTypingClassifier.Layout(centers: centers, keySize: CGSize(width: Self.number(size[0]), height: Self.number(size[1])))
        let path = points.compactMap { $0.count == 2 ? CGPoint(x: Self.number($0[0]), y: Self.number($0[1])) : nil }
        let words = GlideTypingClassifier(layout: layout, lexicon: Self.glideLexicon).candidates(for: path, limit: 5).map(\.text)
        return Self.json(["words": words])
    }

    // MARK: User dictionaries (Vime/Settings/*UserDictionaryView)

    /// The app's dictionary pages, on the same stores the iOS app and the
    /// sessions use: `{"op", "lang": "zh"|"ja", ...}`.
    ///   list                      → the Vime JSON archive {"version","entries"}
    ///   save   "archive"          → replaces the entries
    ///   import "path"             → {"added","skipped"} (Vime JSON or text;
    ///                               Japanese also Google/Microsoft/ATOK/macOS)
    ///   importScel "path"         → {"name","added","skipped"} into what pinyin learned
    ///   export "path","format"    → writes json, text (Chinese) or mozc (Japanese)
    /// Failures come back as {"error": message}.
    public static func dictionary(_ request: String) -> String {
        guard let data = request.data(using: .utf8),
              let input = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let op = input["op"] as? String else { return Self.json(["error": "bad request"]) }
        let japanese = (input["lang"] as? String) == "ja"
        let path = (input["path"] as? String).map { URL(fileURLWithPath: $0) }
        do {
            switch op {
            case "list":
                let archive = japanese ? try JapaneseUserDictionaryStore().exportData() : try ChineseUserDictionaryStore().exportData()
                return String(data: archive, encoding: .utf8) ?? "{}"
            case "save":
                let archive = Data((input["archive"] as? String ?? "").utf8)
                if japanese {
                    let store = JapaneseUserDictionaryStore(); try store.save(try JapaneseUserDictionaryStore.decode(archive))
                } else {
                    let store = ChineseUserDictionaryStore(); try store.save(try ChineseUserDictionaryStore.decode(archive))
                }
                return Self.json(["ok": true])
            case "import":
                guard let path else { return Self.json(["error": "no file"]) }
                let file = try Data(contentsOf: path)
                let result = japanese ? try JapaneseUserDictionaryStore().importFile(file) : try ChineseUserDictionaryStore().importFile(file)
                return Self.json(["added": result.added, "skipped": result.skipped])
            case "importScel":
                guard let path else { return Self.json(["error": "no file"]) }
                let result = try ChineseLearnedWords.shared().importCellDictionary(try Data(contentsOf: path))
                return Self.json(["name": result.name, "added": result.added, "skipped": result.skipped])
            case "export":
                guard let path else { return Self.json(["error": "no file"]) }
                let format = input["format"] as? String ?? "json"
                let out: Data
                if japanese {
                    let store = JapaneseUserDictionaryStore()
                    out = format == "mozc" ? JapaneseUserDictionaryInterchange.mozcText(try store.entries()) : try store.exportData()
                } else {
                    let store = ChineseUserDictionaryStore()
                    out = format == "text" ? try store.exportText() : try store.exportData()
                }
                try out.write(to: path, options: .atomic)
                return Self.json(["ok": true])
            default:
                return Self.json(["error": "unknown op"])
            }
        } catch {
            return Self.json(["error": error.localizedDescription])
        }
    }
}
#endif
