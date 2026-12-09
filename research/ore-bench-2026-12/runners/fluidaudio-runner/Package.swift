// swift-tools-version: 6.0
import PackageDescription

let fluidAudio =
    Context.environment["FLUIDAUDIO_SRC"]
    ?? (Context.environment["HOME"] ?? "") + "/.openramble/voice/fluid/src/FluidAudio"

let package = Package(
    name: "fluidaudio-v3-runner",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: fluidAudio)
    ],
    targets: [
        .executableTarget(
            name: "fluidaudio-v3-runner",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]
        )
    ]
)
