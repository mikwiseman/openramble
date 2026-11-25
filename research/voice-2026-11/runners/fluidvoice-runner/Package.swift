// swift-tools-version: 6.1
import PackageDescription

// Runner for the comparison with FluidVoice: their speech models on their own
// library, called the way their app calls it when a dictation ends.
//
// FluidVoice 1.6.13 pins its fork of FluidAudio (Apache-2.0) at revision
// 386f7195670b77f2954c7ee143ec63fcb50b6c3b. The fork is used from a local
// checkout made with
//   git init FluidAudio && cd FluidAudio
//   git remote add origin https://github.com/altic-dev/FluidAudio.git
//   git fetch --depth 1 origin 386f7195670b77f2954c7ee143ec63fcb50b6c3b
//   git checkout FETCH_HEAD
// in ~/.openramble/voice/fluid/src. FLUIDAUDIO_SRC overrides the location.
// Nothing of FluidVoice (GPL-3.0) or FluidAudio is copied into this repository.
let fluidAudio =
    Context.environment["FLUIDAUDIO_SRC"]
    ?? (Context.environment["HOME"] ?? "") + "/.openramble/voice/fluid/src/FluidAudio"

let package = Package(
    name: "fluidvoice-runner",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: fluidAudio)
    ],
    targets: [
        .executableTarget(
            name: "fluidvoice-runner",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]
        )
    ]
)
