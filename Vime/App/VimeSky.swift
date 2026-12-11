import SwiftUI

/// The v2 sky behind a page's top: a pale gradient (a blue-hour night in dark
/// mode) and an optional soft halo, fading into the grouped background.
struct VimeSky: View {
    /// Where the halo sits, as a fraction of the sky; nil for none.
    var halo: UnitPoint? = nil
    /// Where the gradient has reached the sky's lower colour, before it fades out.
    var fadeStart: CGFloat = 0.7

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            if contrast == .increased {
                // Increased contrast: a plain background, nothing behind the text.
                Color(uiColor: .systemGroupedBackground)
            } else {
                ZStack {
                    LinearGradient(stops: [
                        .init(color: VimeDesign.Palette.skyTop, location: 0),
                        .init(color: VimeDesign.Palette.skyBottom, location: fadeStart),
                        .init(color: Color(uiColor: .systemGroupedBackground), location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                    if let halo {
                        GeometryReader { proxy in
                            Ellipse()
                                .fill(VimeDesign.Palette.halo.opacity(colorScheme == .dark ? 0.2 : 0.75))
                                .frame(width: proxy.size.width * 0.7, height: proxy.size.width * 0.5)
                                .position(x: proxy.size.width * halo.x, y: proxy.size.height * halo.y)
                                .blur(radius: 40)
                        }
                    }
                }
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
