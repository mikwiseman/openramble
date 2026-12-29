// swift-tools-version: 6.0
import PackageDescription

// LocalASR — installing the model and recognizing speech with it.
//
// One file in the entire project talks to the recognition engine:
// OreAdapter.swift, backed by our own engine in `engine/` (Metal on Apple
// silicon Macs and foreground iPhone, AVX2/SSE on Intel Macs, NEON CPU on
// background iPhone). Everything else talks to ASREngineAdapting, declared in
// DictationCore.
let package = Package(
    name: "LocalASR",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "LocalASR", targets: ["LocalASR"]),
        .executable(name: "asr-bench", targets: ["asr-bench"]),
    ],
    dependencies: [
        .package(path: "../DictationCore"),
        // Our own recognition engine compiled directly from the repository's
        // `engine/` folder: C11 + Apple Silicon Metal on macOS and iOS arm64,
        // pure C11 on Intel Macs, Windows, Linux and the server.
        .package(name: "ORE", path: "../../engine"),
        // transcribe.cpp for `TheWhisperEar`, on Apple silicon Macs. A stub
        // until scripts/build-cohere-ear.sh has built it.
        .package(path: "../CohereEar"),
    ],
    targets: [
        .target(
            name: "LocalASR",
            dependencies: [
                .product(name: "DictationCore", package: "DictationCore"),
                .product(name: "ORE", package: "ORE"),
                .product(name: "CohereEar", package: "CohereEar", condition: .when(platforms: [.macOS])),
            ],
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        //P0 phase tool: download, check, recognize, measure.
        .executableTarget(
            name: "asr-bench",
            dependencies: [
                "LocalASR",
                .product(name: "DictationCore", package: "DictationCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "LocalASRTests",
            dependencies: [
                "LocalASR",
                .product(name: "DictationCore", package: "DictationCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // End-to-end tests: dictation controller, real model and real
        // text pipelines are connected to each other. They live here, not in
        // DictationCore because it's the only package that sees and
        // pure logic and loaded model.
        //
        // The goal is separate, so that there is something to separate it: without an installed model
        // tests are skipped, and `--filter DictationEndToEndTests` makes it run
        // only them.
        .testTarget(
            name: "DictationEndToEndTests",
            dependencies: [
                "LocalASR",
                .product(name: "DictationCore", package: "DictationCore"),
                .product(name: "DictationAudio", package: "DictationCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
