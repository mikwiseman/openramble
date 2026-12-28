// swift-tools-version: 6.0
import PackageDescription

// The second recognizer for English, for `CohereSecondEar` in LocalASR.
//
// This manifest has no recognizer in it: a few C functions that say so and give
// nothing. It is what a fresh checkout, CI and the tests build.
//
// scripts/build-cohere-ear.sh builds the real one and writes a second manifest
// beside this, `Package@swift-6.swift`, which SwiftPM and Xcode prefer. Its only
// target is the framework the script made, under the same name and with the same
// header. Neither is committed. Two files and no `if` in this one, because
// SwiftPM remembers what a manifest said for as long as its text is the same: it
// would go on building without the recognizer after the script had made it.
let package = Package(
    name: "CohereEar",
    platforms: [.macOS(.v14)],
    products: [.library(name: "CohereEar", targets: ["CohereEar"])],
    targets: [.target(name: "CohereEar")]
)
