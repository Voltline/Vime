import Foundation

/// The last message sent from the current text field, so the first sentence
/// of the next one has something to follow: chat apps empty the field when a
/// message is sent, which leaves the language model no context at all.
///
/// Kept in memory only: never written to disk or learned from, forgotten when
/// the keyboard closes, when the field changes, or after `lifetime`.
@MainActor
public final class KeyboardSentMessage {
    public static let shared = KeyboardSentMessage()
    /// How long a sent message stays relevant to the next one.
    static let lifetime: TimeInterval = 600
    /// The most of a sent message kept (its end, where the next sentence follows).
    static let limit = 64

    private struct Snapshot { let document: String; let before: String?; let after: String? }
    private var snapshot: Snapshot?
    private var sent: (text: String, document: String, at: TimeInterval)?

    /// Records the field's text around the caret after every change. A field
    /// that held text and is now empty, without Vime deleting it, was sent.
    public func observe(document: String, before: String?, after: String?, ownDeletion: Bool,
                 now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if let previous = snapshot, previous.document == document, !ownDeletion,
           before == "", after == "",
           let text = previous.before?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
           (previous.after ?? "").allSatisfy(\.isWhitespace) {
            sent = (String(text.suffix(Self.limit)), document, now)
        }
        if let sent, sent.document != document { self.sent = nil }
        snapshot = Snapshot(document: document, before: before, after: after)
    }

    /// The message last sent from the field `observe` saw last, while it is recent.
    func text(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> String? {
        guard let sent, sent.document == snapshot?.document, now - sent.at < Self.lifetime else { return nil }
        return sent.text
    }

    public func forget() {
        snapshot = nil
        sent = nil
    }

    /// Left context for generating the first sentence of a new message: the
    /// sent message's last sentence, joined to the new one with a comma.
    static func generationContext(after message: String) -> String {
        var text = Substring(message)
        while let last = text.last, "。．！？!?.，,、；;…~～".contains(last) || last.isWhitespace { text = text.dropLast() }
        guard !text.isEmpty else { return "" }
        let sentence = VimeLanguageModel.sentenceContext(String(text))
        return sentence.isEmpty ? "" : sentence + "，"
    }
}
