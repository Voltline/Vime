import SwiftUI

/// Pinned clipboard entries: never expire, order follows the keyboard panel.
struct KeyboardClipboardPinsView: View {
    @State private var entries: [ClipboardHistoryStore.Entry] = []
    @State private var loaded = false
    @State private var failure: String?
    @State private var confirmingClear = false
    @Environment(\.scenePhase) private var scenePhase
    private let history = ClipboardHistoryStore()

    var body: some View {
        List {
            Section {
                Button(role: .destructive) { confirmingClear = true } label: {
                    Label("删除全部固定条目", systemImage: "trash")
                }
                .disabled(entries.isEmpty)
                .accessibilityIdentifier("vime.settings.clipboard.pins.clear")
            }
            Section {
                if entries.isEmpty, loaded {
                    Text("暂无固定的条目").foregroundStyle(.secondary)
                        .accessibilityIdentifier("vime.settings.clipboard.pins.empty")
                }
                ForEach(entries) { entry in
                    Text(String(String.UnicodeScalarView(entry.text.unicodeScalars.prefix(240))))
                        .lineLimit(3)
                        .accessibilityIdentifier("vime.settings.clipboard.pins.item.\(entry.id)")
                }
                .onDelete(perform: delete)
                .onMove(perform: move)
            } header: {
                Text(verbatim: "\(entries.count) / \(ClipboardHistoryStore.maximumPinnedEntries)")
            } footer: {
                Text(failure ?? String(localized: "在键盘的剪贴板历史中点按图钉即可固定。固定的条目不会过期，最多 50 条、合计 1 MB，仅保存在本机。拖动可调整它们在键盘中的顺序；关闭剪贴板功能会删除全部记录。"))
            }
        }
        .navigationTitle("固定的条目").navigationBarTitleDisplayMode(.inline)
        .listStyle(.insetGrouped)
        .appReadableList()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                EditButton().disabled(entries.isEmpty)
                    .accessibilityIdentifier("vime.settings.clipboard.pins.edit")
            }
        }
        .task { await reload() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await reload() } }
        }
        .confirmationDialog("删除全部固定条目？", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("删除全部", role: .destructive) {
                Task { await perform { try await history.clearPinned() } }
            }
        } message: { Text("最近 24 小时的剪贴板历史不受影响。") }
    }

    private func reload() async {
        do {
            entries = try await history.entries().filter(\.isPinned)
            failure = nil
        } catch { failure = String(localized: "历史暂时无法读取，请稍后重试") }
        loaded = true
    }

    private func delete(_ offsets: IndexSet) {
        let ids = offsets.map { entries[$0].id }
        entries.remove(atOffsets: offsets)
        Task { await perform { for id in ids { try await history.remove(id: id) } } }
    }

    private func move(_ source: IndexSet, _ destination: Int) {
        entries.move(fromOffsets: source, toOffset: destination)
        let ids = entries.map(\.id)
        Task { await perform { try await history.reorderPinned(ids) } }
    }

    private func perform(_ change: () async throws -> Void) async {
        do { try await change(); await reload() }
        // Reload first: a successful read clears the message.
        catch { await reload(); failure = String(localized: "操作失败，请重试") }
    }
}
