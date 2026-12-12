import Foundation

/// What a key press sounds like when key sounds are on.
public nonisolated enum KeySoundScheme: String, CaseIterable, Sendable {
    /// The system keyboard's click.
    case system
    case mechanical
    case typewriter
    case wooden
    case bubble
    case soft

    public var title: String {
        switch self {
        case .system: String(localized: "系统")
        case .mechanical: String(localized: "机械")
        case .typewriter: String(localized: "打字机")
        case .wooden: String(localized: "木质")
        case .bubble: String(localized: "泡泡")
        case .soft: String(localized: "柔和")
        }
    }
}
