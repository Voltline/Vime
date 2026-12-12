import Foundation

/// The stored keyboard theme. Its colours are in UI/Appearance/KeyboardTheme.swift.
public enum KeyboardTheme: String, CaseIterable {
    case system, sakura, ocean, midnight, custom
    public var title: String {
        switch self { case .system: String(localized: "系统"); case .sakura: String(localized: "樱花"); case .ocean: String(localized: "海蓝"); case .midnight: String(localized: "深夜"); case .custom: String(localized: "自定义") }
    }
}
