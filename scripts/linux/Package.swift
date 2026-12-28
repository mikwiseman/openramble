// swift-tools-version: 6.0
import PackageDescription

// DictationCore as scripts/test-on-linux.py lays it out.
let package = Package(
    name: "DictationCore",
    defaultLocalization: "en",
    targets: [
        .target(name: "CoreGraphics"),
        .target(name: "DarwinStub"),
        .target(
            name: "DictationCore",
            dependencies: ["CoreGraphics", "DarwinStub"],
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "DictationCoreTests",
            dependencies: ["DictationCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
