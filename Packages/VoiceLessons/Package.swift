// swift-tools-version: 6.0
import PackageDescription

// VoiceLessons — what "Learn my voice" decides, without doing any of it.
//
// Pure types that the app and its helper (`Packages/LessonHelper`) share: which
// dictations teach and which only test, when a lesson may run, what counts as
// a wrong word, whether a taught version is good enough to keep, and how its
// numbers go into a copy of the model file. No sound, no network, no graphics
// processor, so every rule is tested on any machine.
let package = Package(
    name: "VoiceLessons",
    platforms: [.macOS(.v14)],
    products: [.library(name: "VoiceLessons", targets: ["VoiceLessons"])],
    targets: [
        .target(name: "VoiceLessons", swiftSettings: [.swiftLanguageMode(.v6)]),
        .testTarget(name: "VoiceLessonsTests", dependencies: ["VoiceLessons"], swiftSettings: [.swiftLanguageMode(.v6)]),
    ]
)
