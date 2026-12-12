import Foundation

/// What the text editing panel can do through a keyboard's document proxy.
/// A proxy moves the caret, reads the text around it and the selection, and
/// inserts or deletes; it cannot make a selection, so there is no Select All.
public nonisolated enum KeyboardEditAction: String, CaseIterable, Sendable {
    case lineStart, up, lineEnd, copy, deleteBackward
    case left, down, right, cut, newline
    case wordLeft, wordRight, transform, paste

    /// Arrows, word steps and backspace repeat while held.
    public var repeats: Bool {
        switch self {
        case .up, .down, .left, .right, .wordLeft, .wordRight, .deleteBackward: true
        default: false
        }
    }

    public var needsClipboard: Bool { self == .copy || self == .cut || self == .paste }
    public var needsSelection: Bool { self == .copy || self == .cut || self == .transform }
}

/// The host text the panel plans against, read from the proxy at the tap.
/// Hosts give only part of the document around the caret; nil is unknown.
public nonisolated struct KeyboardEditContext: Equatable, Sendable {

    public init(before: String?, after: String?, selection: String?) {
        self.before = before
        self.after = after
        self.selection = selection
    }

    public var before: String?
    public var after: String?
    public var selection: String?

    public var hasSelection: Bool { selection?.isEmpty == false }
}

/// Pure planning for the panel's caret moves. Steps count whole characters,
/// as the proxy cursor layout does; each move starts with a zero move that
/// collapses any selection to its right edge and records the context.
public nonisolated enum KeyboardEditCommands {
    public static func edits(for action: KeyboardEditAction, context: KeyboardEditContext) -> [KeyboardEdit] {
        let selection = context.selection ?? ""
        // After the collapse the caret sits at the selection's right edge, so
        // the selected text has joined the text before it.
        let before = (context.before ?? "") + selection
        let after = context.after ?? ""
        let horizontal: Int
        var vertical = 0
        switch action {
        case .left: horizontal = selection.isEmpty ? -min(1, before.count) : -selection.count
        case .right: horizontal = selection.isEmpty ? min(1, after.count) : 0
        case .up: horizontal = 0; vertical = -1
        case .down: horizontal = 0; vertical = 1
        case .lineStart: horizontal = -lineStartSteps(before: before)
        case .lineEnd: horizontal = lineEndSteps(after: after)
        case .wordLeft: horizontal = -wordLeftSteps(before: before)
        case .wordRight: horizontal = wordRightSteps(after: after)
        case .deleteBackward: return [.deleteBackward]
        case .newline: return [.insert("\n")]
        case .copy, .cut, .paste, .transform: return []
        }
        var edits: [KeyboardEdit] = [.moveCursor(horizontal: 0, vertical: 0)]
        if horizontal != 0 || vertical != 0 { edits.append(.moveCursor(horizontal: horizontal, vertical: vertical)) }
        return edits
    }

    /// Characters back to the start of the caret's line. The host may cut the
    /// context short, so a long line can take another tap to reach its start.
    /// A soft-wrapped line counts as one: the proxy has no host layout.
    static func lineStartSteps(before: String) -> Int {
        guard let newline = before.lastIndex(where: \.isNewline) else { return before.count }
        return before.distance(from: before.index(after: newline), to: before.endIndex)
    }

    static func lineEndSteps(after: String) -> Int {
        guard let newline = after.firstIndex(where: \.isNewline) else { return after.count }
        return after.distance(from: after.startIndex, to: newline)
    }

    /// To the start of the word before the caret, passing spaces and
    /// punctuation first. Chinese and Japanese words follow the system's
    /// word boundaries. A line break stops the step.
    static func wordLeftSteps(before: String) -> Int {
        guard !before.isEmpty else { return 0 }
        if before.last?.isNewline == true { return 1 }
        var target: String.Index?
        #if os(Android)
        target = wordStart(before)
        #else
        before.enumerateSubstrings(in: before.startIndex..<before.endIndex, options: [.byWords, .reverse]) { _, range, _, stop in
            target = range.lowerBound; stop = true
        }
        #endif
        let lineStart = before.lastIndex(where: \.isNewline).map { before.index(after: $0) } ?? before.startIndex
        let start = max(target ?? lineStart, lineStart)
        return max(1, before.distance(from: start, to: before.endIndex))
    }

    static func wordRightSteps(after: String) -> Int {
        guard !after.isEmpty else { return 0 }
        if after.first?.isNewline == true { return 1 }
        var target: String.Index?
        #if os(Android)
        target = wordEnd(after)
        #else
        after.enumerateSubstrings(in: after.startIndex..<after.endIndex, options: .byWords) { _, range, _, stop in
            target = range.upperBound; stop = true
        }
        #endif
        let lineEnd = after.firstIndex(where: \.isNewline) ?? after.endIndex
        let end = min(target ?? lineEnd, lineEnd)
        return max(1, after.distance(from: after.startIndex, to: end))
    }

    #if os(Android)
    // swift-corelibs-foundation has no word enumeration: a word is a run of
    // letters and digits, and each Han or kana character is a word of its own.
    private static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber }
    private static func isIdeograph(_ c: Character) -> Bool {
        c.unicodeScalars.first.map { $0.properties.isIdeographic || (0x3040...0x30FF).contains($0.value) } ?? false
    }
    private static func wordStart(_ text: String) -> String.Index? {
        guard var index = text.lastIndex(where: isWordCharacter) else { return nil }
        if isIdeograph(text[index]) { return index }
        while index > text.startIndex {
            let previous = text.index(before: index)
            guard isWordCharacter(text[previous]), !isIdeograph(text[previous]) else { break }
            index = previous
        }
        return index
    }
    private static func wordEnd(_ text: String) -> String.Index? {
        guard var index = text.firstIndex(where: isWordCharacter) else { return nil }
        if isIdeograph(text[index]) { return text.index(after: index) }
        while index < text.endIndex, isWordCharacter(text[index]), !isIdeograph(text[index]) { index = text.index(after: index) }
        return index
    }
    #endif
}
