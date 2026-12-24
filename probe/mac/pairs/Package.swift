// swift-tools-version: 6.0
import PackageDescription

let core: Target.Dependency = .product(name: "DictationCore", package: "DictationCore")
let package = Package(
    name: "pairs", platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../../Packages/DictationCore")],
    targets: [
        .executableTarget(name: "Before", dependencies: [core], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "After", dependencies: [core], swiftSettings: [.swiftLanguageMode(.v5), .define("AFTER")]),
    ]
)
