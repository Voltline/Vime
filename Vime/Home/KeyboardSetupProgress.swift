import VimeCore
import SwiftUI

/// What the app can observe of the setup. iOS lists added keyboards in the
/// global AppleKeyboards preference; full access is proved only by the
/// extension's own report, written the first time it runs with access.
struct KeyboardSetupProgress: Equatable {
    var added: Bool
    var fullAccess: Bool
    /// The keyboard has run and reported, so a missing full access is known.
    var reported = false

    static let extensionBundleID = (Bundle.main.bundleIdentifier ?? "com.Voltline.Vime") + ".Keyboard"

    /// `AppleKeyboards` is a global preference listing the added keyboards.
    static func load(keyboards: [String] = UserDefaults.standard.stringArray(forKey: "AppleKeyboards") ?? [],
                     status: KeyboardExtensionStatus? = KeyboardExtensionStatus.load()) -> Self {
        return Self(added: status != nil || keyboards.contains { $0.hasPrefix(extensionBundleID) },
                    fullAccess: status?.fullAccess == true, reported: status != nil)
    }
}
