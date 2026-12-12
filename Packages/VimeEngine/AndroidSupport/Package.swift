// swift-tools-version: 6.0
import PackageDescription

let plainShims = ["CoreGraphics", "Darwin", "CryptoKit", "Accelerate"]
let package = Package(
    name: "VimeAndroidSupport",
    products: (plainShims + ["CoreML", "os"]).map { .library(name: $0, targets: [$0]) },
    targets: [
        .target(
            name: "VimeMLRuntime",
            path: "Sources/VimeMLRuntime",
            publicHeadersPath: "include",
            cxxSettings: [.unsafeFlags(["-O3"])]
        ),
        .target(
            name: "os",
            path: "Sources/AndroidShims/os",
            linkerSettings: [.linkedLibrary("log", .when(platforms: [.android]))]
        ),
        .target(
            name: "CoreML",
            dependencies: ["VimeMLRuntime"],
            path: "Sources/AndroidShims/CoreML"
        ),
    ] + plainShims.map { .target(name: $0, path: "Sources/AndroidShims/\($0)") },
    cxxLanguageStandard: .cxx17
)
