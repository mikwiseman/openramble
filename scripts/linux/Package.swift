// swift-tools-version: 6.0
import PackageDescription

// DictationCore and LocalASR as scripts/test-on-linux.py lays them out: in one
// package, with our own engine in its plain C and small stand-ins for what Apple's
// frameworks bring along.
let settings: [SwiftSetting] = [.swiftLanguageMode(.v6)]
// On a Mac Foundation brings these along.
let brought = settings + [.unsafeFlags(["FoundationNetworking", "DarwinStub"].flatMap {
    ["-Xfrontend", "-import-module", "-Xfrontend", $0]
})]

let package = Package(
    name: "RambleOnLinux",
    defaultLocalization: "en",
    dependencies: [
        .package(name: "ORE", path: "../engine"),
        .package(path: "../Packages/CohereEar"),
    ],
    targets: [
        .target(name: "CoreGraphics", path: "Packages/DictationCore/Sources/CoreGraphics"),
        .target(name: "DarwinStub", path: "Packages/DictationCore/Sources/DarwinStub"),
        .target(
            name: "DictationCore",
            dependencies: ["CoreGraphics", "DarwinStub"],
            path: "Packages/DictationCore/Sources/DictationCore",
            resources: [.process("Resources")],
            swiftSettings: settings
        ),
        .testTarget(
            name: "DictationCoreTests",
            dependencies: ["DictationCore"],
            path: "Packages/DictationCore/Tests/DictationCoreTests",
            swiftSettings: settings
        ),
        // What the Mac writes, for the Rust side to repeat.
        .executableTarget(
            name: "GenerateFixtures",
            dependencies: ["DictationCore"],
            path: "core/conformance/generator/Sources/GenerateFixtures",
            swiftSettings: settings
        ),
        .target(name: "AVFoundation", path: "Packages/LocalASR/Sources/AVFoundation"),
        .target(name: "CoreML", path: "Packages/LocalASR/Sources/CoreML"),
        .target(name: "CryptoKit", path: "Packages/LocalASR/Sources/CryptoKit"),
        .target(name: "os", path: "Packages/LocalASR/Sources/os"),
        .target(name: "zlib", path: "Packages/LocalASR/Sources/zlib"),
        .target(
            name: "LocalASR",
            dependencies: ["AVFoundation", "CohereEar", "CoreML", "CryptoKit", "DarwinStub", "DictationCore", "ORE", "os"],
            path: "Packages/LocalASR/Sources/LocalASR",
            resources: [.process("Resources")],
            swiftSettings: brought
        ),
        .testTarget(
            name: "LocalASRTests",
            dependencies: ["DarwinStub", "LocalASR", "zlib"],
            path: "Packages/LocalASR/Tests/LocalASRTests",
            swiftSettings: brought
        ),
    ]
)
