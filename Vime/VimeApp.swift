@_spi(M8Survey) import VimeCore
//
//  VimeApp.swift
//  Vime
//
//  Created by Voltline on 2026/10/4.
//

import SwiftUI

@main
struct VimeApp: App {
    @UIApplicationDelegateAdaptor(VimeAppDelegate.self) private var appDelegate
#if VIME_DEVICE_BUILD
    private static let surveyExport: UUID? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--m8-export-counts"), i + 1 < args.count else { return nil }
        return UUID(uuidString: args[i + 1])
    }()

    private static func exportCounts(_ request: UUID) -> String {
        guard let group = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup) else {
            return "无法访问观察目录"
        }
        let folder = group.appendingPathComponent("Library/Caches/M8Trial-v1", isDirectory: true)
        do {
            // Survey writes replace the file atomically. Only export known integer fields.
            let counts = try M8TrialMetrics.read(directory: group.appendingPathComponent("M8Trial-v1"))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(counts).write(to: folder.appendingPathComponent(request.uuidString + ".json"),
                                                  options: [.atomic, .completeFileProtection])
            return "已导出观察计数"
        } catch {
            return "未能导出观察计数，请检查键盘完全访问权限和设备解锁状态"
        }
    }
    private let surveyStatus: String?
#endif

    init() {
#if VIME_DEVICE_BUILD
        surveyStatus = Self.surveyExport.map(Self.exportCounts)
        if surveyStatus != nil { return }
#endif
#if VIME_EVAL
        // Eval builds only (Scripts/eval.sh): the status view runs the cases, then exits.
        if ZhEvalRunner.isRequested { return }
#endif
        VimeExtensionAudit.configureFromLaunchArguments()
#if VIME_DEVICE_BUILD
        if KeyTimingReplayHost.isRequested { KeyTimingReplayHost.prepare() }
#endif
        Task { await StorefrontRecorder.record() }
#if DEBUG || VIME_EXTENSION_AUDIT
        // Reproducible settings for opt-in tests of the installed extension.
        // Normal launches never change the user's choices.
        let arguments = ProcessInfo.processInfo.arguments
#if targetEnvironment(simulator)
        let testingDefaults = UserDefaults(suiteName: KeyboardPreferences.appGroup)
        if arguments.contains("--keyboard-extension-test"),
           let index = arguments.firstIndex(of: "--keyboard-extension-test-learning-id"),
           index + 1 < arguments.count, let id = UUID(uuidString: arguments[index + 1]) {
            testingDefaults?.set(id.uuidString, forKey: "VimeExtensionLearningTestID")
        } else { testingDefaults?.removeObject(forKey: "VimeExtensionLearningTestID") }
#endif
        if arguments.contains("--keyboard-extension-test"),
           let index = arguments.firstIndex(of: "--keyboard-extension-test-height"),
           index + 1 < arguments.count, let factor = Double(arguments[index + 1]) {
            KeyboardPreferences().heightFactor = factor
        }
        if arguments.contains("--keyboard-extension-test"),
           let index = arguments.firstIndex(of: "--keyboard-extension-test-ranking"),
           index + 1 < arguments.count,
           let ranking = CandidateRankingMode(rawValue: arguments[index + 1]) {
            let preferences = KeyboardPreferences()
            preferences.candidateRanking = ranking
            preferences.phraseSuggestions = true
        }
        if arguments.contains("--keyboard-extension-test") {
            KeyboardPreferences().liveConversion = arguments.contains("--keyboard-extension-test-live-conversion")
        }
        // Sets the input language before a test run, as the setting in the app does.
        if let index = arguments.firstIndex(of: "--keyboard-input-language"), index + 1 < arguments.count,
           let language = KeyboardInputLanguage(rawValue: arguments[index + 1]), language != .english {
            let preferences = KeyboardPreferences()
            preferences.inputLanguage = language
            switch language {
            case .chinese: preferences.chineseInputEnabled = true
            case .korean: preferences.koreanInputEnabled = true
            case .japanese, .english: preferences.japaneseInputEnabled = true
            }
        }
#endif
    }
    var body: some Scene {
        WindowGroup {
#if VIME_EVAL
            if ZhEvalRunner.isRequested { ZhEvalStatusView() } else { regularRoot }
#else
            regularRoot
#endif
        }
    }

    @ViewBuilder private var regularRoot: some View {
#if VIME_DEVICE_BUILD
        if let surveyStatus { Text(verbatim: surveyStatus) }
        else if KeyTimingReplayHost.isRequested { KeyTimingReplayHostView() } else { auditRoot }
#else
        auditRoot
#endif
    }

    @ViewBuilder private var auditRoot: some View {
#if DEBUG || VIME_EXTENSION_AUDIT
        if ProcessInfo.processInfo.arguments.contains("--keyboard-extension-test") {
            NavigationStack { KeyboardExtensionTestView() }
        } else if ProcessInfo.processInfo.arguments.contains("--chinese-tryout") {
            NavigationStack { ChineseTryOutView() }
        } else { ContentView() }
#else
        ContentView()
#endif
    }
}
