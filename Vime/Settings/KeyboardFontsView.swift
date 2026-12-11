import CoreText
import SwiftUI

/// The 定制 card's entry to imported fonts, styled like the height row.
struct KeyboardFontRow: View {
    @State private var summary = ""
    var body: some View {
        NavigationLink { KeyboardFontsView() } label: {
            HStack(spacing: 10) {
                Image(systemName: "f.cursive").font(.body.weight(.semibold)).foregroundStyle(.orange)
                    .appListIcon(width: 20)
                Text("字体").foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(summary).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14).frame(minHeight: 48)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("vime.skin.fonts")
        .onAppear {
            let library = KeyboardFontLibrary()
            let names = KeyboardFontRole.allCases.compactMap { role in
                library.selection(for: role).flatMap { KeyboardSystemFont.option($0)?.title ?? library.entry($0)?.displayName }
            }
            summary = names.isEmpty ? String(localized: "标准") : Array(Set(names)).sorted().joined(separator: " · ")
        }
    }
}

/// Import, preview, choose and delete fonts for key labels and candidates.
struct KeyboardFontsView: View {
    @State private var entries: [KeyboardCustomFontEntry] = []
    @State private var keyFont = ""
    @State private var candidateFont = ""
    @State private var importing = false
    @State private var importingFont = false
    @State private var error: String?
    @State private var notice: String?
    @State private var deleting: KeyboardCustomFontEntry?
    @State private var previews: [String: Font] = [:]
    @State private var systemFonts: [KeyboardSystemFont] = []
    private let library = KeyboardFontLibrary()
    private static let sample = "Aa 123 你好 漢字 かなカナ 한글"

    var body: some View {
        Form {
            Section {
                AppPageHeader(icon: .symbol("f.cursive"), tint: .orange, title: "字体",
                              detail: "选用 iOS 自带的字体，或导入 TTF、OTF、TTC 字体，用在按键文字和候选栏上。字体里没有的字会用系统字体显示。")
            }
            Section {
                rolePicker("按键文字", selection: $keyFont, role: .keys, id: "vime.fonts.keys")
                rolePicker("候选栏", selection: $candidateFont, role: .candidates, id: "vime.fonts.candidates")
            } header: { Text("使用位置") } footer: {
                Text("键盘需要“允许完全访问”才能使用这里选的字体，否则使用系统字体。所选字体优先于皮肤自带的字体样式，分享皮肤时不会附带字体。")
            }
            // Import and the user's own fonts sit above the long system list,
            // so the button never needs a scroll to reach.
            Section {
                Button { importing = true } label: { Label("导入字体", systemImage: "plus") }
                    .disabled(importingFont || entries.count >= KeyboardFontLibrary.maximumFonts)
                    .accessibilityIdentifier("vime.fonts.import")
                if importingFont { ProgressView("正在导入") }
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(entry.displayName).font(.headline)
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: Int64(entry.bytes), countStyle: .file))
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                        Text(verbatim: Self.sample).font(previews[entry.id] ?? .title3).lineLimit(1).minimumScaleFactor(0.6)
                        if entry.bytes > KeyboardFontLibrary.warningFileBytes {
                            Label("字体较大，键盘首次显示可能稍慢", systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                    .padding(.vertical, 4)
                    .swipeActions { Button("删除", role: .destructive) { deleting = entry } }
                    .contextMenu { Button("删除", systemImage: "trash", role: .destructive) { deleting = entry } }
                    .accessibilityIdentifier("vime.fonts.entry." + entry.id)
                }
            } header: { Text("已导入") } footer: {
                Text("请只导入你有权使用的字体。单个文件不超过 64 MB，最多 10 个。")
            }
            Section {
                ForEach(systemFonts) { option in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: option.title).font(.headline)
                        Text(verbatim: Self.sample).font(Font(option.font(size: 22))).lineLimit(1).minimumScaleFactor(0.6)
                        switch option.chineseCoverage {
                        case .none: Text("无中文字形，中文用苹方显示").font(.caption).foregroundStyle(.secondary)
                        case .partial: Text("部分中文用苹方显示").font(.caption).foregroundStyle(.secondary)
                        case .full: EmptyView()
                        }
                    }
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("vime.fonts." + option.id)
                }
            } header: { Text("系统字体") }
        }
        .appReadableList()
        .navigationTitle("字体").navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .fileImporter(isPresented: $importing, allowedContentTypes: KeyboardFontLibrary.fileTypes) { result in
            switch result {
            case .success(let url):
                // A CJK font is tens of megabytes, maybe still downloading from
                // iCloud Drive: copy and parse it off the main thread.
                importingFont = true
                Task {
                    let result = await Task.detached(priority: .userInitiated) {
                        Result { try KeyboardFontLibrary().importFont(from: url) }
                    }.value
                    importingFont = false
                    reload()
                    switch result {
                    case .success(let entry) where entry.bytes > KeyboardFontLibrary.warningFileBytes:
                        notice = String(localized: "字体较大，键盘首次显示可能稍慢")
                    case .success: break
                    case .failure(let failure): error = failure.localizedDescription
                    }
                }
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .alert("字体操作失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
        .alert("已导入", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("好", role: .cancel) { notice = nil }
        } message: { Text(notice ?? "") }
        .confirmationDialog("删除这个字体？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let deleting {
                    do { try library.remove(deleting.id) } catch { self.error = error.localizedDescription }
                    reload()
                }
                deleting = nil
            }
        }
    }

    private func rolePicker(_ title: LocalizedStringResource, selection: Binding<String>, role: KeyboardFontRole, id: String) -> some View {
        Picker(selection: Binding(get: { selection.wrappedValue }, set: { value in
            selection.wrappedValue = value
            library.select(value.isEmpty ? nil : value, for: role)
        })) {
            Text("标准").tag("")
            Section("系统字体") { ForEach(systemFonts) { Text(verbatim: $0.title).tag($0.id) } }
            if !entries.isEmpty {
                Section("已导入") { ForEach(entries) { Text(verbatim: $0.displayName).tag($0.id) } }
            }
        } label: { Text(title) }
        .accessibilityIdentifier(id)
    }

    private func reload() {
        entries = library.entries()
        if systemFonts.isEmpty { systemFonts = KeyboardSystemFont.all }
        func current(_ role: KeyboardFontRole) -> String {
            library.selection(for: role).flatMap { KeyboardSystemFont.option($0)?.id ?? library.entry($0)?.id } ?? ""
        }
        keyFont = current(.keys)
        candidateFont = current(.candidates)
        // Previews read each file's first face without registering it.
        for entry in entries where previews[entry.id] == nil {
            guard let url = library.fileURL(entry),
                  let descriptor = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first
            else { continue }
            previews[entry.id] = Font(CTFontCreateWithFontDescriptor(descriptor, 22, nil))
        }
    }
}
