import SwiftUI
import VimeCore

/// The release notes that ship with the app. Shown once after an update to
/// this version, and any time from 关于 Vime. Nothing is fetched.
nonisolated struct WhatsNew: Sendable {
    struct Item: Identifiable, Sendable {
        let symbol: String
        let title: LocalizedStringResource
        let detail: LocalizedStringResource
        /// Adds a link to 设置 › 转换与联想.
        var opensConversionSettings = false
        var id: String { symbol }
    }

    let version: String
    let items: [Item]
    /// Set for a release whose privacy policy changed (policy section 8.2).
    var policyNote: LocalizedStringResource?

    static let current = WhatsNew(version: "1.7", items: [
        Item(symbol: "text.badge.checkmark", title: "中文候选更准", detail: "更新了中文模型。"),
        Item(symbol: "person", title: "个性化", detail: "按你的拼写习惯和兴趣调整中文候选，默认关闭。", opensConversionSettings: true),
        Item(symbol: "character.book.closed", title: "词库合为一页", detail: "添加、导入和学到的词，都在“设置 › 词库”里管理。"),
    ], policyNote: "隐私政策已更新，补充了个性化等说明。")

    static let seenKey = "vime.whatsNew.seen"

    /// A new user has nothing to compare with, so `isNewUser` only records the
    /// version. 1.7.1 keeps 1.7's notes: people who saw them are left alone.
    /// A release without notes of its own shows none.
    func shouldShow(appVersion: String, isNewUser: Bool, defaults: UserDefaults = .standard) -> Bool {
        guard appVersion == version || appVersion.hasPrefix(version + ".") else { return false }
        if isNewUser { markSeen(defaults: defaults); return false }
        return defaults.string(forKey: Self.seenKey) != version
    }

    func markSeen(defaults: UserDefaults = .standard) { defaults.set(version, forKey: Self.seenKey) }
}

/// A sheet as tall as its content; it scrolls only when that does not fit.
struct WhatsNewView: View {
    var notes = WhatsNew.current
    let openConversionSettings: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var contentHeight: CGFloat = 380
    @State private var footerHeight: CGFloat = 80
    @State private var safeBottom: CGFloat = 0
    @State private var showsPolicy = false
    private static let margin: CGFloat = 24

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 12) {
                        Image(uiImage: KeyboardGlyphs.logo(size: 44, appIcon: true)).resizable()
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .accessibilityHidden(true)
                        Text("Vime \(notes.version) 更新内容").font(.title3.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(notes.items) { row($0) }
                    if let note = notes.policyNote { policy(note) }
                }
                .padding(.horizontal, Self.margin).padding(.top, 32).padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .frame(idealHeight: contentHeight)
            .scrollBounceBehavior(.basedOnSize)
            Button { dismiss() } label: {
                Text("继续使用").font(.headline).frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
            // The same distance to the sheet's edge below as at the sides: the
            // safe area counts toward it instead of adding to it.
            .padding(.horizontal, Self.margin).padding(.top, 12).padding(.bottom, Self.margin - safeBottom)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
            .accessibilityIdentifier("vime.whatsNew.continue")
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { safeBottom = $0 }
        .presentationDetents([.height(contentHeight + footerHeight)])
        .presentationDragIndicator(.visible)
        // Glass would let the buttons behind it show through the text.
        .presentationBackground(Color(uiColor: .secondarySystemGroupedBackground))
        // An iPad sheet takes its height from the content instead of the detent.
        .presentationSizing(.form.fitted(horizontal: false, vertical: true))
        .onAppear { notes.markSeen() }
        .sheet(isPresented: $showsPolicy) {
            NavigationStack {
                PrivacyPolicyView().toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { showsPolicy = false } label: { Image(systemName: "xmark") }
                            .accessibilityLabel(Text("关闭隐私政策"))
                            .accessibilityIdentifier("vime.whatsNew.policy.close")
                    }
                }
            }
        }
    }

    private func row(_ item: WhatsNew.Item) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: item.symbol).font(.title3).foregroundStyle(.tint)
                .frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.headline)
                Text(item.detail).font(.subheadline).foregroundStyle(.secondary)
                if item.opensConversionSettings, KeyboardPreferences().chineseInputEnabled {
                    Button { dismiss(); openConversionSettings() } label: { Text("前往设置") }
                        .font(.subheadline).padding(.top, 2)
                        .accessibilityIdentifier("vime.whatsNew.settings")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func policy(_ note: LocalizedStringResource) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: "lock.shield").foregroundStyle(.tint)
                .frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(note).foregroundStyle(.secondary)
                Button { showsPolicy = true } label: { Text("查看隐私政策") }
                    .accessibilityIdentifier("vime.whatsNew.policy")
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
    }
}
