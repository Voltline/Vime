import VimeCore
import SwiftUI

// Small looping pictures for the first-launch steps. Each plays a few rounds
// and then rests on the frame that matters; with Reduce Motion it shows only
// that frame. They are pictures, not controls: VoiceOver reads the step's text.

private let demoPush = Animation.spring(response: 0.55, dampingFraction: 0.86)
private let demoPop = Animation.spring(response: 0.35, dampingFraction: 0.55)
private let demoRounds = 3

/// Grey bars stand in for rows the user does not need to read.
private struct SkeletonBar: View {
    var width: CGFloat
    var body: some View {
        Capsule().fill(Color(uiColor: .quaternaryLabel)).frame(width: width, height: 9)
    }
}

/// A ring that grows and fades where a finger would tap.
private struct TapMark: View {
    let shown: Bool
    var body: some View {
        Circle().fill(Color.vimeBlue)
            .frame(width: 30, height: 30)
            .scaleEffect(shown ? 1 : 1.7)
            .opacity(shown ? 0.28 : 0)
            .allowsHitTesting(false)
    }
}

// MARK: - Add the keyboard (1B)

/// Settings in miniature: 通用 › 键盘 → 添加新键盘… → Vime, pushed one after
/// another, with a tap on the row to choose.
struct SettingsDemoCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var panel = 0
    @State private var tapping = false

    private struct Panel {
        let header: LocalizedStringResource
        let target: LocalizedStringResource
        /// Where the target row sits among three.
        let row: Int
        let logo: Bool
    }

    private static let panels = [
        Panel(header: "通用", target: "键盘", row: 1, logo: false),
        Panel(header: "键盘", target: "添加新键盘…", row: 2, logo: false),
        Panel(header: "添加新键盘…", target: "Vime", row: 0, logo: true),
    ]

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            HStack(spacing: 0) {
                ForEach(Self.panels.indices, id: \.self) { index in
                    panelView(Self.panels[index], active: index == panel, row: Self.rowHeight(in: proxy.size.height))
                        .frame(width: width)
                }
            }
            .frame(width: width * CGFloat(Self.panels.count), alignment: .leading)
            .offset(x: -CGFloat(panel) * width)
            .frame(width: width, height: proxy.size.height, alignment: .leading)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .background(Color(uiColor: .systemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color(uiColor: .separator).opacity(0.5)))
        // A picture: its text stops growing where the app's other small pictures do.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityHidden(true)
        .task(id: reduceMotion) { await play() }
    }

    /// Rows shrink on short screens (the card is a share of the height), so
    /// the third row, the one to tap on the second panel, is not cut off.
    private static func rowHeight(in height: CGFloat) -> CGFloat {
        let category = UITraitCollection.current.preferredContentSizeCategory
        let capped = UITraitCollection(preferredContentSizeCategory: category.isAccessibilityCategory ? .extraExtraExtraLarge : category)
        let header = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: capped).lineHeight
        return min(44, max(28, (height - 32 - header - 8 - 1) / 3))
    }

    private func panelView(_ item: Panel, active: Bool, row rowHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.header).font(.footnote).foregroundStyle(.secondary).padding(.leading, 14)
            VStack(spacing: 0) {
                ForEach(0..<3, id: \.self) { row in
                    Group {
                        if row == item.row {
                            HStack(spacing: 10) {
                                if item.logo { SmallVimeMark().frame(width: 26, height: 26) }
                                Text(item.target)
                                    .font(.body.weight(item.logo ? .semibold : .regular))
                                    .foregroundStyle(item.logo ? Color.primary : Color.vimeBlue)
                                Spacer(minLength: 0)
                                if !item.logo { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
                            }
                            .overlay(alignment: .leading) { TapMark(shown: active && tapping).offset(x: item.logo ? 60 : 40) }
                        } else {
                            HStack { SkeletonBar(width: row == 0 ? 92 : 70); Spacer() }
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(height: rowHeight)
                    if row < 2 { Divider().padding(.leading, 14) }
                }
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func play() async {
        guard !reduceMotion else { panel = Self.panels.count - 1; return }
        for round in 0..<demoRounds {
            for index in Self.panels.indices {
                if index == 0 { var t = Transaction(); t.disablesAnimations = true; withTransaction(t) { panel = 0 } }
                else { withAnimation(demoPush) { panel = index } }
                guard await waitUnlessCancelled(0.75) else { return }
                withAnimation(.easeOut(duration: 0.18)) { tapping = true }
                guard await waitUnlessCancelled(0.3) else { return }
                withAnimation(.easeOut(duration: 0.4)) { tapping = false }
                // The last round rests on Vime.
                if round == demoRounds - 1 && index == Self.panels.count - 1 { return }
                guard await waitUnlessCancelled(0.6) else { return }
            }
        }
    }
}

// MARK: - Full access (2A)

/// The Settings switch turning on, and what it turns on with it.
struct FullAccessDemo: View {
    /// Shown on for good once the keyboard reports full access.
    let granted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var on = false
    @State private var lit = 0

    private static let uses: [(String, LocalizedStringResource)] = [
        ("speaker.wave.2", "按键声音和振动"),
        ("book.closed", "共享词典与学习"),
        ("lock", "输入内容只在本机处理，不会上传"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("允许完全访问").font(.body)
                Spacer()
                Capsule()
                    .fill(on ? Color.green : Color(uiColor: .systemFill))
                    .frame(width: 51, height: 31)
                    .overlay(alignment: on ? .trailing : .leading) {
                        Circle().fill(.white).shadow(color: .black.opacity(0.18), radius: 2, y: 1).padding(2)
                    }
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16).frame(minHeight: 54)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Self.uses.indices, id: \.self) { index in
                    HStack(spacing: 14) {
                        Image(systemName: Self.uses[index].0)
                            .font(.title3).foregroundStyle(Color.vimeBlue)
                            .frame(width: 28).accessibilityHidden(true)
                        Text(Self.uses[index].1).font(.body).fixedSize(horizontal: false, vertical: true)
                    }
                    .opacity(lit > index ? 1 : 0.35)
                }
            }
            .padding(.horizontal, 4)
        }
        .task(id: reduceMotion) { await play() }
        .onChange(of: granted) { _, now in if now { withAnimation(demoPop) { on = true; lit = Self.uses.count } } }
    }

    private func play() async {
        guard !reduceMotion && !granted else { on = true; lit = Self.uses.count; return }
        guard await waitUnlessCancelled(0.9) else { return }
        withAnimation(demoPop) { on = true }
        for index in Self.uses.indices {
            guard await waitUnlessCancelled(0.12) else { return }
            withAnimation(.spring(response: 0.5, dampingFraction: 1)) { lit = index + 1 }
        }
    }
}

// MARK: - Switch to Vime (3A)

/// The bottom row of the system keyboard: hold the globe key, choose Vime
/// from the menu, and the candidates of a first word appear.
struct GlobeKeyDemo: View {
    /// A first word's candidates in the language the keyboard opens in.
    let candidates: [String]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 0 rest, 1 globe held, 2 menu open, 3 Vime chosen, 4 Vime in use.
    @State private var phase = 0
    /// The card is a share of the screen's height; the menu's rows shrink so
    /// it stays inside on short screens.
    @State private var cardHeight: CGFloat = 186
    private var menuRow: CGFloat { min(30, max(22, (cardHeight - 60 - 14) / 3)) }
    /// The keyboard's own key colours, so the dark picture is not inverted.
    private static let letterKey = Color(uiColor: KeyboardTheme.system.key)
    private static let utilityKey = Color(uiColor: KeyboardTheme.system.utility)

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            VStack(spacing: 0) {
                HStack(spacing: 20) {
                    ForEach(candidates.indices, id: \.self) { index in
                        Text(verbatim: candidates[index])
                            .font(.body.weight(index == 0 ? .semibold : .regular))
                            .foregroundStyle(index == 0 ? Color.vimeBlue : Color.primary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).frame(height: 44)
                .opacity(phase == 4 ? 1 : 0)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Image(systemName: "globe").font(.title3)
                        .frame(width: 44, height: 44)
                        .background(phase == 1 || phase == 2 ? Self.utilityKey : Self.letterKey, in: RoundedRectangle(cornerRadius: 8))
                        .shadow(color: .black.opacity(0.2), radius: 0, y: 1)
                    RoundedRectangle(cornerRadius: 8).fill(Self.letterKey)
                        .frame(height: 44).shadow(color: .black.opacity(0.2), radius: 0, y: 1)
                    RoundedRectangle(cornerRadius: 8).fill(Self.utilityKey).frame(width: 78, height: 44)
                }
                .padding(10)
            }
            menu
                .padding(.leading, 10).padding(.bottom, 60)
                .scaleEffect(phase == 2 || phase == 3 ? 1 : 0.9, anchor: .bottomLeading)
                .opacity(phase == 2 || phase == 3 ? 1 : 0)
        }
        .background(Color(uiColor: KeyboardPalette.background), in: RoundedRectangle(cornerRadius: 22))
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { cardHeight = $0 }
        // A picture of fixed-size keys: the glyphs stop growing at xxxLarge.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityHidden(true)
        .task(id: reduceMotion) { await play() }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { SkeletonBar(width: 96) }.padding(.horizontal, 12).frame(height: menuRow)
            HStack(spacing: 8) {
                SmallVimeMark(color: phase == 3 ? .white : .vimeBlue).frame(width: 18, height: 18)
                Text(verbatim: "Vime").font(.subheadline.weight(.semibold))
                    .foregroundStyle(phase == 3 ? Color.white : Color.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(height: menuRow)
            .background(phase == 3 ? Color.vimeBlue : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            HStack { SkeletonBar(width: 64) }.padding(.horizontal, 12).frame(height: menuRow)
        }
        .padding(5)
        .frame(width: 180)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 13))
        .shadow(color: .black.opacity(0.16), radius: 12, y: 6)
    }

    private func play() async {
        guard !reduceMotion else { phase = 3; return }
        for round in 0..<demoRounds {
            phase = 0
            for (next, wait) in [(1, 0.7), (2, 0.3), (3, 0.6), (4, 0.6)] {
                guard await waitUnlessCancelled(wait) else { return }
                withAnimation(next == 2 ? demoPop : .spring(response: 0.4, dampingFraction: 0.9)) { phase = next }
            }
            if round == demoRounds - 1 { return }
            guard await waitUnlessCancelled(1.8) else { return }
            withAnimation(.easeInOut(duration: 0.25)) { phase = 0 }
        }
    }
}

// MARK: - Shared

/// The plain V, for small places.
struct SmallVimeMark: View {
    var color: Color = .vimeBlue
    var body: some View {
        GeometryReader { proxy in
            let s = proxy.size.width / 100
            Path { p in
                p.move(to: CGPoint(x: 25 * s, y: 35 * s)); p.addLine(to: CGPoint(x: 46 * s, y: 69 * s))
                p.addLine(to: CGPoint(x: 75 * s, y: 28 * s))
                p.move(to: CGPoint(x: 65 * s, y: 69 * s)); p.addLine(to: CGPoint(x: 77 * s, y: 69 * s))
            }
            .stroke(color, style: StrokeStyle(lineWidth: 10.5 * s, lineCap: .round, lineJoin: .round))
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// Sleeps; false once the task is cancelled.
func waitUnlessCancelled(_ seconds: Double) async -> Bool {
    try? await Task.sleep(for: .seconds(seconds))
    return !Task.isCancelled
}
