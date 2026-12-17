import VimeCore
import UIKit

enum KeyboardGlyphs {
    static func logo(size: CGFloat = 32, appIcon: Bool = false) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { renderer in
            let rect = CGRect(x: 0, y: 0, width: size, height: size)
            if appIcon {
                UIColor(cgColor: VimeLogo.blue).setFill(); renderer.fill(rect)
            }
            VimeLogo.draw(in: renderer.cgContext, rect: rect,
                          color: appIcon ? UIColor.white.cgColor : VimeLogo.blue)
        }.withRenderingMode(.alwaysOriginal)
    }

    /// Two-segment pill: the input language on the left, English on the right,
    /// with the active side filled. Drawn in `ink`, a resolved color: the
    /// image keeps it, so it must be the keyboard's, not whatever trait
    /// collection is current. The active glyph is cut out of its fill and
    /// shows the key beneath.
    static func language(active: KeyboardInputLanguage, other: KeyboardInputLanguage, ink: UIColor) -> UIImage {
        let segments = active == .english ? [other, active] : [active, other]
        return language(segments: segments.map(\.glyph), activeIndex: active == .english ? 1 : 0, ink: ink)
    }

    /// The same pill for a custom keyboard: its own glyph beside English.
    static func language(customGlyph: String, englishActive: Bool, ink: UIColor) -> UIImage {
        language(segments: [customGlyph, KeyboardInputLanguage.english.glyph], activeIndex: englishActive ? 1 : 0, ink: ink)
    }

    private static func language(segments: [String], activeIndex: Int, ink: UIColor) -> UIImage {
        let size = CGSize(width: 38, height: 22)
        return UIGraphicsImageRenderer(size: size).image { renderer in
            let outline = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 0.75, dy: 0.75),
                                       cornerRadius: size.height / 2)
            outline.lineWidth = 1.2
            ink.withAlphaComponent(0.35).setStroke()
            outline.stroke()
            for (index, glyph) in segments.enumerated() {
                let half = CGRect(x: CGFloat(index) * size.width / 2, y: 0, width: size.width / 2, height: size.height)
                let isActive = index == activeIndex
                if isActive {
                    let fill = half.insetBy(dx: 2.5, dy: 2.5)
                    ink.setFill()
                    UIBezierPath(roundedRect: fill, cornerRadius: fill.height / 2).fill()
                }
                let text = glyph as NSString
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: glyph.count > 1 ? 9 : 12, weight: .semibold),
                    .foregroundColor: isActive ? UIColor.black : ink.withAlphaComponent(0.45),
                ]
                let textSize = text.size(withAttributes: attributes)
                renderer.cgContext.setBlendMode(isActive ? .destinationOut : .normal)
                text.draw(at: CGPoint(x: half.midX - textSize.width / 2, y: half.midY - textSize.height / 2),
                          withAttributes: attributes)
                renderer.cgContext.setBlendMode(.normal)
            }
        }.withRenderingMode(.alwaysOriginal)
    }

}
