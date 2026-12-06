import AppKit
import XCTest

/// A window opened from the menu bar, Dock, or Spotlight must end up in front
/// of everything — and the retry that gets it there must always stop.
@MainActor
final class WindowRaiserTests: XCTestCase {
    private final class FakeWindow: Raisable {
        let isRaisableWindow: Bool
        let isMiniaturizedWindow: Bool
        private(set) var raises = 0

        init(raisable: Bool, miniaturized: Bool = false) {
            self.isRaisableWindow = raisable
            self.isMiniaturizedWindow = miniaturized
        }

        func raiseToFront() { raises += 1 }
    }

    private final class MockNSWindow: NSWindow {
        var mockCanBecomeMain = true
        var mockIsVisible = false
        var mockIsMiniaturized = false
        private(set) var deminiaturizeCalls = 0
        private(set) var orderFrontRegardlessCalls = 0
        private(set) var makeKeyAndOrderFrontCalls = 0

        override var canBecomeMain: Bool { mockCanBecomeMain }
        override var isVisible: Bool { mockIsVisible }
        override var isMiniaturized: Bool { mockIsMiniaturized }

        override func deminiaturize(_ sender: Any?) {
            deminiaturizeCalls += 1
            mockIsMiniaturized = false
            mockIsVisible = true
        }

        override func orderFrontRegardless() {
            orderFrontRegardlessCalls += 1
        }

        override func makeKeyAndOrderFront(_ sender: Any?) {
            makeKeyAndOrderFrontCalls += 1
        }
    }

    /// A minimized main window still counts as an open window and is
    /// deminiaturized when raised, instead of being ignored while hidden in
    /// the Dock.
    func testMinimizedNSWindowIsRaisableAndDeminiaturizes() {
        let window = MockNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: true
        )
        window.mockCanBecomeMain = true
        window.mockIsVisible = false
        window.mockIsMiniaturized = true

        XCTAssertTrue(window.isRaisableWindow)
        XCTAssertTrue(window.isMiniaturizedWindow)
        XCTAssertEqual(WindowRaiser.policy(for: [window]), .regular)
        XCTAssertEqual(WindowRaiser.step(windows: [window], attempt: 0), .raised)
        XCTAssertEqual(window.deminiaturizeCalls, 1)
        XCTAssertEqual(window.orderFrontRegardlessCalls, 1)
        XCTAssertEqual(window.makeKeyAndOrderFrontCalls, 1)
    }

    /// A closed NSWindow (neither visible nor miniaturized) is not raisable.
    func testClosedNSWindowIsNotRaisable() {
        let window = MockNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        window.mockCanBecomeMain = true
        window.mockIsVisible = false
        window.mockIsMiniaturized = false

        XCTAssertFalse(window.isRaisableWindow)
        XCTAssertEqual(WindowRaiser.policy(for: [window]), .accessory)
    }

    /// In menu-bar-only mode, the Dock icon lasts exactly as long as there is
    /// a main window to go with it.
    func testTheAppIsARegularOneOnlyWhileItHasAWindow() {
        let panel = FakeWindow(raisable: false)
        let settings = FakeWindow(raisable: true)

        XCTAssertEqual(WindowRaiser.policy(for: [settings]), .regular)
        XCTAssertEqual(WindowRaiser.policy(for: [panel, settings]), .regular)
        // The dictation panel is not a window to have a Dock icon for: it is
        // shown during dictation, which is every day, and a Dock icon that
        // blinks on every phrase is worse than none.
        XCTAssertEqual(WindowRaiser.policy(for: [panel]), .accessory)
        XCTAssertEqual(WindowRaiser.policy(for: []), .accessory)
    }

    /// The dictation panel is a borderless non-activating panel: it must never
    /// be dragged into focus by someone opening Settings.
    func testOnlyMainCapableWindowsAreRaised() {
        let panel = FakeWindow(raisable: false)
        let settings = FakeWindow(raisable: true)

        let step = WindowRaiser.step(windows: [panel, settings], attempt: 0)

        XCTAssertEqual(step, .raised)
        XCTAssertEqual(settings.raises, 1)
        XCTAssertEqual(panel.raises, 0, "the dictation panel is not a window to focus")
    }

    /// Settings opened while onboarding is up: both stay reachable.
    func testEveryEligibleWindowComesForward() {
        let onboarding = FakeWindow(raisable: true)
        let settings = FakeWindow(raisable: true)

        XCTAssertEqual(WindowRaiser.step(windows: [onboarding, settings], attempt: 0), .raised)
        XCTAssertEqual(onboarding.raises, 1)
        XCTAssertEqual(settings.raises, 1)
    }

    /// SwiftUI creates the window after the menu action returns, so the first
    /// look normally finds nothing. That is not a failure — look again.
    func testMissingWindowAsksForAnotherTurn() {
        XCTAssertEqual(
            WindowRaiser.step(windows: [FakeWindow(raisable: false)], attempt: 0),
            .retry
        )
    }

    /// A window that never appears must not leave anything looking forever.
    func testAttemptsAreBounded() {
        let last = WindowRaiser.maximumAttempts - 1
        XCTAssertEqual(WindowRaiser.step(windows: [], attempt: last - 1), .retry)
        XCTAssertEqual(WindowRaiser.step(windows: [], attempt: last), .giveUp)
        XCTAssertEqual(WindowRaiser.retryDelayMilliseconds(forAttempt: 0), 0)
        XCTAssertEqual(WindowRaiser.retryDelayMilliseconds(forAttempt: 4), 25)
        XCTAssertNil(WindowRaiser.retryDelayMilliseconds(forAttempt: last))
    }

    // MARK: - Reopening via app icon (Dock / Applications / Spotlight)

    func testReopenOpensOnboardingBeforeSetupCompletes() {
        let panel = FakeWindow(raisable: false)
        XCTAssertEqual(
            WindowRaiser.reopenAction(onboardingCompleted: false, windows: []),
            .openOnboarding
        )
        XCTAssertEqual(
            WindowRaiser.reopenAction(onboardingCompleted: false, windows: [panel]),
            .openOnboarding
        )
    }

    func testReopenOpensHistoryWhenNoMainWindowExists() {
        let panel = FakeWindow(raisable: false)
        XCTAssertEqual(
            WindowRaiser.reopenAction(onboardingCompleted: true, windows: []),
            .openHistory
        )
        XCTAssertEqual(
            WindowRaiser.reopenAction(onboardingCompleted: true, windows: [panel]),
            .openHistory
        )
    }

    func testReopenRaisesExistingVisibleOrMinimizedWindow() {
        let visible = FakeWindow(raisable: true, miniaturized: false)
        let minimized = FakeWindow(raisable: true, miniaturized: true)

        XCTAssertEqual(
            WindowRaiser.reopenAction(onboardingCompleted: true, windows: [visible]),
            .raiseExisting
        )
        XCTAssertEqual(
            WindowRaiser.reopenAction(onboardingCompleted: true, windows: [minimized]),
            .raiseExisting
        )
    }

    func testRaiseExistingPrefersVisibleOverMinimizedWindows() {
        let panel = FakeWindow(raisable: false)
        let visible = FakeWindow(raisable: true, miniaturized: false)
        let minimized = FakeWindow(raisable: true, miniaturized: true)

        XCTAssertTrue(WindowRaiser.raiseExisting(windows: [panel, visible, minimized]))
        XCTAssertEqual(panel.raises, 0)
        XCTAssertEqual(visible.raises, 1)
        XCTAssertEqual(minimized.raises, 0, "intentionally minimized windows stay minimized when another window is visible")
    }

    func testRaiseExistingDeminiaturizesWhenOnlyMinimizedWindowsExist() {
        let panel = FakeWindow(raisable: false)
        let minimized = FakeWindow(raisable: true, miniaturized: true)

        XCTAssertTrue(WindowRaiser.raiseExisting(windows: [panel, minimized]))
        XCTAssertEqual(panel.raises, 0)
        XCTAssertEqual(minimized.raises, 1)
        XCTAssertFalse(WindowRaiser.raiseExisting(windows: [panel]))
    }

    func testSceneIDMatchingHandlesExactAndPrefixedIdentifiers() {
        XCTAssertTrue(WindowRaiser.matches(windowIdentifier: "settings", sceneID: "settings"))
        XCTAssertTrue(WindowRaiser.matches(windowIdentifier: "settings-AppWindow-1", sceneID: "settings"))
        XCTAssertFalse(WindowRaiser.matches(windowIdentifier: "recordings", sceneID: "settings"))
        XCTAssertFalse(WindowRaiser.matches(windowIdentifier: "settings2", sceneID: "settings"))
        XCTAssertFalse(WindowRaiser.matches(windowIdentifier: nil, sceneID: "settings"))
    }

    // MARK: - Dock right-click menu

    func testDockMenuPolicyMatchesRecordingStates() {
        XCTAssertEqual(
            DockMenuPolicy.items(recordingState: .idle),
            [.openHistory, .openSettings, .separator, .startRecording, .startScreenRecording]
        )
        XCTAssertEqual(
            DockMenuPolicy.items(recordingState: .recording),
            [.openHistory, .openSettings, .separator, .pauseRecording, .stopRecording]
        )
        XCTAssertEqual(
            DockMenuPolicy.items(recordingState: .paused),
            [.openHistory, .openSettings, .separator, .resumeRecording, .stopRecording]
        )
        XCTAssertEqual(
            DockMenuPolicy.items(recordingState: .starting),
            [.openHistory, .openSettings, .separator, .recordingStatus(L10n.tr("Starting recording"))]
        )
        XCTAssertEqual(
            DockMenuPolicy.items(recordingState: .stopping),
            [.openHistory, .openSettings, .separator, .recordingStatus(L10n.tr("Saving recording"))]
        )
    }
}
