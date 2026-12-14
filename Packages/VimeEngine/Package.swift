// swift-tools-version: 6.0
import PackageDescription

let androidShims = ["os", "CoreGraphics", "Darwin", "CryptoKit", "Accelerate", "CoreML"]
let package = Package(
    name: "VimeEngine",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "VimeCore", targets: ["VimeCore"]),
        // Only the iOS keyboard extension embeds the default dictionary.
        .library(name: "VimeDictionary", targets: ["VimeDictionary"]),
    ],
    dependencies: [
        .package(path: "AndroidSupport"),
        // The C++ engine; Apple hosts reach it through NativeInputSession.
        .package(path: "Native"),
        .package(path: "Dependencies/VimeRime"),
        .package(path: "Dependencies/VimeSentencePiece"),
        .package(url: "https://github.com/azooKey/AzooKeyKanaKanjiConverter",
                 revision: "d59a28e4c7ca049aef04f29a91eae9677a7753f2"),
    ],
    targets: [
        .target(
            name: "VimeDictionary",
            dependencies: [
                .product(name: "KanaKanjiConverterModuleWithDefaultDictionary", package: "AzooKeyKanaKanjiConverter"),
            ]),
        .target(
            name: "VimeCore",
            dependencies: [
                .product(name: "VimeRime", package: "VimeRime"),
                .product(name: "VimeSentencePiece", package: "VimeSentencePiece"),
                .product(name: "KanaKanjiConverterModule", package: "AzooKeyKanaKanjiConverter"),
                .product(name: "VimeNative", package: "Native", condition: .when(platforms: [.iOS, .macOS])),
            ] + androidShims.map {
                .product(name: $0, package: "AndroidSupport", condition: .when(platforms: [.android]))
            },
            swiftSettings: [.swiftLanguageMode(.v5), .enableUpcomingFeature("MemberImportVisibility")]),
        // The old engines answer beside the native one in the parity tests.
        .testTarget(name: "VimeCoreTests", dependencies: ["VimeCore", "VimeDictionary"]),
    ]
)
