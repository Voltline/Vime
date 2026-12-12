import VimeCore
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
    /// Where 试打's editor sits on screen, for the first line to land in.
    var landing: () -> CGRect? = { nil }
    /// Gives the first line to 试打's editor just before this page goes; an
    /// empty line first, as the line sets off, clears the way for it.
    var handOff: (String) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var page = Self.startsOnTryIt ? Page.tryIt : Page.language
    /// Unbounded, so the wheel turns the short way round and an item that
    /// wraps to the other end gets a fresh identity instead of flying across.
    @State private var position = Choice.initial.rawValue
    /// Rows the finger has turned the wheel by, before it lets go.
    @State private var dragRows = 0.0
    @State private var began = Date()
    @State private var introFinished = false
    @State private var progress = Self.loadProgress()
    /// Set when the access page sends the user to Settings; coming back moves on.
    @State private var visitedSettings = false
    @State private var text = ""
    @State private var composition = ""
    @State private var focusRequest = 0
    @State private var dismissRequest = 0
    @State private var finishing = false
    @State private var keyboardUp = false
    /// The try-it editor on screen, where a first line starts its trip.
    @State private var fieldFrame = CGRect.zero
    @State private var screen = CGSize.zero
    @State private var relay: Relay?
    @State private var relaySize = CGSize.zero
    @State private var morph: Morph?
    @State private var ghost: Ghost?
    /// The page's own background and logo; at 0 试打 shows through.
    @State private var veil = 1.0
    @State private var stepFade = 1.0
    @State private var editorHidden = false
    @State private var nod = 0
    @State private var relays = 0

    /// A line on its way from the editor to 试打.
    private struct Relay { var word: String; var point: CGPoint; var scale: CGFloat; var opacity = 1.0 }
    /// Typed text that is not the chosen language, turning into its greeting:
    /// 0 as typed, 1 coloured dots, 2 gathered, 3 the greeting.
    private struct Morph { let glyphs: [String]; let greeting: String; let point: CGPoint; var stage = 0 }
    /// Vime typing the greeting itself after a quiet while.
    private struct Ghost { var shown: String; var marked: Bool }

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
            .opacity(veil)
            if page == .add || page == .access { controls.transition(.opacity) }
            handOffLayer.ignoresSafeArea()
        }
        // The v2 sky; the halo sits where the logo settles.
        .background(VimeSky(halo: UnitPoint(x: 0.5, y: 0.2), fadeStart: 0.62)
            .opacity(veil).ignoresSafeArea())
        .onGeometryChange(for: CGSize.self, of: { $0.frame(in: .global).size }) { screen = $0 }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            withAnimation(Self.pageSpring) { keyboardUp = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(Self.pageSpring) { keyboardUp = false }
        }
        // A finished line moves on by itself; so does a quiet page, after Vime types one.
        .task(id: "typed|\(page.rawValue)|\(composition)|\(text)") { await typed() }
        .task(id: "idle|\(page.rawValue)|\(composition)|\(text)|\(keyboardUp)") { await idle() }
        .sensoryFeedback(.success, trigger: relays)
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
                progress = Self.loadProgress()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            progress = Self.loadProgress()
            if page == .access && visitedSettings { go(to: .tryIt) }
        }
        .onChange(of: progress.added) { _, added in
            guard added, page == .add else { return }
            Task { try? await Task.sleep(for: .seconds(0.7)); if page == .add { go(to: .access) } }
        }
        .onChange(of: progress.fullAccess) { _, ready in
            guard ready, page != .language, page != .tryIt else { return }
            go(to: .tryIt)
        }
        // A tick each time a new language reaches the middle, under the finger or by tap.
        .sensoryFeedback(.selection, trigger: Int((Double(position) - dragRows).rounded()))
        .sensoryFeedback(.success, trigger: progress.added) { old, new in !old && new }
        .sensoryFeedback(.success, trigger: progress.fullAccess) { old, new in !old && new }
        .accessibilityIdentifier("vime.onboarding")
    }

    // MARK: Flow

    private func start() {
        Self.choose(choice.language)
        go(to: progress.fullAccess ? .tryIt : progress.added ? .access : .add)
    }

    /// The try-it page waits for a tap on the editor, so its picture of the
    /// globe key stays in view until then.
    private func go(to next: Page) {
        withAnimation(Self.pageSpring) { page = next }
    }

    /// Skipping: the page fades and 试打 is underneath.
    private func leave() {
        guard !finishing else { return }
        finishing = true
        dismissRequest += 1
        withAnimation(.easeInOut(duration: 0.3)) { veil = 0; stepFade = 0 }
        Task { _ = await waitUnlessCancelled(0.32); onFinish() }
    }

    // MARK: Hand-off

    private struct Greeting { let word: String; let typing: [String]; let candidates: [String] }

    /// What the keyboard says first in the language it opens in, and how it is typed.
    private static func greeting(_ language: KeyboardInputLanguage) -> Greeting {
        switch language {
        case .chinese: Greeting(word: "你好", typing: ["n", "ni", "nih", "niha", "nihao"], candidates: ["你好", "你", "尼好", "拟好"])
        case .korean: Greeting(word: "안녕하세요", typing: ["안", "안녕", "안녕하", "안녕하세", "안녕하세요"], candidates: ["안녕하세요", "안녕", "안녕히"])
        default: Greeting(word: "こんにちは", typing: ["こ", "こん", "こんに", "こんにち", "こんにちは"], candidates: ["こんにちは", "今日は", "こんにちわ"])
        }
    }

    private var openingGreeting: Greeting { Self.greeting(KeyboardHomeView.openingLanguage()) }

    /// Whether the text has a character of the language the keyboard opens in.
    static func isOwnScript(_ text: String, _ language: KeyboardInputLanguage) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            switch language {
            case .chinese: return scalar.properties.isIdeographic
            case .korean: return (0xAC00...0xD7A3).contains(v) || (0x1100...0x11FF).contains(v) || (0x3130...0x318F).contains(v)
            default: return scalar.properties.isIdeographic || (0x3040...0x30FF).contains(v)
            }
        }
    }

    /// The first line of what was typed, short enough to fly.
    static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return String(line.trimmingCharacters(in: .whitespaces).prefix(12))
    }

    /// Where text starts inside the editor.
    private var fieldOrigin: CGPoint { CGPoint(x: fieldFrame.minX + 6, y: fieldFrame.minY + 4) }

    /// A finished line in the chosen language goes as typed, after a short
    /// pause; anything else turns into the greeting after a longer one.
    private func typed() async {
        guard page == .tryIt, relay == nil, morph == nil, !finishing else { return }
        let language = KeyboardHomeView.openingLanguage()
        // Korean keeps the whole word marked until Space, so a pause with
        // Hangul still marked counts as a finished word.
        let held = language == .korean && Self.isOwnScript(composition, .korean)
        guard composition.isEmpty || held else { return }
        let line = Self.firstLine(text + (held ? composition : ""))
        guard !line.isEmpty else { return }
        let own = Self.isOwnScript(line, language)
        guard await waitUnlessCancelled(held ? 1 : own ? 0.6 : 1.6) else { return }
        if own { startRelay(line) } else { startMorph(line, into: openingGreeting.word) }
    }

    /// After 15 quiet seconds Vime types the greeting itself; typing, or
    /// raising the keyboard, stops it and starts the wait again.
    private func idle() async {
        if ghost != nil { withAnimation(.easeOut(duration: 0.2)) { ghost = nil } }
        // VoiceOver users may still be reading the page; they type or skip themselves.
        guard page == .tryIt, text.isEmpty, composition.isEmpty, relay == nil, morph == nil, !finishing, !voiceOver else { return }
        guard await waitUnlessCancelled(15) else { return }
        let greeting = openingGreeting
        withAnimation(.spring(response: 0.5, dampingFraction: 1)) { ghost = Ghost(shown: "", marked: true) }
        guard await waitUnlessCancelled(0.5) else { return }
        for step in greeting.typing {
            guard await waitUnlessCancelled(0.16) else { return }
            ghost?.shown = step
        }
        guard await waitUnlessCancelled(0.35) else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.55)) { ghost = Ghost(shown: greeting.word, marked: false) }
        guard await waitUnlessCancelled(0.45) else { return }
        startRelay(greeting.word)
    }

    private func startMorph(_ line: String, into greeting: String) {
        guard morph == nil, relay == nil else { return }
        // Without motion the greeting simply lands in 试打.
        if reduceMotion { startRelay(greeting); return }
        editorHidden = true
        dismissRequest += 1
        morph = Morph(glyphs: line.map(String.init), greeting: greeting, point: fieldOrigin)
        Task {
            for (stage, wait) in [(1, 0.05), (2, 0.35), (3, 0.3)] {
                _ = await waitUnlessCancelled(wait)
                withAnimation(stage == 3 ? .spring(response: 0.35, dampingFraction: 0.55) : .spring(response: 0.45, dampingFraction: 0.8)) {
                    morph?.stage = stage
                }
            }
            _ = await waitUnlessCancelled(0.5)
            startRelay(greeting)
        }
    }

    /// 4C: the keyboard goes down, the line rises to the middle while the
    /// logo nods, then it settles into 试打's editor as the page fades away.
    private func startRelay(_ word: String) {
        guard relay == nil, !finishing else { return }
        if reduceMotion { fadeInto(word); return }
        finishing = true
        relay = Relay(word: word, point: morph?.point ?? fieldOrigin, scale: 1)
        morph = nil
        ghost = nil
        editorHidden = true
        dismissRequest += 1
        relays += 1
        // 试打 relays out for the chosen language while this page still covers it,
        // so that work is done before anything moves.
        if landing() != nil { handOff("") }
        Task {
            withAnimation(.easeOut(duration: 0.25)) { stepFade = 0 }
            _ = await waitUnlessCancelled(0.05)
            let scale: CGFloat = 1.8
            let middle = CGPoint(x: (screen.width - relaySize.width * scale) / 2, y: screen.height * 0.42 - relaySize.height * scale / 2)
            withAnimation(.spring(response: 0.55, dampingFraction: 0.72)) { relay?.point = middle; relay?.scale = scale }
            _ = await waitUnlessCancelled(0.2)
            nod += 1
            _ = await waitUnlessCancelled(0.75)
            if let target = landing(), target.width > 0 {
                withAnimation(.spring(response: 0.6, dampingFraction: 0.9)) {
                    relay?.point = CGPoint(x: target.minX + 6, y: target.minY + 4); relay?.scale = 1
                }
                withAnimation(.easeInOut(duration: 0.45)) { veil = 0 }
                _ = await waitUnlessCancelled(0.6)
                handOff(word)
                _ = await waitUnlessCancelled(0.05)
            } else {
                withAnimation(.easeInOut(duration: 0.4)) { veil = 0; relay?.opacity = 0 }
                _ = await waitUnlessCancelled(0.45)
            }
            onFinish()
        }
    }

    /// With Reduce Motion: the line is already in 试打's editor as the page fades.
    private func fadeInto(_ word: String) {
        finishing = true
        morph = nil
        ghost = nil
        dismissRequest += 1
        relays += 1
        Task {
            if landing() != nil {
                handOff("")
                _ = await waitUnlessCancelled(0.05)
                handOff(word)
            }
            withAnimation(.easeInOut(duration: 0.35)) { veil = 0; stepFade = 0 }
            _ = await waitUnlessCancelled(0.4)
            onFinish()
        }
    }

    /// The line in flight, the morph and Vime's own typing, over everything.
    private var handOffLayer: some View {
        ZStack(alignment: .topLeading) {
            if let relay {
                Text(verbatim: relay.word).font(.body)
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self, of: { $0.size }) { relaySize = $0 }
                    .scaleEffect(relay.scale, anchor: .topLeading)
                    .offset(x: relay.point.x, y: relay.point.y)
                    .opacity(relay.opacity)
            }
            if let morph { morphView(morph).offset(x: morph.point.x, y: morph.point.y) }
            if let ghost, page == .tryIt { ghostView(ghost) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func morphView(_ morph: Morph) -> some View {
        let colours = VimeCorrectionMarkView.sweep.map { Color(uiColor: $0) }
        let count = morph.glyphs.count
        return ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                ForEach(morph.glyphs.indices, id: \.self) { index in
                    Text(verbatim: morph.glyphs[index]).font(.body)
                        .opacity(morph.stage == 0 ? 1 : 0)
                        .overlay {
                            Circle().fill(colours[index % colours.count]).frame(width: 11, height: 11)
                                .opacity(morph.stage == 1 || morph.stage == 2 ? 1 : 0)
                        }
                        // Gathered: every dot moves most of the way to the middle.
                        .offset(x: morph.stage >= 2 ? (CGFloat(count - 1) / 2 - CGFloat(index)) * 7 : 0)
                        .scaleEffect(morph.stage == 3 ? 0.2 : 1)
                        .animation(.spring(response: 0.45, dampingFraction: 0.75).delay(Double(index) * 0.03), value: morph.stage)
                }
            }
            .fixedSize()
            Text(verbatim: morph.greeting).font(.body).fixedSize()
                .scaleEffect(morph.stage == 3 ? 1 : 0.6, anchor: .leading)
                .opacity(morph.stage == 3 ? 1 : 0)
        }
    }

    private func ghostView(_ ghost: Ghost) -> some View {
        ZStack(alignment: .topLeading) {
            Text(verbatim: ghost.shown).font(.body)
                .foregroundStyle(ghost.marked ? Color.vimeBlue : Color.primary)
                .underline(ghost.marked)
                .fixedSize()
                .offset(x: fieldOrigin.x, y: fieldOrigin.y)
            HStack(spacing: 6) {
                SmallVimeMark().frame(width: 16, height: 16)
                Text("Vime 替你打一句").font(.footnote).foregroundStyle(.secondary)
            }
            .fixedSize()
            .offset(x: fieldFrame.minX, y: fieldFrame.maxY + 22)
        }
        .transition(.opacity)
    }

    /// `-VimeFirstLaunchFresh`, with `-VimeShowFirstLaunch`, walks every step
    /// on a phone that is already set up: nothing counts as done, and the
    /// Settings buttons only move to the next step.
    private static let pretendsFresh = ProcessInfo.processInfo.arguments.contains("-VimeFirstLaunchFresh")
    /// Debug: open on the try-it step, so its idle hand-off can be timed without taps.
    private static let startsOnTryIt = ProcessInfo.processInfo.arguments.contains("-VimeFirstLaunchTryIt")

    private static func loadProgress() -> KeyboardSetupProgress {
        pretendsFresh ? KeyboardSetupProgress(added: false, fullAccess: false) : .load()
    }

    private func openSettings() {
        if Self.pretendsFresh { go(to: page == .add ? .access : .tryIt); return }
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
                // The logo nods as the first line passes under it.
                .keyframeAnimator(initialValue: 0.0, trigger: nod) { content, angle in
                    content.rotationEffect(.degrees(angle), anchor: UnitPoint(x: 0.5, y: 0.8))
                } keyframes: { _ in
                    KeyframeTrack {
                        SpringKeyframe(-12, duration: 0.18)
                        SpringKeyframe(9, duration: 0.2)
                        SpringKeyframe(-3, duration: 0.16)
                        SpringKeyframe(0, duration: 0.22)
                    }
                }
                .offset(y: startTop + (endTop - startTop) * rise)
                .accessibilityHidden(true)
            Group {
                if page == .language {
                    languagePage(width: width, height: height, t: t)
                } else {
                    stepPage(height: height).id(page).opacity(stepFade)
                }
            }
            .transition(reduceMotion ? AnyTransition.opacity : .asymmetric(insertion: .offset(x: 60).combined(with: .opacity),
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
                SettingsDemoCard().frame(height: min(196, height * 0.23))
                pathChip("设置 › 通用 › 键盘 › 添加新键盘 › Vime")
            case .access:
                stepTitle("允许完全访问", done: progress.fullAccess)
                FullAccessDemo(granted: progress.fullAccess)
                pathChip("设置 › 通用 › 键盘 › 键盘 › Vime › 允许完全访问")
            case .tryIt, .language:
                stepTitle("打一句试试", done: progress.fullAccess)
                Text(Self.sample).font(.body).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if progress.reported && !progress.fullAccess {
                    Label("完全访问未开启", systemImage: "exclamationmark.triangle")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.orange)
                }
                // Until the keyboard is up, a picture of switching to Vime.
                // Once the line is on its way the editor stays where it is.
                if !keyboardUp && !editorHidden {
                    GlobeKeyDemo(candidates: openingGreeting.candidates)
                        .frame(height: min(186, height * 0.22))
                        .transition(.scale(scale: 0.92, anchor: .top).combined(with: .opacity))
                }
                ZStack(alignment: .topLeading) {
                    if text.isEmpty && composition.isEmpty && ghost == nil && !editorHidden {
                        Text("点这里试打").foregroundStyle(.tertiary)
                            .padding(.horizontal, 6).padding(.top, 4).allowsHitTesting(false)
                    }
                    SystemKeyboardEditor(text: $text, composition: $composition, focusRequest: focusRequest,
                                         dismissRequest: dismissRequest)
                        .frame(height: 64)
                        .opacity(editorHidden ? 0 : 1)
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { fieldFrame = $0 }
                }
                .padding(10)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                .accessibilityIdentifier("vime.onboarding.editor")
                // The system keyboard covers the bottom of the screen here, so
                // the page's few actions sit under the field.
                HStack {
                    if progress.reported && !progress.fullAccess {
                        Button("打开系统设置", action: openSettings)
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Color.vimeBlue)
                            .accessibilityIdentifier("vime.onboarding.primary")
                        Spacer()
                    }
                    Button("先逛逛，稍后再说", action: leave)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("vime.onboarding.skip")
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .buttonStyle(.plain)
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
                secondaryButton("下一步") { go(to: .tryIt) }
            default:
                primaryButton("打开系统设置", arrow: false, id: "vime.onboarding.primary", action: openSettings)
                secondaryButton("先逛逛，稍后再说", action: leave)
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
    /// others tilt away above and below. It turns under the finger and
    /// springs to the nearest language on release; a tap turns it one step.
    private var wheel: some View {
        let step = Self.rowHeight * 0.95
        return ZStack {
            VStack(spacing: 0) {
                Divider()
                Spacer()
                Divider()
            }
            .frame(height: Self.rowHeight)
            .padding(.horizontal, 22)
            LanguageDrum(phase: Double(position) - dragRows, rowHeight: Self.rowHeight) { turn(by: $0) }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 4)
            .onChanged { drag in dragRows = Double(drag.translation.height / step) }
            .onEnded { drag in
                // A flick carries on to the next language; at most two steps.
                let flung = Double(drag.predictedEndTranslation.height / step)
                let rows = max(-2, min(2, flung.rounded()))
                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                    position -= Int(rows); dragRows = 0
                }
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
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { position += step }
    }

    private static func mod(_ value: Int, _ base: Int) -> Int { ((value % base) + base) % base }
    private static func floorDiv(_ value: Int, _ base: Int) -> Int { (value - mod(value, base)) / base }
}

/// The wheel's rows at a continuous phase, so a drag and the spring after it
/// move them frame by frame. A row past the top or bottom fades out before it
/// wraps round to the other side.
private struct LanguageDrum: View, Animatable {
    var phase: Double
    let rowHeight: CGFloat
    let tap: (Int) -> Void
    var animatableData: Double {
        get { phase }
        set { phase = newValue }
    }
    var body: some View {
        ZStack {
            ForEach(FirstLaunchView.Choice.allCases, id: \.rawValue) { item in
                let raw = Double(item.rawValue) - phase
                let d = raw - 3 * (raw / 3).rounded()
                let near = min(abs(d), 1)
                let edge = max(0, min(1, (1.5 - abs(d)) / 0.5))
                Text(verbatim: item.name)
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, minHeight: rowHeight)
                    .contentShape(Rectangle())
                    .scaleEffect(1 - 0.2 * near)
                    .rotation3DEffect(.degrees(-d * 42), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
                    .offset(y: CGFloat(d) * rowHeight * 0.95)
                    .opacity((1 - 0.72 * near) * edge)
                    .onTapGesture { tap(Int(d.rounded())) }
            }
        }
    }
}

// MARK: - Timing

/// A damped spring from 0 to 1, as SwiftUI's response and damping describe it.
struct WelcomeSpring {
    let response: Double
    let damping: Double
    /// When the value stays within 0.002 of 1. Found once: `value` reads it
    /// on every frame of the intro.
    let settle: Double

    init(response: Double, damping: Double) {
        self.response = response
        self.damping = damping
        var last = 0.0, t = 0.0
        while t < 6 {
            if abs(Self.raw(t, response: response, damping: damping) - 1) > 0.002 { last = t + 0.005 }
            t += 0.005
        }
        settle = last
    }

    private static func raw(_ t: Double, response: Double, damping: Double) -> Double {
        let w = 2 * .pi / response
        if damping < 1 {
            let wd = w * (1 - damping * damping).squareRoot()
            return 1 - exp(-damping * w * t) * (cos(wd * t) + damping * w / wd * sin(wd * t))
        }
        return 1 - exp(-w * t) * (1 + w * t)
    }

    private func raw(_ t: Double) -> Double { Self.raw(t, response: response, damping: damping) }

    func value(_ t: Double) -> Double {
        guard t > 0 else { return 0 }
        return t < settle ? raw(t) : 1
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
