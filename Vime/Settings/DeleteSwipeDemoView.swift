import VimeCore
import SwiftUI

/// Looping demo of the delete key's two swipes, under the setting that
/// picks their directions. Ten seconds a loop: stepwise delete takes three
/// characters and gives one back, then the other swipe clears the line.
/// The tracks and captions mirror KeyboardDeletePrompt.
struct DeleteSwipeDemoView: View {
    /// true: stepwise delete runs up, clearing runs left.
    let swapped: Bool
    /// A fixed moment of the loop (0..<1) instead of playing it.
    var frozenAt: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let loop: Double = 10
    private static let step: CGFloat = 18
    private static let keyHeight: CGFloat = 34
    private static let gap: CGFloat = 4
    private static let rowSpacing: CGFloat = 8
    private var accent: Color { Color(cgColor: VimeLogo.blue) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let frozen = frozenAt ?? (reduceMotion ? 0.2 : nil) {
                content(at: frozen)
            } else {
                TimelineView(.animation) { context in
                    let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.loop) / Self.loop
                    content(at: t)
                }
            }
        }
        .padding(12)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: - One frame

    private func content(at t: Double) -> some View {
        let f = Frame(t: t, swapped: swapped)
        let sample = Array(String(localized: "明天一起吃饭吗"))
        let shown = f.cleared ? [] : sample.dropLast(f.taken)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) {
                Text(String(shown)).font(.system(size: 18)).lineLimit(1)
                Rectangle().fill(accent).frame(width: 2, height: 20)
                    .opacity(t.truncatingRemainder(dividingBy: 0.1) < 0.05 ? 1 : 0)
                Spacer(minLength: 0)
            }
            .opacity(f.textOpacity)
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
            keyboard(f, sample: sample).accessibilityHidden(true)
            legend(String(localized: swapped ? "↑ 上滑" : "← 左滑"),
                   String(localized: "逐字删除：滑过几个字删几个，往回滑可恢复"), lit: f.stepsLit)
            legend(String(localized: swapped ? "← 左滑" : "↑ 上滑"),
                   String(localized: "清空：先清空待选区，没有待选区时删除这一行"), lit: f.clearLit)
        }
    }

    private func legend(_ direction: String, _ text: String, lit: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(direction).fontWeight(.semibold).foregroundStyle(accent).frame(minWidth: 44, alignment: .leading)
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(lit ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 8))
        .animation(.easeInOut(duration: 0.25), value: lit)
    }

    // MARK: - Keyboard

    private func keyboard(_ f: Frame, sample: [Character]) -> some View {
        let height = Self.rowSpacing + Self.keyHeight * 3 + Self.rowSpacing * 2 + 10
        return GeometryReader { proxy in
            let width = proxy.size.width
            let inner = width - 8
            let flex = (inner - Self.gap * 2) / 9.8
            let deleteWidth = flex * 1.4
            let lastRowTop = Self.rowSpacing + (Self.keyHeight + Self.rowSpacing) * 2
            let key = CGRect(x: 4 + inner - deleteWidth, y: lastRowTop, width: deleteWidth, height: Self.keyHeight)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8).fill(Color(.systemGray4))
                VStack(spacing: Self.rowSpacing) {
                    keyRow(10)
                    keyRow(9).padding(.horizontal, 14)
                    HStack(spacing: Self.gap) {
                        RoundedRectangle(cornerRadius: 5).fill(Color(.systemGray2)).frame(width: deleteWidth)
                        keyRow(7)
                        RoundedRectangle(cornerRadius: 5).fill(Color(.systemGray2)).frame(width: deleteWidth)
                    }
                }
                .padding(.top, Self.rowSpacing).padding(.horizontal, 4)
                track(f, key: key, sample: sample)
                Circle()
                    .fill(accent.opacity(0.35))
                    .overlay(Circle().stroke(accent, lineWidth: 2))
                    .frame(width: 30, height: 30)
                    .position(x: key.midX + f.finger.width, y: key.midY + f.finger.height)
                    .opacity(f.fingerOpacity)
            }
        }
        .frame(height: height)
    }

    private func keyRow(_ count: Int) -> some View {
        HStack(spacing: Self.gap) {
            ForEach(0..<count, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 5).fill(Color(.systemBackground)).frame(height: Self.keyHeight)
            }
        }
    }

    /// The prompt over the delete key: whichever track this moment shows.
    @ViewBuilder
    private func track(_ f: Frame, key: CGRect, sample: [Character]) -> some View {
        let steps = f.phase == .steps
        let leftward = steps != swapped
        let filled = !steps && f.armed
        let caption: String = {
            if steps {
                guard f.taken > 0 else { return String(localized: "左右滑动逐字删除") }
                return String(localized: "删除 \(String(sample.suffix(f.taken)))")
            }
            if f.armed { return String(localized: "松手清空") }
            return leftward ? String(localized: "左滑清空") : String(localized: "上滑清空")
        }()
        let rect: CGRect = {
            if leftward {
                let reach = steps ? max(0, -f.finger.width) : 96
                return CGRect(x: key.maxX - key.width - reach, y: key.minY, width: key.width + reach, height: key.height)
            }
            let height = key.height * 2 + 8
            return CGRect(x: key.minX, y: key.maxY - height, width: key.width, height: height)
        }()
        if f.phase != .none {
            ZStack(alignment: .topLeading) {
                Capsule()
                    .fill(filled ? accent : Color(.systemGray2))
                    .overlay(Capsule().stroke(accent, lineWidth: 1.5))
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                Image(systemName: filled ? "eraser.fill" : leftward ? "chevron.left" : "chevron.up")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(filled ? .white : accent)
                    .position(leftward ? CGPoint(x: rect.minX + 16, y: rect.midY) : CGPoint(x: rect.midX, y: rect.minY + 14))
                    .opacity(leftward && rect.width < key.width + 24 ? 0 : 1)
                Image(systemName: "delete.left")
                    .font(.system(size: 15))
                    .foregroundStyle(filled ? Color.white : Color.primary)
                    .position(x: key.midX, y: key.midY)
                Text(caption)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(filled ? Color.white : Color.primary)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(filled ? accent : Color(.systemBackground), in: Capsule())
                    .shadow(color: .black.opacity(0.16), radius: 3, y: 2)
                    .alignmentGuide(.leading) { $0[.trailing] - (leftward ? rect.maxX : rect.minX - 8) }
                    .alignmentGuide(.top) { $0[.bottom] - (leftward ? rect.minY - 8 : rect.minY + 28) }
            }
            .opacity(f.trackOpacity)
        }
    }
}

/// Where the demo is at a moment of its loop.
private struct Frame {
    enum Phase { case none, steps, clear }
    var phase = Phase.none
    var finger = CGSize.zero
    var fingerOpacity = 0.0
    var trackOpacity = 0.0
    var taken = 0
    var armed = false
    var cleared = false
    var textOpacity = 1.0
    var stepsLit = false
    var clearLit = false

    init(t: Double, swapped: Bool) {
        let step: CGFloat = 18
        // Stepwise delete: 0.03–0.34.
        if t >= 0.03 && t < 0.40 {
            phase = t < 0.34 ? .steps : .none
            stepsLit = true
            let up: CGFloat = swapped ? -16 * Self.ramp(t, 0.04, 0.07) : 0
            let start = swapped ? 0.07 : 0.04
            let x = -Self.lerp(t, [(start, 0), (0.09, step), (0.14, step * 2), (0.19, step * 3), (0.26, step * 2)])
            finger = CGSize(width: x, height: up)
            fingerOpacity = Self.ramp(t, 0.03, 0.04) * (1 - Self.ramp(t, 0.32, 0.34))
            trackOpacity = Self.ramp(t, 0.035, 0.045) * (1 - Self.ramp(t, 0.32, 0.34))
            taken = t >= 0.04 ? Int((-x + 0.5) / step) : 0
        } else if t >= 0.40 {
            taken = 2
        }
        // Clearing: 0.42–0.58.
        if t >= 0.40 && t < 0.60 {
            clearLit = t >= 0.42 && t < 0.58
            phase = t >= 0.42 && t < 0.58 ? .clear : .none
            let p = Self.ramp(t, 0.42, 0.48)
            finger = swapped ? CGSize(width: -96 * p, height: 0) : CGSize(width: 0, height: -60 * p)
            fingerOpacity = Self.ramp(t, 0.41, 0.42) * (1 - Self.ramp(t, 0.56, 0.58))
            trackOpacity = Self.ramp(t, 0.415, 0.425) * (1 - Self.ramp(t, 0.56, 0.58))
            armed = t >= 0.48
        }
        cleared = t >= 0.56 && t < 0.88
        if t >= 0.88 {
            taken = 0
            textOpacity = Self.ramp(t, 0.88, 0.92)
        }
    }

    private static func ramp(_ t: Double, _ a: Double, _ b: Double) -> Double {
        min(1, max(0, (t - a) / (b - a)))
    }

    private static func lerp(_ t: Double, _ keys: [(Double, CGFloat)]) -> CGFloat {
        guard let first = keys.first, t > first.0 else { return keys.first?.1 ?? 0 }
        for (a, b) in zip(keys, keys.dropFirst()) where t <= b.0 {
            return a.1 + (b.1 - a.1) * CGFloat(ramp(t, a.0, b.0))
        }
        return keys.last!.1
    }
}
