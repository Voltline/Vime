import Foundation

/// Where this copy of the app came from and what it was built from, for the
/// About page. The App Store and TestFlight install the same Xcode Cloud
/// archive, so the channel is read at run time, from local files only.
enum AppBuildInfo {
    enum Channel: Equatable {
        case appStore, testFlight, development
    }

    static let channel: Channel = {
        #if targetEnvironment(simulator)
        return .development
        #else
        // A development or ad hoc signature embeds its provisioning profile;
        // App Store and TestFlight builds are re-signed without one.
        if Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") != nil { return .development }
        return Receipt.isSandbox ? .testFlight : .appStore
        #endif
    }()

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0" }
    /// The build number (CFBundleVersion).
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }
    /// The app's Git commit ("+" when the tree had local changes) and the
    /// Vime-Engine revision; only local builds (Scripts/install_device.sh) set them.
    static var commit: String? { stamp("VimeBuildCommit") }
    static var engineRevision: String? { stamp("VimeEngineRevision").map { String($0.prefix(7)) } }

    private static func stamp(_ key: String) -> String? {
        guard let value = (Bundle.main.object(forInfoDictionaryKey: key) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

/// TestFlight installs carry a sandbox receipt; nothing else here reads it.
private enum Receipt {
    @available(iOS, deprecated: 18.0, message: "Only its file name is read, to tell TestFlight from the App Store")
    static var isSandbox: Bool { Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" }
}
