import SwiftUI

/// First launch, as one stage. The logo draws itself in the middle of the
/// screen and rises to the top, where it stays while the page below walks
/// through the setup: pick the first keyboard's language on a wheel, add the
/// keyboard, allow full access, then type a line. Steps the app can observe
/// move on by themselves. Everything except the wheel's names follows the
/// system language; the wheel only chooses the keyboard's opening language.
struct FirstLaunchView: View {
    enum Page: Int, CaseIterable { case language, add, access, tryIt }

    enum Choice: Int, CaseIterable {
        case japanese, chinese, korean
        /// Each language in its own script, whatever the system language is.
        var name: String { ["日本語", "中文", "한국어"][rawValue] }
        var language: KeyboardInputLanguage { [.japanese, .chinese, .korean][rawValue] }

        /// The system language's own keyboard, else the middle of the wheel.
        static var initial: Choice {
            let code = Bundle.main.preferredLocalizations.first ?? ""
            if code.hasPrefix("ja") { return .japanese }
            if code.hasPrefix("ko") { return .korean }
            return .chinese
        }
    }

    let onFinish: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var page = Page.language
    /// Unbounded, so the wheel turns the short way round and an item that
    /// wraps to the other end gets a fresh identity instead of flying across.
    @State private var position = Choice.initial.rawValue
    @State private var began = Date()
    @State private var introFinished = false
    @State private var progress = KeyboardSetupProgress.load()
    /// Set when the access page sends the user to Settings; coming back moves on.
    @State private var visitedSettings = false
    @State private var text = ""
    @State private var composition = ""
    @State private var focusRequest = 0
    @State private var finishing = false

    private var choice: Choice { Choice(rawValue: Self.mod(position, 3))! }
    private static let pageSpring = Animation.spring(response: 0.55, dampingFraction: 0.86)

    var body: some View {
        ZStack {
            // The stage keeps its proportions when the system keyboard rises.
            // Placed on the whole screen, as the design measures it.
            GeometryReader { proxy in
                let size = proxy.size
                TimelineView(.animation(paused: introFinished)) { context in
                    let t = reduceMotion || introFinished ? Timing.end : context.date.timeIntervalSince(began)
                    stage(size: size, t: t)
                }
            }
            .ignoresSafeArea()
            if page == .add || page == .access { controls.transition(.opacity) }
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .task {
            began = Date()
            guard !reduceMotion else { introFinished = true; return }
            try? await Task.sleep(for: .seconds(Timing.end))
            introFinished = true
        }
        .task {
            // The keyboard runs in another process; what it reports arrives
            // through the App Group while this page stays open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                progress = .load()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            progress = .load()
            if page == .access && visitedSettings { go(to: .tryIt) }
        }
        .onChange(of: progress.added) { _, added in
            guard added, page == .add else { return }
            Task { try? await Task.sleep(for: .seconds(0.7)); if page == .add { go(to: .access) } }
        }
        .onChange(of: progress.fullAccess) { _, ready in
            guard ready, page != .language else { return }
            if page != .tryIt { go(to: .tryIt) }
            finish(after: 1.4)
        }
        .sensoryFeedback(.selection, trigger: position)
        .sensoryFeedback(.success, trigger: progress.added) { old, new in !old && new }
        .sensoryFeedback(.success, trigger: progress.fullAccess) { old, new in !old && new }
        .accessibilityIdentifier("vime.onboarding")
    }

    // MARK: Flow

    private func start() {
        Self.choose(choice.language)
        go(to: progress.fullAccess ? .tryIt : progress.added ? .access : .add)
        if progress.fullAccess { finish(after: 1.4) }
    }

    private func go(to next: Page) {
        withAnimation(Self.pageSpring) { page = next }
        if next == .tryIt { focusRequest += 1 }
    }

    private func finish(after delay: Double) {
        guard !finishing else { return }
        finishing = true
        Task { try? await Task.sleep(for: .seconds(delay)); onFinish() }
    }

    private func openSettings() {
        visitedSettings = true
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }

    /// The chosen language is turned on and becomes the one the keyboard opens in.
    static func choose(_ language: KeyboardInputLanguage, preferences: KeyboardPreferences = KeyboardPreferences()) {
        switch language {
        case .japanese: preferences.japaneseInputEnabled = true
        case .chinese: preferences.chineseInputEnabled = true
        case .korean: preferences.koreanInputEnabled = true
        case .english: break
        }
        preferences.inputLanguage = language
    }

    // MARK: Stage

    /// Proportions of a phone screen; wider screens keep a phone-sized column.
    private func stage(size: CGSize, t: Double) -> some View {
        let width = min(size.width, 430), height = size.height
        let logoWidth = min(width * 0.52, 220)
        let logoHeight = logoWidth * 50 / 60
        // The logo starts centred and settles near the top, smaller.
        let rise = Timing.rise.value(t - Timing.drawn)
        let startTop = (height - logoHeight) / 2, endTop = height * 0.13
        return ZStack(alignment: .top) {
            VimeWelcomeLogo(t: t)
                .frame(width: logoWidth, height: logoHeight)
                .scaleEffect(1 - 0.36 * rise, anchor: .top)
                // The setup pages need the room: the logo steps back a little more.
                .scaleEffect(page == .language ? 1 : 0.62, anchor: .top)
                .offset(y: startTop + (endTop - startTop) * rise)
                .accessibilityHidden(true)
            Group {
                if page == .language {
                    languagePage(width: width, height: height, t: t)
                } else {
                    stepPage(height: height).id(page)
                }
            }
            .transition(.asymmetric(insertion: .offset(x: 60).combined(with: .opacity),
                                    removal: .offset(x: -60).combined(with: .opacity)))
        }
        // Measured from the top of the screen, however tall the page below is.
        .frame(width: width, height: height, alignment: .top)
        .frame(maxWidth: .infinity)
    }

    private func languagePage(width: CGFloat, height: CGFloat, t: Double) -> some View {
        let settled = Timing.settled
        return ZStack(alignment: .top) {
            Text(verbatim: "Vime")
                .font(.system(size: 36, weight: .medium)).tracking(-0.4)
                .appear(Timing.gentle, at: t - settled, rise: 14)
                .offset(y: height * 0.325)
                .accessibilityAddTraits(.isHeader)
            Text("主要用哪种语言？")
                .font(.body).foregroundStyle(.secondary)
                .appear(Timing.gentle, at: t - settled - 0.2, rise: 8)
                .offset(y: height * 0.448)
            wheel
                .frame(width: width - 60, height: Self.rowHeight * 3)
                .appear(Timing.bouncy, at: t - settled - 0.28, rise: 26)
                .offset(y: height * 0.505)
            VStack(spacing: 18) {
                primaryButton("开始", arrow: true, id: "vime.welcome.start", action: start)
                    .appear(Timing.bouncy, at: t - settled - 0.44, rise: 46)
                Text("英文键盘始终可用")
                    .font(.footnote).foregroundStyle(.tertiary)
                    .frame(minHeight: 44)
                    .appear(Timing.gentle, at: t - settled - 0.64, rise: 0)
            }
            .padding(.horizontal, 28)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, max(40, height * 0.045))
        }
        // Nothing to press until the controls are in place.
        .allowsHitTesting(t > settled + 0.3)
    }

    // MARK: Steps

    /// One setup step under the logo: where it is in the three, what to do and how.
    private func stepPage(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                ForEach([Page.add, .access, .tryIt], id: \.self) { step in
                    Capsule()
                        .fill(step.rawValue <= page.rawValue ? Color.vimeBlue : Color(uiColor: .tertiarySystemFill))
                        .frame(width: step == page ? 22 : 7, height: 7)
                }
            }
            .accessibilityHidden(true)
            .padding(.bottom, 4)
            switch page {
            case .add:
                stepTitle("添加键盘", done: progress.added)
                Text(progress.added ? "已检测到 Vime" : "正在等待添加键盘…")
                    .font(.body).foregroundStyle(.secondary)
                pathChip("设置 › 通用 › 键盘 › 添加新键盘 › Vime")
            case .access:
                stepTitle("允许完全访问", done: progress.fullAccess)
                Text("用于按键声音、振动、共享词典与学习。输入内容只在本机处理，不会上传。")
                    .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                pathChip("设置 › 通用 › 键盘 › 键盘 › Vime › 允许完全访问")
            case .tryIt, .language:
                stepTitle("打一句试试", done: progress.fullAccess)
                Text(Self.sample).font(.body).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if progress.reported && !progress.fullAccess {
                    Label("完全访问未开启", systemImage: "exclamationmark.triangle")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.orange)
                }
                ZStack(alignment: .topLeading) {
                    if text.isEmpty && composition.isEmpty {
                        Text("点这里试打").foregroundStyle(.tertiary)
                            .padding(.horizontal, 6).padding(.top, 4).allowsHitTesting(false)
                    }
                    SystemKeyboardEditor(text: $text, composition: $composition, focusRequest: focusRequest)
                        .frame(height: 64)
                }
                .padding(10)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                .accessibilityIdentifier("vime.onboarding.editor")
                // The system keyboard covers the bottom of the screen here, so
                // the page's few actions sit under the field.
                Group {
                    if progress.fullAccess {
                        Label("全部完成，正在打开试打…", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.green)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .transition(.scale(scale: 0.8).combined(with: .opacity))
                    } else {
                        HStack {
                            if progress.reported {
                                Button("打开系统设置", action: openSettings)
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(Color.vimeBlue)
                                    .accessibilityIdentifier("vime.onboarding.primary")
                                Spacer()
                            }
                            Button("先逛逛，稍后再说", action: onFinish)
                                .font(.subheadline).foregroundStyle(.secondary)
                                .accessibilityIdentifier("vime.onboarding.skip")
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .buttonStyle(.plain)
                    }
                }
                .animation(Self.pageSpring, value: progress.fullAccess)
            }
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, height * 0.25)
    }

    private func stepTitle(_ title: LocalizedStringResource, done: Bool) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 30, weight: .medium)).accessibilityAddTraits(.isHeader)
            if done {
                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
                    .accessibilityLabel(Text("已完成"))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.55), value: done)
    }

    private func pathChip(_ path: LocalizedStringResource) -> some View {
        Text(path).font(.footnote.weight(.medium)).foregroundStyle(Color.vimeBlue)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.vimeBlue.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            .fixedSize(horizontal: false, vertical: true)
    }

    /// What to type first, in the language the keyboard opens in.
    private static var sample: LocalizedStringResource {
        switch KeyboardHomeView.openingLanguage() {
        case .chinese: "长按地球键切到 Vime，输入 nihao"
        case .korean: "长按地球键切到 Vime，输入 안녕"
        default: "长按地球键切到 Vime，输入 nihongo"
        }
    }

    /// The step's buttons, above the system keyboard when it is up.
    private var controls: some View {
        VStack(spacing: 10) {
            switch page {
            case .access:
                primaryButton("打开系统设置", arrow: false, id: "vime.onboarding.primary", action: openSettings)
                secondaryButton("继续") { go(to: .tryIt) }
            default:
                primaryButton("打开系统设置", arrow: false, id: "vime.onboarding.primary", action: openSettings)
                secondaryButton("先逛逛，稍后再说", action: onFinish)
                    .accessibilityIdentifier("vime.onboarding.skip")
            }
        }
        .padding(.horizontal, 28).padding(.bottom, 8)
        .frame(maxWidth: 430)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private func primaryButton(_ title: LocalizedStringResource, arrow: Bool, id: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                if arrow { Image(systemName: "arrow.right").accessibilityHidden(true) }
            }
            .font(.headline)
            .foregroundStyle(Color(uiColor: .systemBackground))
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(Color.primary, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func secondaryButton(_ title: LocalizedStringResource, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.plain)
    }

    // MARK: Wheel

    private static let rowHeight: CGFloat = 56

    /// A drum of the three languages: the chosen one faces the user, the
    /// others tilt away above and below. Swipe or tap to turn it.
    private var wheel: some View {
        ZStack {
            VStack(spacing: 0) {
                Divider()
                Spacer()
                Divider()
            }
            .frame(height: Self.rowHeight)
            .padding(.horizontal, 22)
            ForEach(Choice.allCases, id: \.rawValue) { item in
                let relative = item.rawValue - position + 1
                let offset = Self.mod(relative, 3) - 1
                let cycle = Self.floorDiv(relative, 3)
                Text(verbatim: item.name)
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, minHeight: Self.rowHeight)
                    .contentShape(Rectangle())
                    .scaleEffect(offset == 0 ? 1 : 0.8)
                    .rotation3DEffect(.degrees(Double(-offset) * 42), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
                    .offset(y: CGFloat(offset) * Self.rowHeight * 0.95)
                    .opacity(offset == 0 ? 1 : 0.28)
                    .onTapGesture { turn(by: offset) }
                    .id("\(item.rawValue):\(cycle)")
                    .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 8).onEnded { drag in
            let dy = drag.translation.height
            if abs(dy) > 12 { turn(by: dy < 0 ? 1 : -1) }
        })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("主要用哪种语言？"))
        .accessibilityValue(Text(verbatim: choice.name))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: turn(by: 1)
            case .decrement: turn(by: -1)
            @unknown default: break
            }
        }
        .accessibilityIdentifier("vime.welcome.language")
    }

    private func turn(by step: Int) {
        guard step != 0 else { return }
        withAnimation(.spring(response: 0.6, dampingFraction: 0.88)) { position += step }
    }

    private static func mod(_ value: Int, _ base: Int) -> Int { ((value % base) + base) % base }
    private static func floorDiv(_ value: Int, _ base: Int) -> Int { (value - mod(value, base)) / base }
}

// MARK: - Timing

/// A damped spring from 0 to 1, as SwiftUI's response and damping describe it.
struct WelcomeSpring {
    let response: Double
    let damping: Double

    private func raw(_ t: Double) -> Double {
        let w = 2 * .pi / response
        if damping < 1 {
            let wd = w * (1 - damping * damping).squareRoot()
            return 1 - exp(-damping * w * t) * (cos(wd * t) + damping * w / wd * sin(wd * t))
        }
        return 1 - exp(-w * t) * (1 + w * t)
    }

    func value(_ t: Double) -> Double {
        guard t > 0 else { return 0 }
        return t < settle ? raw(t) : 1
    }

    /// When the value stays within 0.002 of 1.
    var settle: Double {
        var last = 0.0, t = 0.0
        while t < 6 {
            if abs(raw(t) - 1) > 0.002 { last = t + 0.005 }
            t += 0.005
        }
        return last
    }

    /// The time the value first reaches `fraction`.
    func time(reaching fraction: Double) -> Double {
        var t = 0.0
        while t < 6 && raw(t) < fraction { t += 0.005 }
        return t
    }
}

private enum Timing {
    static let bouncy = WelcomeSpring(response: 0.55, damping: 0.72)
    static let gentle = WelcomeSpring(response: 0.5, damping: 1)
    static let pop = WelcomeSpring(response: 0.35, damping: 0.55)
    /// The rise: critically damped, about 1.7 s.
    static let rise = WelcomeSpring(response: 1.15, damping: 1)
    static let strokeDelay = 0.26, strokeDuration = 0.76
    static let barDelay = 0.98
    static let sweepDuration = 1.25
    /// The V is drawn, the bar popped and the colours settled on blue; the
    /// logo rises straight away.
    static let drawn = max(strokeDelay + strokeDuration, strokeDelay + sweepDuration)
    /// The rest follows once the logo is most of the way up.
    static let settled = drawn + rise.time(reaching: 0.8)
    static let end = max(drawn + rise.settle, settled + 0.64 + gentle.settle, settled + 0.44 + bouncy.settle) + 0.05
}

private extension View {
    /// Fades in while sliding up `rise` points on `spring`, `t` seconds after its start.
    func appear(_ spring: WelcomeSpring, at t: Double, rise: CGFloat) -> some View {
        let value = spring.value(t)
        return opacity(min(1, max(0, value))).offset(y: rise * (1 - value))
    }
}

// MARK: - Logo

/// The Vime V drawn with a band of colours sweeping across it that settles on
/// brand blue, then the cursor bar popping in.
struct VimeWelcomeLogo: View {
    let t: Double

    private static let sweep: [Color] = VimeCorrectionMarkView.sweep.map { Color(uiColor: $0) }
    private static let blue = Color(uiColor: UIColor(cgColor: VimeLogo.blue))
    private static let stroke = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.65, y: 0), endControlPoint: UnitPoint(x: 0.35, y: 1))

    var body: some View {
        let appear = Timing.bouncy.value(t)
        let drawn = Self.stroke.value(at: min(1, max(0, (t - Timing.strokeDelay) / Timing.strokeDuration)))
        let bar = Timing.pop.value(t - Timing.barDelay)
        let sweep = min(1, max(0, (t - Timing.strokeDelay) / Timing.sweepDuration))
        GeometryReader { proxy in
            // Room around the 60 × 50 box for the round caps and the bar's overshoot.
            let unit = proxy.size.width / 60, pad = 8 * unit
            canvas(unit: unit, pad: pad, appear: appear, drawn: drawn, bar: bar, sweep: sweep)
                .frame(width: proxy.size.width + pad * 2, height: proxy.size.height + pad * 2)
                .offset(x: -pad, y: -pad)
        }
        .scaleEffect(0.82 + 0.18 * appear)
        .opacity(min(1, max(0, appear)))
    }

    private func canvas(unit: CGFloat, pad: CGFloat, appear: Double, drawn: Double, bar: Double, sweep: Double) -> some View {
        Canvas { context, _ in
            // The logo's 60 × 50 box of the shared 100-unit geometry, from (21, 23.5).
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: (x - 21) * unit + pad, y: (y - 23.5) * unit + pad) }
            var v = Path()
            v.move(to: point(25, 35)); v.addLine(to: point(46, 69)); v.addLine(to: point(75, 28))
            // A 400-unit band slides 330 units left, ending on its blue tail.
            let shift = 330 * sweep
            let gradient = Gradient(stops: [
                .init(color: Self.sweep[0], location: 0), .init(color: Self.sweep[1], location: 0.15),
                .init(color: Self.sweep[2], location: 0.3), .init(color: Self.sweep[3], location: 0.42),
                .init(color: Self.sweep[4], location: 0.54), .init(color: Self.blue, location: 0.68),
                .init(color: Self.blue, location: 1),
            ])
            if drawn > 0 {
                context.stroke(v.trimmedPath(from: 0, to: drawn),
                               with: .linearGradient(gradient, startPoint: point(-shift, 0), endPoint: point(400 - shift, 0)),
                               style: StrokeStyle(lineWidth: 10.5 * unit, lineCap: .round, lineJoin: .round))
            }
            if bar > 0 {
                // The bar grows from its centre, its width with it.
                let centre = point(71, 69), half = 6 * unit * bar
                var cursor = Path()
                cursor.move(to: CGPoint(x: centre.x - half, y: centre.y))
                cursor.addLine(to: CGPoint(x: centre.x + half, y: centre.y))
                var layer = context
                layer.opacity = min(1, bar)
                layer.stroke(cursor, with: .color(Self.blue),
                             style: StrokeStyle(lineWidth: 10.5 * unit * bar, lineCap: .round))
            }
        }
    }
}

#Preview {
    FirstLaunchView {}
}
