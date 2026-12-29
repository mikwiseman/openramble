import AppKit

/// One Ramble at a time. For macOS, the one on the disk image and the one in
/// Applications are two programs. Both would hear the key and type every
/// dictation twice, and the second would clear away the model that the first
/// is still downloading.
enum OneCopy {
    enum Step: Equatable {
        /// It is this very program: Ramble starts itself again, or an update
        /// does, and the one before may still be ending.
        case goOn
        /// It lies where it won't stay, and this one is there for good.
        case replaceIt
        /// The one that runs goes on, and this one ends.
        case showIt
    }

    /// - Parameter running: where the other copy lies. Nil if macOS can't say,
    ///   as when its disk image is gone.
    static func step(own: URL, running: URL?) -> Step {
        if let running, running.resolvingSymlinksInPath().path == own.resolvingSymlinksInPath().path {
            return .goOn
        }
        let runningStays = running.map { !willDisappear($0) } ?? false
        return runningStays || willDisappear(own) ? .showIt : .replaceIt
    }

    /// A mounted DMG or Gatekeeper's translocated copy is gone after relaunch.
    static func willDisappear(_ bundleURL: URL) -> Bool {
        bundleURL.path.hasPrefix("/Volumes/") || bundleURL.path.contains("/AppTranslocation/")
    }

    /// Returns only if this copy may work.
    @MainActor
    static func makeSure() {
        // scripts/open-in-an-empty-home.sh tries a finished app beside the one
        // that somebody works with, in a home of its own.
        guard ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == nil,
              let identifier = Bundle.main.bundleIdentifier else { return }
        for other in NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        where other.processIdentifier != ProcessInfo.processInfo.processIdentifier && !other.isTerminated {
            let next = step(own: Bundle.main.bundleURL, running: other.bundleURL)
            if next == .goOn || (next == .replaceIt && quits(other)) { continue }
            show(other)
            exit(0)
        }
    }

    /// Asks as its menu does, so it finishes a dictation first, and asks the
    /// person about a recording. It gives itself three seconds for that.
    @MainActor
    private static func quits(_ other: NSRunningApplication) -> Bool {
        let process = other.processIdentifier
        _ = other.terminate()
        let deadline = ContinuousClock.now + Duration.seconds(5)
        // `isTerminated` changes only while the run loop turns. It doesn't yet.
        while kill(process, 0) == 0 {
            guard ContinuousClock.now < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return true
    }

    /// As a click on its icon: the window opens even if that Ramble is in the
    /// menu bar alone.
    @MainActor
    private static func show(_ other: NSRunningApplication) {
        guard let place = other.bundleURL else {
            _ = other.activate()
            return
        }
        let asked = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(
            at: place, configuration: NSWorkspace.OpenConfiguration()
        ) { @Sendable _, _ in asked.signal() }
        _ = asked.wait(timeout: .now() + 5)
    }
}
