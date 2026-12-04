import SwiftUI

struct ContentView: View {
    @StateObject private var router = AppRouter()
    /// Shown once, until the user finishes or skips it.
    @AppStorage("vime.onboarding.completed") private var onboardingCompleted = false
    @State private var showsOnboarding = false
    /// The redesigned first launch is built but not switched on yet; the
    /// `-VimeShowFirstLaunch` launch argument shows it for checking on a device.
    private let previewsFirstLaunch = ProcessInfo.processInfo.arguments.contains("-VimeShowFirstLaunch")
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
                        switch destination { case .numberSymbols: KeyboardNumberSymbolsView() }
                    }
            }
                .tabItem { Label("设置", systemImage: "slider.horizontal.3") }.tag(AppRouter.Tab.settings)
        }
        .environmentObject(router)
        .tint(blue)
        .onOpenURL { router.openURL($0) }
        .onAppear {
            // A keyboard that already reported full access needs no setup.
            if previewsFirstLaunch { showsOnboarding = true }
            else if !onboardingCompleted && !KeyboardSetupProgress.load().fullAccess { showsOnboarding = true }
            else { onboardingCompleted = true }
        }
        .fullScreenCover(isPresented: $showsOnboarding) {
            let finish = {
                onboardingCompleted = true
                showsOnboarding = false
                router.tab = .typing
            }
            if previewsFirstLaunch {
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
            } else { KeyboardOnboardingView(onFinish: finish) }
        }
        .sheet(item: $router.sheet, onDismiss: router.sheetDismissed) { sheet in
            switch sheet {
            case .skin(let document): KeyboardSkinEditor(document: document, store: KeyboardSkinStore())
            // On iPad the page-sized sheet is wide enough to preview the docked keyboard.
            case .height: KeyboardHeightEditor().presentationSizing(.page)
            case .importSkin(let document, let fileSize):
                KeyboardSkinImportView(router: router, document: document, fileSize: fileSize)
            }
        }
        .alert("皮肤导入失败", isPresented: Binding(get: { router.error != nil }, set: { if !$0 { router.acknowledgeError() } })) {
            Button("好", role: .cancel) { router.acknowledgeError() }
        } message: { Text(router.error ?? "") }
        .alert("已导入过这款皮肤", isPresented: Binding(get: { router.alreadyImported != nil },
                                                   set: { if !$0 { router.acknowledgeAlreadyImported() } })) {
            Button("好", role: .cancel) { router.acknowledgeAlreadyImported() }
        } message: { Text("「\(router.alreadyImported ?? "")」已经在“我的皮肤”里。") }
    }
}

#Preview { ContentView() }
