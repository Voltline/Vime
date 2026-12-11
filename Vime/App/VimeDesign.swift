import SwiftUI

/// Vime design spec v2: colours, shapes and motion shared by the app's pages.
/// The keyboard extension keeps its own look.
enum VimeDesign {
    enum Palette {
        static let brand = Color.vimeBlue
        /// Small text and thin glyphs: the brand blue lifted a step in dark mode.
        static let brandText = dynamic(light: 0x2474F5, dark: 0x4A8EFF)
        /// The sky of the App Store header by day; a blue-hour night in dark mode.
        static let skyTop = dynamic(light: 0xECF3FC, dark: 0x0F1E3D)
        static let skyBottom = dynamic(light: 0xDEEAFA, dark: 0x1E3A6E)
        static let halo = dynamic(light: 0xFFFFFF, dark: 0x4A8EFF)

        static func rgb(_ value: UInt32) -> UIColor {
            UIColor(red: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
                    blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        }
        static func dynamic(light: UInt32, dark: UInt32) -> Color {
            Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) })
        }
    }

    enum Radius {
        static let xs: CGFloat = 6
        static let s: CGFloat = 10
        static let m: CGFloat = 14
        static let card: CGFloat = 20
        static let hero: CGFloat = 28
    }

    enum Motion {
        /// Selection marks, switches, segment thumbs.
        static let snap = Animation.spring(response: 0.3, dampingFraction: 0.86)
        /// Cards changing state, rows coming in, sections opening.
        static let settle = Animation.spring(response: 0.45, dampingFraction: 0.86)
        /// Small things popping in: badges, the mark's bar.
        static let pop = Animation.spring(response: 0.35, dampingFraction: 0.55)
        /// Large things moving far, like the welcome logo rising.
        static let float = Animation.spring(response: 1.15, dampingFraction: 1)
        /// Strokes drawing themselves: the V, a tick.
        static let draw = Animation.easeOut(duration: 0.38)
    }
}

extension View {
    /// A hero number (a practice speed, a count on the status card) in SF Pro
    /// Rounded. Chinese and Japanese text beside it is unaffected.
    func vimeHeroNumber() -> some View { fontDesign(.rounded) }
}
