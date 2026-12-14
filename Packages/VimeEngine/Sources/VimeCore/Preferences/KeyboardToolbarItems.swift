import Foundation

/// The buttons the user puts at the toolbar's trailing end, stored as ids
/// in `vime.toolbarItems` (shared with Android, and in .vimebackup).
/// `dismiss` always stands rightmost, wherever the array has it.
public nonisolated enum KeyboardToolbarItem: String, CaseIterable, Sendable {
    /// The script or mode toggle (简/繁, あ/ア), where the language has one.
    case script
    case edit
    case clipboard
    case emoji
    /// Hide the keyboard. While composing, in a panel, in emoji search or
    /// with next-word suggestions the same button returns, whatever the list.
    case dismiss

    public static let maximum = 5
    public static let defaults: [KeyboardToolbarItem] = [.script, .dismiss]

    /// Known ids in order, each once, at most `maximum`; unknown ids drop out.
    public static func items(from ids: [String]?) -> [KeyboardToolbarItem] {
        guard let ids else { return defaults }
        var seen = Set<KeyboardToolbarItem>()
        return ids.compactMap(KeyboardToolbarItem.init(rawValue:)).filter { seen.insert($0).inserted }
            .prefix(maximum).map { $0 }
    }

    /// The buttons other than `dismiss`, right to left: the first one sits
    /// next to `dismiss`.
    public static func trailingOrder(_ items: [KeyboardToolbarItem]) -> [KeyboardToolbarItem] {
        items.filter { $0 != .dismiss }.reversed()
    }
}
