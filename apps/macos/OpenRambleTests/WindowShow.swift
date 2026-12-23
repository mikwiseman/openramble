import AppKit
import DictationCore
import LocalASR
import XCTest

/// Lays the made-up library of the window tests into a folder, so that the real
/// app can be opened on it.
///
/// Opt-in: `scripts/show-window.sh` runs it, and every other run skips it. What
/// lies in the folder afterwards is what the app keeps under Application
/// Support, and `arguments`: the settings that belong to it, one word a line,
/// for the command line. Given there they are never written down, so whatever
/// this Mac's own settings are, they stay.
@MainActor
final class WindowShow: XCTestCase {
    func testLayOutTheWorld() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let folder = environment["RAMBLE_SHOW_ROOT"] else { throw XCTSkip("Run scripts/show-window.sh.") }
        let world = try await WindowWorld(.wholeYear)
        defer { world.close() }

        let files = FileManager.default
        // The models of the tests are empty files. The app gets a clone of the
        // real one, which takes no space on the disk, or offers to load it.
        try files.removeItem(at: AppPaths(root: world.harness.root).models())
        if let models = environment["RAMBLE_SHOW_MODELS"] {
            let installed = try ModelInstallLayout(manifest: .bundled(), root: URL(fileURLWithPath: models, isDirectory: true))
            if files.fileExists(atPath: installed.engineDirectory.path) {
                try world.harness.installModel(cloningFrom: installed.engineDirectory)
            }
        }

        let root = URL(fileURLWithPath: folder, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        for part in try files.contentsOfDirectory(at: world.harness.root, includingPropertiesForKeys: nil) {
            try files.copyItem(at: part, to: root.appending(path: part.lastPathComponent))
        }

        var settings = [
            AppState.onboardingCompletedKey: "YES",
            AppState.systemAudioIntroShownKey: "YES",
            "coverHistoryText": "NO",
            "detectCalls": "NO",
            "spotlightIndexingEnabled": "NO",
            "SUEnableAutomaticChecks": "NO",
        ]
        for key in ["replacements", "voiceSnippets"] {
            let words = try XCTUnwrap(world.harness.defaults.data(forKey: key), key)
            settings[key] = "<" + words.map { String(format: "%02x", $0) }.joined() + ">"
        }
        try settings.flatMap { ["-\($0.key)", $0.value] }.joined(separator: "\n").appending("\n")
            .write(to: root.appending(path: "arguments"), atomically: true, encoding: .utf8)
    }
}
