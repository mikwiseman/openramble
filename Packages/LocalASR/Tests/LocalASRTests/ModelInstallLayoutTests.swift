import XCTest
@testable import LocalASR

/// The layout decides where the 483 MB of downloaded files will go.
///
/// The path of each file comes from the manifest, and the manifest is the data. Error
/// here means writing outside of your directory: to someone else’s settings, to
/// autoload into the adjacent model installation. The manifesto eliminates such paths,
/// but the layout must hold the barrier on its own - that’s why it’s second.
final class ModelInstallLayoutTests: XCTestCase {
    private var directory: URL!
    private var layout: ModelInstallLayout!

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: "/tmp/openramble-tests/parakeet", isDirectory: true)
        layout = ModelInstallLayout(
            root: URL(fileURLWithPath: "/tmp/openramble-tests", isDirectory: true),
            modelID: "parakeet",
            revision: String(repeating: "a", count: 40),
            engineFolderName: "parakeet-tdt-0.6b-v3"
        )
    }

    private func file(_ path: String) -> ModelManifest.File {
        .init(path: path, byteCount: 1, sha256: String(repeating: "0", count: 64))
    }

    // MARK: - Exiting directory boundaries

    // MARK: - Installation paths
}

/// The ready label is the only thing that distinguishes a working installation from a folder
/// with files. If she agrees to someone else's data, the user will receive
/// “the model is installed” and a crash at the time of the first dictation.
final class ModelReadyMarkerTests: XCTestCase {
}

/// The barrier should not depend on what is already on the disk.
///
/// This is where he broke down: bringing the path to canonical form asks
/// file system, and it responds with “/tmp” about an existing folder and
/// “/private/tmp” is about a file in it that has not yet been created. The entire installation crashed
/// on the first legal file.
final class ModelInstallLayoutFilesystemIndependenceTests: XCTestCase {
    private func file(_ path: String) -> ModelManifest.File {
        ModelManifest.File(path: path, byteCount: 1, sha256: String(repeating: "0", count: 64))
    }
}
