// swift-tools-version: 6.0
import PackageDescription

// Voices for Ramble on a Mac: the pages of web/voices in a window, with the
// three microphones of a MacBook. Not a part of Ramble.
let package = Package(
    name: "VoicesMac",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "VoicesMac"),
        .executableTarget(name: "Voices", dependencies: ["VoicesMac"], path: "Sources/App"),
        .testTarget(name: "VoicesMacTests", dependencies: ["VoicesMac"]),
    ]
)
