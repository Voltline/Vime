import VimeCore
import SwiftUI

/// The shared input engine: what it does, what it is built from, and its license.
struct VimeEngineView: View {
    var body: some View {
        AppSettingsPage {
            AppHeaderCard(title: "Vime Engine", subtitle: "Vime 系列的输入引擎") {
                Image("VimeEngineLogo").resizable().scaledToFit().frame(width: 64, height: 64).accessibilityHidden(true)
            }
            AppCardSection("简介") {
                Text("接收按键和输入框上下文，生成预编辑文本、候选词和上屏内容。转换、纠错、排序和学习都在设备上完成。")
                    .font(.subheadline).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
            AppCardSection("组成") {
                AppCardRow("中文转换") { Text(verbatim: "Rime") }
                AppCardDivider()
                AppCardRow("日语转换") { Text(verbatim: "azooKey") }
            }
            AppCardSection("本地模型") {
                ForEach(Array(Self.models.enumerated()), id: \.offset) { index, model in
                    if index > 0 { AppCardDivider() }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: model.name).font(.body.monospaced())
                        Text(model.use).font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            }
            AppCardSection("开源") {
                Link(destination: URL(string: "https://github.com/Voltline/Vime-Engine")!) {
                    AppSettingsActionRow(title: "源代码", subtitle: "在 GitHub 查看引擎源码", symbol: "chevron.left.forwardslash.chevron.right", accessory: "arrow.up.right")
                }
                AppCardDivider(inset: 52)
                NavigationLink { LicenseDetailView(component: Self.license) } label: {
                    AppSettingsActionRow(title: "开源许可", subtitle: "GPL v3 或更高版本，附加例外", symbol: "doc.text")
                }.accessibilityIdentifier("vime.engine.license")
            }
            if let revision = AppBuildInfo.engineRevision {
                AppCardSection("版本") {
                    AppCardRow("引擎版本") { Text(verbatim: revision).monospaced() }
                }
            }
        }
        .navigationTitle(Text(verbatim: "Vime Engine")).navigationBarTitleDisplayMode(.inline)
    }

    /// Standard model names, as published (vimeml-<language>-v<version>-<size>).
    static let models: [(name: String, use: LocalizedStringResource)] = [
        ("vimeml-zh-v\(ChineseLanguageModel.configuredVersion.displayVersion)-20m", "中文候选排序与联想"),
        ("vimeml-ja-v\(JapaneseLanguageModelV6.configuredVersion.displayVersion)-20m", "日语候选排序与联想"),
    ]

    /// Vime-Engine carries the same GPL and App Store permission as the app,
    /// so its notice is Vime's.
    static let license = LicenseComponent(
        id: "vime-engine", name: "Vime Engine", use: "Vime 系列的输入引擎", category: "本项目",
        license: "GPL v3+*", copyright: "Voltline / Vime contributors",
        source: "https://github.com/Voltline/Vime-Engine", revision: AppBuildInfo.engineRevision ?? "",
        modified: "附 App Store 等应用商店分发的额外许可（GPLv3 第 7 条）", noticeFile: "vime")
}
