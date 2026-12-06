import UIKit

/// The first-launch pages are laid out on a portrait phone's proportions; in
/// landscape the start button covered the language wheel. While they show,
/// an iPhone stays upright. iPads keep every orientation.
final class VimeAppDelegate: NSObject, UIApplicationDelegate {
    private static var portraitOnly = false

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.orientations(portraitOnly: Self.portraitOnly, idiom: UIDevice.current.userInterfaceIdiom)
    }

    nonisolated static func orientations(portraitOnly: Bool, idiom: UIUserInterfaceIdiom) -> UIInterfaceOrientationMask {
        guard idiom == .phone else { return .all }
        return portraitOnly ? .portrait : .allButUpsideDown
    }

    static func setPortraitOnly(_ on: Bool) {
        guard portraitOnly != on else { return }
        portraitOnly = on
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
            if on { scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) }
        }
    }
}
