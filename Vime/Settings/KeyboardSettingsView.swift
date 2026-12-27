import VimeCore
import SwiftUI

/// Settings home: the keyboard's reported status, then destinations as tiles.
struct KeyboardSettingsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var summary: KeyboardSettingsSummary
    @State private var counts: KeyboardSettingsCounts
    @State private var refresh = 0
    /// Fixed values for rendering tests; the live page reloads on appear.
    private let fixed: Bool

    init(summary: KeyboardSettingsSummary? = nil, counts: KeyboardSettingsCounts? = nil) {
        _summary = State(initialValue: summary ?? .load())
        _counts = State(initialValue: counts ?? KeyboardSettingsCounts())
        fixed = summary != nil
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: typeSize.isAccessibilitySize ? 1 : 2)
    }

    var body: some View {
        AppDashboardPage {
            KeyboardStatusCard(summary: summary, counts: counts)
            SettingsQuickToggles { reload() }
            VStack(alignment: .leading, spacing: 10) {
                AppSectionTitle("更多设置")
                LazyVGrid(columns: columns, spacing: 12) {
                    SettingsTile(title: "输入法", detail: summary.inputMethodsDetail,
                                 icon: .symbol("globe"), tint: .cyan, id: "vime.settings.inputMethods") { KeyboardInputMethodsView() }
                    SettingsTile(title: "转换与联想", detail: summary.suggestions ? String(localized: "下一词联想 开") : String(localized: "下一词联想 关"),
                                 icon: .glyph(summary.inputGlyph), tint: .blue, id: "vime.settings.input") { KeyboardInputSettingsView() }
                    SettingsTile(title: "词库", detail: String(localized: "添加、导入和学到的词"),
                                 icon: .symbol("character.book.closed"), tint: .orange, id: "vime.settings.dictionary") { KeyboardWordLibraryView() }
                    SettingsTile(title: "手感与布局", detail: summary.feelDetail,
                                 icon: .symbol("keyboard"), tint: .teal, id: "vime.settings.feedback") { KeyboardFeedbackSettingsView() }
                    SettingsTile(title: "符号与括号", detail: summary.symbolDetail,
                                 icon: .symbol("number"), tint: .indigo, id: "vime.settings.symbols") { KeyboardNumberSymbolsView() }
                    SettingsTile(title: "剪贴板", detail: summary.clipboard ? String(localized: "自动读取已开启") : String(localized: "自动读取已关闭"),
                                 icon: .symbol("doc.on.clipboard"), tint: .gray, id: "vime.settings.clipboard") { KeyboardClipboardSettingsView() }
                }
            }
            AppSettingsActionGroup {
                NavigationLink { KeyboardDataPrivacyView() } label: { SettingsListRow(title: "学习与隐私") }
                    .accessibilityIdentifier("vime.settings.privacy")
                Divider().padding(.leading, 16)
                NavigationLink { KeyboardSetupGuide() } label: { SettingsListRow(title: "启用指南") }
                    .accessibilityIdentifier("vime.settings.setup")
                Divider().padding(.leading, 16)
                NavigationLink { TipJarView() } label: { SettingsListRow(title: "赞助开发") }
                    .accessibilityIdentifier("vime.settings.tips")
                Divider().padding(.leading, 16)
#if DEBUG
                // Developer test host; App Store builds use the home typing tab instead.
                NavigationLink { KeyboardExtensionTestView() } label: { SettingsListRow(title: "问题诊断") }
                    .accessibilityIdentifier("vime.settings.diagnostics")
                Divider().padding(.leading, 16)
                NavigationLink { PersonalizationStatsView() } label: { SettingsListRow(title: "个性化统计") }
                    .accessibilityIdentifier("vime.settings.activeStatistics")
                Divider().padding(.leading, 16)
#endif
                NavigationLink { AboutVimeView() } label: { SettingsListRow(title: "关于 Vime", value: summary.appVersion) }
                    .accessibilityIdentifier("vime.settings.about")
            }
        }
        .navigationTitle("设置")
        .onAppear { reload() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { reload() } }
        .task(id: refresh) {
            guard !fixed else { return }
            let next = await KeyboardSettingsCounts.load()
            guard !Task.isCancelled else { return }
            counts = next
        }
        .task {
            // The keyboard may first report while this page is open.
            while !fixed && !Task.isCancelled && summary.status?.fullAccess != true {
                try? await Task.sleep(for: .seconds(1))
                summary = .load()
            }
        }
    }

    /// Returning from a sub-page or from iOS Settings may change any value.
    private func reload() {
        guard !fixed else { return }
        summary = .load()
        refresh += 1
    }
}

/// Values shown on the home page. Each read is a UserDefaults lookup.
struct KeyboardSettingsSummary: Equatable {
    var status: KeyboardExtensionStatus?
    var ranking: CandidateRankingMode
    var suggestions: Bool
    var hapticIntensity: Double
    var nineKeyNumbers: Bool
    var autoPairBrackets: Bool
    var symbolCount: Int
    var clipboard: Bool
    var appVersion: String
    /// Listed in iOS's added keyboards; it may not have run since.
    var added = false
    var japanese = true
    var kanaLayout = false
    var chinese = true
    var korean = false
    var koreanTenKey = false
    var chineseModel = true
    var chineseLayout = ChineseKeyboardLayout.fullPinyin

    static func load(preferences: KeyboardPreferences = KeyboardPreferences(),
                     status: KeyboardExtensionStatus? = KeyboardExtensionStatus.load()) -> Self {
        Self(status: status, ranking: preferences.candidateRanking, suggestions: preferences.phraseSuggestions,
             hapticIntensity: preferences.hapticIntensity, nineKeyNumbers: preferences.nineKeyNumbers,
             autoPairBrackets: preferences.autoPairBrackets, symbolCount: preferences.numberSymbols.count,
             clipboard: preferences.clipboardSuggestions,
             appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0",
             added: KeyboardSetupProgress.load(status: status).added,
             japanese: preferences.japaneseInputEnabled, kanaLayout: preferences.kanaLayout,
             chinese: preferences.chineseInputEnabled && RimeEngine.bundledData != nil,
             korean: preferences.koreanInputEnabled, koreanTenKey: preferences.koreanTenKey,
             chineseModel: preferences.chineseLanguageModel, chineseLayout: preferences.chineseLayout)
    }

    var feelDetail: String {
        let level = HapticIntensity.levels.first { abs($0.value - hapticIntensity) < 1e-7 }?.title
            ?? "\(Int((hapticIntensity * 100).rounded()))%"
        let haptic = hapticIntensity == 0 ? String(localized: "振动关") : String(localized: "振动\(level)")
        let layout = nineKeyNumbers ? String(localized: "九宫格") : String(localized: "全键盘")
        return String(localized: "\(haptic) · \(layout)")
    }
    var symbolDetail: String {
        autoPairBrackets ? String(localized: "\(symbolCount) 个常用 · 自动配对开")
            : String(localized: "\(symbolCount) 个常用 · 自动配对关")
    }

    /// The 转换与联想 tile's glyph: the first language the keyboard has.
    var inputGlyph: String { japanese ? "あ" : chinese ? "中" : "한" }

    /// Ranking stat on the status card.
    var rankingValue: String {
        // One switch covers Japanese and Chinese; Korean has no model.
        guard (japanese && ranking == .languageModel) || (chinese && chineseModel) else { return String(localized: "词典排序") }
        guard let status else { return String(localized: "待使用") }
        if status.modelPaused { return String(localized: "已暂停") }
        // The model version is diagnostics detail; users only need the state.
        return status.modelShortVersion == nil ? String(localized: "待加载") : String(localized: "已开启")
    }
}

/// File-backed counts, read off the main thread. nil: not available here.
nonisolated struct KeyboardSettingsCounts: Equatable, Sendable {
    /// Words the user added, and imported ones not chosen yet.
    var dictionary: Int?
    var learned: Int?

    static func total(_ sources: Int?...) -> Int? {
        let available = sources.compactMap { $0 }
        return available.isEmpty ? nil : available.reduce(0, +)
    }

    static func load() async -> Self {
        await Task.detached(priority: .userInitiated) {
            let japaneseAdded = try? JapaneseUserDictionaryStore().entries().count
            let chineseAdded = try? ChineseUserDictionaryStore().entries().count
            let requests = KeyboardPreferences().learningResetRequests
            let japanese = JapaneseWordLibraryPage.learnedCount(requests: requests)
            // Rime keeps learned and imported words together; an imported one
            // that was never chosen counts with the added words.
            let store = ChineseLearnedWords.shared()
            let words = try? store.words(resetPending: store.isResetPending(requests))
            let chinese = words.map { $0.count { $0.wasLearned } }
            let imported = words.map { $0.count { !$0.wasLearned } }
            let korean = KoreanPersonalLearningStore.shared.allWords().count
            return Self(dictionary: total(japaneseAdded, chineseAdded, imported),
                        learned: total(japanese, chinese, korean))
        }.value
    }
}

private struct KeyboardStatusCard: View {
    let summary: KeyboardSettingsSummary
    let counts: KeyboardSettingsCounts
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title3) private var iconSize: CGFloat = 44
    @ScaledMetric(relativeTo: .caption) private var stepSize: CGFloat = 20
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let blue = Color.vimeBlue
    private var running: Bool { summary.status?.fullAccess == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let status = summary.status, status.fullAccess {
                header(symbol: nil, title: "键盘运行正常", detail: String(localized: "完全访问已开启 · \(Self.lastSeen(status.lastSeen))"))
                let stats = Group {
                    stat("智能排序", summary.rankingValue, id: "vime.settings.status.ranking") { KeyboardInputSettingsView() }
                    stat("已学习", counts.learned.map { String(localized: "\($0) 个") } ?? "—", id: "vime.settings.status.learned") { KeyboardWordLibraryView(showing: .learned) }
                    stat("添加与导入", counts.dictionary.map { String(localized: "\($0) 条") } ?? "—", id: "vime.settings.status.dictionary") { KeyboardWordLibraryView(showing: .added) }
                }
                if typeSize.isAccessibilitySize { VStack(spacing: 8) { stats } }
                else { HStack(alignment: .top, spacing: 8) { stats } }
            } else {
                if summary.status != nil {
                    header(symbol: "exclamationmark.triangle", title: "完全访问未开启",
                           detail: String(localized: "声音、振动、共享词典与学习需要完全访问"))
                } else if summary.added {
                    // Full access is unknown until the keyboard runs and reports.
                    header(symbol: "keyboard", title: "正在等待完全访问…",
                           detail: String(localized: "在任意输入框切换到 Vime 打一个字"))
                } else {
                    header(symbol: "exclamationmark.triangle", title: "还没检测到键盘",
                           detail: String(localized: "添加 Vime 并开启完全访问后，这里会显示状态"))
                }
                VStack(alignment: .leading, spacing: 8) {
                    step(1, "设置 › 通用 › 键盘 › 添加新键盘 › Vime")
                    step(2, "点 Vime，打开「允许完全访问」")
                    step(3, "在任意输入框切换到 Vime 打一个字")
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                let buttons = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
                buttons {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    } label: {
                        Text("打开系统设置").font(.subheadline.weight(.semibold)).foregroundStyle(blue)
                            .padding(.vertical, 6).frame(maxWidth: .infinity, minHeight: 44).background(.white, in: Capsule())
                    }.accessibilityIdentifier("vime.settings.status.openSettings")
                    NavigationLink { KeyboardSetupGuide() } label: {
                        Text("启用指南").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .padding(.vertical, 6).frame(maxWidth: .infinity, minHeight: 44).background(.white.opacity(0.18), in: Capsule())
                    }.accessibilityIdentifier("vime.settings.status.guide")
                }
                .buttonStyle(.plain)
            }
        }
        .padding(20)
        .foregroundStyle(.white)
        .background(blue, in: RoundedRectangle(cornerRadius: 24))
        // Waiting turns into running in place, and counts roll to their values.
        .animation(reduceMotion ? nil : VimeDesign.Motion.settle, value: running)
        .animation(reduceMotion ? nil : VimeDesign.Motion.settle, value: counts)
        .sensoryFeedback(.success, trigger: running) { old, new in !old && new }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("vime.settings.status")
    }

    private func header(symbol: String?, title: LocalizedStringResource, detail: String) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return layout {
            Group {
                if let symbol { Image(systemName: symbol).font(.title3.weight(.semibold)) }
                else { VimeLogoMark().stroke(.white, style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round)).padding(7) }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .frame(width: min(iconSize, 60), height: min(iconSize, 60))
            .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
            // Running: the tile breathes, a slow glow that says the keyboard is alive.
            .background { if symbol == nil { StatusBreath(cornerRadius: 12) } }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title3.weight(.bold))
                Text(detail).font(.footnote).foregroundStyle(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func stat<Destination: View>(_ title: LocalizedStringResource, _ value: String, id: String,
                                         @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink(destination: destination) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1).minimumScaleFactor(0.75)
                Text(value).font(.subheadline.weight(.semibold)).vimeHeroNumber().foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    private func step(_ number: Int, _ text: LocalizedStringResource) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)").font(.caption.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: min(stepSize, 28), height: min(stepSize, 28)).overlay(Circle().stroke(.white, lineWidth: 1.5))
                .accessibilityHidden(true)
            Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
        }
    }

    static func lastSeen(_ date: Date, now: Date = Date()) -> String {
        if now.timeIntervalSince(date) < 60 { return String(localized: "刚刚使用过") }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "zh-Hans")
        formatter.unitsStyle = .full
        return String(localized: "\(formatter.localizedString(for: date, relativeTo: now))使用过")
    }
}

/// A soft white glow around the status tile that swells and fades every few
/// seconds; still with Reduce Motion.
private struct StatusBreath: View {
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var inhale = false

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(.white.opacity(reduceMotion ? 0 : (inhale ? 0.22 : 0)))
            .padding(inhale ? -5 : 0)
            .blur(radius: 6)
            .allowsHitTesting(false)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) { inhale = true }
            }
    }
}

/// The folded V of the app icon, drawn from the shared logo geometry.
private struct VimeLogoMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height) }
        path.move(to: point(0.25, 0.35)); path.addLine(to: point(0.46, 0.69)); path.addLine(to: point(0.75, 0.28))
        path.move(to: point(0.65, 0.69)); path.addLine(to: point(0.77, 0.69))
        return path
    }
}

/// The switches changed most often, without opening a sub-page.
private struct SettingsQuickToggles: View {
    @AppStorage private var suggestions: Bool
    @AppStorage private var sound: Bool
    @AppStorage private var clipboard: Bool
    @State private var confirmingClipboard = false
    @State private var confirmingDisable = false
    @State private var clearingClipboard = false
    @State private var clearFailed = false
    let onChange: () -> Void

    init(onChange: @escaping () -> Void) {
        let prefs = KeyboardPreferences(), store = prefs.store
        _suggestions = AppStorage(wrappedValue: prefs.phraseSuggestions, "vime.phraseSuggestions", store: store)
        _sound = AppStorage(wrappedValue: prefs.sound, "vime.sound", store: store)
        _clipboard = AppStorage(wrappedValue: prefs.clipboardSuggestions, "vime.clipboardSuggestions", store: store)
        self.onChange = onChange
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AppSectionTitle("常用开关")
            AppSettingsActionGroup {
                toggle("下一词联想", "确认文字后建议接下来的词", symbol: "text.append", isOn: $suggestions,
                       id: "vime.settings.quick.suggestions")
                Divider().padding(.leading, 52)
                toggle("按键声音", "需要允许完全访问", symbol: "speaker.wave.2", isOn: $sound, id: "vime.settings.quick.sound")
                Divider().padding(.leading, 52)
                // A cached or failed pin count cannot authorize deleting history.
                toggle("自动读取剪贴板", "复制的文字出现在候选栏", symbol: "doc.on.clipboard",
                       isOn: Binding(get: { clipboard }, set: { value in
                           if value { confirmingClipboard = true } else { confirmingDisable = true }
                       }), id: "vime.settings.quick.clipboard")
                    .disabled(clearingClipboard)
            }
        }
        .onChange(of: suggestions) { onChange() }
        .onChange(of: sound) { onChange() }
        .onChange(of: clipboard) { onChange() }
        .alert("开启自动读取剪贴板？", isPresented: $confirmingClipboard) {
            Button("取消", role: .cancel) {}
            Button("了解并开启") { clipboard = true }
        } message: {
            Text("键盘显示时会读取你复制的文本，可能包含敏感信息。最近 24 小时的记录和你固定的条目仅保存在本机，不上传；你可以清空历史，关闭功能也会删除全部记录。iOS 仍会单独请求粘贴权限。")
        }
        .confirmationDialog("关闭后将删除全部剪贴板记录", isPresented: $confirmingDisable,
                            titleVisibility: .visible) {
            Button("关闭并删除", role: .destructive) { turnClipboardOff() }
        } message: {
            Text("固定的条目也会删除。")
        }
        .alert("清空失败，请稍后重试", isPresented: $clearFailed) {
            Button("取消", role: .cancel) {}
            Button("重试") { turnClipboardOff() }
        }
    }

    private func turnClipboardOff() {
        clipboard = false
        clearingClipboard = true
        Task {
            defer { clearingClipboard = false }
            do { try await ClipboardHistoryStore().clear(includingReadState: true) }
            catch { clearFailed = true }
        }
    }

    private func toggle(_ title: LocalizedStringResource, _ subtitle: LocalizedStringResource, symbol: String,
                        isOn: Binding<Bool>, id: String) -> some View {
        Toggle(isOn: isOn) { AppSettingsLabel(title: title, subtitle: subtitle, symbol: symbol) }
            .tint(.vimeBlue)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(minHeight: 60)
            .accessibilityIdentifier(id)
    }
}

private struct SettingsTile<Destination: View>: View {
    let title: LocalizedStringResource
    let detail: String
    let icon: AppIconChip.Icon
    let tint: Color
    let id: String
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination) {
            VStack(alignment: .leading, spacing: 14) {
                AppIconChip(icon: icon, tint: tint)
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.callout.weight(.semibold)).foregroundStyle(.primary)
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
            .appCard()
            .contentShape(RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }
}

private struct SettingsListRow: View {
    let title: LocalizedStringResource
    var value: String? = nil
    var body: some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(.primary)
            Spacer(minLength: 8)
            if let value { Text(value).foregroundStyle(.secondary) }
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct KeyboardInputSettingsView: View {
    @AppStorage private var ranking: CandidateRankingMode
    @AppStorage private var suggestions: Bool
    @AppStorage private var fullWidthSpace: Bool
    @AppStorage private var liveConversion: Bool
    @AppStorage private var autoCapitalize: Bool
    @AppStorage private var doubleSpacePeriod: Bool
    @AppStorage private var englishContractions: Bool
    @AppStorage private var englishCompletion: Bool
    @AppStorage private var glideTyping: Bool
    @AppStorage private var japaneseInput: Bool
    @AppStorage private var chineseInput: Bool
    @AppStorage private var koreanInput: Bool
    @AppStorage private var pinyinLookup: Bool
    @AppStorage private var katakanaEnglish: Bool
    @AppStorage private var chineseModel: Bool
    @AppStorage private var fuzzyRetroflex: Bool
    @AppStorage private var fuzzyNasal: Bool
    @AppStorage private var fuzzyInitials: Bool
    @AppStorage private var japanesePunctuation: JapanesePunctuationStyle
    @AppStorage private var radicalLookup: Bool
    @AppStorage(KeyboardPreferences.personalizationSpellingKey, store: KeyboardPreferences().store) private var personalizesSpelling = false
    @AppStorage(KeyboardPreferences.personalizationCorrectionsKey, store: KeyboardPreferences().store) private var personalizesCorrections = false
    @AppStorage(KeyboardPreferences.personalizationSemanticKey, store: KeyboardPreferences().store) private var personalizesSemantic = false
    @AppStorage private var chineseDateFormat: String
    @AppStorage private var chineseTimeFormat: String
    @AppStorage private var chineseLayout: String
    @AppStorage private var koreanEnglish: Bool
    init() {
        let prefs = KeyboardPreferences()
        // The stored choices, not the effective values, which follow the other input method.
        _japaneseInput = AppStorage(wrappedValue: true, "vime.japaneseInputEnabled", store: prefs.store)
        _chineseInput = AppStorage(wrappedValue: prefs.chineseInputEnabled, "vime.chineseInputEnabled", store: prefs.store)
        _koreanInput = AppStorage(wrappedValue: prefs.koreanInputEnabled, "vime.koreanInputEnabled", store: prefs.store)
        _pinyinLookup = AppStorage(wrappedValue: true, "vime.pinyinLookupInJapanese", store: prefs.store)
        _katakanaEnglish = AppStorage(wrappedValue: true, "vime.katakanaEnglish", store: prefs.store)
        _koreanEnglish = AppStorage(wrappedValue: true, "vime.koreanEnglish", store: prefs.store)
        _chineseModel = AppStorage(wrappedValue: prefs.chineseLanguageModel, "vime.chineseLanguageModel", store: prefs.store)
        _fuzzyRetroflex = AppStorage(wrappedValue: false, FuzzyPinyin.retroflex.key, store: prefs.store)
        _fuzzyNasal = AppStorage(wrappedValue: false, FuzzyPinyin.nasal.key, store: prefs.store)
        _fuzzyInitials = AppStorage(wrappedValue: false, FuzzyPinyin.initials.key, store: prefs.store)
        _japanesePunctuation = AppStorage(wrappedValue: prefs.japanesePunctuation, "vime.japanesePunctuation", store: prefs.store)
        _radicalLookup = AppStorage(wrappedValue: prefs.chineseRadicalLookup, "vime.chineseRadicalLookup", store: prefs.store)
        _ranking = AppStorage(wrappedValue: prefs.candidateRanking, "vime.candidateRanking", store: prefs.store)
        _suggestions = AppStorage(wrappedValue: prefs.phraseSuggestions, "vime.phraseSuggestions", store: prefs.store)
        _fullWidthSpace = AppStorage(wrappedValue: prefs.fullWidthSpace, "vime.fullWidthSpace", store: prefs.store)
        _liveConversion = AppStorage(wrappedValue: prefs.liveConversion, "vime.liveConversion", store: prefs.store)
        _autoCapitalize = AppStorage(wrappedValue: prefs.autoCapitalize, "vime.autoCapitalize", store: prefs.store)
        _doubleSpacePeriod = AppStorage(wrappedValue: prefs.doubleSpacePeriod, "vime.doubleSpacePeriod", store: prefs.store)
        _englishContractions = AppStorage(wrappedValue: prefs.englishContractions, "vime.englishContractions", store: prefs.store)
        _englishCompletion = AppStorage(wrappedValue: prefs.englishCompletion, "vime.englishCompletion", store: prefs.store)
        _glideTyping = AppStorage(wrappedValue: prefs.glideTyping, "vime.glideTyping", store: prefs.store)
        _chineseDateFormat = AppStorage(wrappedValue: prefs.chineseDateFormat.rawValue, "vime.chineseDateFormat", store: prefs.store)
        _chineseTimeFormat = AppStorage(wrappedValue: prefs.chineseTimeFormat.rawValue, "vime.chineseTimeFormat", store: prefs.store)
        _chineseLayout = AppStorage(wrappedValue: prefs.chineseLayout.rawValue, "vime.chineseLayout", store: prefs.store)
    }

    /// As KeyboardPreferences reads them: one input method always stays on.
    private var chinese: Bool { chineseInput && RimeEngine.bundledData != nil }
    private var japanese: Bool { japaneseInput || (!chinese && !koreanInput) }
    /// Shape codes and 粤拼 have no pinyin and no model.
    private var isShapeLayout: Bool {
        [ChineseKeyboardLayout.cangjie, .quick, .wubi, .jyutping].contains { $0.rawValue == chineseLayout }
    }
    private var chineseModelApplies: Bool { chinese && !isShapeLayout }

    /// Japanese and Chinese keep a stored value each; one switch sets both.
    private var smartRanking: Binding<Bool> {
        Binding(get: { (japanese && ranking == .languageModel) || (chineseModelApplies && chineseModel) }, set: { value in
            ranking = value ? .languageModel : .engine
            chineseModel = value
            // A model paused by low memory starts again with the switch.
            if value { KeyboardPreferences().requestNeuralRetry() }
        })
    }
    /// Spelling habits, fewer corrections and interests, together.
    private var personalization: Binding<Bool> {
        Binding(get: { personalizesSpelling || personalizesCorrections || personalizesSemantic }, set: { value in
            personalizesSpelling = value
            personalizesCorrections = value
            personalizesSemantic = value
        })
    }

    var body: some View {
        Form {
            Section {
                AppPageHeader(icon: .glyph(japanese ? "あ" : chinese ? "中" : "한"), tint: .blue, title: "转换与联想",
                              detail: "决定候选怎么排、读音怎么变成文字，以及打完一个词后建议什么。学习数据只保存在本机。")
            }
            // Every language follows one order: ranking, reading to text, hints, then space and symbols.
            Section {
                Toggle(isOn: $suggestions) {
                    Text("下一词联想"); Text("确认文字后建议接下来的词")
                }.accessibilityIdentifier("vime.settings.suggestions")
                if japanese || chineseModelApplies {
                    Toggle(isOn: smartRanking) { Text("智能排序"); Text("用本地模型调整候选顺序") }
                        .accessibilityIdentifier("vime.settings.smartRanking")
                }
            } header: { Text("所有语言") }
            if japanese {
                Section {
                    Toggle(isOn: $liveConversion) { Text("实时转换"); Text("边打假名边显示转换结果，回车确认") }
                        .accessibilityIdentifier("vime.settings.liveConversion")
                    Toggle(isOn: $katakanaEnglish) { Text("外来语英文"); Text("片假名候选旁显示英文原词，输入英文也能打出片假名") }
                        .accessibilityIdentifier("vime.settings.katakanaEnglish")
                    if chinese {
                        Toggle(isOn: $pinyinLookup) { Text("用拼音查词"); Text("输入普通话拼音也能找到日语词") }
                            .accessibilityIdentifier("vime.settings.pinyinLookupInJapanese")
                    }
                    LabeledContent {
                        Picker("空格宽度", selection: $fullWidthSpace) {
                            Text("半角").tag(false)
                            Text("全角").tag(true)
                        }
                        .pickerStyle(.segmented).fixedSize()
                        .accessibilityIdentifier("vime.settings.fullWidthSpace")
                    } label: { Text("空格宽度"); Text("Shift + 空格输入另一种") }
                    Picker(selection: $japanesePunctuation) {
                        ForEach(JapanesePunctuationStyle.allCases, id: \.self) { Text(verbatim: $0.rawValue).tag($0) }
                    } label: { Text("句读点"); Text("键盘输入的逗号和句号") }
                    .accessibilityIdentifier("vime.settings.japanesePunctuation")
                } header: { LanguageHeader(glyph: "あ", title: "日语") }
            }
            if chinese {
                Section {
                    if !isShapeLayout {
                        Toggle(isOn: personalization) { Text("个性化"); Text("按你的拼写习惯和兴趣调整候选，需要允许完全访问") }
                            .accessibilityIdentifier("vime.settings.personalization")
                        NavigationLink {
                            FuzzyPinyinSettingsView(retroflex: $fuzzyRetroflex, nasal: $fuzzyNasal, initials: $fuzzyInitials)
                        } label: {
                            LabeledContent {
                                Text(fuzzyCount == 0 ? String(localized: "关闭") : String(localized: "\(fuzzyCount) 项"))
                            } label: { Text("模糊音"); Text("平翘舌、前后鼻音、n/l 等") }
                        }.accessibilityIdentifier("vime.settings.fuzzyPinyin")
                    }
                    if chineseLayout == ChineseKeyboardLayout.fullPinyin.rawValue {
                        Toggle(isOn: $radicalLookup) {
                            Text("u 拆字"); Text("先打 u，再打各部件的拼音查字，如 uwuniao 得到“鹜”")
                        }.accessibilityIdentifier("vime.settings.radicalLookup")
                    }
                    Picker("日期格式", selection: $chineseDateFormat) {
                        Text(verbatim: "2026年11月22日").tag(ChineseSpecialConversions.DateFormat.chinese.rawValue)
                        Text(verbatim: "2026-11-22").tag(ChineseSpecialConversions.DateFormat.hyphen.rawValue)
                        Text(verbatim: "2026/11/22").tag(ChineseSpecialConversions.DateFormat.slash.rawValue)
                    }.accessibilityIdentifier("vime.settings.chineseDateFormat")
                    Picker("时间格式", selection: $chineseTimeFormat) {
                        Text(verbatim: "14:05").tag(ChineseSpecialConversions.TimeFormat.colon.rawValue)
                        Text(verbatim: "14时05分").tag(ChineseSpecialConversions.TimeFormat.chinese.rawValue)
                    }.accessibilityIdentifier("vime.settings.chineseTimeFormat")
                } header: { LanguageHeader(glyph: "中", title: "中文") }
            }
            if koreanInput {
                Section {
                    Toggle(isOn: $koreanEnglish) { Text("韩英混输"); Text("两套式键盘直接打英文单词，候选里会出现英文") }
                        .accessibilityIdentifier("vime.settings.koreanEnglish")
                } header: { LanguageHeader(glyph: "한", title: "韩语") }
            }
            Section {
                Toggle(isOn: $glideTyping) { Text("滑行输入"); Text("英文和中文全拼可划过字母输入，字母键横划不再移动光标") }
                    .accessibilityIdentifier("vime.settings.glideTyping")
            }
            Section {
                Toggle(isOn: $englishCompletion) { Text("单词补全"); Text("点按候选替换当前单词") }
                    .accessibilityIdentifier("vime.settings.englishCompletion")
                Toggle(isOn: $autoCapitalize) { Text("自动大写"); Text("按输入框的要求在句首或词首大写") }
                    .accessibilityIdentifier("vime.settings.autoCapitalize")
                Toggle(isOn: $doubleSpacePeriod) { Text("连按两下空格输入句号"); Text("在单词后输入句号和空格") }
                    .accessibilityIdentifier("vime.settings.doubleSpacePeriod")
                Toggle(isOn: $englishContractions) { Text("自动补上撇号"); Text("按空格时把 dont 改成 don't、i 改成 I；紧接着按删除可撤销") }
                    .accessibilityIdentifier("vime.settings.englishContractions")
            } header: { LanguageHeader(glyph: "A", title: "英文") }
        }
        .appReadableList()
        // Rows that depend on a switch open and close with it.
        .animation(VimeDesign.Motion.settle, value: ranking)
        .animation(VimeDesign.Motion.settle, value: chineseModel)
        .navigationTitle("转换与联想").navigationBarTitleDisplayMode(.inline)
    }

    private var fuzzyCount: Int { [fuzzyRetroflex, fuzzyNasal, fuzzyInitials].filter { $0 }.count }
}

/// A language section's header: its glyph tile and name.
private struct LanguageHeader: View {
    let glyph: String
    let title: LocalizedStringResource
    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: glyph).font(.caption2.weight(.bold)).foregroundStyle(.tint)
                .frame(minWidth: 18, minHeight: 18)
                .background(Color.vimeBlue.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                .accessibilityHidden(true)
            Text(title)
        }
    }
}

/// The three fuzzy pinyin groups, one level below 转换与联想.
private struct FuzzyPinyinSettingsView: View {
    @Binding var retroflex: Bool
    @Binding var nasal: Bool
    @Binding var initials: Bool
    var body: some View {
        Form {
            Section {
                Toggle("平翘舌 z/zh、c/ch、s/sh", isOn: $retroflex)
                    .accessibilityIdentifier("vime.settings.fuzzyRetroflex")
                Toggle("前后鼻音 an/ang、en/eng、in/ing", isOn: $nasal)
                    .accessibilityIdentifier("vime.settings.fuzzyNasal")
                Toggle("声母 n/l、f/h、r/l", isOn: $initials)
                    .accessibilityIdentifier("vime.settings.fuzzyInitials")
            } footer: {
                Text("读音相近也能打出想要的字，例如 zi 也能打出“知”。切换后下次打开键盘时生效。")
            }
        }
        .appReadableList()
        .navigationTitle("模糊音").navigationBarTitleDisplayMode(.inline)
    }
}

struct KeyboardFeedbackSettingsView: View {
    @EnvironmentObject private var router: AppRouter
    @ScaledMetric(relativeTo: .caption) private var scaleHeight = 24.0
    @AppStorage private var sound: Bool
    @AppStorage private var intensity: Double
    @AppStorage private var hapticPreset: HapticPreset
    @AppStorage private var keySound: KeySoundScheme
    @State private var sampler = KeyboardHaptics()
    @AppStorage private var nineKeyNumbers: Bool
    @AppStorage private var japaneseInput: Bool
    @AppStorage private var chineseInput: Bool
    @AppStorage private var koreanInput: Bool
    @AppStorage private var japaneseNumberForms: Bool
    @AppStorage private var previews: Bool
    @AppStorage private var oneHanded: KeyboardOneHandedSide
    @AppStorage private var deleteSwipeSwapped: Bool
    init() {
        let prefs = KeyboardPreferences(), store = prefs.store
        _sound = AppStorage(wrappedValue: prefs.sound, "vime.sound", store: store)
        _intensity = AppStorage(wrappedValue: prefs.hapticIntensity, "vime.hapticIntensity", store: store)
        _hapticPreset = AppStorage(wrappedValue: prefs.hapticPreset, "vime.hapticPreset", store: store)
        _keySound = AppStorage(wrappedValue: prefs.keySound, "vime.keySound", store: store)
        _nineKeyNumbers = AppStorage(wrappedValue: prefs.nineKeyNumbers, "vime.nineKeyNumbers", store: store)
        _japaneseInput = AppStorage(wrappedValue: true, "vime.japaneseInputEnabled", store: store)
        _chineseInput = AppStorage(wrappedValue: prefs.chineseInputEnabled, "vime.chineseInputEnabled", store: store)
        _koreanInput = AppStorage(wrappedValue: prefs.koreanInputEnabled, "vime.koreanInputEnabled", store: store)
        _japaneseNumberForms = AppStorage(wrappedValue: prefs.japaneseNumberForms, "vime.japaneseNumberForms", store: store)
        _previews = AppStorage(wrappedValue: prefs.previews, "vime.previews", store: store)
        _oneHanded = AppStorage(wrappedValue: prefs.oneHanded, "vime.oneHanded", store: store)
        _deleteSwipeSwapped = AppStorage(wrappedValue: prefs.deleteSwipeSwapped, "vime.deleteSwipeSwapped", store: store)
    }
    private static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    /// Japanese is on (it is the fallback when nothing else can be). Korean
    /// alone counts as something else, as on the input methods page.
    private var japanese: Bool { japaneseInput || (!(chineseInput && RimeEngine.bundledData != nil) && !koreanInput) }
    var body: some View {
        Form {
            Section {
                AppPageHeader(icon: .symbol("keyboard"), tint: .teal, title: "手感与布局",
                              detail: "调整按键的声音、振动和键盘布局。声音和振动需要允许完全访问。")
            }
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("按键声音")
                    // nil turns the sound off; the scheme is kept for the quick switches.
                    ChoiceChips(values: [nil] + KeySoundScheme.allCases.map(Optional.some), selection: sound ? keySound : nil,
                                title: { $0?.title ?? String(localized: "关闭") },
                                identifier: { "vime.settings.keySound.\($0?.rawValue ?? "off")" }) { scheme in
                        sound = scheme != nil
                        guard let scheme else { return }
                        keySound = scheme
                        playSoundSample(scheme)
                    }
                }
                .padding(.vertical, 4)
                // iPad has no Taptic Engine.
                if !Self.isPad { VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("振动强度")
                        Spacer()
                        Text(HapticIntensity.description(intensity)).font(.subheadline).foregroundStyle(.tint)
                    }
                    AppHapticSlider(value: $intensity).frame(height: 44)
                    AppHapticScale().frame(height: scaleHeight)
                        .accessibilityHidden(true)
                }.padding(.vertical, 4)
                VStack(alignment: .leading, spacing: 10) {
                    Text("振动风格")
                    ChoiceChips(values: HapticPreset.allCases, selection: hapticPreset, title: \.title,
                                identifier: { "vime.settings.hapticPreset.\($0.rawValue)" }) { preset in
                        hapticPreset = preset
                        playSample(preset)
                    }
                }
                .padding(.vertical, 4)
                .disabled(intensity == 0) }
            } header: { Text("按键反馈") } footer: {
                Text("点按可试听、试振；静音时不播放按键声")
            }
            Section {
                Button { router.present(.height) } label: {
                    HStack {
                        Text("键盘高度").foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                }.accessibilityIdentifier("vime.settings.height")
                // The docked iPad keyboard has a single number page.
                if !Self.isPad {
                    Picker("数字布局", selection: $nineKeyNumbers) {
                        Text("九宫格").tag(true); Text("全键盘").tag(false)
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("删除键滑动")
                    Picker("删除键滑动", selection: $deleteSwipeSwapped) {
                        Text("左滑逐字删").tag(false)
                        Text("上滑逐字删").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("vime.settings.deleteSwipe")
                    DeleteSwipeDemoView(swapped: deleteSwipeSwapped)
                }
                .padding(.vertical, 4)
                Toggle("按键预览", isOn: $previews)
            } header: { Text("布局") } footer: {
                Text("声音、振动和数字布局也可在键盘左上角快速调整\n修改后重新打开键盘即可读取更新")
            }
            if japanese {
                Section {
                    Toggle("数字页转汉字写法", isOn: $japaneseNumberForms)
                        .accessibilityIdentifier("vime.settings.japaneseNumberForms")
                } header: { LanguageHeader(glyph: "あ", title: "日语") } footer: {
                    Text("打开后，数字页输入的数字可以转成一二三、百二十三或壱百弐拾参")
                }
            }
            if UIDevice.current.userInterfaceIdiom == .phone {
                Section {
                    Picker("单手模式", selection: $oneHanded) {
                        Text("关闭").tag(KeyboardOneHandedSide.off)
                        Text("靠左").tag(KeyboardOneHandedSide.left)
                        Text("靠右").tag(KeyboardOneHandedSide.right)
                    }
                    .accessibilityIdentifier("vime.settings.oneHanded")
                } footer: {
                    Text("单手模式仅在竖屏时生效，点按键盘旁的空白条可恢复全宽，也可在键盘左上角快速切换")
                }
            }
        }
        .appReadableList()
        .navigationTitle("手感与布局").navigationBarTitleDisplayMode(.inline)
    }

    /// A few presses as they feel while typing: two letters, then a utility key.
    private func playSample(_ preset: HapticPreset) {
        let sampler = sampler, strength = intensity
        sampler.preset = preset
        sampler.prepare()
        sampler.play(intensity: strength, style: .letter)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { sampler.play(intensity: strength, style: .letter) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { sampler.play(intensity: strength, style: .utility) }
    }

    /// A few presses as they sound while typing.
    private func playSoundSample(_ scheme: KeySoundScheme) {
        let player = KeySoundPlayer.shared
        player.prepare(scheme)
        for delay in [0, 0.14, 0.27, 0.45] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { player.play(scheme) }
        }
    }

}

private struct AppHapticSlider: View {
    @Binding var value: Double
    var body: some View {
        // Native tracking arbitrates with NavigationStack's content-back swipe.
        // The extension's raw-touch slider is specific to the keyboard host.
        Slider(value: $value, in: 0...1, onEditingChanged: { editing in
            if !editing { value = HapticIntensity.snapped(value) }
        })
        .tint(Color(cgColor: VimeLogo.blue))
        .accessibilityLabel("振动强度")
        .accessibilityIdentifier("vime.setting.haptics")
        .accessibilityValue(HapticIntensity.description(value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = HapticIntensity.levels.first { $0.value > value + 1e-6 }?.value ?? 1
            case .decrement: value = HapticIntensity.levels.last { $0.value < value - 1e-6 }?.value ?? 0
            @unknown default: break
            }
        }
    }
}

/// Choices as chips; tapping one picks it (and lets the caller play a sample).
private struct ChoiceChips<Value: Hashable>: View {
    let values: [Value]
    let selection: Value
    let title: (Value) -> String
    let identifier: (Value) -> String
    let choose: (Value) -> Void
    private let columns = [GridItem(.adaptive(minimum: 88), spacing: 8)]
    var body: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(values, id: \.self) { value in
                let selected = value == selection
                Button { choose(value) } label: {
                    Text(title(value))
                        .font(.subheadline.weight(selected ? .semibold : .regular))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .background(selected ? Color(cgColor: VimeLogo.blue) : Color(.tertiarySystemFill),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(identifier(value))
            }
        }
    }
}

private struct AppHapticScale: UIViewRepresentable {
    func makeUIView(context: Context) -> HapticIntensityScale { HapticIntensityScale() }
    func updateUIView(_ view: HapticIntensityScale, context: Context) { view.setNeedsLayout() }
}

struct KeyboardDataPrivacyView: View {
    @State private var confirmLearningReset = false
    @State private var resetting = false
    @State private var resetFailed = false
    @AppStorage private var chineseCompleted: String
    @AppStorage private var resetRequest: String
    @AppStorage private var resetCompleted: String
    init() {
        let store = KeyboardPreferences().store
        _chineseCompleted = AppStorage(wrappedValue: "", "vime.learningReset.completed.rime.Rime", store: store)
        _resetRequest = AppStorage(wrappedValue: "", "vime.learningReset.request", store: store)
        _resetCompleted = AppStorage(wrappedValue: "", "vime.learningReset.completed", store: store)
    }
    static func resetMessage(request: String, japanese: String, chinese: String) -> String {
        if request.isEmpty { return String(localized: "清空后将重新学习输入习惯，导入的词也会清空。你添加的词、剪贴板历史和皮肤会保留。") }
        // Japanese and Chinese acknowledge the same request independently.
        switch (japanese == request, chinese == request) {
        case (true, false): return String(localized: "请打开中文键盘完成清空。")
        case (false, true): return String(localized: "请打开日语键盘完成清空。")
        case (false, false): return String(localized: "清空请求已保存，中文和日语键盘会在各自下次打开时执行。")
        case (true, true): return String(localized: "上次清空已完成。键盘会重新学习输入习惯；你添加的词、剪贴板历史和皮肤保留。")
        }
    }

    var body: some View {
        AppSettingsPage {
            AppSettingsActionGroup {
                AppPageHeader(icon: .symbol("lock.shield"), tint: .blue, title: "学习与隐私",
                              detail: "转换、纠错、排序和联想在设备上完成，不上传输入或剪贴板内容。")
                    .padding(.horizontal, 16).padding(.vertical, 10)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("学习记录").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                AppSettingsActionGroup {
                    Button { confirmLearningReset = true } label: {
                        AppSettingsActionRow(title: "清空全部学习记录", subtitle: "重置所有语言的词语偏好与转换学习", symbol: "arrow.counterclockwise")
                    }.disabled(resetting)
                    .accessibilityIdentifier("vime.privacy.resetLearning")
                }
                Text(Self.resetMessage(request: resetRequest, japanese: resetCompleted, chinese: chineseCompleted))
                    .font(.footnote).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("管理与政策").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                AppSettingsActionGroup {
                    NavigationLink { KeyboardClipboardSettingsView() } label: {
                        AppSettingsActionRow(title: "剪贴板自动读取", subtitle: "管理一天历史、读取开关与系统授权", symbol: "doc.on.clipboard")
                    }.accessibilityIdentifier("vime.privacy.clipboard")
                    Divider().padding(.leading, 52)
                    NavigationLink { KeyboardSettingsBackupView() } label: {
                        AppSettingsActionRow(title: "设置备份", subtitle: "把设置和词库导出成一个文件，换机后恢复", symbol: "externaldrive")
                    }.accessibilityIdentifier("vime.privacy.backup")
                    Divider().padding(.leading, 52)
                    NavigationLink { PrivacyPolicyView() } label: {
                        AppSettingsActionRow(title: "隐私政策", subtitle: "阅读完整的信息处理与权限说明", symbol: "doc.text")
                    }.accessibilityIdentifier("vime.privacy.policy")
                }
            }

            DisclosureGroup("本地数据说明") {
                VStack(alignment: .leading, spacing: 24) {
                    AppInformationSection("输入与学习") {
                        Text("确认的词语、读音和使用情况用于本地学习，帮助调整候选。关闭智能排序或下一词联想会保留已有学习数据。")
                    }
                    AppInformationSection("存储与备份") {
                        Text("App 与键盘在本机共享设置、皮肤、字体、词库和学习文件。系统备份可能包含这些数据，恢复备份时也可能恢复。普通剪贴板记录保留 24 小时，固定的条目不会过期。两者均不备份。")
                    }
                    AppInformationSection("管理与删除") {
                        Text("自定义皮肤可在“定制”页编辑、导出和删除，自定义字体也可在那里删除。每种语言的词可在“设置 › 词库”中分别清空；删除你添加的词不会同时删除已有学习记录。")
                    }
                    AppInformationSection("系统短语与通讯录") {
                        Text("读取系统文本替换和通讯录姓名，只在本机使用；可在“设置 › 词库”中关闭“使用 iOS 文本替换”。")
                    }
                }.padding(.top, 16)
            }
            .font(.subheadline)
        }
        .navigationTitle("学习与隐私").navigationBarTitleDisplayMode(.inline)
        .alert("清空未完成", isPresented: $resetFailed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("部分记录可能已删除，请稍后重试。")
        }
        .confirmationDialog("清空全部学习记录？", isPresented: $confirmLearningReset, titleVisibility: .visible) {
            Button("清空全部学习记录", role: .destructive) {
                resetting = true
                Task {
                    let cleared = await Task.detached(priority: .userInitiated) {
                        let chinese = ChineseLearnedWords.shared()
                        chinese.discardPending()
                        // Inspect only the waiting batches, without copying the active database.
                        guard (try? chinese.words(resetPending: true).isEmpty) == true else { return false }
                        let korean = KoreanPersonalLearningStore.shared
                        korean.clearAllAndPersist()
                        guard korean.allWords().isEmpty else { return false }
                        KeyboardPreferences().learningResetRequests.request()
                        return true
                    }.value
                    resetting = false
                    resetFailed = !cleared
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("下次打开键盘时清空所有语言学到的词和转换学习，导入的词也会一起清空，此操作无法撤销。你添加的词、剪贴板历史和皮肤不会删除。")
        }
    }
}
