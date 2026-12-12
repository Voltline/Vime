import Foundation

/// The feel of a key press. The intensity slider scales every preset the same way.
public nonisolated enum HapticPreset: String, CaseIterable, Sendable {
    /// Rigid snap with a heavy body underneath (the original scheme).
    case standard
    /// A sharp, thin click.
    case crisp
    /// A rounded, cushioned press.
    case soft
    /// A deep, full thud.
    case heavy
    /// A barely-there tap.
    case light
    /// A press and a lighter release, like a mechanical switch.
    case double

    public var title: String {
        switch self {
        case .standard: String(localized: "默认")
        case .crisp: String(localized: "清脆")
        case .soft: String(localized: "柔和")
        case .heavy: String(localized: "厚重")
        case .light: String(localized: "轻点")
        case .double: String(localized: "双击感")
        }
    }
}
