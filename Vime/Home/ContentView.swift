import SwiftUI

struct ContentView: View {
    @StateObject private var router = AppRouter()
    /// Shown once, until the user finishes or skips it. People who set up
    /// Vime before this first launch existed already have it set.
    @AppStorage("vime.onboarding.completed") private var onboardingCompleted = false
    @State private var showsOnboarding = false
    /// `-VimeShowFirstLaunch` replays the first launch on a phone that is already set up.
    private let replaysFirstLaunch = ProcessInfo.processInfo.arguments.contains("-VimeShowFirstLaunch")
    /// `-VimeShowWhatsNew` shows the release notes again.
    private let replaysWhatsNew = ProcessInfo.processInfo.arguments.contains("-VimeShowWhatsNew")
    private let blue = Color(uiColor: UIColor(cgColor: VimeLogo.blue))
    var body: some View {
        TabView(selection: $router.tab) {
            NavigationStack { KeyboardHomeView() }
                .tabItem { Label("试打", systemImage: "keyboard") }.tag(AppRouter.Tab.typing)
            NavigationStack { KeyboardSkinsView() }
                .tabItem { Label("定制", systemImage: "paintpalette") }.tag(AppRouter.Tab.customize)
            NavigationStack(path: $router.settingsPath) {
                KeyboardSettingsView()
                    .navigationDestination(for: AppRouter.SettingsDestination.self) { destination in
                        switch destination {
                        case .numberSymbols: KeyboardNumberSymbolsView()
                        case .conversion: KeyboardInputSettingsView()
                        }
                    }
            }
                .tabItem { Label("设置", systemImage: "slider.horizontal.3") }.tag(AppRouter.Tab.settings)
        }
        .environmentObject(router)
        .tint(blue)
        .onOpenURL { router.openURL($0) }
        .onAppear {
            // A keyboard that already reported full access needs no setup.
            let isNewUser = !onboardingCompleted && !KeyboardSetupProgress.load().fullAccess
            let showsNotes = WhatsNew.current.shouldShow(appVersion: AppBuildInfo.version, isNewUser: isNewUser)
            guard replaysFirstLaunch || isNewUser else {
                onboardingCompleted = true
                if showsNotes || replaysWhatsNew { router.present(.whatsNew) }
                return
            }
            // The welcome page is the first thing on screen, not a sheet sliding up over 试打.
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { showsOnboarding = true }
        }
        .onChange(of: showsOnboarding) { _, shown in VimeAppDelegate.setPortraitOnly(shown) }
        .fullScreenCover(isPresented: $showsOnboarding) {
            let finish = {
                onboardingCompleted = true
                showsOnboarding = false
                router.tab = .typing
            }
            // The page fades itself out over 试打 and then goes at once.
            FirstLaunchView(onFinish: {
                var quiet = Transaction()
                quiet.disablesAnimations = true
                withTransaction(quiet, finish)
            }, landing: {
                // No frame yet means 试打 never laid out: nothing to land on.
                let frame = KeyboardHomeView.editorFrame
                return frame.width > 0 ? frame : nil
            }, handOff: { NotificationCenter.default.post(name: KeyboardHomeView.handOff, object: $0) })
            .presentationBackground(.clear)
        }
        .sheet(item: $router.sheet, onDismiss: router.sheetDismissed) { sheet in
            switch sheet {
            case .skin(let document): KeyboardSkinEditor(document: document, store: KeyboardSkinStore())
            // On iPad the page-sized sheet is wide enough to preview the docked keyboard.
            case .height: KeyboardHeightEditor().presentationSizing(.page)
            case .importSkin(let document, let fileSize):
                KeyboardSkinImportView(router: router, document: document, fileSize: fileSize)
            case .whatsNew: WhatsNewView { router.openConversionSettings() }.tint(blue)
            }
        }
        .alert("皮肤导入失败", isPresented: Binding(get: { router.error != nil }, set: { if !$0 { router.acknowledgeError() } })) {
            Button("好", role: .cancel) { router.acknowledgeError() }
        } message: { Text(router.error ?? "") }
        .alert("已导入过这款皮肤", isPresented: Binding(get: { router.alreadyImported != nil },
                                                   set: { if !$0 { router.acknowledgeAlreadyImported() } })) {
            Button("好", role: .cancel) { router.acknowledgeAlreadyImported() }
        } message: { Text("「\(router.alreadyImported ?? "")」已经在“我的皮肤”里。") }
        .alert("自定义键盘", isPresented: Binding(get: { router.keyboardImportMessage != nil },
                                              set: { if !$0 { router.acknowledgeKeyboardImport() } })) {
            Button("好", role: .cancel) { router.acknowledgeKeyboardImport() }
        } message: { Text(router.keyboardImportMessage ?? "") }
    }
}

#Preview { ContentView() }
