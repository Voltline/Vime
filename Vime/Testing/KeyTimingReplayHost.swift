import SwiftUI
import UIKit
import VimeCore

#if VIME_DEVICE_BUILD
/// Dev builds only: the host field `KeyTimingReplay` types into. Launched by
/// Scripts/key_timing.py with `--key-timing-replay` after it has copied a
/// request into the App Group. Sets the request's Chinese layout, or Japanese
/// romaji for "romaji", and turns key timing on for the run, then puts the
/// user's settings back.
enum KeyTimingReplayHost {
    static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains("--key-timing-replay") }

    private static var restoreURL: URL? { KeyTimingRecorder.directory?.appendingPathComponent("replay-restore.json") }

    /// Before the keyboard appears: the layout, the input language and timing.
    static func prepare() {
        guard let request = KeyTimingReplay.pendingRequest() else { return }
        let preferences = KeyboardPreferences()
        let store = KeyboardPreferences.sharedStore()
        if let url = restoreURL, !FileManager.default.fileExists(atPath: url.path) {
            let saved: [String: Any] = ["layout": preferences.chineseLayout.rawValue,
                                        "language": preferences.inputLanguage.rawValue,
                                        "kana": preferences.kanaLayout]
            try? JSONSerialization.data(withJSONObject: saved).write(to: url, options: .atomic)
        }
        if request.layout == KeyTimingReplay.romaji {
            preferences.japaneseInputEnabled = true
            preferences.kanaLayout = false
            preferences.inputLanguage = .japanese
        } else {
            if let layout = ChineseKeyboardLayout(rawValue: request.layout) { preferences.chineseLayout = layout }
            preferences.chineseInputEnabled = true
            preferences.inputLanguage = .chinese
        }
        store?.set(true, forKey: KeyTimingRecorder.enabledKey)
    }

    /// After the run: the user's own settings again.
    static func restore() {
        guard let url = restoreURL, let data = try? Data(contentsOf: url),
              let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let preferences = KeyboardPreferences()
        if let raw = saved["layout"] as? String, let layout = ChineseKeyboardLayout(rawValue: raw) {
            preferences.chineseLayout = layout
        }
        if let raw = saved["language"] as? String, let language = KeyboardInputLanguage(rawValue: raw) {
            preferences.inputLanguage = language
        }
        if let kana = saved["kana"] as? Bool { preferences.kanaLayout = kana }
        turnTimingOff()
        try? FileManager.default.removeItem(at: url)
    }

    /// Timing runs only during a replay: an ordinary launch turns off what an
    /// interrupted run, or the switch About once had, left on.
    static func turnTimingOff() {
        KeyboardPreferences.sharedStore()?.removeObject(forKey: KeyTimingRecorder.enabledKey)
    }
}

struct KeyTimingReplayHostView: View {
    @State private var status = "等待键盘回放…"
    private let request = KeyTimingReplay.pendingRequest()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: status).font(.headline)
                .accessibilityIdentifier("vime.keyTiming.status")
            Text(verbatim: "需要把 Vime 设为当前键盘。回放期间不要触碰屏幕。")
                .font(.subheadline).foregroundStyle(.secondary)
            ReplayTextView(text: request?.context ?? "").frame(maxWidth: .infinity, minHeight: 160, maxHeight: 240)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            Spacer()
        }
        .padding(20)
        .task {
            guard let request else { status = "没有回放请求"; return }
            status = "回放 \(request.runID)…"
            while let url = KeyTimingReplay.doneURL(runID: request.runID), !FileManager.default.fileExists(atPath: url.path) {
                try? await Task.sleep(for: .seconds(1))
            }
            KeyTimingReplayHost.restore()
            status = "完成 \(request.runID)"
        }
    }
}

/// A plain text view that asks for the keyboard as soon as it is on screen.
private struct ReplayTextView: UIViewRepresentable {
    let text: String
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.text = text
        view.font = .preferredFont(forTextStyle: .body)
        view.backgroundColor = .clear
        view.accessibilityIdentifier = "vime.keyTiming.editor"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { view.becomeFirstResponder() }
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {}
}
#endif
