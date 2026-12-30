import AppKit
import DictationCore
import XCTest

@MainActor
final class DeferredPressTests: XCTestCase {
    private var harness: AppHarness!
    private var block: RecordingWaitingOverlay!

    override func setUp() async throws {
        harness = try AppHarness()
        block = RecordingWaitingOverlay()
        harness.overlayOverride = block
        harness.waitingTapLimit = .milliseconds(50)
        harness.copyFailure = TextInsertionError.clipboardWriteFailed
        try harness.installModelMarker()
    }

    override func tearDown() async throws { harness.tearDown() }

    private func until(_ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(60)
        while !condition() {
            guard ContinuousClock.now < end else {
                XCTFail("Timed out waiting for dictation")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func waiting() async throws -> AppState {
        let state = harness.makeState()
        await state.refreshModelState()
        await harness.inserter.setError(.pasteNotRead)
        harness.monitor.onPress?()
        try await until { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await until { state.dictationState == .idle && state.waitingWords?.isCopied == false }
        await harness.inserter.setError(nil)
        return state
    }

    private func sleepAndWake() {
        harness.workspaceNotifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        harness.workspaceNotifications.post(name: NSWorkspace.didWakeNotification, object: nil)
    }

    func testSleepDropsHoldEvenIfKeyIsDownAgainAtWake() async throws {
        let state = try await waiting()
        harness.monitor.onPress?()
        XCTAssertEqual(block.keyDown.last, true)
        sleepAndWake()
        XCTAssertEqual(block.keyDown.last, false)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertNotNil(state.waitingWords)
        XCTAssertEqual(state.dictationState, .idle)
        let starts = await harness.capture.startCount
        XCTAssertEqual(starts, 1)
        harness.monitor.onPress?()
        try await until { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await until { state.dictationState == .idle }
    }

    func testHoldTimerChecksPhysicalReleaseBeforeTheMonitorDeliversIt() async throws {
        let state = try await waiting()
        harness.monitor.onPress?()
        harness.monitor.isKeyDown = false
        try await until { self.block.keyDown.last == false }
        XCTAssertNotNil(state.waitingWords)
        XCTAssertEqual(state.dictationState, .idle)
        let starts = await harness.capture.startCount
        XCTAssertEqual(starts, 1)
    }

    private func pasteUnderway() async throws -> AppState {
        let state = try await waiting()
        await harness.inserter.holdInsertions()
        state.retryRecoveredText()
        XCTAssertEqual(state.dictationState, .inserting)
        harness.monitor.onPress?()
        return state
    }

    func testSleepForgetsReplayEvenWhenRetrySucceedsAndKeyIsDownAgain() async throws {
        let state = try await pasteUnderway()
        sleepAndWake()
        await harness.inserter.releaseInsertions()
        try await until { state.dictationState != .inserting }
        XCTAssertEqual(state.dictationState, .idle)
        let starts = await harness.capture.startCount
        XCTAssertEqual(starts, 1)
    }

    func testScreenLockBeforeRetryDispatchKeepsTheWordsAndForgetsThePress() async throws {
        let state = try await waiting()
        state.retryRecoveredText()
        harness.monitor.onPress?()
        harness.keyboardNotifications.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        harness.keyboardNotifications.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)

        try await until { state.dictationState != .inserting }
        let (pastes, starts) = await (harness.inserter.insertedTexts, harness.capture.startCount)
        XCTAssertTrue(pastes.isEmpty)
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
    }

    func testLandedPasteChecksPhysicalKeyEvenWithoutAReleaseEvent() async throws {
        let state = try await pasteUnderway()
        harness.monitor.isKeyDown = false
        await harness.inserter.releaseInsertions()
        try await until { state.dictationState != .inserting }
        XCTAssertEqual(state.dictationState, .idle)
        let starts = await harness.capture.startCount
        XCTAssertEqual(starts, 1)
    }

    func testAReleasedKeyCannotBeReplayedEvenWhenTheTapWasReported() async throws {
        let state = try await pasteUnderway()
        harness.monitor.isKeyDown = false
        harness.monitor.onRelease?()
        await harness.inserter.releaseInsertions()
        try await until { state.dictationState != .inserting }
        let starts = await harness.capture.startCount
        XCTAssertEqual(starts, 1)
    }

    func testAStoppedMonitorsQueuedCallbacksCannotReachANewGesture() {
        let source = RetainedCallbacks()
        let monitor = GlobalHotkeyMonitor(source: source)
        var presses = 0
        var escapes = 0
        monitor.onPress = { presses += 1 }
        monitor.onEscape = { escapes += 1 }
        monitor.start()
        monitor.stop()
        monitor.start()
        let down = HotkeyEvent(keyCode: monitor.hotkey.keyCode, rawFlags: monitor.hotkey.sideMask, at: Date())
        source.flags[0](down)
        source.keys[0](HotkeyEvent(keyCode: 53, rawFlags: 0, at: Date()))
        XCTAssertEqual(presses, 0)
        XCTAssertEqual(escapes, 0)
        source.flags[1](down)
        XCTAssertEqual(presses, 1)
        monitor.stop()
    }
}

@MainActor
private final class RetainedCallbacks: HotkeyEventSource {
    let isTrusted = true
    var flags: [@MainActor (HotkeyEvent) -> Void] = []
    var keys: [@MainActor (HotkeyEvent) -> Void] = []
    func addFlagsMonitor(_ handler: @escaping @MainActor (HotkeyEvent) -> Void) -> Any? {
        flags.append(handler)
        return flags.count
    }
    func addKeyDownMonitor(_ handler: @escaping @MainActor (HotkeyEvent) -> Void) -> Any? {
        keys.append(handler)
        return keys.count
    }
    func removeMonitor(_ token: Any) {}
}
