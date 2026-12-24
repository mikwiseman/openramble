import ObjectiveC
import XCTest

/// The settings of this run alone, in place of `UserDefaults.standard`.
///
/// Every test program on a Mac is Apple's `xctest`, and they all share its
/// settings: two runs side by side gave each other the interface language that
/// a test had just chosen, and a run that was stopped halfway left it to the
/// next one. So `.standard` is a domain named after this process, for the app's
/// code and its views as well, and it goes when the tests are over.
final class TestSettings: NSObject, XCTestObservation {
    private static let family = "OpenRambleTests-"
    private static let name = family + String(getpid())
    /// In place of Application Support, where the installed Ramble keeps its
    /// voice, History and lock (`AppPaths.standard`).
    private static let folder = URL.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)

    /// Called before the first test, on the main thread.
    static func begin() {
        sweep()
        guard let own = UserDefaults(suiteName: name),
              let standard = class_getClassMethod(UserDefaults.self, #selector(getter: UserDefaults.standard))
        else { fatalError("This run has no settings of its own.") }
        own.removePersistentDomain(forName: name)
        let answer: @convention(block) (AnyObject) -> UserDefaults = { _ in own }
        method_setImplementation(standard, imp_implementationWithBlock(answer))
        setenv("OPENRAMBLE_SUPPORT_ROOT", folder.path, 0)
        XCTestObservationCenter.shared.addTestObserver(TestSettings())
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        UserDefaults.standard.removePersistentDomain(forName: Self.name)
        try? FileManager.default.removeItem(at: Self.folder)
    }

    /// Removes what ended runs left: macOS writes the file of an empty domain
    /// once more after the program has gone.
    private static func sweep() {
        let folder = URL.libraryDirectory.appending(path: "Preferences", directoryHint: .isDirectory)
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            guard file.lastPathComponent.hasPrefix(family),
                  let run = pid_t(file.deletingPathExtension().lastPathComponent.dropFirst(family.count)),
                  kill(run, 0) != 0, errno == ESRCH
            else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}
