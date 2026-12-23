import VimeCore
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

    init() {
#if VIME_EVAL
        // Eval builds only (Scripts/eval.sh): the status view runs the cases, then exits.
        if ZhEvalRunner.isRequested { return }
#endif
        VimeExtensionAudit.configureFromLaunchArguments()
#if VIME_DEVICE_BUILD
        if KeyTimingReplayHost.isRequested { KeyTimingReplayHost.prepare() } else { KeyTimingReplayHost.turnTimingOff() }
#endif
        KeyboardPreferences().migratePersonalization()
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
        if KeyTimingReplayHost.isRequested { KeyTimingReplayHostView() } else { auditRoot }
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
