import UIKit

/// Shared character-safe navigation and deletion. The App uses real text view
/// geometry; the extension estimates wrapped lines with KeyboardProxyCursorLayout.
enum KeyboardTextNavigation {
    static func horizontalOffset(before: String, after: String, steps: Int) -> Int {
        steps < 0 ? -before.suffix(-steps).utf16.count : after.prefix(steps).utf16.count
    }

    static func move(in view: UITextView, horizontal: Int, vertical: Int, preferredX: inout CGFloat?) {
        if horizontal == 0 && vertical == 0 {
            preferredX = nil
            if let range = view.selectedTextRange, !range.isEmpty {
                view.selectedTextRange = view.textRange(from: range.end, to: range.end)
            }
            return
        }
        guard let range = view.selectedTextRange else { return }
        var caret = range.end
        if horizontal != 0 {
            preferredX = nil
            let before = view.textRange(from: view.beginningOfDocument, to: caret).flatMap { view.text(in: $0) } ?? ""
            let after = view.textRange(from: caret, to: view.endOfDocument).flatMap { view.text(in: $0) } ?? ""
            let offset = horizontalOffset(before: before, after: after, steps: horizontal)
            caret = view.position(from: caret, offset: offset) ?? caret
        }
        if vertical != 0 {
            let rect = view.caretRect(for: caret)
            let x = preferredX ?? rect.midX; preferredX = x
            let point = CGPoint(x: x, y: rect.midY + CGFloat(vertical) * max(rect.height, view.font?.lineHeight ?? 20))
            caret = view.closestPosition(to: point) ?? caret
        }
        view.selectedTextRange = view.textRange(from: caret, to: caret)
        view.scrollRangeToVisible(view.selectedRange)
    }

    @discardableResult
    static func deleteLinePrefix(in view: UITextView) -> String {
        guard let selection = view.selectedTextRange,
              let prefixRange = view.textRange(from: view.beginningOfDocument, to: selection.start),
              let before = view.text(in: prefixRange) else { return "" }
        let prefixStart = before.lastIndex(where: \.isNewline).map { before.index(after: $0) } ?? before.startIndex
        let prefix = before[prefixStart...]
        guard !prefix.isEmpty || !selection.isEmpty,
              let start = view.position(from: selection.start, offset: -prefix.utf16.count),
              let range = view.textRange(from: start, to: selection.end) else { return "" }
        let deleted = view.text(in: range) ?? ""
        view.replace(range, withText: "")
        return deleted
    }

    /// Number of characters to remove in one word-delete step during accelerated backspace.
    /// Removes trailing spaces plus one spaced word (Latin, Hangul, digits) or a short CJK chunk (up to 2 chars),
    /// stopping at newlines and punctuation boundaries.
    nonisolated static func trailingWordDeletionCount(in before: String) -> Int {
        guard !before.isEmpty else { return 1 }
        var index = before.endIndex
        var count = 0
        // Consume a single newline on its own.
        let last = before[before.index(before: index)]
        if last.isNewline { return 1 }
        // Consume any trailing horizontal whitespace first.
        while index > before.startIndex {
            let prev = before.index(before: index)
            let ch = before[prev]
            if ch.isWhitespace && !ch.isNewline {
                index = prev
                count += 1
            } else {
                break
            }
        }
        guard index > before.startIndex else { return max(1, count) }
        let anchor = before[before.index(before: index)]
        let isCJK: (Character) -> Bool = { ch in
            ch.unicodeScalars.contains { $0.properties.isIdeographic || (0x3040...0x30FF).contains($0.value) }
        }
        // Words written with spaces between them: Latin with or without
        // accents (café), Cyrillic, Greek, Hangul (안녕하세요), digits.
        let isLatinWord: (Character) -> Bool = { ch in
            ((ch.isLetter || ch.isNumber) && !isCJK(ch)) || ch == "'" || ch == "_"
        }
        if isLatinWord(anchor) {
            while index > before.startIndex {
                let prev = before.index(before: index)
                if isLatinWord(before[prev]) {
                    index = prev
                    count += 1
                } else {
                    break
                }
            }
            return max(1, count)
        }
        if isCJK(anchor) {
            var taken = 0
            while index > before.startIndex && taken < 2 {
                let prev = before.index(before: index)
                if isCJK(before[prev]) {
                    index = prev
                    count += 1
                    taken += 1
                } else {
                    break
                }
            }
            return max(1, count)
        }
        // Single punctuation / emoji / symbol grapheme cluster.
        return max(1, count + 1)
    }
}

/// A proxy provides text, not host layout. Estimate soft wraps using a reusable
/// TextKit view; this is approximate when the host uses a different width/font.
final class KeyboardProxyCursorLayout {
    private let layout = UITextView()
    private var text = ""
    private var width: CGFloat = 80
    private var laidOut = false
    private var gestureCaret: Int?
    private var gestureX: CGFloat?
    init() {
        layout.font = .systemFont(ofSize: 17)
        layout.textContainerInset = .zero
        layout.textContainer.lineFragmentPadding = 0
    }
    /// Starting a gesture only records the text: wrapping is laid out on the
    /// first vertical step, so a horizontal drag never pays for TextKit.
    func beginGesture(before: String, after: String, width: CGFloat) {
        text = before + after
        self.width = max(80, width)
        laidOut = false
        gestureCaret = before.utf16.count
        gestureX = nil
    }
    /// Whether the caret stands at the end of the recorded text. A proxy's
    /// after-context stops at the line break, so this is often a line end.
    var isAtRecordedEnd: Bool { gestureCaret == text.utf16.count }
    /// Context read after stepping past the recorded end still shows the old
    /// place: nothing after the caret and the text before it unchanged.
    func isUnchanged(before: String, after: String) -> Bool {
        after.isEmpty && (before.isEmpty ? text.isEmpty : text.hasSuffix(before))
    }
    func endGesture() {
        text = ""
        if laidOut { layout.text = "" }
        laidOut = false
        gestureCaret = nil
        gestureX = nil
    }

    /// Keep text passed by the caret during this gesture. Some proxies return
    /// nil/truncated after-context after moving upward; rebuilding each step
    /// would make the new position the apparent document end and block down.
    func moveInGesture(horizontal: Int, vertical: Int) -> Int {
        guard let caret = gestureCaret else { return 0 }
        if vertical == 0 {
            // Whole characters over the recorded text, without layout.
            gestureX = nil
            let start = String.Index(utf16Offset: caret, in: text)
            let limit = horizontal < 0 ? text.startIndex : text.endIndex
            let end = text.index(start, offsetBy: horizontal, limitedBy: limit) ?? limit
            gestureCaret = end.utf16Offset(in: text)
            return gestureCaret! - caret
        }
        if !laidOut {
            layout.frame = CGRect(x: 0, y: 0, width: width, height: 2000)
            layout.text = text
            layout.layoutManager.ensureLayout(for: layout.textContainer)
            laidOut = true
        }
        layout.selectedRange = NSRange(location: caret, length: 0)
        KeyboardTextNavigation.move(in: layout, horizontal: horizontal, vertical: vertical, preferredX: &gestureX)
        gestureCaret = layout.selectedRange.location
        return layout.selectedRange.location - caret
    }
}

/// A cursor swipe that starts on selected text leaves the selection until its
/// first step, whose direction picks the edge the caret appears at: a left
/// swipe at the selection's right end, a right swipe at its left end. That
/// step only places the caret. A vertical first step starts from the right
/// end and moves on from there.
struct KeyboardSelectionSwipe {
    struct Placement: Equatable {
        let selected: String
        /// UTF-16 units back from the selection's right end.
        let backFromEnd: Int
        let consumesStep: Bool
        /// The text either side of the placed caret, for the gesture's layout.
        let before: String
        let after: String
    }

    private var pending: (before: String, selected: String, after: String)?
    var isPending: Bool { pending != nil }

    mutating func begin(before: String, selected: String, after: String) {
        pending = selected.isEmpty ? nil : (before, selected, after)
    }

    mutating func cancel() { pending = nil }

    /// Where the first step puts the caret, or nil once it has been placed.
    mutating func place(horizontal: Int, vertical: Int) -> Placement? {
        guard let selection = pending, horizontal != 0 || vertical != 0 else { return nil }
        pending = nil
        if horizontal > 0, vertical == 0 {
            return Placement(selected: selection.selected, backFromEnd: selection.selected.utf16.count, consumesStep: true,
                             before: selection.before, after: selection.selected + selection.after)
        }
        return Placement(selected: selection.selected, backFromEnd: 0, consumesStep: vertical == 0,
                         before: selection.before + selection.selected, after: selection.after)
    }
}
