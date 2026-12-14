// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VimeNative",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "VimeNative", targets: ["VimeNative"])],
    targets: [
        .target(name: "CVimeEngine", path: ".", sources: ["src"], publicHeadersPath: "include"),
        .target(name: "CVimeHost", dependencies: ["CVimeEngine"], path: "host",
                sources: ["host.cpp"], publicHeadersPath: "include",
                cxxSettings: [.headerSearchPath("../src")]),
        .target(name: "VimeNative", dependencies: ["CVimeHost"], path: "swift"),
        .testTarget(name: "VimeNativeTests", dependencies: ["VimeNative"], path: "tests/swift")
    ],
    cxxLanguageStandard: .cxx20
)
