import SwiftUI

/// The correction mark's five colours, for the app's small celebrations.
extension VimeDesign.Palette {
    static let sweep: [Color] = VimeCorrectionMarkView.sweep.map { Color(uiColor: $0) }
}

/// A short burst of the five brand colours, played each time `trigger` changes.
/// It draws nothing at rest, never takes touches and stays still with Reduce Motion.
struct VimeConfetti: View {
    let trigger: Int
    var count = 22
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start: Date?

    private static let duration = 1.2

    var body: some View {
        Group {
            if let start, !reduceMotion {
                TimelineView(.animation) { timeline in
                    let t = timeline.date.timeIntervalSince(start)
                    Canvas { context, size in draw(in: &context, size: size, t: t) }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: trigger) {
            let now = Date()
            start = now
            Task {
                try? await Task.sleep(for: .seconds(Self.duration))
                if start == now { start = nil }
            }
        }
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, t: Double) {
        guard t < Self.duration else { return }
        let origin = CGPoint(x: size.width / 2, y: size.height * 0.62)
        let fade = max(0, 1 - pow(t / Self.duration, 3))
        for index in 0..<count {
            // A fixed spread per piece, so every burst looks the same and tests stay stable.
            let seed = Double(index) / Double(count)
            let angle = -Double.pi / 2 + (seed - 0.5) * 2.2 + sin(Double(index) * 12.9898) * 0.18
            let speed = 230 + 120 * abs(sin(Double(index) * 78.233))
            let x = origin.x + cos(angle) * speed * t
            let y = origin.y + sin(angle) * speed * t + 0.5 * 520 * t * t
            let spin = Angle.radians(t * (6 + Double(index % 5)) * (index.isMultiple(of: 2) ? 1 : -1))
            var piece = context
            piece.opacity = fade
            piece.translateBy(x: x, y: y)
            piece.rotate(by: spin)
            let rect = index.isMultiple(of: 3)
                ? CGRect(x: -3, y: -3, width: 6, height: 6) : CGRect(x: -4, y: -1.75, width: 8, height: 3.5)
            let colour = VimeDesign.Palette.sweep[index % VimeDesign.Palette.sweep.count]
            piece.fill(index.isMultiple(of: 3) ? Path(ellipseIn: rect) : Path(roundedRect: rect, cornerRadius: 1.5),
                       with: .color(colour))
        }
    }
}

/// A progress bar that springs as it fills; when it fills, the five colours
/// sweep across it once and it settles on green.
struct VimeSweepBar: View {
    let progress: Double
    let done: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sweepStart: Date?

    private static let sweepDuration = 0.9

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(uiColor: .tertiarySystemFill))
                Capsule()
                    .fill(done ? Color.green : VimeDesign.Palette.brand)
                    .frame(width: max(0, min(1, progress)) * proxy.size.width)
                    .overlay(alignment: .leading) {
                        if let sweepStart {
                            TimelineView(.animation) { timeline in
                                sweep(at: timeline.date.timeIntervalSince(sweepStart), width: proxy.size.width)
                            }
                        }
                    }
                    .clipShape(Capsule())
            }
        }
        .frame(height: 6)
        .animation(reduceMotion ? nil : VimeDesign.Motion.settle, value: progress)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3).delay(done ? Self.sweepDuration * 0.7 : 0), value: done)
        .onChange(of: done) { _, done in
            guard done, !reduceMotion else { sweepStart = nil; return }
            let now = Date()
            sweepStart = now
            Task {
                try? await Task.sleep(for: .seconds(Self.sweepDuration))
                if sweepStart == now { sweepStart = nil }
            }
        }
    }

    /// A band twice the bar's width slides from right to left across it.
    private func sweep(at t: Double, width: CGFloat) -> some View {
        let p = min(1, max(0, t / Self.sweepDuration))
        let eased = 1 - pow(1 - p, 3)
        let colours = VimeDesign.Palette.sweep
        return LinearGradient(colors: [.clear] + colours + [.clear], startPoint: .leading, endPoint: .trailing)
            .frame(width: width * 2)
            .offset(x: width * (1 - 3 * eased))
            .opacity(1 - max(0, (p - 0.75) / 0.25))
    }
}
