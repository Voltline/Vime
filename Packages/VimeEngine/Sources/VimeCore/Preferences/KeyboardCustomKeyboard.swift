import Foundation

/// A keyboard the user lays out key by key. It takes a place in the language
/// rotation beside あ, 中 and 한; its rows replace the letter rows while the
/// standard bottom row (123, space, language, return) stays. Each key types
/// its text into the chosen engine, or straight into the field, with no hit
/// correction, touch calibration, glide typing or 双拼 hints: the layout is
/// the user's own rule.
public struct KeyboardCustomKeyboard: Codable, Equatable, Identifiable {
    public static let maximumRows = 4
    public static let maximumKeysPerRow = 12
    public static let maximumNameLength = 20
    public static let maximumGlyphLength = 2
    public static let maximumOutputLength = 32
    public static let maximumLabelLength = 8
    public static let widthRange: ClosedRange<Double> = 0.5...4
    /// Width steps the editor offers.
    public static let widthStep = 0.25

    /// Where a text key's output goes.
    public enum Engine: String, Codable, CaseIterable {
        /// Into the field as it is.
        case direct
        /// Into Japanese conversion: romaji or kana.
        case japanese
        /// Into Chinese full pinyin.
        case chinese
        /// Into Korean composition: jamo.
        case korean

        public var language: KeyboardInputLanguage {
            switch self {
            case .direct, .japanese: .japanese
            case .chinese: .chinese
            case .korean: .korean
            }
        }
    }

    /// What a key does.
    public enum Action: String, Codable, CaseIterable {
        /// Types `output` (and `swipeUp` on a swipe up).
        case text
        case delete, shift, space, returnKey, cursorLeft, cursorRight
    }

    public struct Key: Codable, Equatable, Identifiable {
        public var id = UUID()
        public var action: Action = .text
        /// The text typed; for a text key also its keycap unless `label` is set.
        public var output = ""
        /// The keycap of a text key; empty shows `output`.
        public var label = ""
        /// Typed on a swipe up; empty means none.
        public var swipeUp = ""
        /// Width in standard letter keys.
        public var width = 1.0

        public var keycap: String { label.isEmpty ? output : label }

        static func text(_ output: String, swipeUp: String = "", width: Double = 1) -> Key {
            Key(output: output, swipeUp: swipeUp, width: width)
        }
        static func action(_ action: Action, width: Double = 1) -> Key { Key(action: action, width: width) }

        public init(id: UUID = UUID(), action: Action = .text, output: String = "", label: String = "", swipeUp: String = "", width: Double = 1) {
            self.id = id; self.action = action; self.output = output; self.label = label; self.swipeUp = swipeUp; self.width = width
        }

        /// Files from newer versions may carry actions or fields this one does not know.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
            action = (try? container.decode(String.self, forKey: .action)).flatMap(Action.init(rawValue:)) ?? .text
            output = (try? container.decode(String.self, forKey: .output)) ?? ""
            label = (try? container.decode(String.self, forKey: .label)) ?? ""
            swipeUp = (try? container.decode(String.self, forKey: .swipeUp)) ?? ""
            width = (try? container.decode(Double.self, forKey: .width)) ?? 1
        }

        /// Trimmed text within the limits, a width on the editor's steps, and
        /// nil for a text key with nothing to type.
        public var normalized: Key? {
            var key = self
            key.output = Self.clean(output, limit: KeyboardCustomKeyboard.maximumOutputLength)
            key.label = Self.clean(label, limit: KeyboardCustomKeyboard.maximumLabelLength)
            key.swipeUp = Self.clean(swipeUp, limit: KeyboardCustomKeyboard.maximumOutputLength)
            let width = width.isFinite ? width : 1
            let step = KeyboardCustomKeyboard.widthStep, range = KeyboardCustomKeyboard.widthRange
            key.width = min(max((width / step).rounded() * step, range.lowerBound), range.upperBound)
            if action != .text { key.output = ""; key.swipeUp = "" }
            return action == .text && key.output.isEmpty ? nil : key
        }

        private static func clean(_ text: String, limit: Int) -> String {
            let scalars = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
            return String(String(String.UnicodeScalarView(scalars)).prefix(limit))
        }
    }

    public var id = UUID()
    public var name: String
    /// Shown on the language key; empty uses the name's first character.
    public var glyph = ""
    public var engine: Engine = .direct
    public var rows: [[Key]]

    public var languageGlyph: String {
        let text = glyph.isEmpty ? String(name.prefix(1)) : glyph
        return text.isEmpty ? "⌨" : text
    }

    init(id: UUID = UUID(), name: String, glyph: String = "", engine: Engine = .direct, rows: [[Key]]) {
        self.id = id; self.name = name; self.glyph = glyph; self.engine = engine; self.rows = rows
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? container.decode(String.self, forKey: .name)) ?? ""
        glyph = (try? container.decode(String.self, forKey: .glyph)) ?? ""
        engine = (try? container.decode(String.self, forKey: .engine)).flatMap(Engine.init(rawValue:)) ?? .direct
        rows = (try? container.decode([[Key]].self, forKey: .rows)) ?? []
    }

    /// Limits applied and empty rows dropped; nil when no key is left.
    public var normalized: KeyboardCustomKeyboard? {
        var result = self
        result.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumNameLength))
        if result.name.isEmpty { result.name = String(localized: "自定义键盘") }
        result.glyph = String(glyph.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumGlyphLength))
        result.rows = rows.prefix(Self.maximumRows).map { Array($0.compactMap(\.normalized).prefix(Self.maximumKeysPerRow)) }
            .filter { !$0.isEmpty }
        return result.rows.isEmpty ? nil : result
    }

    // MARK: Templates

    /// A copy of the letters, ready to rearrange.
    public static func qwerty(name: String = String(localized: "我的键盘")) -> KeyboardCustomKeyboard {
        let letters = ["qwertyuiop", "asdfghjkl", "zxcvbnm"].map { Array($0).map { Key.text(String($0)) } }
        return KeyboardCustomKeyboard(name: name, engine: .direct, rows: [
            letters[0], letters[1],
            [.action(.shift, width: 1.5)] + letters[2] + [.action(.delete, width: 1.5)],
        ])
    }

    /// One row of common marks and a delete key, to fill in.
    public static func blank(name: String = String(localized: "我的键盘")) -> KeyboardCustomKeyboard {
        KeyboardCustomKeyboard(name: name, engine: .direct, rows: [
            ["，", "。", "？", "！", "、"].map { Key.text($0) },
            ["（", "）", "「", "」", "…"].map { Key.text($0) } + [.action(.delete, width: 1.5)],
        ])
    }

    // MARK: Files

    public static let fileExtension = "vimekeyboard"

    /// One keyboard as a file to share; a new identity is given on import.
    public func fileData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(File(keyboard: self))
    }

    public static func importing(_ data: Data) -> KeyboardCustomKeyboard? {
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.format == File.format,
              var keyboard = file.keyboard.normalized else { return nil }
        keyboard.id = UUID()
        keyboard.rows = keyboard.rows.map { $0.map { var key = $0; key.id = UUID(); return key } }
        return keyboard
    }

    private struct File: Codable {
        static let format = "vime.keyboard"
        var format = Self.format
        var version = 1
        var keyboard: KeyboardCustomKeyboard
    }
}

/// The user's custom keyboards, in rotation order, and which are turned on.
public struct KeyboardCustomKeyboards: Codable, Equatable {
    public static let maximumCount = 8
    var version = 1
    public var keyboards: [KeyboardCustomKeyboard] = []
    /// Keyboards in the language rotation.
    public var enabled: Set<UUID> = []

    var enabledKeyboards: [KeyboardCustomKeyboard] { keyboards.filter { enabled.contains($0.id) } }

    func keyboard(id: UUID?) -> KeyboardCustomKeyboard? {
        guard let id else { return nil }
        return keyboards.first { $0.id == id }
    }

    var normalized: KeyboardCustomKeyboards {
        var seen = Set<UUID>()
        var result = KeyboardCustomKeyboards()
        for keyboard in keyboards {
            guard result.keyboards.count < Self.maximumCount, !seen.contains(keyboard.id),
                  let keyboard = keyboard.normalized else { continue }
            seen.insert(keyboard.id)
            result.keyboards.append(keyboard)
        }
        result.enabled = enabled.intersection(seen)
        return result
    }

    static func decode(_ data: Data?) -> KeyboardCustomKeyboards {
        guard let data, let value = try? JSONDecoder().decode(Lenient.self, from: data) else { return KeyboardCustomKeyboards() }
        var result = KeyboardCustomKeyboards()
        result.keyboards = value.keyboards?.compactMap(\.keyboard) ?? []
        result.enabled = Set(value.enabled ?? [])
        return result.normalized
    }

    func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(normalized)
    }

    private struct Lenient: Decodable {
        struct Item: Decodable {
            let keyboard: KeyboardCustomKeyboard?
            init(from decoder: Decoder) throws { keyboard = try? KeyboardCustomKeyboard(from: decoder) }
        }
        let keyboards: [Item]?
        let enabled: [UUID]?
    }
}
