// swift-tools-version: 6.3
import PackageDescription

// LessonHelper — the program that teaches Ramble a person's voice, beside the
// app and only on Apple silicon.
//
// A package of its own, because the app must not depend on MLX: it builds with
// an older Swift, runs on Intel Macs too, and a fault or 4 GB of memory in here
// end with the helper and never touch a dictation. The app starts it, hands it
// a `LessonJob` and reads `LessonMessage`s; both are in `Packages/VoiceLessons`.
//
// `swift build` cannot make MLX's Metal library, so a Mac builds it with
// scripts/build-lesson-helper.sh. On Linux `SPM_CUDA=0 swift test` runs the
// arithmetic on the processor, which is what the tests need.
let package = Package(
    name: "LessonHelper",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "ramble-lessons", targets: ["ramble-lessons"])],
    dependencies: [
        .package(path: "../VoiceLessons"),
        .package(name: "ORE", path: "../../engine"),
        // Without JACCL, its way to other computers.
        .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.33.1", traits: []),
        // Only MLX uses it, and leaves its version open. scripts/build-lesson-helper.sh knows this one by its commit.
        .package(url: "https://github.com/apple/swift-numerics", exact: "1.1.1"),
    ],
    targets: [
        // Ramble's own speech model and its lip reader, each with a way back, and the lessons themselves.
        .target(name: "LessonNet", dependencies: [
            "VoiceLessons", .product(name: "MLX", package: "mlx-swift"),
        ]),
        // The downloaded teacher, which writes what was said.
        .target(name: "LessonTeacher", dependencies: [
            "VoiceLessons", .product(name: "MLX", package: "mlx-swift"),
        ]),
        // Shuts the network for this process before anything else runs.
        .target(name: "LessonQuiet"),
        .executableTarget(name: "ramble-lessons", dependencies: [
            "LessonNet", "LessonTeacher", "LessonQuiet", "VoiceLessons", .product(name: "MLX", package: "mlx-swift"),
            .product(name: "ORE", package: "ORE"),
        ]),
        .testTarget(name: "LessonNetTests", dependencies: ["LessonNet", "VoiceLessons", .product(name: "MLX", package: "mlx-swift")]),
        .testTarget(name: "LessonTeacherTests", dependencies: ["LessonTeacher"]),
        // The engine too: it has to read with a lip lesson's part exactly what the lesson computed with it.
        .testTarget(name: "WholeLessonTests", dependencies: [
            "ramble-lessons", "LessonNet", "VoiceLessons", .product(name: "MLX", package: "mlx-swift"), .product(name: "ORE", package: "ORE"),
        ]),
    ]
)
