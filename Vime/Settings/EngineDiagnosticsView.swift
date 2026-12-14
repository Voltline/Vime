import MetricKit
import SwiftUI
import UIKit
import VimeCore

/// The engine switch and the diagnostic log testers export and share.
struct EngineDiagnosticsView: View {
    @AppStorage private var nativeEngine: Bool
    @AppStorage private var diagnosticLog: Bool
    @State private var size = 0
    @State private var fileCount = 0
    @State private var preparing = false
    @State private var export: ExportedLog?
    @State private var confirmingClear = false

    init() {
        let prefs = KeyboardPreferences()
        _nativeEngine = AppStorage(wrappedValue: prefs.nativeEngine, "vime.nativeEngine", store: prefs.store)
        _diagnosticLog = AppStorage(wrappedValue: prefs.diagnosticLog, "vime.diagnosticLog", store: prefs.store)
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $nativeEngine) { Text("新输入引擎"); Text("中日韩共用一套本地引擎。学习数据与原引擎分开保存") }
                    .accessibilityIdentifier("vime.settings.nativeEngine")
            } header: { Text("引擎") } footer: { Text("关闭后改用原来的引擎，键盘不会自动切换。") }
            Section {
                Toggle(isOn: $diagnosticLog) { Text("记录诊断日志"); Text("记录耗时、内存和错误，不记录输入的文字。日志只保存在本机，由你手动分享") }
                    .accessibilityIdentifier("vime.settings.diagnosticLog")
                LabeledContent("已保存") {
                    Text("\(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) · \(fileCount) 个文件")
                }
                Button {
                    prepareExport()
                } label: {
                    Text(preparing ? "正在准备…" : "导出日志")
                }
                .disabled(preparing || fileCount == 0)
                .accessibilityIdentifier("vime.settings.diagnosticLog.export")
                Button("清除日志", role: .destructive) { confirmingClear = true }
                    .disabled(fileCount == 0)
            } header: { Text("诊断日志") }
        }
        .appReadableList()
        .navigationTitle("引擎与日志").navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .onChange(of: diagnosticLog) { _, on in
            if on { KeyboardDiagnosticLog.start(.app) } else { KeyboardDiagnosticLog.stop() }
            reload()
        }
        .confirmationDialog("清除所有诊断日志？", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("清除日志", role: .destructive) { KeyboardDiagnosticLog.clear(); reload() }
        }
        .sheet(item: $export) { item in ShareSheet(items: [item.url]) }
    }

    private func reload() {
        let files = KeyboardDiagnosticLog.files()
        fileCount = files.count
        size = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// Zips the whole folder (every process's files and MetricKit reports).
    private func prepareExport() {
        preparing = true
        Task.detached(priority: .userInitiated) {
            let url = ExportedLog.makeArchive()
            await MainActor.run {
                preparing = false
                export = url.map(ExportedLog.init)
                reload()
            }
        }
    }
}

struct ExportedLog: Identifiable {
    let url: URL
    var id: URL { url }

    nonisolated static func makeArchive() -> URL? {
        _ = KeyboardDiagnosticLog.files() // writes what is buffered
        guard let directory = KeyboardDiagnosticLog.directory else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent("Vime-diagnostics-\(formatter.string(from: Date())).zip")
        var result: URL?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: directory, options: .forUploading, error: &error) { zipped in
            try? FileManager.default.removeItem(at: target)
            if (try? FileManager.default.copyItem(at: zipped, to: target)) != nil { result = target }
        }
        return result
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Crash, hang and resource reports the system delivers to the app, kept
/// with the log so an export carries them.
final class DiagnosticMetricsCollector: NSObject, MXMetricManagerSubscriber {
    static let shared = DiagnosticMetricsCollector()

    func start() { MXMetricManager.shared.add(self) }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads { save(payload.jsonRepresentation(), kind: "metrics") }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads { save(payload.jsonRepresentation(), kind: "diagnostics") }
    }

    private func save(_ data: Data, kind: String) {
        guard KeyboardPreferences().diagnosticLog, let directory = KeyboardDiagnosticLog.directory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = "metrickit-\(kind)-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).json"
        try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }
}
