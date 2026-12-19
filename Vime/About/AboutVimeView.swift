import VimeCore
import SwiftUI

struct AboutVimeView: View {
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0" }
    var body: some View {
        AppSettingsPage {
            AppHeaderCard(title: "Vime \(version)", subtitle: "多语言输入法") { AboutLogo() }
            AppCardSection("项目") {
                Link(destination: URL(string: "https://github.com/Voltline/Vime")!) {
                    AppSettingsActionRow(title: "开源项目", subtitle: "在 GitHub 查看源码和反馈问题", symbol: "chevron.left.forwardslash.chevron.right", accessory: "arrow.up.right")
                }
                AppCardDivider(inset: 52)
                NavigationLink { VimeEngineView() } label: {
                    AppSettingsActionRow(title: "Vime Engine", subtitle: "输入引擎与许可", symbol: "gearshape.2")
                }.accessibilityIdentifier("vime.about.engine")
            }
            AppCardSection("隐私与许可") {
                NavigationLink { PrivacyPolicyView() } label: {
                    AppSettingsActionRow(title: "隐私政策", subtitle: "了解本地数据与系统权限", symbol: "lock.shield")
                }
                AppCardDivider(inset: 52)
                NavigationLink { LicenseListView() } label: {
                    AppSettingsActionRow(title: "开源组件与许可", subtitle: "查看组件来源及完整许可", symbol: "doc.text")
                }.accessibilityIdentifier("vime.about.licenses")
            }
            AppCardSection("本地模型", footer: "用于候选排序和下一词联想，在设备上运行。") {
                AppCardRow("Vime 中文模型") { Text(verbatim: "V\(ChineseLanguageModel.configuredVersion.displayVersion)") }
                AppCardDivider()
                AppCardRow("Vime 日文模型") { Text(verbatim: "V\(JapaneseLanguageModelV6.configuredVersion.displayVersion)") }
            }
            if AppBuildInfo.channel != .appStore {
                AppCardSection("构建") {
                    switch AppBuildInfo.channel {
                    case .testFlight:
                        AppCardRow("频道") { ChannelTag(name: "TestFlight", tint: .blue) }
                        AppCardDivider()
                        AppCardRow("构建号") { Text(verbatim: AppBuildInfo.build).monospacedDigit() }
                    case .development, .appStore:
                        AppCardRow("频道") { ChannelTag(name: "dev", tint: .orange) }
                        if let commit = AppBuildInfo.commit {
                            AppCardDivider()
                            AppCardRow("提交") { Text(verbatim: commit).monospaced() }
                        }
                        if let engine = AppBuildInfo.engineRevision {
                            AppCardDivider()
                            AppCardRow("引擎") { Text(verbatim: engine).monospaced() }
                        }
                    }
                }
            }
            if AppBuildInfo.channel == .development && KeyTimingRecorder.available {
                KeyTimingSection()
            }
        }
        .navigationTitle("关于 Vime").navigationBarTitleDisplayMode(.inline)
    }
}

/// Dev builds only: turns on per-key timing in the keyboard (`KeyTimingRecorder`).
private struct KeyTimingSection: View {
    @AppStorage(KeyTimingRecorder.enabledKey, store: KeyboardPreferences().store) private var enabled = false
    var body: some View {
        AppCardSection("诊断", footer: "记录每次按键到候选显示的各段耗时，不记录输入内容。下次打开键盘时生效。") {
            Toggle("按键计时", isOn: $enabled)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .accessibilityIdentifier("vime.about.keyTiming")
        }
    }
}

/// The build's channel as a small tinted label.
private struct ChannelTag: View {
    let name: String
    let tint: Color
    var body: some View {
        Text(verbatim: name).font(.footnote.weight(.medium)).foregroundStyle(tint)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(tint.opacity(0.14), in: Capsule())
    }
}

/// The app icon; a tap redraws the V with the correction mark's colour sweep.
private struct AboutLogo: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var replay: Date?

    var body: some View {
        ZStack {
            Image(uiImage: KeyboardGlyphs.logo(size: 48, appIcon: true)).resizable()
                .opacity(replay == nil ? 1 : 0)
            if let replay {
                TimelineView(.animation) { timeline in
                    // The welcome page's drawing, skipping its fade-in.
                    VimeWelcomeLogo(t: timeline.date.timeIntervalSince(replay) + 0.2)
                        .padding(9)
                }
                .background(.white)
                .transition(.opacity)
            }
        }
        .frame(width: 48, height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture {
            guard !reduceMotion, replay == nil else { return }
            let start = Date()
            replay = start
            Task {
                try? await Task.sleep(for: .seconds(2.2))
                if replay == start { withAnimation(.easeOut(duration: 0.35)) { replay = nil } }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: replay) { old, new in old == nil && new != nil }
        .accessibilityHidden(true)
    }
}

struct LicenseListView: View {
    @State private var catalog: LicenseCatalog?
    @State private var error: String?
    @State private var search = ""
    private let categories = ["转换与分词", "语言与表情数据", "其他依赖", "本项目"]
    private var filtered: [LicenseComponent] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return (catalog?.components ?? []).filter {
            query.isEmpty || ($0.name + " " + $0.localizedUse + " " + $0.license).localizedCaseInsensitiveContains(query)
        }
    }
    var body: some View {
        List {
            if let error { Section {} footer: { Text(error) } }
            ForEach(categories, id: \.self) { category in
                let rows = filtered.filter { $0.category == category }
                if !rows.isEmpty {
                    Section(LicenseComponent.localizedCategory(category)) {
                        ForEach(rows) { component in
                            NavigationLink {
                                LicenseDetailView(component: component)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(component.name)
                                    Text(component.localizedUse).font(.caption).foregroundStyle(.secondary)
                                    Text(component.license).font(.caption2).foregroundStyle(.secondary)
                                }.padding(.vertical, 3)
                            }.accessibilityIdentifier("vime.license." + component.id)
                        }
                    }
                }
            }
            if catalog != nil && filtered.isEmpty {
                Section {} footer: { Text("没有匹配的组件") }
            }
            if catalog != nil {
                Section { NavigationLink("完整许可汇总") { FullLicenseNoticesView() } }
            }
        }
        .appReadableList()
        .navigationTitle("开源组件与许可").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "搜索组件或许可")
        .task { do { catalog = try LicenseCatalog() } catch { self.error = error.localizedDescription } }
    }
}

struct LicenseDetailView: View {
    let component: LicenseComponent
    @State private var notice = ""
    @State private var error: String?
    var body: some View {
        AppSettingsPage {
            AppInformationSection("组件信息") {
                Text(component.localizedUse)
                LabeledContent("许可", value: component.license)
                Text("版权方\n\(component.copyright)")
                if !component.revision.isEmpty { Text("版本 / 修订\n\(component.revision)") }
            }
            if let url = URL(string: component.source) {
                AppSettingsActionGroup {
                    Link(destination: url) {
                        AppSettingsActionRow(title: "查看来源", subtitle: "打开组件的官方来源页面", symbol: "link", accessory: "arrow.up.right")
                    }
                }
            }
            if !component.modified.isEmpty {
                AppInformationSection("补充说明") { Text(component.localizedModified) }
            }
            AppInformationSection("许可原文") {
                Text(error ?? notice).font(.footnote).foregroundStyle(.primary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("vime.license.notice")
            }
        }
        .navigationTitle(component.name).navigationBarTitleDisplayMode(.inline)
        .task {
            do { notice = try LicenseCatalog().notice(for: component) }
            catch { self.error = error.localizedDescription }
        }
    }
}

/// About 250 KB of notices. One `Text` would lay all of it out at once, a
/// view over 100,000 points tall; sections in a lazy stack lay out as they
/// scroll in.
struct FullLicenseNoticesView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var sections: [String] = []
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(sections.indices, id: \.self) { index in
                    Text(sections[index]).font(.footnote).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: AppReadableColumn.centers(sizeClass) ? AppReadableColumn.width : .infinity, alignment: .leading)
            .padding(20).frame(maxWidth: .infinity)
        }
        .navigationTitle("完整许可汇总").navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                guard let url = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt") else { throw LicenseCatalog.ResourceError.missing }
                let catalog = try LicenseCatalog()
                guard let own = catalog.components.first(where: { $0.id == "vime" }) else { throw LicenseCatalog.ResourceError.invalid }
                sections = Self.sections(of: try String(contentsOf: url, encoding: .utf8) + "\n\n" + catalog.notice(for: own))
            } catch { sections = [error.localizedDescription] }
        }
    }

    /// Paragraphs gathered into sections of about `size` UTF-16 units; joined
    /// with blank lines they give the text back.
    static func sections(of text: String, size: Int = 2000) -> [String] {
        var sections: [String] = [], current = "", started = false
        for paragraph in text.components(separatedBy: "\n\n") {
            if started && current.utf16.count + paragraph.utf16.count > size {
                sections.append(current); current = ""; started = false
            }
            current += started ? "\n\n" + paragraph : paragraph
            started = true
        }
        if started { sections.append(current) }
        return sections
    }
}
