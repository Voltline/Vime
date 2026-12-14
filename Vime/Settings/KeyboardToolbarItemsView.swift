import SwiftUI
import VimeCore

/// The row on the Customize page that opens the toolbar editor.
struct KeyboardToolbarItemsRow: View {
    @State private var customized = false
    var body: some View {
        NavigationLink { KeyboardToolbarItemsView() } label: {
            HStack(spacing: 10) {
                Image(systemName: "menubar.rectangle").font(.body.weight(.semibold)).foregroundStyle(.orange)
                    .appListIcon(width: 20)
                Text("工具栏").foregroundStyle(.primary)
                Spacer(minLength: 8)
                (customized ? Text("已自定义") : Text("标准")).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14).frame(minHeight: 48)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("vime.skin.toolbar")
        .onAppear {
            let preferences = KeyboardPreferences()
            customized = preferences.toolbarItems != KeyboardToolbarItem.defaults || preferences.brandGearBadge
        }
    }
}

/// The buttons at the toolbar's trailing end, their order, and the V's gear.
struct KeyboardToolbarItemsView: View {
    private let preferences: KeyboardPreferences
    /// The buttons other than dismiss, left to right.
    @State private var items: [KeyboardToolbarItem]
    @State private var dismiss: Bool
    @State private var gear: Bool
    @Environment(\.scenePhase) private var scenePhase

    init(preferences: KeyboardPreferences = KeyboardPreferences()) {
        self.preferences = preferences
        let stored = preferences.toolbarItems
        _items = State(initialValue: stored.filter { $0 != .dismiss })
        _dismiss = State(initialValue: stored.contains(.dismiss))
        _gear = State(initialValue: preferences.brandGearBadge)
    }

    private var available: [KeyboardToolbarItem] {
        KeyboardToolbarItem.allCases.filter { $0 != .dismiss && !items.contains($0) }
    }

    var body: some View {
        List {
            Section {
                ToolbarPreview(items: items, dismiss: dismiss, gear: gear)
                    .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            } footer: {
                Text("按钮靠右排列，只在没有候选词时显示。输入、联想或打开面板时，右侧的收起按钮会回来，用于展开候选或返回键盘。")
            }
            Section {
                // The remove button is the row's own: an always-editing List
                // gives rows added later no system delete control.
                ForEach(items, id: \.self) { item in
                    HStack(spacing: 12) {
                        Button {
                            withAnimation { items.removeAll { $0 == item } }
                        } label: {
                            Image(systemName: "minus.circle.fill").font(.title3)
                                .symbolRenderingMode(.palette).foregroundStyle(.white, .red)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text("移除") + Text(item.title))
                        .accessibilityIdentifier("vime.toolbar.remove." + item.rawValue)
                        Label { Text(item.title) } icon: { ToolbarItemIcon(item: item) }
                            .accessibilityIdentifier("vime.toolbar.item." + item.rawValue)
                    }
                }
                .onMove { items.move(fromOffsets: $0, toOffset: $1) }
                if items.isEmpty {
                    Text("没有按钮").foregroundStyle(.secondary)
                }
            } header: { Text("已添加") } footer: {
                Text("拖动调整顺序，点按减号移除。输入模式按钮只在当前语言有简繁或平假名、片假名切换时出现。")
            }
            if !available.isEmpty {
                Section("可添加") {
                    ForEach(available, id: \.self) { item in
                        Button {
                            withAnimation { items.append(item) }
                        } label: {
                            HStack {
                                Label { Text(item.title).foregroundStyle(.primary) } icon: { ToolbarItemIcon(item: item) }
                                Spacer()
                                Image(systemName: "plus.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
                            }
                        }
                        .accessibilityLabel(Text("添加") + Text(item.title))
                        .accessibilityIdentifier("vime.toolbar.add." + item.rawValue)
                    }
                }
            }
            Section {
                Toggle(isOn: $dismiss) {
                    Label { Text("收起键盘按钮") } icon: { ToolbarItemIcon(item: .dismiss) }
                }
                .accessibilityIdentifier("vime.toolbar.dismiss")
            } footer: {
                Text("始终在最右侧。")
            }
            Section {
                Toggle("在 V 上显示齿轮", isOn: $gear)
                    .accessibilityIdentifier("vime.toolbar.gear")
            } footer: {
                Text("给工具栏左侧的 V 加一个小齿轮，表示点按会打开快捷设置。")
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("工具栏").navigationBarTitleDisplayMode(.inline)
        .onChange(of: items) { save() }
        .onChange(of: dismiss) { save() }
        .onChange(of: gear) { _, value in preferences.brandGearBadge = value }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            let stored = preferences.toolbarItems
            items = stored.filter { $0 != .dismiss }
            dismiss = stored.contains(.dismiss)
            gear = preferences.brandGearBadge
        }
    }

    private func save() {
        preferences.toolbarItems = items + (dismiss ? [.dismiss] : [])
    }
}

extension KeyboardToolbarItem {
    var title: LocalizedStringResource {
        switch self {
        case .script: "输入模式"
        case .edit: "文本编辑"
        case .clipboard: "剪贴板历史"
        case .emoji: "表情"
        case .dismiss: "收起键盘"
        }
    }

    var symbolName: String? {
        switch self {
        case .script: nil
        case .edit: "character.cursor.ibeam"
        case .clipboard: "doc.on.clipboard"
        case .emoji: "face.smiling"
        case .dismiss: "chevron.down"
        }
    }
}

private struct ToolbarItemIcon: View {
    let item: KeyboardToolbarItem
    var body: some View {
        if let symbol = item.symbolName {
            Image(systemName: symbol)
        } else {
            Text(verbatim: "简").font(.system(size: 15, weight: .semibold))
        }
    }
}

/// The keyboard's toolbar as it shows with nothing typed.
private struct ToolbarPreview: View {
    let items: [KeyboardToolbarItem]
    let dismiss: Bool
    let gear: Bool
    private let diameter: CGFloat = 34

    var body: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .topTrailing) {
                Image(uiImage: KeyboardGlyphs.logo(size: diameter))
                    .frame(width: diameter, height: diameter)
                if gear {
                    GearBadge()
                        .frame(width: badgeSide, height: badgeSide)
                        .offset(x: badgeSide / 2 - diameter / 2 * (1 - cos(.pi / 4)),
                                y: -(badgeSide / 2 - diameter / 2 * (1 - sin(.pi / 4))))
                }
            }
            Spacer(minLength: 0)
            ForEach(items, id: \.self) { item in circle { ToolbarItemIcon(item: item) } }
            if dismiss { circle { ToolbarItemIcon(item: .dismiss) } }
        }
        .font(.system(size: 15, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Color(uiColor: KeyboardPalette.background), in: RoundedRectangle(cornerRadius: 14))
        .animation(.spring(duration: 0.3), value: items)
        .animation(.spring(duration: 0.3), value: dismiss)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("工具栏预览")
        .accessibilityIdentifier("vime.toolbar.preview")
    }

    private var badgeSide: CGFloat { KeyboardBrandGearBadge.frame(for: CGRect(x: 0, y: 0, width: diameter, height: diameter)).width }

    private func circle<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content().frame(width: diameter, height: diameter)
            .background(Color(uiColor: KeyboardPalette.key), in: Circle())
    }
}

private struct GearBadge: UIViewRepresentable {
    func makeUIView(context: Context) -> KeyboardBrandGearBadge { KeyboardBrandGearBadge() }
    func updateUIView(_ view: KeyboardBrandGearBadge, context: Context) {
        view.ringColor = KeyboardPalette.background
        view.holeColor = KeyboardPalette.background
    }
}
