@_spi(M8Survey) import VimeCore
import SwiftUI

/// Optional learning for Chinese input, one level below 转换与联想.
struct PersonalizationSettingsView: View {
    @Binding var cache: Bool
    @Binding var spelling: Bool
    @Binding var corrections: Bool
    @Binding var semantic: Bool
    @State private var confirmsClear = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $cache) { Text("扩展搭配记忆"); Text("记住更多常用搭配") }
                    .accessibilityIdentifier("vime.settings.personalization.cache")
                Toggle(isOn: $spelling) { Text("学习简拼与混拼"); Text("按你的拼写习惯多找一些候选，需要开启智能排序") }
                    .accessibilityIdentifier("vime.settings.personalization.spelling")
                Toggle(isOn: $corrections) { Text("减少纠错干扰"); Text("多次跳过同类纠错后，把它从第二位移到第三位") }
                    .accessibilityIdentifier("vime.settings.personalization.corrections")
                Toggle(isOn: $semantic) { Text("按兴趣推荐简拼词"); Text("把可能感兴趣的词放到第五位，前四位不变，需要开启智能排序") }
                    .accessibilityIdentifier("vime.settings.personalization.semantic")
                Button("全部关闭") {
                    cache = false
                    spelling = false
                    corrections = false
                    semantic = false
                }
                .disabled(!cache && !spelling && !corrections && !semantic)
                .accessibilityIdentifier("vime.settings.personalization.allOff")
            } footer: {
                Text("需要允许键盘完全访问。更改在重新打开键盘后生效，关闭后仍保留已有的学习记录。")
            }
            Section {
                NavigationLink("个性化统计") { PersonalizationStatsView() }
                    .accessibilityIdentifier("vime.settings.activeStatistics")
                Button("清除兴趣方向", role: .destructive) { confirmsClear = true }
                    .confirmationDialog("清除兴趣方向？", isPresented: $confirmsClear, titleVisibility: .visible) {
                        Button("清除", role: .destructive) {
                            ChineseInputSession.clearSemanticProfile(in: KeyboardPreferences().store)
                        }
                    } message: { Text("只清除兴趣推荐累计的方向，词库、搭配和其他学习记录不受影响。") }
            }
        }
        .appReadableList()
        .navigationTitle("个性化").navigationBarTitleDisplayMode(.inline)
    }
}

/// Running totals of what the options above did. Numbers only, no text.
struct PersonalizationStatsView: View {
    @Environment(\.scenePhase) private var phase
    @State private var stats: M8TrialMetrics?

    var body: some View {
        List {
            if let stats { sections(stats) } else { Text("暂时无法读取统计，请解锁后下拉重试。") }
        }
        .appReadableList()
        .navigationTitle("个性化统计").navigationBarTitleDisplayMode(.inline)
        .onAppear { refresh() }
        .onChange(of: phase) { _, phase in if phase == .active { refresh() } }
        .refreshable { refresh() }
    }

    @ViewBuilder private func sections(_ s: M8TrialMetrics) -> some View {
        Section {
            LabeledContent("累计保留的输入") {
                Text(s[.kept].formatted()).font(.title2.bold()).monospacedDigit()
            }
            row("其中主动点选", s[.taps])
        } footer: {
            if s[.kept] == 0 {
                Text("暂无记录。打开个性化选项并重新打开键盘，输入一段文字后切走键盘，再回到这里下拉刷新。")
            } else {
                Text("每次完整输入且没有立即删除，记一次。最后一次可能要等切换输入框或关闭键盘后才计入。下拉刷新。")
            }
        }
        Section {
            row("记住的搭配", s[.promotedEntries])
            row("模型参与排序", s[.cacheScored])
            row("搭配影响评分", s[.cacheHit], of: s[.cacheScored])
            row("顺序有变化", s[.changed], of: s[.cacheHit])
            row("首选有变化", s[.leadChanged])
            row("选中的词提前", s[.movedUp])
            row("其中主动点选", s[.tappedUp])
            row("选中的词靠后", s[.movedDown])
            row("选中的词新进入列表", s[.newlyRanked])
        } header: { Text("扩展搭配记忆") } footer: {
            Text("与不使用搭配记忆时的顺序相比，只计算这一轮排序。一次输入可能记住多个搭配。")
        }
        Section {
            row("学习全拼", s[.full])
            row("学习简拼", s[.abbreviated])
            row("学习混拼", s[.mixed])
            row("扩大查找", s[.expanded])
            row("找到额外候选", s[.extraOffered], of: s[.expanded])
            row("选中额外候选", s[.extraChosen], of: s[.extraOffered])
        } header: { Text("学习简拼与混拼") } footer: {
            Text("额外候选可能排在后面，需要滚动才能看到。")
        }
        Section {
            row("纠错排在第二位", s[.correctionSecond])
            row("主动跳过纠错", s[.confirmedSkip])
            row("纠错移到第三位", s[.deferred], of: s[.correctionSecond])
            row("选中前移的原拼候选", s[.choseLiteral])
            row("仍选中后移的纠错", s[.choseDeferred])
        } header: { Text("减少纠错干扰") } footer: {
            Text("同类纠错要在同一次使用中多次跳过才会后移。这里是历次使用的累计次数。")
        }
        Section {
            row("计入兴趣的词", s[.semanticLearned])
            row("符合条件的简拼", s[.semanticTriggered])
            row("找到推荐词", s[.semanticNominated], of: s[.semanticTriggered])
            row("通过模型复核", s[.semanticPassed], of: s[.semanticNominated])
            row("显示在第五位", s[.semanticShown], of: s[.semanticPassed])
            row("选中推荐词", s[.semanticChosen], of: s[.semanticShown])
            row("选中后立即删除", s[.semanticUndone], of: s[.semanticChosen])
        } header: { Text("按兴趣推荐简拼词") } footer: {
            Text("每次按键分别计数。计入 8 个词后开始推荐。只保存兴趣方向，不保存词语。")
        }
        if let data = try? JSONEncoder().encode(s) {
            Section {
                ShareLink(item: String(decoding: data, as: UTF8.self)) { Label("分享统计数字", systemImage: "square.and.arrow.up") }
            } footer: {
                Text("只统计打开的选项，且只在允许学习的输入框中计数。统计只有累计数字，不含按键、候选或前文。关闭选项后数字仍会保留。")
            }
        }
    }

    private func row(_ title: LocalizedStringResource, _ value: Int, of total: Int? = nil) -> some View {
        LabeledContent {
            if let total, total > 0 {
                Text(verbatim: "\(value.formatted()) / \(total.formatted())").monospacedDigit()
            } else {
                Text(value.formatted()).monospacedDigit()
            }
        } label: { Text(title) }
    }

    private func refresh() {
        let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup)
        stats = group.flatMap { try? M8TrialMetrics.read(directory: $0.appendingPathComponent("M8Trial-v1")) }
    }
}
