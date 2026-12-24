// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "probe", platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../../Packages/DictationCore")],
    targets: [.executableTarget(name: "probe", dependencies: ["DictationCore"])]
)
