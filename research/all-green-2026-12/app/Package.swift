// swift-tools-version: 6.0
import PackageDescription

// A headless replay of the same Swift code that recognizes and scores a take.
let package = Package(
    name: "OtherVoices",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../../../Packages/DictationCore"),
        .package(path: "../../../Packages/LocalASR"),
    ],
    targets: [
        .executableTarget(
            name: "OtherVoices",
            dependencies: [
                .product(name: "DictationCore", package: "DictationCore"),
                .product(name: "LocalASR", package: "LocalASR"),
            ]
        )
    ]
)
