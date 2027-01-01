import DictationAudio
import DictationCore
import LocalASR
import XCTest

private actor OwnedPreparationProbe {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var started = false
    private(set) var observedCancellation = false

    func run() async {
        started = true
        await withCheckedContinuation { continuation = $0 }
        observedCancellation = Task.isCancelled
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

/// A cancellation-deaf vocabulary prepare models the exact window where model
/// deletion used to unload/delete files while the old warm-up later resumed and
/// published Ready again.
private actor ModelDeletionWarmupRecognizer: DictationRecognizing {
    private var loadContinuation: CheckedContinuation<Void, Never>?
    private(set) var preparationStarted = false
    private(set) var warmUpCount = 0
    private(set) var unloadCount = 0

    var isPrepared: Bool { warmUpCount > 0 && unloadCount == 0 }
    var isBusy: Bool { preparationStarted && loadContinuation != nil }

    /// Blocks until released, standing in for a model load already past the
    /// point where cancelling it would help.
    func prepare(modelDirectory: URL) async throws {
        preparationStarted = true
        await withCheckedContinuation { continuation in
            loadContinuation = continuation
        }
    }


    func transcribe(fileURL: URL) async throws -> ASRResult {
        ASRResult(text: "", audioDuration: 1, processingDuration: 0)
    }

    func transcribe(samples: [Float]) async throws -> ASRResult {
        ASRResult(text: "", audioDuration: 1, processingDuration: 0)
    }

    func warmUpInference() async throws { warmUpCount += 1 }

    func unload() async { unloadCount += 1 }

    func unloadIfIdle() async -> Bool {
        unloadCount += 1
        return true
    }

    func releasePreparation() {
        loadContinuation?.resume()
        loadContinuation = nil
    }
}

private final class LegacyCleanupThreadProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var invocationThreadWasMain: Bool?

    func recordInvocation() {
        lock.lock()
        invocationThreadWasMain = Thread.isMainThread
        lock.unlock()
    }

    var result: Bool? {
        lock.lock()
        defer { lock.unlock() }
        return invocationThreadWasMain
    }
}

/// Application wiring: what happens at the edges, where things usually break.
@MainActor
final class AppStateTests: XCTestCase {
    func testForegroundCancellationDoesNotCancelWorkerOwnedPreparation() async throws {
        let probe = OwnedPreparationProbe()
        let waiter = Task {
            try await awaitOwnedEnginePreparation { await probe.run() }
        }
        for _ in 0..<100 {
            if await probe.started { break }
            await Task.yield()
        }
        let didStart = await probe.started
        XCTAssertTrue(didStart)

        waiter.cancel()
        for _ in 0..<20 { await Task.yield() }
        let cancelledBeforeRelease = await probe.observedCancellation
        XCTAssertFalse(cancelledBeforeRelease)

        await probe.release()
        try await waiter.value
        let cancelledAfterRelease = await probe.observedCancellation
        XCTAssertFalse(cancelledAfterRelease)
    }

    /// What the person can do something about has a message of its own. The rest is one.
    func testScenario001() {
        let other = AppState.whyTheMicrophoneStopped(.engineUnavailable("no answer"))
        XCTAssertEqual(other.topic, .microphoneStopped)
        XCTAssertEqual(AppState.whyTheMicrophoneStopped(.unsupportedAudioFormat("48 kHz stereo")).message, other.message)
        var messages: Set = [other.message]
        for (error, topic) in [
            (AudioCaptureError.diskFull, NoticeTopic.diskIsFull), (.microphonePermissionDenied, .microphoneIsOff),
            (.writeFailed("no answer"), .microphoneStopped), (.deviceDisconnected, .microphoneStopped),
            (.noAudioArriving, .microphoneStopped),
        ] {
            let told = AppState.whyTheMicrophoneStopped(error)
            XCTAssertEqual(told.topic, topic)
            XCTAssertTrue(messages.insert(told.message).inserted, "\(error) hides what the person can do")
        }
    }

    private var harness: AppHarness!

    private var root: URL { harness.root }
    private var defaults: UserDefaults { harness.defaults }
    private var permissions: FakePermissions { harness.permissions }
    private var accessibilityManager: FakeAccessibilityManager { harness.accessibilityManager }
    private var monitor: FakeHotkeyMonitor { harness.monitor }
    private var overlay: FakeOverlay { harness.overlay }
    private var capture: FakeCapture { harness.capture }

    override func setUp() async throws {
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    private func makeState() -> AppState { harness.makeState() }

    private func installModelMarker() throws { try harness.installModelMarker() }

    /// WAVs quietly kept for safety after failures and interruptions.
    private func recoveryFiles() -> [String] {
        guard let directory = try? AppPaths(root: root).audioRecovery() else { return [] }
        return (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    // MARK: - Permissions

    func testFirstLaunchDoesNotCoverOnboardingWithPermissionNotice() async {
        permissions.microphoneGranted = false
        permissions.accessibilityGranted = false

        _ = makeState()
        await Task.yield()

        let notices = await overlay.notices
        XCTAssertTrue(notices.isEmpty)
    }

    func testReturningUserSeesOnlyTheMissingPermissionNamed() async {
        defaults.set(true, forKey: "onboardingCompleted")
        permissions.microphoneGranted = true
        permissions.accessibilityGranted = false

        _ = makeState()
        for _ in 0..<20 where await overlay.notices.isEmpty { await Task.yield() }

        let message = await overlay.notices.first?.message
        XCTAssertEqual(message, "Dictation is off: grant Accessibility access in System Settings.")
    }

    func testReturningUserMicrophoneNoticeNamesOnlyMicrophone() async {
        defaults.set(true, forKey: "onboardingCompleted")
        permissions.microphoneGranted = false
        permissions.accessibilityGranted = true

        _ = makeState()
        for _ in 0..<20 where await overlay.notices.isEmpty { await Task.yield() }

        let message = await overlay.notices.first?.message
        XCTAssertEqual(message, "Dictation is off: grant Microphone access in System Settings.")
    }

    func testReturningUserBothPermissionsNoticeNamesBoth() async {
        defaults.set(true, forKey: "onboardingCompleted")
        permissions.microphoneGranted = false
        permissions.accessibilityGranted = false

        _ = makeState()
        for _ in 0..<20 where await overlay.notices.isEmpty { await Task.yield() }

        let message = await overlay.notices.first?.message
        XCTAssertEqual(
            message,
            "Dictation is off: grant Microphone and Accessibility access in System Settings."
        )
    }

    func testScenario002() {
        permissions.accessibilityGranted = false

        let state = makeState()

        XCTAssertFalse(state.accessibilityGranted)
        XCTAssertFalse(state.isDictationReady)
        XCTAssertFalse(monitor.isRunning)
        XCTAssertEqual(state.accessibilityState, .denied)
    }

    /// The permission poll runs forever by design — so an unchanged tick must
    /// change nothing. An unguarded write here once drew the entire menu bar
    /// again every second for the whole life of the process.
    func testSteadyStatePermissionTickPublishesNothing() async throws {
        permissions.accessibilityGranted = true
        permissions.microphoneGranted = true
        let state = makeState()
        state.refreshPermissions()
        // Let the launch-time async work (model scan, recovery import) settle
        // so it cannot masquerade as tick-driven churn.
        for _ in 0..<40 {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }

        let watch = StateWatch(state)
        state.refreshPermissions()
        state.refreshPermissions()

        XCTAssertEqual(watch.changes, 0, "an unchanged permission tick must not touch what is shown")
    }

    func testScenario003() {
        permissions.accessibilityGranted = false
        let state = makeState()

        state.requestAccessibility()

        XCTAssertEqual(accessibilityManager.requestCount, 1)
        XCTAssertEqual(accessibilityManager.openSettingsCount, 1)
        XCTAssertEqual(accessibilityManager.resetCount, 0)
        XCTAssertEqual(state.accessibilityState, .waitingForSettings)
    }

    /// Coming back from System Settings without the grant is not a reason to
    /// relaunch. A relaunch threw away the 740 MB download, which cannot
    /// resume across launches, and then often led to a second one for repair.
    /// The grant is read live; the person just has not turned it on yet.
    func testScenario004() async {
        permissions.accessibilityGranted = false
        let state = makeState()
        state.requestAccessibility()
        XCTAssertFalse(state.accessibilityReturnedWithoutGrant)

        harness.notifications.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        for _ in 0..<5 { await Task.yield() }

        XCTAssertEqual(state.accessibilityState, .waitingForSettings)
        XCTAssertTrue(
            state.accessibilityReturnedWithoutGrant,
            "the one quiet way out, Repair, is offered only now"
        )
        XCTAssertEqual(accessibilityManager.relaunchCount, 0)
    }

    /// The toggle turned on in System Settings brings the window back, as the
    /// microphone grant already does: one fewer window to hunt for.
    func testTheAccessibilityGrantBringsTheWindowBackOnce() {
        permissions.accessibilityGranted = false
        let state = makeState()
        state.requestAccessibility()

        permissions.accessibilityGranted = true
        state.refreshPermissions()
        state.refreshPermissions()

        XCTAssertEqual(state.accessibilityState, .granted)
        XCTAssertEqual(harness.microphonePermissionFlow.activationCount, 1)
        XCTAssertFalse(state.accessibilityReturnedWithoutGrant)
        XCTAssertEqual(accessibilityManager.relaunchCount, 0, "a live grant needs no relaunch")
    }

    /// Only a grant the person went to System Settings for raises the app.
    func testAGrantNobodyAskedForDoesNotRaiseTheApp() {
        permissions.accessibilityGranted = false
        let state = makeState()

        permissions.accessibilityGranted = true
        state.refreshPermissions()

        XCTAssertEqual(state.accessibilityState, .granted)
        XCTAssertEqual(harness.microphonePermissionFlow.activationCount, 0)
    }

    /// Older versions left a relaunch marker behind. It no longer means
    /// anything, so it must not trap a new launch in a repair state.
    func testScenario006() {
        permissions.accessibilityGranted = false
        defaults.set(true, forKey: "accessibilityRelaunchPending")

        let state = makeState()

        XCTAssertEqual(state.accessibilityState, .denied)
        XCTAssertEqual(accessibilityManager.resetCount, 0)
    }

    /// "Already on? Repair": remove this app's stale entry and relaunch, once.
    func testScenario008() async {
        permissions.accessibilityGranted = false
        let state = makeState()
        state.requestAccessibility()
        XCTAssertEqual(accessibilityManager.resetCount, 0)

        state.repairAccessibility()
        for _ in 0..<20 where accessibilityManager.relaunchCount == 0 {
            await Task.yield()
        }

        XCTAssertEqual(accessibilityManager.resetCount, 1)
        XCTAssertEqual(accessibilityManager.relaunchCount, 1)
    }

    func testMicrophoneGrantReturnsFocusToOpenRamble() async throws {
        permissions.microphoneGranted = false
        harness.microphonePermissionFlow.requestResult = true
        let state = makeState()

        state.requestMicrophone()
        for _ in 0..<200 where harness.microphonePermissionFlow.activationCount == 0 {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(harness.microphonePermissionFlow.requestCount, 1)
        XCTAssertEqual(harness.microphonePermissionFlow.activationCount, 1)
        XCTAssertEqual(harness.microphonePermissionFlow.openSettingsCount, 0)
        XCTAssertTrue(state.microphoneGranted)
        XCTAssertFalse(state.microphoneRefused)
    }

    func testDeniedMicrophoneRequestKeepsSystemSettingsInFront() async throws {
        permissions.microphoneGranted = false
        harness.microphonePermissionFlow.requestResult = false
        let state = makeState()

        state.requestMicrophone()
        for _ in 0..<200 where harness.microphonePermissionFlow.openSettingsCount == 0 {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(harness.microphonePermissionFlow.requestCount, 1)
        XCTAssertEqual(harness.microphonePermissionFlow.openSettingsCount, 1)
        XCTAssertEqual(harness.microphonePermissionFlow.activationCount, 0)
        XCTAssertFalse(state.microphoneGranted)
        XCTAssertTrue(state.microphoneRefused, "setup now points at System Settings instead of asking again")
    }

    /// The refusal is not a verdict: once the switch is flipped in System
    /// Settings, setup stops talking about it.
    func testTurningTheMicrophoneOnInSystemSettingsClearsTheRefusal() async throws {
        permissions.microphoneGranted = false
        harness.microphonePermissionFlow.requestResult = false
        let state = makeState()
        state.requestMicrophone()
        for _ in 0..<200 where !state.microphoneRefused {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(state.microphoneRefused)

        permissions.microphoneGranted = true
        state.refreshPermissions()

        XCTAssertTrue(state.microphoneGranted)
        XCTAssertFalse(state.microphoneRefused)
        XCTAssertEqual(harness.microphonePermissionFlow.activationCount, 1)
    }

    /// The microphone came back while the person was busy elsewhere, for example
    /// because macOS answered differently for a second. Their app stays in front.
    func testAMicrophoneThatComesBackByItselfDoesNotRaiseTheApp() {
        permissions.microphoneGranted = false
        permissions.microphoneRefused = true
        let state = makeState()
        state.refreshPermissions()
        XCTAssertTrue(state.microphoneRefused)

        permissions.microphoneGranted = true
        permissions.microphoneRefused = false
        state.refreshPermissions()
        XCTAssertTrue(state.microphoneGranted)
        XCTAssertEqual(harness.microphonePermissionFlow.activationCount, 0)

        permissions.microphoneGranted = false
        state.refreshPermissions()
        state.openMicrophoneSettings()
        permissions.microphoneGranted = true
        state.refreshPermissions()
        state.refreshPermissions()
        XCTAssertEqual(harness.microphonePermissionFlow.activationCount, 1)
    }

    /// "Don't Allow" was chosen in an earlier run, or the switch was turned
    /// off in System Settings. macOS will not ask again, so setup must show
    /// the switch from the start instead of promising a question.
    func testAMicrophoneRefusedBeforeThisRunIsKnownWithoutAsking() {
        permissions.microphoneGranted = false
        permissions.microphoneRefused = true
        let state = makeState()

        state.refreshPermissions()

        XCTAssertTrue(state.microphoneRefused)
        XCTAssertEqual(harness.microphonePermissionFlow.requestCount, 0)

        permissions.microphoneGranted = true
        permissions.microphoneRefused = false
        state.refreshPermissions()

        XCTAssertFalse(state.microphoneRefused)
    }

    /// Never asked: the question is still to come, and setup says so.
    func testAMicrophoneNeverAskedAboutIsNotARefusal() {
        permissions.microphoneGranted = false
        permissions.microphoneRefused = false
        let state = makeState()

        state.refreshPermissions()

        XCTAssertFalse(state.microphoneRefused)
    }

    func testScenario009() async {
        permissions.accessibilityGranted = false
        accessibilityManager.resetError = CocoaError(.fileWriteNoPermission)
        let state = makeState()

        state.repairAccessibility()
        for _ in 0..<20 where state.accessibilityState == .repairing {
            await Task.yield()
        }

        guard case .failed = state.accessibilityState else {
            return XCTFail("Visible recovery error expected")
        }
        XCTAssertEqual(accessibilityManager.relaunchCount, 0)
    }

    func testScenario010() {
        let state = makeState()

        state.revealApplicationForAccessibility()

        XCTAssertEqual(accessibilityManager.revealApplicationCount, 1)
    }

    func testScenario011() {
        permissions.accessibilityGranted = true

        _ = makeState()

        XCTAssertTrue(monitor.isRunning)
    }

    /// Access was denied while the application was running.
    ///
    /// Tracking must stop: the system has stopped sending anyway
    /// events, and a live subscription would create the appearance that the key is working.
    func testScenario012() {
        permissions.accessibilityGranted = true
        let state = makeState()
        XCTAssertTrue(monitor.isRunning)

        permissions.accessibilityGranted = false
        state.refreshPermissions()

        XCTAssertFalse(monitor.isRunning)
        XCTAssertFalse(state.isDictationReady)
    }

    func testScenario013() async throws {
        try installModelMarker()
        let state = makeState()
        await state.refreshModelState()
        monitor.onPress?()
        for _ in 0..<40 where state.dictationState != .listening {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .listening)

        permissions.accessibilityGranted = false
        state.refreshPermissions()
        // The take reaches the list before the session finishes cleaning up:
        // wait for the idle state too, or a slow machine reads mid-teardown.
        for _ in 0..<200 where state.history.isEmpty || state.dictationState != .idle {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertFalse(monitor.isRunning)
        XCTAssertEqual(state.dictationState, .idle)
        assertOneUnfinishedDictation(in: state)
    }

    func testStorageCapacityStopKeepsTextAndExplainsWhyWithoutSound() async throws {
        try installModelMarker()
        // The reason recording stopped takes precedence over a microphone gap.
        await capture.setLostAudio(.seconds(1))
        let state = makeState()
        await state.refreshModelState()
        monitor.onPress?()
        for _ in 0..<12_000 where state.dictationState != .listening {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .listening)
        let active = await capture.session
        let session = try XCTUnwrap(active)
        let signalLimit = try XCTUnwrap(harness.captureMemoryLimit)
        signalLimit(DictationSessionID())
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(state.dictationState, .listening, "an old capture must not stop this dictation")
        XCTAssertNil(state.lastNotice)

        signalLimit(session)
        for _ in 0..<12_000 where state.dictationState != .idle {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .idle)
        XCTAssertFalse(state.history.isEmpty, "the retained take must still be transcribed")
        let notice = try XCTUnwrap(state.lastNotice)
        XCTAssertEqual(notice.kind, .warning)
        XCTAssertTrue(notice.message.contains("disk"))
        XCTAssertFalse(notice.wordsDidNotLand, "a storage notice must not add a stop sound")
    }

    func testScenario014() async throws {
        try installModelMarker()
        let state = makeState()
        await state.refreshModelState()
        monitor.onPress?()
        for _ in 0..<40 where state.dictationState != .listening {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .listening)

        permissions.microphoneGranted = false
        state.refreshPermissions()
        // Same as above: the take lands before the session reaches idle.
        for _ in 0..<200 where state.history.isEmpty || state.dictationState != .idle {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(state.dictationState, .idle)
        XCTAssertFalse(state.isDictationReady)
        assertOneUnfinishedDictation(in: state)
    }

    func testScenario015() async throws {
        try installModelMarker()
        harness.transcription.delay = .milliseconds(300)
        let state = makeState()
        await state.refreshModelState()
        monitor.onPress?()
        for _ in 0..<40 where state.dictationState != .listening {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        monitor.onRelease?()
        for _ in 0..<40 where state.dictationState != .transcribing {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .transcribing)

        permissions.accessibilityGranted = false
        state.refreshPermissions()

        XCTAssertEqual(state.lastNotice?.message.contains("Accessibility was turned off for Ramble"), true)
    }

    /// Right ⌘ and Return, "send" in a chat, pressed while the last words are
    /// still being written: the press starts nothing, and the shortcut it turns
    /// into used to delete the dictation before it.
    func testAShortcutPressedRightAfterADictationKeepsIt() async throws {
        try installModelMarker()
        harness.transcription.delay = .milliseconds(300)
        let state = makeState()
        await state.refreshModelState()
        func wait(for reached: DictationState) async throws {
            for _ in 0..<12_000 where state.dictationState != reached { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(state.dictationState, reached)
        }
        monitor.onPress?()
        try await wait(for: .listening)
        monitor.onRelease?()
        try await wait(for: .transcribing)

        monitor.onPress?()
        monitor.onAbortShortcut?()

        try await wait(for: .idle)
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ping test"])
        XCTAssertEqual(state.history.map(\.text), ["Ping test"])
    }

    func testScenario016() {
        permissions.microphoneGranted = false

        let state = makeState()

        XCTAssertFalse(state.isDictationReady)
    }

    /// Pressing a key without permissions should not trigger recording.
    func testScenario017() {
        permissions.accessibilityGranted = false
        permissions.microphoneGranted = false
        let state = makeState()

        monitor.onPress?()

        XCTAssertEqual(state.dictationState, .idle)
    }

    // MARK: - Model

    func testScenario018() async {
        let state = makeState()
        await state.refreshModelState()
        XCTAssertFalse(state.modelState.isReady)

        monitor.onPress?()

        XCTAssertEqual(state.dictationState, .idle)
    }

    // MARK: - First successful dictation

    func testScenario019() async throws {
        try installModelMarker()
        let state = makeState()
        await state.refreshModelState()
        XCTAssertNil(state.lastDictation)

        monitor.onPress?()
        for _ in 0..<40 where state.dictationState != .listening {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNil(state.lastDictation)
        monitor.onRelease?()
        for _ in 0..<60 where state.dictationState != .idle {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertNotNil(state.lastDictation)
    }

    func testScenario020() async throws {
        try installModelMarker()
        let state = makeState()
        await state.refreshModelState()

        monitor.onPress?()
        for _ in 0..<40 where state.dictationState != .listening {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        state.cancelCurrentDictation()
        for _ in 0..<40 where state.dictationState != .idle {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(
            state.lastNotice?.message,
            "Dictation cancelled."
        )
        XCTAssertNil(state.lastDictation)
    }

    func testScenario021() async throws {
        try installModelMarker()
        let state = makeState()
        await state.refreshModelState()
        XCTAssertTrue(state.modelState.isReady)

        monitor.onPress?()

        XCTAssertEqual(state.dictationState, .preparing)
    }

    /// The menu bar's red and the panel's red dot are one promise: speak, the
    /// microphone hears you.
    /// Also when macOS lets it begin late, as right after a dictation with three microphones.
    func testTheMenuBarTurnsRedOnceTheMicrophoneHears() async throws {
        try installModelMarker()
        let state = makeState()
        await state.refreshModelState()
        await capture.holdStarts()
        await capture.holdWake()

        monitor.onPress?()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(state.menuBarState, .preparing)
        var shown = await harness.overlay.presentedStates
        XCTAssertFalse(shown.contains(.listening))
        await capture.releaseStarts()
        for _ in 0..<500 where state.dictationState != .listening {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(state.dictationState, .listening)
        XCTAssertEqual(state.menuBarState, .preparing)
        shown = await harness.overlay.presentedStates
        XCTAssertFalse(shown.contains(.listening))

        await capture.releaseWake()
        for _ in 0..<500 where state.menuBarState != .listening {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(state.menuBarState, .listening)

        monitor.onRelease?()
        for _ in 0..<500 where state.dictationState != .idle {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(state.menuBarState, .idle)
    }

    /// Deleting a model in the middle of a dictation.
    ///
    /// The model is currently in operation. To take it out from under you means to lose it already
    /// said and show a vague loading error instead.
    func testScenario022() async throws {
        try installModelMarker()
        let state = makeState()
        await state.refreshModelState()
        monitor.onPress?()
        XCTAssertNotEqual(state.dictationState, .idle)

        state.deleteModel()

        XCTAssertEqual(state.lastNotice?.kind, .warning)
        XCTAssertEqual(state.modelState.isReady, true)
        // The message must reach the screen, and not settle in the field.
        XCTAssertEqual(state.windowNotices.onHome?.notice, state.lastNotice)
    }

    func testScenario023() async throws {
        try installModelMarker()
        let state = makeState()
        await state.refreshModelState()
        XCTAssertTrue(state.modelState.isReady)

        state.deleteModel()
        XCTAssertEqual(state.modelState, .deleting)
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertFalse(state.modelState.isReady)
    }

    func testDeletingModelRevokesCancellationDeafWarmupBeforeReadyCanRepublish() async throws {
        try installModelMarker()
        let recognizer = ModelDeletionWarmupRecognizer()
        harness.recognizer = recognizer
        let state = makeState()

        for _ in 0..<200 {
            if await recognizer.preparationStarted { break }
            await Task.yield()
            try await Task.sleep(for: .milliseconds(2))
        }
        let preparationStarted = await recognizer.preparationStarted
        XCTAssertTrue(preparationStarted)

        state.deleteModel()
        XCTAssertEqual(state.modelState, .deleting)
        XCTAssertFalse(state.isDictationReady)
        for _ in 0..<200 {
            if await recognizer.unloadCount == 1 { break }
            await Task.yield()
            try await Task.sleep(for: .milliseconds(2))
        }
        let unloadCount = await recognizer.unloadCount
        XCTAssertEqual(unloadCount, 1)

        await recognizer.releasePreparation()
        for _ in 0..<200 where state.modelState.isReady {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(2))
        }

        let warmUpCount = await recognizer.warmUpCount
        XCTAssertEqual(warmUpCount, 0)
        XCTAssertFalse(state.isEngineReady)
        XCTAssertFalse(state.modelState.isReady)
    }

    func testScenario024() async throws {
        // Previous builds wrote unrecognized text in Recovered/. Promise
        // “recognized text is not written to disk” must also cover their traces.
        let legacy = harness.root.appending(path: "OpenRamble", directoryHint: .isDirectory)
            .appending(path: "Recovered", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data("old dictation".utf8).write(to: legacy.appending(path: "recovery-1.txt"))

        _ = makeState()
        for _ in 0..<200 {
            if !FileManager.default.fileExists(atPath: legacy.path) { break }
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: legacy.path),
            "Dictation texts of old builds should disappear the first time you run them"
        )
    }

    func testLegacyFilesystemCleanupNeverRunsOnMainActor() async throws {
        let probe = LegacyCleanupThreadProbe()
        harness.cleanupLegacyAgentStaging = { probe.recordInvocation() }

        _ = makeState()
        for _ in 0..<200 where probe.result == nil {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(2))
        }

        XCTAssertEqual(probe.result, false)
    }

    /// The delete confirmation names what deleting will cost, not what is missing.
    ///
    /// Nothing is missing when the button is offered — that is the whole reason
    /// it is offered — so the remainder is 0 there, and the sentence used to
    /// paper over it with a hardcoded number that no manifest change would
    /// ever reach. It is read from the manifest instead.
    func testTheDeleteConfirmationNamesTheWholeDownloadItWillCost() async throws {
        try installModelMarker()
        try harness.installDiarizationModelMarker()
        let state = makeState()

        await state.refreshModelState()

        XCTAssertEqual(state.remainingDownloadMegabytes, 0, "nothing is missing from disk")
        XCTAssertEqual(state.fullModelDownloadMegabytes, 908)
    }

    /// The download button is drawn before the disk has been read. Its first
    /// number has to come from the manifest too, or a retired model's size
    /// flashes on the setup screen before the real one replaces it.
    func testTheFirstDownloadSizeShownIsTheManifests() {
        let state = makeState()

        XCTAssertEqual(state.remainingDownloadMegabytes, 908)
    }

    // MARK: - Failure journal

    /// Why each shown failure happened, as the journal recorded it.
    private func journaledFailureReasons(_ state: AppState) -> [String?] {
        state.diagnostics.snapshot().data.split(separator: 10).compactMap { line in
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  entry["event"] as? String == "dictationFailed" else { return nil }
            return .some(entry["failureReason"] as? String)
        }
    }

    /// A failure is journaled by a case name. The sentence the person read
    /// never is: messages carry error descriptions, and those carry paths.
    func testAFailureNoticeIsJournaledByReasonAndNeverByMessage() {
        let state = makeState()

        permissions.accessibilityGranted = false
        state.refreshPermissions()

        XCTAssertEqual(state.lastNotice?.kind, .failure)
        XCTAssertEqual(journaledFailureReasons(state), ["accessibilityRevoked"])
        let journal = String(decoding: state.diagnostics.snapshot().data, as: UTF8.self)
        XCTAssertFalse(journal.contains("System Settings"), "the message itself stays out of the journal")
    }

    /// A take the controller gave up on carries its cause from the controller
    /// into the journal; the error text never enters.
    func testAFailedTakeIsJournaledWithTheControllersReason() async throws {
        try installModelMarker()
        harness.transcription.error = ASREngineError.inferenceFailed("PRIVATE_CANARY", code: -3)
        let state = makeState()
        await state.refreshModelState()
        monitor.onPress?()
        for _ in 0..<40 where state.dictationState != .listening {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        monitor.onRelease?()
        for _ in 0..<200 where state.lastNotice?.kind != .failure {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(state.lastNotice?.kind, .failure)
        XCTAssertEqual(journaledFailureReasons(state), ["recognitionFailed"])
        let journal = String(decoding: state.diagnostics.snapshot().data, as: UTF8.self)
        XCTAssertFalse(journal.contains("PRIVATE_CANARY"))
    }

    func testScenario026() async throws {
        // The model files are intact, but Core ML does not pick them up. Inspection of the disk is like this
        //cannot see the state: it will say “ready” again.
        try installModelMarker()
        harness.warmUpEngine = FailingASREngine()
        let state = makeState()

        // Warm-up at the start drops and requires explicit restoration.
        for _ in 0..<200 {
            if case .repairRequired = state.modelState { break }
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        guard case .repairRequired = state.modelState else {
            return XCTFail("Warming up should have ended with repairRequired, not \(state.modelState)")
        }

        // The person opened the settings - the screen updated the state of the model from the disk.
        await state.refreshModelState()

        // The recovery button is not allowed to disappear: dictation does not work,
        // and “I’m preparing a model...” without end is a dead end with no way out.
        guard case .repairRequired = state.modelState else {
            return XCTFail(
                "The disk inspection was overwritten by repairRequired: \(state.modelState). The person was left without a repair button."
            )
        }
        XCTAssertFalse(state.isEngineReady)
    }

    func testWorkerPreparationTimeoutRetriesWithoutRedownloadingVerifiedModels() async throws {
        try installModelMarker()
        let engine = TransientWarmupASREngine(failures: 1)
        harness.warmUpEngine = engine
        harness.engineWarmupRetryDelay = .milliseconds(5)
        let state = makeState()

        for _ in 0..<500 where !state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }

        XCTAssertTrue(state.isEngineReady)
        XCTAssertEqual(engine.loadAttempts, 2, "one transient generation is retried exactly once")
        XCTAssertEqual(engine.inferences, 1, "Ready is published only after real inference warm-up")
        XCTAssertTrue(state.modelState.isReady, "a pipe timeout is not model corruption")
        let notices = await overlay.notices.map(\.message)
        XCTAssertFalse(notices.contains { $0.contains("redownload") })
        // A transient worker hiccup is the app's own business now: it retries
        // silently while the interface keeps saying "preparing".
        XCTAssertFalse(notices.contains { $0.contains("retrying automatically") })
    }

    func testWorkerReadinessEventsInvalidateAndRestoreAppReadinessCausally() async throws {
        try installModelMarker()
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        let state = makeState()

        for _ in 0..<500 where !state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(state.isEngineReady)

        await recognizer.setReady(false)
        for _ in 0..<200 where state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertFalse(
            state.isEngineReady,
            "a dead ready generation must invalidate the app before the next key press"
        )

        await recognizer.setReady(true)
        for _ in 0..<200 where !state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(
            state.isEngineReady,
            "only a fully warmed replacement may republish Ready"
        )
    }

    /// A cold take opens the microphone first and reloads the model second.
    ///
    /// The reload used to start at the key-down, before the take even began,
    /// so the ~0.3 s model load ran beside the microphone start, where the
    /// first word lives. The reload has the whole take to finish, so it waits
    /// until the take is listening.
    func testColdKeyPressOpensTheMicrophoneBeforeReloadingTheModel() async throws {
        try installModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.idleUnloadDelayOverride = .milliseconds(30)
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        let state = makeState()
        for _ in 0..<500 where !state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        for _ in 0..<500 where state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertFalse(state.isEngineReady, "the idle countdown put the engine down")
        let baselineWarmUps = await recognizer.warmUps

        await capture.holdStarts()
        monitor.onPress?()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(state.dictationState, .preparing)
        let warmUpsWhileOpening = await recognizer.warmUps
        XCTAssertEqual(warmUpsWhileOpening, baselineWarmUps, "nothing reloads while the microphone opens")

        await capture.releaseStarts()
        for _ in 0..<500 where state.dictationState != .listening || !state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(state.dictationState, .listening)
        XCTAssertTrue(state.isEngineReady, "the reload rides the take")
        let warmUps = await recognizer.warmUps
        XCTAssertGreaterThan(warmUps, baselineWarmUps)
        monitor.onRelease?()
        for _ in 0..<500 where state.dictationState != .idle {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    func testLipsInstalledDuringDictationReloadOnceAtIdle() async throws {
        try installModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        await recognizer.setSamplesText("hello")
        let state = makeState()
        for _ in 0..<12_000 where !state.isEngineReady { try await Task.sleep(for: .milliseconds(5)) }
        let before = await recognizer.warmUps
        monitor.onPress?()
        for _ in 0..<12_000 where state.dictationState != .listening { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(state.dictationState, .listening)
        await state.voicePack.onFilesChanged(true)
        let during = await recognizer.warmUps
        XCTAssertEqual(during, before)
        monitor.onRelease?()
        for _ in 0..<12_000 {
            if await recognizer.warmUps > before, state.isEngineReady { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let after = await recognizer.warmUps
        XCTAssertEqual(after, before + 1)
        XCTAssertTrue(state.isEngineReady)
    }

    /// The engine finds lip files that lie there when it loads. Only one that
    /// comes later has it load again.
    func testLipFilesFoundAtTheStartLoadTheEngineOnceAndLaterOnesAgain() async throws {
        try installModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        let folder = try AppPaths(root: harness.root).models().appending(path: "Eyes", directoryHint: .isDirectory)
        let lips = folder.appending(path: "mouth.eyes", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try LipFile.write(to: lips)
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        let state = makeState()
        for _ in 0..<12_000 where !state.isEngineReady || state.voicePack.readyFiles[.lips] == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.voicePack.readyFiles[.lips]?.lastPathComponent, "mouth.eyes")
        try await Task.sleep(for: .milliseconds(300))
        let atStart = await recognizer.warmUps
        XCTAssertEqual(atStart, 1)
        XCTAssertTrue(state.isEngineReady)

        try FileManager.default.removeItem(at: lips)
        await state.voicePack.refresh()
        for _ in 0..<12_000 {
            if await recognizer.warmUps == 2, state.isEngineReady { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try LipFile.write(to: lips, mark: 1)
        await state.voicePack.refresh()
        for _ in 0..<12_000 {
            if await recognizer.warmUps == 3, state.isEngineReady { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let later = await recognizer.warmUps
        XCTAssertEqual(later, 3, "gone is one change, here again another")
        XCTAssertTrue(state.isEngineReady)
    }

    /// After an hour without dictation the engine's memory goes back, and the
    /// next take brings it back under the voice.
    func testIdleUnloadFreesTheEngineAfterTheCountdown() async throws {
        try installModelMarker()
        // Idle unload is a courtesy for someone who has finished setting up.
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        harness.idleUnloadDelayOverride = .milliseconds(40)
        let state = makeState()
        for _ in 0..<500 where !state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(state.isEngineReady)

        for _ in 0..<500 where state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertFalse(state.isEngineReady, "the countdown returns the memory")

        monitor.onPress?()
        for _ in 0..<500 where !state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(state.isEngineReady, "the comeback rides the next take")
        monitor.onRelease?()
        for _ in 0..<500 where state.dictationState != .idle {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    /// The engine stays an hour after the last dictation, for everyone. Every
    /// other residency test shortens the countdown, so this is the one that
    /// notices if the hour itself changes.
    func testTheEngineStaysLoadedForAnHourAfterTheLastDictation() {
        XCTAssertEqual(AppState.engineIdleUnloadDelay, .seconds(60 * 60))
    }

    /// The "Unload model" picker is gone. Somebody who once chose "Never"
    /// gets the same hour as everyone else, and one reload after an idle hour.
    func testALegacyNeverSettingNoLongerKeepsTheEngineForever() async throws {
        try installModelMarker()
        harness.defaults.set("never", forKey: "modelUnloadTimeout")
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        harness.idleUnloadDelayOverride = .milliseconds(30)
        let state = makeState()
        for _ in 0..<500 where !state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(state.isEngineReady)

        for _ in 0..<500 where state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertFalse(state.isEngineReady, "a stored Never is ignored")
    }

    /// The reported first-run stall, reproduced.
    ///
    /// Setup takes a trip through System Settings for two permissions, and that
    /// trip can outlast the idle-unload timer. The engine then gave its memory
    /// back and waited for a key press that nobody makes on the setup screen,
    /// leaving a fresh install staring at "Preparing the model" forever.
    func testIdleUnloadNeverStrandsSetupBeforeOnboardingIsFinished() async throws {
        try installModelMarker()
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        harness.idleUnloadDelayOverride = .milliseconds(30)
        // Onboarding is still open: the person has not finished setting up.
        let state = makeState()
        for _ in 0..<500 where !state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(state.isEngineReady)

        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(
            state.isEngineReady,
            "setup is not idleness: the engine must still be there when the person returns"
        )

        // Once setup is done, the courtesy applies again from the first
        // dictation on.
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        monitor.onPress?()
        for _ in 0..<500 where state.dictationState != .listening {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        monitor.onRelease?()
        for _ in 0..<500 where state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertFalse(state.isEngineReady, "after setup, idle memory goes back as promised")
    }

    /// Whatever event is missed, a ready model with a cold engine and nothing
    /// running is a state the app leaves by itself.
    func testReadyModelWithColdEngineStartsPreparingWithoutAnyEvent() async throws {
        try installModelMarker()
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        let state = makeState()
        for _ in 0..<500 where !state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        let baseline = await recognizer.warmUps

        // The worker's readiness disappears without any app-side decision: no
        // residency unload, no idle unload, nobody pressed anything.
        await recognizer.setReady(false)
        for _ in 0..<300 where state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }

        state.prepareEngineIfIdleAndCold()
        for _ in 0..<500 where !state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(state.isEngineReady, "the standing rule brings the engine back")
        let warmUps = await recognizer.warmUps
        XCTAssertGreaterThan(warmUps, baseline)
    }

    /// Readiness learned from the disk starts preparation, like any other route.
    ///
    /// Letting the setup screen through is only half of a first run; the person
    /// then presses the key. A model that became usable while the app was
    /// already running — the download finishing, or the Settings window
    /// re-reading the disk — used to start nothing at all, and an engine that
    /// has never once been loaded is the one cold engine a key press cannot
    /// warm: dictation refuses with "the model is getting ready", and nothing
    /// is. Quitting the app was the only way out, which is the same bug one
    /// screen further along.
    func testReadinessLearnedFromTheDiskStartsPreparation() async throws {
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        // This run starts before the download, exactly as a wiped Mac does.
        let state = makeState()
        for _ in 0..<100 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        var prepares = await recognizer.prepares
        XCTAssertEqual(prepares, 0, "there is nothing on disk to prepare yet")

        // The files become usable, and the app learns it by looking at the disk.
        try installModelMarker()
        await state.refreshModelState()

        for _ in 0..<500 where !state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(
            state.isEngineReady,
            "a usable model with a cold engine is a state the app leaves by itself"
        )
        XCTAssertTrue(
            state.hasEngineBeenReady,
            "the first dictation has something to recognize with"
        )
        prepares = await recognizer.prepares
        XCTAssertGreaterThan(prepares, 0)
    }

    /// A ready engine must NOT be given a second inference when a key is pressed.
    ///
    /// This assertion used to say the opposite — "even a recently used ready
    /// generation gets a representative inference under speech" — and it was
    /// wrong, in a way that cost seconds. Every key press ran a full inference
    /// over a second of silence and the real dictation then waited for it, so
    /// every dictation was two inferences where the comparable app does one.
    ///
    /// The cost was invisible to the numbers that were supposed to find it: the
    /// warm-up's own duration was discarded rather than reported, and the wait
    /// sat inside the logged `recognition` but outside the logged `engine`.
    /// That is why the engine figure never passed ~1.07 s while the unexplained
    /// gap reached 13.74 s — the sacrificial first run paid whatever the
    /// measured second one would have.
    ///
    /// Its stated purpose was keeping Core ML's prediction paths materialised.
    /// This app has no Core ML; that engine was removed and the reason outlived
    /// the runtime it described. Warming still happens where it is earned —
    /// once after a model load, and once after the machine wakes.
    func testAReadyEngineIsNotWarmedAgainOnEveryPress() async throws {
        try installModelMarker()
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        let state = makeState()

        for _ in 0..<500 where !state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        let afterLoad = await recognizer.warmUps
        XCTAssertGreaterThanOrEqual(afterLoad, 1, "a freshly loaded model is warmed once")

        monitor.onPress?()
        // Long enough that a per-press warm-up would have landed: the old
        // behaviour was observed here within a few milliseconds.
        for _ in 0..<100 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }

        let afterPress = await recognizer.warmUps
        XCTAssertEqual(
            afterPress,
            afterLoad,
            "pressing the key on a ready engine must not spend an inference before the dictation's own"
        )
    }

    /// After a long rest the weights may be in swap, and the take's own run
    /// would read them back after key-up: 1.4–7.1 s on 23 October. The press
    /// starts the warm-up instead, so they page in while the person speaks.
    func testAnEngineIdlePastItsResidencyIsWarmedUnderTheVoice() async throws {
        try installModelMarker()
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        let state = makeState()

        for _ in 0..<500 where !state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        let afterLoad = await recognizer.warmUps
        await recognizer.setIdle(.seconds(266))

        monitor.onPress?()
        for _ in 0..<500 where await recognizer.warmUps == afterLoad {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }

        let afterPress = await recognizer.warmUps
        XCTAssertEqual(afterPress, afterLoad + 1, "a rested engine is warmed once, under the voice")
    }

    func testAnEngineUsedRecentlyIsNotWarmedOnThePress() async throws {
        try installModelMarker()
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        let state = makeState()

        for _ in 0..<500 where !state.isEngineReady {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        let afterLoad = await recognizer.warmUps
        await recognizer.setIdle(.seconds(30))

        monitor.onPress?()
        for _ in 0..<100 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }

        let afterPress = await recognizer.warmUps
        XCTAssertEqual(afterPress, afterLoad, "weights still inside ggml's keep-alive need no warm-up")
    }

    /// Preparation never gives up and never blames the verified files.
    ///
    /// This used to stop after a fixed budget and tell the person to restart
    /// the app — the state a first install could land in for good. Now the
    /// attempts continue, so the only honest report is "still preparing".
    func testPersistentWorkerFailuresKeepRetryingWithoutBlamingTheModel() async throws {
        try installModelMarker()
        let engine = TransientWarmupASREngine(failures: 10)
        harness.warmUpEngine = engine
        harness.engineWarmupRetryDelay = .milliseconds(2)
        let state = makeState()

        for _ in 0..<800 where engine.loadAttempts < 4 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }

        XCTAssertGreaterThanOrEqual(
            engine.loadAttempts,
            4,
            "attempts continue past any fixed budget"
        )
        XCTAssertFalse(state.isEngineReady)
        XCTAssertTrue(state.isPreparingEngine, "the interface stays honestly busy")
        XCTAssertTrue(state.modelState.isReady, "a worker failure is not model corruption")
        let notices = await overlay.notices.map(\.message)
        XCTAssertFalse(notices.contains { $0.contains("redownload") })
        XCTAssertFalse(
            notices.contains { $0.contains("couldn't become ready") },
            "there is no giving-up message to show: \(notices)"
        )
    }

    // MARK: - Press when not ready

    /// Wait for a message on the panel. The explanation goes there through the problem, and
    /// immediately after clicking it is not there yet.
    private func waitForNotice(
        containing fragment: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline {
            let messages = await overlay.notices.map(\.message)
            if messages.contains(where: { $0.contains(fragment) }) { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        let messages = await overlay.notices.map(\.message)
        XCTFail("did not wait for '\(fragment)'. Said: \(messages)", file: file, line: line)
    }

    /// Previously, pressing when not ready did absolutely nothing: the kernel
    /// rejected the start silently, and the person was left with a seemingly working program,
    /// which does not respond to a key.
    func testScenario027() async throws {
        let state = makeState()
        await state.refreshModelState()
        XCTAssertFalse(state.modelState.isReady)

        monitor.onPress?()

        XCTAssertEqual(state.dictationState, .idle)
        try await waitForNotice(containing: "model isn’t downloaded")
    }

    func testScenario028() async throws {
        try installModelMarker()
        harness.permissions.microphoneGranted = false
        let state = makeState()
        await state.refreshModelState()

        monitor.onPress?()

        XCTAssertEqual(state.dictationState, .idle)
        try await waitForNotice(containing: L10n.tr("The microphone is off for Ramble."))
    }

    /// The same response to a gesture without holding: remain silent on a double tap
    /// dishonest, as usual.
    func testScenario029() async throws {
        let state = makeState()
        await state.refreshModelState()

        monitor.onDoubleTap?()

        XCTAssertEqual(state.dictationState, .idle)
        XCTAssertFalse(state.isHandsFreeActive)
        try await waitForNotice(containing: "model isn’t downloaded")
    }

    /// There is nothing to explain in readiness: the panel shows the dictation itself.
    func testScenario030() async throws {
        try installModelMarker()
        let state = makeState()
        await state.refreshModelState()
        let before = await overlay.notices.count

        monitor.onPress?()
        XCTAssertEqual(state.dictationState, .preparing)

        // Give the explain task a chance to work if it were started.
        try await Task.sleep(for: .milliseconds(50))
        let after = await overlay.notices.count
        XCTAssertEqual(after, before, "ready dictation has no right to explain anything")
    }

    /// Clicking on top of an ongoing dictation is also rejected by the kernel - and here there is silence
    /// appropriate: the panel is on the screen, a person can already see what is happening.
    func testScenario031() async throws {
        try installModelMarker()
        let state = makeState()
        await state.refreshModelState()
        monitor.onPress?()
        XCTAssertEqual(state.dictationState, .preparing)
        let before = await overlay.notices.count

        monitor.onPress?()

        try await Task.sleep(for: .milliseconds(50))
        let after = await overlay.notices.count
        XCTAssertEqual(after, before)
    }

    /// A test's dictation holds the lock under the test root, where another
    /// program sees it as the command-line tool would. The real one belongs to
    /// the installed app, which holds it whenever its person dictates.
    func testDictationTakesTheLockUnderItsOwnRoot() async throws {
        try installModelMarker()
        let state = makeState()
        await state.refreshModelState()
        monitor.onPress?()

        XCTAssertEqual(state.dictationState, .preparing)
        XCTAssertNil(state.lastNotice)

        let asker = Process()
        // Not python3: on a Mac with two Xcodes that one may not start at all.
        asker.executableURL = URL(fileURLWithPath: "/bin/zsh")
        asker.arguments = ["-fc", """
        # No lock here is no lock held: then it lies under the wrong root.
        [[ -e "$1" ]] && zmodload zsh/system || exit
        if zsystem flock -t 0 "$1"; then print free; else print held; fi
        """, "asker", DictationPriority.location(under: harness.root).path]
        let output = Pipe()
        asker.standardOutput = output
        try asker.run()
        let answer = output.fileHandleForReading.readDataToEndOfFile()
        asker.waitUntilExit()
        XCTAssertEqual(String(decoding: answer, as: UTF8.self), "held\n")
    }

    // MARK: - Gestures

    func testScenario032() async throws {
        try installModelMarker()
        let state = makeState()
        await state.refreshModelState()

        monitor.onDoubleTap?()

        XCTAssertEqual(state.dictationState, .preparing)
        XCTAssertTrue(state.isHandsFreeActive)
    }

    /// The double click comes after the first one has launched the session.
    ///
    /// You cannot start a new one at this moment - it would not pass the test
    /// free state, and the mode without holding would remain unattainable.
    func testScenario033() async throws {
        try installModelMarker()
        let state = makeState()
        await state.refreshModelState()
        monitor.onPress?()
        XCTAssertFalse(state.isHandsFreeActive)

        monitor.onDoubleTap?()

        XCTAssertTrue(state.isHandsFreeActive)
        XCTAssertTrue(monitor.isHandsFreeActive, "the monitor needs to know the mode, otherwise the next press will start a new dictation instead of stopping")
    }

    func testScenario034() async throws {
        try installModelMarker()
        let state = makeState()
        await state.refreshModelState()

        // While there is no dictation, Escape is a regular key for someone else's application.
        monitor.onEscape?()

        XCTAssertEqual(state.dictationState, .idle)
        let aborts = await capture.abortCount
        XCTAssertEqual(aborts, 0)
    }

    func testScenario035() async throws {
        try installModelMarker()
        let state = makeState()
        await state.refreshModelState()
        monitor.onPress?()

        monitor.onEscape?()
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertEqual(state.dictationState, .idle)
    }

    /// Escape during insertion.
    ///
    /// From `.inserting` there is nothing to cancel: ⌘V has already gone into someone
    /// else's window, `DictationStopPolicy` knows this and the kernel ignores the request.
    /// The text appears in the person's document a moment later - so the message about
    /// a recording queued for deletion would say the exact opposite of what he sees, and would
    /// overwrite a real warning about the insertion itself.
    func testScenario061() async throws {
        try installModelMarker()
        let state = makeState()
        await state.refreshModelState()

        await harness.inserter.holdInsertions()
        monitor.onPress?()
        for _ in 0..<200 where state.dictationState != .inserting {
            if state.dictationState == .listening { monitor.onRelease?() }
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .inserting)

        monitor.onEscape?()

        XCTAssertNotEqual(
            state.lastNotice?.message,
            "Dictation cancelled.",
            "The insertion was not cancelled, and the text is about to appear in the document"
        )

        await harness.inserter.releaseInsertions()
        for _ in 0..<200 where state.dictationState != .idle {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ping test"], "The text lands in someone else's window anyway")
    }

    // MARK: - Settings

    func testScenario036() async throws {
        try installModelMarker()
        let spokenTerm = "\u{0437}\u{0435}\u{0442}\u{0430}\u{043F}\u{0440}\u{0430}\u{0439}\u{043C}"
        harness.transcription.text = "open \(spokenTerm) port and check the indexes"
        let state = makeState()
        await state.refreshModelState()

        monitor.onPress?()
        for _ in 0..<40 where state.dictationState != .listening {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        monitor.onRelease?()
        for _ in 0..<200 where state.lastDictation == nil {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }

        let last = try XCTUnwrap(state.lastDictation)
        XCTAssertTrue(last.insertedText.contains(spokenTerm))

        // The person corrected the term - the dictionary learned exactly this pair.
        let learned = state.learn(
            original: last.insertedText,
            edited: last.insertedText.replacingOccurrences(of: spokenTerm, with: "ZetaPrime")
        )

        XCTAssertEqual(learned, 1)
        XCTAssertTrue(state.replacements.contains { $0.spoken == spokenTerm && $0.written == "ZetaPrime" })

        // Repeating the same edit does not produce duplicates.
        XCTAssertEqual(state.learn(
            original: last.insertedText,
            edited: last.insertedText.replacingOccurrences(of: spokenTerm, with: "ZetaPrime")
        ), 0)
    }

    func testScenario038() {
        let state = makeState()

        XCTAssertFalse(
            state.learnFromEdits,
            """
            Training on edits rereads the contents of the field via Accessibility \
            ANOTHER application. While it's enabled by default, the promise "read exactly\
            bundle id - not screen, not content” is false. Only a person has the right to enable this.
            """
        )
    }

    func testScenario039() {
        let state = makeState()

        state.learnFromEdits = true
        XCTAssertTrue(harness.defaults.bool(forKey: AppState.learnFromEditsKey))

        // "Restart": new AppState with the same defaults.
        XCTAssertTrue(makeState().learnFromEdits, "A person's informed choices should not be reset")

        state.learnFromEdits = false
        XCTAssertFalse(makeState().learnFromEdits)
    }

    /// A turned off toggle switch must mean “the field is not read”, and not “read and kept silent”.
    ///
    /// The difference is visible only from the outside: the observer has no observable trace except
    /// the reference to the field itself. Therefore, we count the captures, not the result.
    func testScenario040() async throws {
        try installModelMarker()
        harness.transcription.text = "Open the post gerz"
        let state = makeState()
        state.learnFromEdits = false
        await state.refreshModelState()

        try await dictateOnce(state)

        XCTAssertEqual(
            harness.focusedField.captured, 0,
            "The toggle switch is turned off - the application does not have the right to look into someone else's field"
        )
    }

    /// Positive control for the previous test: without it it will pass
    /// broken wiring, where the field is never read.
    func testScenario041() async throws {
        try installModelMarker()
        harness.transcription.text = "Open the post gerz"
        let state = makeState()
        state.learnFromEdits = true
        await state.refreshModelState()

        try await dictateOnce(state)

        XCTAssertEqual(harness.focusedField.captured, 1)
    }

    func testUseFieldContextDefaultsOffPersistsAndBiasesOnlyActiveTake() async throws {
        try installModelMarker()
        let recognizer = ScriptedImportRecognizer()
        harness.recognizer = recognizer
        let initial = makeState()
        XCTAssertFalse(initial.useFieldContext, "field context must be opt-in")

        initial.useFieldContext = true
        XCTAssertTrue(harness.defaults.bool(forKey: AppState.useFieldContextKey))

        // "Restart": new AppState with the same defaults (owns `monitor.onPress`).
        let state = makeState()
        XCTAssertTrue(state.useFieldContext, "A person's informed choice should not be reset")

        state.addReplacement(spoken: "open ramble", written: "OpenRamble")
        harness.focusedField.value = "Fix `LocalTranscriber` in AppState.swift for GigaAM-v4"
        await state.refreshModelState()

        // Wait for engine warmup so dictation is ready
        for _ in 0..<100 where !state.isEngineReady {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }

        monitor.onPress?()
        for _ in 0..<40 where state.dictationState != .listening {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .listening)
        // Wait for vocabulary push carrying field context
        for _ in 0..<40 {
            if let last = await recognizer.vocabularies.last, last.contains("LocalTranscriber") { break }
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        let duringTake = await recognizer.vocabularies.last ?? []
        XCTAssertEqual(duringTake.first, "OpenRamble", "user dictionary keeps priority")
        XCTAssertTrue(duringTake.contains("LocalTranscriber"), "\(duringTake)")
        XCTAssertTrue(duringTake.contains("AppState.swift"), "\(duringTake)")
        XCTAssertTrue(duringTake.contains("GigaAM-v4"), "\(duringTake)")
        XCTAssertEqual(harness.focusedField.captured, 1)

        // Import recognizer must never receive transient field context
        let importVocab = await harness.importEngine.vocabularies.last ?? []
        XCTAssertEqual(importVocab, ["OpenRamble"])

        monitor.onRelease?()
        for _ in 0..<200 where state.dictationState != .idle {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        for _ in 0..<40 {
            if await recognizer.vocabularies.last == ["OpenRamble"] { break }
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        let afterTake = await recognizer.vocabularies.last ?? []
        XCTAssertEqual(afterTake, ["OpenRamble"], "field context must clear when the take finishes")
    }

    /// One complete dictation: pressed, waited for recording, released, waited for insertion.
    private func dictateOnce(_ state: AppState) async throws {
        monitor.onPress?()
        for _ in 0..<40 where state.dictationState != .listening {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        monitor.onRelease?()
        for _ in 0..<200 where state.lastDictation == nil {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        _ = try XCTUnwrap(state.lastDictation)
    }

    func testScenario043() {
        let state = makeState()

        state.hotkey = .leftControl

        XCTAssertEqual(monitor.hotkey, .leftControl)
        XCTAssertEqual(defaults.string(forKey: "hotkey"), "leftControl")
        XCTAssertEqual(makeState().hotkey, .leftControl)
    }

    func testScenario044() {
        defaults.set(1, forKey: "AppleFnUsageType")
        let state = makeState()

        XCTAssertNil(state.hotkeyWarning)

        state.hotkey = .fn

        XCTAssertNotNil(state.hotkeyWarning)
    }

    // MARK: - Dictionary

    func testScenario045() {
        let state = makeState()

        state.addReplacement(spoken: "Sentry", written: "Sentry")

        XCTAssertEqual(state.replacements.map(\.written), ["Sentry"])
        XCTAssertEqual(makeState().replacements.map(\.written), ["Sentry"])
    }

    func testScenario046() {
        let state = makeState()

        state.addReplacement(spoken: "   ", written: "Sentry")
        state.addReplacement(spoken: "sentry", written: " ")

        XCTAssertEqual(state.replacements, [])
    }

    /// An unread dictionary blocks the entire entry.
    ///
    /// Previously, it turned into an empty array, and the very first edit would overwrite
    /// the key to them: a person lost everything accumulated silently and irreversibly.
    func testScenario047() async {
        let broken = "{this is not json"
        defaults.set(Data(broken.utf8), forKey: "replacements")

        let state = makeState()
        XCTAssertFalse(state.isDictionaryEditable)
        XCTAssertNotNil(state.dictionaryProblem)

        state.addReplacement(spoken: "Sentry", written: "Sentry")

        XCTAssertEqual(state.replacements, [])
        XCTAssertEqual(
            defaults.data(forKey: "replacements").map { String(decoding: $0, as: UTF8.self) },
            broken,
            "the original data must remain in place"
        )
    }

    func testScenario048() async {
        defaults.set(Data("{this is not json".utf8), forKey: "replacements")

        _ = makeState()
        // The message is shown by the task, so we let it reach the overlay.
        try? await Task.sleep(for: .milliseconds(100))

        let notices = await overlay.notices
        XCTAssertTrue(notices.contains { $0.message.contains("dictionary") })
    }

    func testScenario049() {
        let future = #"{"version": 99, "items": []}"#
        defaults.set(Data(future.utf8), forKey: "replacements")

        let state = makeState()
        state.addReplacement(spoken: "future", written: "Future")

        XCTAssertFalse(state.isDictionaryEditable)
        XCTAssertEqual(
            defaults.data(forKey: "replacements").map { String(decoding: $0, as: UTF8.self) },
            future
        )
    }

    func testScenario050() {
        let state = makeState()
        state.addReplacement(spoken: "Sentry", written: "Sentry")
        state.addReplacement(spoken: "deploy", written: "deploy")

        state.removeReplacements(at: IndexSet(integer: 0))

        XCTAssertEqual(state.replacements.map(\.written), ["deploy"])
        XCTAssertEqual(makeState().replacements.map(\.written), ["deploy"])
    }

    func testScenario062() async throws {
        try installModelMarker()
        harness.transcription.text = "\u{0412}\u{043A}\u{043B}\u{044E}\u{0447}\u{0438} \u{0444}\u{0438}\u{0447}\u{0435}\u{0440} \u{0444}\u{043B}\u{044D}\u{043A} \u{043D}\u{0430} staging"
        let state = makeState()
        XCTAssertTrue(state.replacements.isEmpty, "built-in vocabulary must not clutter personal replacements")
        await state.refreshModelState()

        try await dictateOnce(state)

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted.last, "\u{0412}\u{043A}\u{043B}\u{044E}\u{0447}\u{0438} feature flag \u{043D}\u{0430} staging")
    }

    func testScenario063() async throws {
        try installModelMarker()
        harness.transcription.text = "\u{0444}\u{0438}\u{0447}\u{0435}\u{0440} \u{0444}\u{043B}\u{044D}\u{043A}"
        let state = makeState()
        state.addReplacement(spoken: "\u{0444}\u{0438}\u{0447}\u{0435}\u{0440} \u{0444}\u{043B}\u{044D}\u{043A}", written: "launch switch")
        await state.refreshModelState()

        try await dictateOnce(state)

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted.last, "Launch switch", "a personal replacement wins over the built-in spelling")
    }

    func testScenario064() async throws {
        try installModelMarker()
        let state = makeState()
        await state.refreshModelState()

        try await dictateOnce(state)

        XCTAssertNotNil(state.lastSpeed, "performance diagnostics stay available in memory")
        // The window goes away in its own turn, which may come after the text.
        for _ in 0..<200 where await overlay.dismissCount == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        let dismissCount = await overlay.dismissCount
        XCTAssertGreaterThan(dismissCount, 0, "successful insertion dismisses instead of showing a result banner")
    }

    // MARK: - Cleaning

    func testRetiredAgentStagingCleanupRemovesOnlyOwnedAudioNames() throws {
        let temporary = root.appending(path: "darwin-temp", directoryHint: .isDirectory)
        let incoming = temporary
            .appending(path: "is.waiwai.dictation", directoryHint: .isDirectory)
            .appending(path: "incoming", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        let staged = incoming.appending(
            path: "audio-550E8400-E29B-41D4-A716-446655440000.wav"
        )
        let unrelated = incoming.appending(path: "keep-me.wav")
        let malformed = incoming.appending(path: "audio-not-a-uuid.wav")
        try Data([1]).write(to: staged)
        try Data([2]).write(to: unrelated)
        try Data([3]).write(to: malformed)

        try LegacyAgentStagingCleanup.removeAbandonedAudio(
            bundleIdentifier: "is.waiwai.dictation",
            temporaryDirectory: temporary
        )

        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: malformed.path))
    }

    func testAPrivateCopyLeavesTheInstalledRamblesStagingAlone() throws {
        let incoming = root.appending(path: "is.waiwai.dictation/incoming", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        let staged = incoming.appending(path: "audio-550E8400-E29B-41D4-A716-446655440000.wav")
        try Data([1]).write(to: staged)

        try LegacyAgentStagingCleanup.removeAbandonedAudio(
            bundleIdentifier: "is.waiwai.dictation.private", temporaryDirectory: root
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.path))
    }

    func testRetiredAgentStagingCleanupCannotEscapeIncomingThroughASymlink() throws {
        let temporary = root.appending(path: "darwin-temp-link", directoryHint: .isDirectory)
        let incoming = temporary
            .appending(path: "is.waiwai.dictation", directoryHint: .isDirectory)
            .appending(path: "incoming", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        let outside = root.appending(path: "outside-voice.wav")
        try Data([9]).write(to: outside)
        let stagedLink = incoming.appending(
            path: "audio-550E8400-E29B-41D4-A716-446655440001.wav"
        )
        try FileManager.default.createSymbolicLink(at: stagedLink, withDestinationURL: outside)

        try LegacyAgentStagingCleanup.removeAbandonedAudio(
            bundleIdentifier: "is.waiwai.dictation",
            temporaryDirectory: temporary
        )

        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedLink.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }

    func testRetiredAgentSocketIsRemovedEvenWhenIncomingDirectoryIsAbsent() throws {
        let temporary = root.appending(path: "darwin-temp-socket", directoryHint: .isDirectory)
        let runtime = temporary.appending(
            path: "is.waiwai.dictation",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
        let socket = runtime.appending(path: "agent-v1.sock")
        try Data([1]).write(to: socket)

        try LegacyAgentStagingCleanup.removeAbandonedAudio(
            bundleIdentifier: "is.waiwai.dictation",
            temporaryDirectory: temporary
        )

        XCTAssertFalse(FileManager.default.fileExists(atPath: socket.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: runtime.path))
    }

    /// The list holds one dictation that waits for its words, with its sound,
    /// and nothing is left of it where nobody would look.
    private func assertOneUnfinishedDictation(
        in state: AppState, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(state.history.map(\.text), [""], file: file, line: line)
        XCTAssertEqual(state.history.first?.isUnfinished, true, file: file, line: line)
        XCTAssertNotNil(state.history.first.flatMap { state.historyAudioURL(for: $0) }, file: file, line: line)
        XCTAssertEqual(state.recoveredRecordingCount, 0, file: file, line: line)
    }

    /// A dictation that Ramble was closed in the middle of comes back into the
    /// list at the next launch, with its sound, and stays like all the others.
    func testADictationCutOffByACrashReturnsToTheList() async throws {
        let orphan = try AppPaths(root: root).takes().appending(path: "take-old.wav")
        try writeAbandonedTestWAV(to: orphan, sampleBytes: 32_000)

        let state = makeState()
        for _ in 0..<500 where state.history.isEmpty || !recoveryFiles().isEmpty {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertEqual(recoveryFiles(), [], "it is in the list, so nothing waits outside it")
        assertOneUnfinishedDictation(in: state)
        let entry = try XCTUnwrap(state.history.first)
        XCTAssertEqual(entry.durationSeconds, 1, "the interrupted WAV header must be repaired")
        XCTAssertEqual(entry.wordlessTitle, "Not written down yet")
        XCTAssertLessThan(entry.date, Date().addingTimeInterval(-60), "it stands where it was spoken")
        try await waitForNotice(containing: "An unfinished dictation is back in Ramble")

        // The next launch finds it in the list, once.
        XCTAssertEqual(makeState().history.map(\.id), [entry.id])
    }

    /// Every dictation stays, so from the day after its sound takes less than
    /// half the space. The page finds it where it was.
    func testSoundsAreStoredSmallerFromTheDayAfter() async throws {
        let store = DictationHistoryStore(
            directory: try AppPaths(root: root).support().appending(path: "History", directoryHint: .isDirectory)
        )
        let sound = root.appending(path: "said.wav")
        let writer = WAVWriter(url: sound)
        try writer.open()
        try writer.append((0..<48_000).map { sin(Float($0) / 9) * 0.3 })
        _ = try writer.close()
        _ = try store.record(text: "yesterday", audio: sound, limit: 0, date: Date().addingTimeInterval(-100_000))
        _ = try store.record(text: "today", audio: sound, limit: 0)

        let state = makeState()
        XCTAssertEqual(state.history.map(\.text), ["today", "yesterday"])
        await state.packSounds()

        let kept = state.history.compactMap { state.historyAudioURL(for: $0) }
        XCTAssertEqual(kept.map(\.pathExtension), ["wav", "flac"])
        let size = try kept.map { try XCTUnwrap($0.resourceValues(forKeys: [.fileSizeKey]).fileSize) }
        XCTAssertLessThan(size[1] * 2, size[0])
        XCTAssertEqual(makeState().history, state.history)
    }

    /// Records that survived an application crash are repaired, moved to
    /// safekeeping and disclosed with an actionable Finder destination. With
    /// History off there is no list to put them in.
    func testScenario052() async throws {
        defaults.set(HistoryRetention.never.rawValue, forKey: "historyRetention")
        let paths = AppPaths(root: root)
        let orphan = try paths.takes().appending(path: "take-old.wav")
        try writeAbandonedTestWAV(to: orphan, sampleBytes: 32_000)

        let state = makeState()
        for _ in 0..<40 where recoveryFiles().isEmpty {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        let kept = recoveryFiles()
        XCTAssertEqual(kept.count, 1, "the take must move into safekeeping")
        let repaired = try Data(
            contentsOf: paths.audioRecovery().appending(path: XCTUnwrap(kept.first))
        )
        let payloadSize = repaired[40..<44].withUnsafeBytes {
            UInt32(littleEndian: $0.load(as: UInt32.self))
        }
        XCTAssertEqual(payloadSize, 32_000, "the interrupted WAV header must be repaired")
        for _ in 0..<100 where state.recoveredRecordingCount != 1 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(state.recoveredRecordingCount, 1)
        // The count and the disclosure are two events, and the notice reaches
        // the panel asynchronously. Asserting the instant the count changes
        // passes on a fast machine and fails on a loaded one.
        var notices = await overlay.notices
        for _ in 0..<500
        where !notices.contains(where: { $0.message.contains("under Recovered Recordings") }) {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
            notices = await overlay.notices
        }
        XCTAssertTrue(
            notices.contains { $0.message.contains("under Recovered Recordings") },
            "new crash recovery must be disclosed: \(notices.map(\.message))"
        )
    }

    /// An immediate relaunch can see a crash take younger than the
    /// cross-instance grace. It must be imported by the same running process
    /// once the grace expires, not stranded until a second relaunch.
    func testFreshCrashRecordingIsRecoveredByIdleMaintenanceWithoutRelaunch() async throws {
        harness.recordingRecoveryCompatibilityGrace = 0.05
        harness.recordingRecoveryIdleScanInterval = 0.02
        let paths = AppPaths(root: root)
        let orphan = try paths.takes().appending(path: "take-fresh.wav")
        try writeAbandonedTestWAV(to: orphan, sampleBytes: 32_000)
        try FileManager.default.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: orphan.path
        )

        let state = makeState()
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: orphan.path),
            "the initial compatibility pass must leave a fresh peer-owned candidate alone"
        )

        for _ in 0..<500 where state.history.isEmpty {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }

        assertOneUnfinishedDictation(in: state)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        try await waitForNotice(containing: "An unfinished dictation is back in Ramble")
    }

    /// If the bounded deletion-intent lane loses exact identities, recovery
    /// fails closed: bytes remain untouched and the condition stays visible.
    func testRecoveryStorageFaultIsPersistentAndDoesNotGuessAboutAudio() async throws {
        let paths = AppPaths(root: root)
        let takes = try paths.takes()
        let ambiguous = takes.appending(path: "take-ambiguous.wav")
        try writeAbandonedTestWAV(to: ambiguous, sampleBytes: 32_000)
        let marker = takes.appending(path: ".openramble-recovery-storage-fault")
        try Data("openramble-recovery-storage-fault-v1\n".utf8).write(to: marker)

        let state = makeState()
        for _ in 0..<200 where !state.recordingRecoveryStorageFaulted {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }

        XCTAssertTrue(state.recordingRecoveryStorageFaulted)
        XCTAssertEqual(state.recoveredRecordingCount, 0)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: ambiguous.path),
            "an ambiguous take is neither imported nor deleted"
        )
        // The state changes before notify dispatches to the overlay.
        try await waitForNotice(containing: "stopped bringing back unfinished dictations")
        let notices = await overlay.notices
        XCTAssertEqual(
            notices.filter { $0.message.contains("stopped bringing back unfinished dictations") }.count,
            1
        )
    }

    /// A leftover from a previous launch stays kept — silently.
    func testLeftoverRecordingIsNotAnnouncedOnEveryLaunch() async throws {
        let paths = AppPaths(root: root)
        let leftover = try paths.audioRecovery().appending(path: "recording-old.wav")
        try Data(repeating: 7, count: 64_000).write(to: leftover)

        let state = makeState()
        for _ in 0..<30 {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: leftover.path),
            "a fresh leftover stays within the retention window"
        )
        XCTAssertEqual(state.recoveredRecordingCount, 1)
        XCTAssertEqual(
            state.newestRecoveredRecording,
            try URL(fileURLWithPath: leftover.path)
                .resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
            "Home asks whether one is newer than those put away"
        )
        let notices = await overlay.notices
        XCTAssertTrue(
            notices.isEmpty,
            "The past stays quiet at launch: \(notices.map(\.message))"
        )
        XCTAssertNil(state.lastNotice)
    }

    /// A fragment shorter than the recognition minimum does not survive launch.
    ///
    /// An accidental key press killed together with the app is not "a recording
    /// after a failure": the main path deletes such takes silently, and the
    /// import must behave the same.
    func testTooShortFragmentDoesNotBecomeALaunchError() async throws {
        let paths = AppPaths(root: root)
        let blip = try paths.takes().appending(path: "take-blip.wav")
        try writeAbandonedTestWAV(to: blip, sampleBytes: 3200)

        let state = makeState()
        for _ in 0..<30 {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertTrue(recoveryFiles().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: blip.path))
        let notices = await overlay.notices
        XCTAssertTrue(notices.isEmpty, "A fragment is not an event: \(notices.map(\.message))")
        XCTAssertNil(state.lastNotice)
    }
}

/// The saved text remains only in memory with Copy/Retry.
@MainActor
final class RecoveredFileTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    private func settle(_ iterations: Int = 30) async {
        for _ in 0..<iterations {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func testScenario053() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        XCTAssertNil(state.recoveredText, "Nothing has been rescued yet, nothing to show")

        await harness.inserter.setError(.accessibilityPermissionDenied)

        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        await settle()

        XCTAssertEqual(state.recoveredText, "Ping test")
    }

    func testScenario054() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        await harness.inserter.setError(.accessibilityPermissionDenied)
        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        await settle()
        XCTAssertNotNil(state.recoveredText)

        await harness.inserter.setError(nil)
        harness.monitor.onPress?()
        await settle()
        harness.monitor.onEscape?()
        await settle()

        XCTAssertEqual(state.recoveredText, "Ping test")
    }

    /// Failed-insert words join History, and so the menu, at failure time.
    ///
    /// The single recovery slot is overwritten by the next failure; without
    /// this the first failure's words would silently vanish. This is also why
    /// the menu needs no Copy/Delete items for saved text: the words are
    /// copyable from Recent Dictations like any other dictation.
    func testScenario055() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        await harness.inserter.setError(.accessibilityPermissionDenied)
        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        await settle()

        XCTAssertEqual(state.recoveredText, "Ping test")
        XCTAssertEqual(state.history.map(\.text), ["Ping test"])
        XCTAssertEqual(state.recentDictations.map(\.text), ["Ping test"])
    }

    /// The label was the keyboard's: Russian words were "en" in History and for the AI apps.
    func testHistoryNamesTheLanguageOfTheWordsAndNotOfTheKeyboard() async throws {
        try harness.installModelMarker()
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setNextSamples([
            ASRResult(text: "Давай завтра созвонимся и обсудим план", audioDuration: 1, processingDuration: 0),
        ])
        harness.recognizer = recognizer
        harness.keyboardLanguages = KeyboardLanguages(current: "en", enabled: ["en", "ru"])
        await harness.capture.setBufferedSamples([Float](repeating: 0.1, count: 16_000))
        let state = harness.makeState()
        await state.refreshModelState()
        for _ in 0..<400 where !state.isEngineReady { await settle(1) }
        await dictate(state)
        XCTAssertEqual(state.history.first?.language, "ru")
    }

    func testRetranscribingWordlessTakeRecomputesLanguageFromRecoveredWords() async throws {
        try harness.installModelMarker()
        let audio = harness.root.appending(path: "wordless-ru.wav")
        try Data("RIFF-test-audio".utf8).write(to: audio)
        let history = try AppPaths(root: harness.root).support()
            .appending(path: "History", directoryHint: .isDirectory)
        _ = try DictationHistoryStore(directory: history).record(
            text: "", audio: audio, limit: 5, language: "en"
        )
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(
            ASRResult(text: "положи синий конверт на стол", audioDuration: 2, processingDuration: 0)
        )
        harness.recognizer = recognizer
        harness.keyboardLanguages = KeyboardLanguages(current: "en", enabled: ["en"])
        let state = harness.makeState()
        await state.refreshModelState()
        for _ in 0..<400 where !state.isEngineReady { await settle(1) }

        let entry = try XCTUnwrap(state.history.first)
        XCTAssertEqual(entry.language, "en")
        state.retranscribeHistoryEntry(entry)
        for _ in 0..<400 where state.isRetranscribing || state.history.first?.text.isEmpty != false {
            await settle(1)
        }

        let updated = try XCTUnwrap(state.history.first)
        XCTAssertEqual(updated.text, "Положи синий конверт на стол")
        XCTAssertEqual(updated.language, "ru")
    }

    func testDeletingAFailedTakeAfterASuccessLeavesNoRecoveryCopies() async throws {
        try harness.installModelMarker()
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setNextSamples([
            ASRResult(text: "Private", words: [.init(text: "Private", start: 0, end: 0.8)],
                      audioDuration: 1, processingDuration: 0),
            ASRResult(text: "Public", audioDuration: 1, processingDuration: 0)
        ])
        harness.recognizer = recognizer
        await harness.capture.setBufferedSamples([Float](repeating: 0.1, count: 16_000))
        let state = harness.makeState()
        await state.refreshModelState()
        for _ in 0..<400 where !state.isEngineReady { await settle(1) }
        await harness.inserter.setError(.clipboardWriteFailed)
        await dictate(state)
        let entry = try XCTUnwrap(state.history.first)
        let controller = try XCTUnwrap(state.controller)
        XCTAssertEqual(state.historyWords(for: entry)?.first?.text, "Private")
        XCTAssertTrue(controller.lastTakeWords.isEmpty)
        XCTAssertEqual(state.recoveredText, "Private")
        state.keepWaitingWordsForLater()
        await harness.inserter.setError(nil)
        await dictate(state)
        state.deleteHistoryEntry(entry)
        XCTAssertNil(controller.pendingRecovery)
        XCTAssertNil(state.lastNotice?.recoverableText)
        XCTAssertEqual(state.lastTakeText, "Public")
    }

    /// Retrying and failing again must not fill the history with copies.
    func testFailedRetryDoesNotDuplicateHistory() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        await harness.inserter.setError(.accessibilityPermissionDenied)
        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        await settle()
        XCTAssertEqual(state.recoveredText, "Ping test")

        state.retryRecoveredText()
        await settle()

        XCTAssertEqual(state.recoveredText, "Ping test", "the words stay recoverable")
        XCTAssertEqual(
            state.history.map(\.text), ["Ping test"],
            "repeat failures of the same words keep one history entry"
        )
    }

    /// A successful retry closes the recovery without double bookkeeping.
    func testSuccessfulRetryKeepsOneHistoryEntryAndClearsStaleProvenance() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        await harness.inserter.setError(.accessibilityPermissionDenied)
        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        await settle()
        XCTAssertEqual(state.recoveredText, "Ping test")
        await harness.inserter.setError(nil)

        state.retryRecoveredText()
        await settle()

        XCTAssertNil(state.waitingWords, "the words landed: nothing waits")
        XCTAssertEqual(state.lastTakeText, "Ping test", "and they stay the last take, one chord away")
        XCTAssertEqual(
            state.history.map(\.text), ["Ping test"],
            "the words entered history at failure time; success must not append again"
        )
        XCTAssertNil(
            state.lastDictation,
            "the slot still held the PREVIOUS dictation — after inserting recovered words neither Copy Last nor correction learning may act on it"
        )
    }

    func testScenario056() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        await harness.inserter.setError(.accessibilityPermissionDenied)
        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        await settle()
        await harness.inserter.setError(nil)

        state.retryRecoveredText()
        state.retryRecoveredText()
        await settle()

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ping test"])
        XCTAssertNil(state.waitingWords)
    }

    /// "Insert Last Dictation" waits for its paste to be read just as a
    /// dictation does. A press of the dictation key during that wait means
    /// nothing appeared and the person is trying again: it ends the wait, so
    /// an unread paste is reported now rather than the press vanishing.
    func testAPressWhileARecoveredPasteWaitsForItsReadEndsTheWait() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        await harness.inserter.setError(.accessibilityPermissionDenied)
        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        await settle()
        XCTAssertEqual(state.recoveredText, "Ping test")
        let endsBeforeTheRetry = harness.inserter.readWaitEnds

        await harness.inserter.setError(nil)
        await harness.inserter.holdInsertions()
        state.retryRecoveredText()
        await settle()
        XCTAssertEqual(state.dictationState, .inserting)

        harness.monitor.onPress?()

        XCTAssertEqual(harness.inserter.readWaitEnds, endsBeforeTheRetry + 1)
        await harness.inserter.setError(.pasteNotRead)
        await harness.inserter.releaseInsertions()
        await settle()
        XCTAssertEqual(state.dictationState, .idle)
        let starts = await harness.capture.startCount
        XCTAssertEqual(starts, 1, "a paste nobody read speaks for itself; the press starts nothing")
    }

    /// The recovered text has landed, and "Insert Last Dictation" holds the
    /// clipboard only for the restore floor. A press of the dictation key then
    /// is the person going on: it starts its take as soon as the paste is
    /// done, as it does after a dictation, and is never lost.
    func testAPressWhileALandedRecoveredPasteFinishesStartsItsTake() async throws {
        let state = try await recoveredTextWaitingForItsPaste()

        let pressedIn = TargetApplication(bundleIdentifier: "test.intended", processIdentifier: 48, localizedName: "Intended")
        harness.inserter.frontmost = pressedIn
        harness.monitor.onPress?()
        harness.inserter.frontmost = TargetApplication(bundleIdentifier: "test.later", processIdentifier: 49, localizedName: "Later")
        await harness.inserter.releaseInsertions()
        await settle()

        XCTAssertNil(state.waitingWords, "the recovered text landed")
        let starts = await harness.capture.startCount
        XCTAssertEqual(starts, 2, "the press started its take")
        XCTAssertEqual(state.dictationState, .listening)
        harness.monitor.onRelease?()
        await settle()
        let targets = await harness.inserter.destinations
        XCTAssertEqual(targets.last ?? nil, pressedIn)
    }

    /// A press and release inside that hold is the tap it would have been a
    /// moment later: its take starts and stops, and the microphone is never
    /// left on for a key that is already up.
    func testATapWhileALandedRecoveredPasteFinishesIsStillATap() async throws {
        let state = try await recoveredTextWaitingForItsPaste()

        harness.monitor.onPress?()
        harness.monitor.onRelease?()
        await harness.inserter.releaseInsertions()
        await settle()

        let starts = await harness.capture.startCount
        let stops = await harness.capture.stopCount
        XCTAssertEqual(starts, 2)
        XCTAssertEqual(stops, 2, "the tap's take was stopped, not left listening")
        XCTAssertNotEqual(state.dictationState, .listening)
    }

    /// A press inside the hold that turns out to be a shortcut is no take:
    /// the hotkey monitor cancels it and swallows its release.
    func testAShortcutPressedWhileARecoveredPasteFinishesStartsNothing() async throws {
        let state = try await recoveredTextWaitingForItsPaste()

        harness.monitor.onPress?()
        harness.monitor.onAbortShortcut?()
        await harness.inserter.releaseInsertions()
        await settle()

        let starts = await harness.capture.startCount
        XCTAssertEqual(starts, 1, "the shortcut started no take")
        XCTAssertEqual(state.dictationState, .idle)
    }

    /// Nothing read the recovered paste, and the person's clipboard could not
    /// be put back either. The card says the first, and the second is said once it is gone.
    func testARecoveredPasteThatAlsoLostTheClipboardSaysSo() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        await harness.inserter.setError(.accessibilityPermissionDenied)
        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        await settle()
        XCTAssertEqual(state.recoveredText, "Ping test")

        await harness.inserter.setError(.clipboardRestoreFailed)
        state.retryRecoveredText()
        await settle()

        XCTAssertEqual(state.lastNotice?.topic, .clipboardIsLost)
        XCTAssertEqual(state.lastNotice?.wordsDidNotLand, false, "the block says that part")
        XCTAssertEqual(state.waitingWords?.words, "Ping test", "the words still wait where they were")
        XCTAssertEqual(state.recoveredText, "Ping test")
    }

    /// The words landed, only the person's clipboard could not be put back. The dictation is no failure, so this is
    /// said beside it.
    func testALostClipboardIsSaidWhereTheWordsLanded() async throws {
        let state = harness.makeState()
        XCTAssertNil(state.lastNotice)

        harness.clipboardRestoreReporter.report()
        await settle()

        XCTAssertEqual(state.lastNotice?.topic, .clipboardIsLost)
        XCTAssertNotEqual(state.lastNotice?.wordsDidNotLand, true)
    }

    /// One failed dictation keeps its text, then "Insert Last Dictation" is
    /// clicked and its paste is held open, as it is until the restore floor.
    private func recoveredTextWaitingForItsPaste() async throws -> AppState {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        await harness.inserter.setError(.accessibilityPermissionDenied)
        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        await settle()
        XCTAssertEqual(state.recoveredText, "Ping test")

        await harness.inserter.setError(nil)
        await harness.inserter.holdInsertions()
        state.retryRecoveredText()
        await settle()
        XCTAssertEqual(state.dictationState, .inserting)
        return state
    }

    func testRetryInsertionDeadlineReturnsIdleAndKeepsTextRecoverable() async throws {
        harness.recoveryInsertionDeadline = .milliseconds(50)
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        await harness.inserter.setError(.accessibilityPermissionDenied)
        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        await settle()
        XCTAssertEqual(state.recoveredText, "Ping test")

        await harness.inserter.setError(nil)
        await harness.inserter.holdInsertions()
        state.retryRecoveredText()
        for _ in 0..<200 where state.dictationState != .idle {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }

        XCTAssertEqual(state.dictationState, .idle)
        XCTAssertEqual(state.recoveredText, "Ping test")

        // The abandoned inserter cannot lock the core dictation state. A new
        // recording remains startable while the old system edge is unresolved.
        harness.monitor.onPress?()
        for _ in 0..<100 where state.dictationState != .listening {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(state.dictationState, .listening)
        harness.monitor.onEscape?()
        await harness.inserter.releaseInsertions()
        await settle()
    }

    /// A successful new dictation supersedes an older insertion warning. The menu
    /// must not keep saying that the last dictation failed after text landed.
    func testScenario057() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        await harness.inserter.setError(.accessibilityPermissionDenied)
        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        await settle()
        XCTAssertEqual(state.recoveredText, "Ping test")

        await harness.inserter.setError(nil)
        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        await settle()

        XCTAssertNil(state.recoveredText)
        XCTAssertEqual(state.recentDictations.first?.text, "Ping test")
    }

    // MARK: - One history

    private func dictate(_ state: AppState) async {
        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        await settle()
    }

    /// History set to Forever, the default, keeps every dictation: the menu
    /// still shows the newest eight, History shows them all.
    func testForeverKeepsEveryDictationByDefault() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        XCTAssertEqual(state.historyRetention, .forever)

        for _ in 0..<9 { await dictate(state) }

        XCTAssertEqual(state.history.count, 9)
        XCTAssertEqual(state.recentDictations.count, 8)
    }

    /// The menu lists History, so the Keep limit is the menu's limit too. It
    /// used to keep its own eight in memory whatever Keep said.
    func testTheMenuListsHistoryWithinTheKeepLimit() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        state.historyLimit = 5

        for _ in 0..<8 { await dictate(state) }

        XCTAssertEqual(state.history.count, 5)
        XCTAssertEqual(state.recentDictations.map(\.id), state.history.map(\.id))
    }

    func testDeletingARowRemovesItFromTheMenu() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        await dictate(state)
        await dictate(state)
        let doomed = try XCTUnwrap(state.history.first)

        state.deleteHistoryEntry(doomed)

        XCTAssertFalse(state.recentDictations.contains { $0.id == doomed.id })
        XCTAssertEqual(state.recentDictations.count, 1)
    }

    func testDeleteAllWaitsForARescanBeforeReportingNothingLeft() async throws {
        let state = harness.makeState()
        let folder = try AppPaths(root: harness.root).audioRecovery()
        let file = folder.appending(path: "recording-held.wav")
        try Data(repeating: 1, count: 80).write(to: file)
        let lease = try XCTUnwrap(RecordingFileLease.claimExclusiveIfAvailable(at: file))
        defer { lease.release() }
        state.clearHistory()
        XCTAssertTrue(state.isClearingHistory)
        for _ in 0..<400 where state.isClearingHistory { await settle(1) }
        XCTAssertTrue(state.historyClearFailed)
        XCTAssertTrue(state.canClearHistory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        lease.release()
        for _ in 0..<600 where state.historyClearFailed { await settle(1) }
        XCTAssertFalse(state.historyClearFailed)
        XCTAssertFalse(state.canClearHistory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    /// "Delete All" means every copy of what was said: the menu, Copy Last
    /// and the failed-insertion slot, not just the list in the window.
    func testDeleteAllForgetsEveryCopy() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        await dictate(state)
        await harness.inserter.setError(.accessibilityPermissionDenied)
        await dictate(state)
        XCTAssertNotNil(state.lastDictation)
        XCTAssertNotNil(state.recoveredText)
        XCTAssertFalse(state.recentDictations.isEmpty)

        state.clearHistory()

        XCTAssertTrue(state.history.isEmpty)
        XCTAssertTrue(state.recentDictations.isEmpty)
        XCTAssertNil(state.lastDictation, "Copy Last must have nothing left to copy")
        XCTAssertNil(state.recoveredText, "Insert Last must have nothing left to insert")
    }

    /// A take whose paste is under way was said before "Delete All" too.
    func testDeleteAllDuringAPasteTakesThatTakeToo() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        await harness.inserter.holdInsertions()
        await dictate(state)
        for _ in 0..<400 where state.dictationState != .inserting { await settle(1) }
        XCTAssertEqual(state.dictationState, .inserting)

        state.clearHistory()
        await harness.inserter.releaseInsertions()
        await settle()

        XCTAssertEqual(state.dictationState, .idle)
        let pasted = await harness.inserter.insertedTexts
        XCTAssertEqual(pasted, ["Ping test"])
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertNil(state.lastTakeText)

        await dictate(state)
        XCTAssertEqual(state.history.map(\.text), ["Ping test"], "the take after it is kept")
    }

    func testNotNowAfterDeleteAllDoesNotPromiseASavedCopy() async throws {
        try await dismissAfterDeleteAll()
    }

    func testNotNowAfterDeleteAllWithoutAMenuOrShortcut() async throws {
        harness.defaults.set(AppPresence.dock.rawValue, forKey: "presence")
        harness.defaults.set("", forKey: "copyShortcut")
        try await dismissAfterDeleteAll(dockOnly: true)
    }

    private func dismissAfterDeleteAll(dockOnly: Bool = false) async throws {
        try harness.installModelMarker()
        let block = RecordingWaitingOverlay()
        harness.overlayOverride = block
        let state = harness.makeState()
        await state.refreshModelState()
        state.history = try XCTUnwrap(state.historyStore).record(text: "Older", audio: nil, limit: 0)
        await harness.inserter.holdInsertions()
        await dictate(state)
        for _ in 0..<400 where state.dictationState != .inserting { await settle(1) }
        XCTAssertEqual(state.dictationState, .inserting)

        state.clearHistory()
        await harness.inserter.setError(.clipboardWriteFailed)
        await harness.inserter.releaseInsertions()
        for _ in 0..<400 where state.dictationState != .idle { await settle(1) }
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertNil(state.controller?.pendingRecovery)
        XCTAssertEqual(state.waitingWords?.canKeepForLater, true)
        state.keepWaitingWordsForLater()
        XCTAssertEqual(state.lastTakeText, "Ping test")
        if dockOnly {
            XCTAssertTrue(block.outcomes.isEmpty)
            XCTAssertEqual(state.lastNotice?.message, L10n.mac("This dictation couldn’t be saved."))
            return
        }
        XCTAssertEqual(block.outcomes, [.kept(inHistory: false, chord: "⌃⌘V")])

        // A cancelled take resets the deletion flag. Retrying still cannot save a copy.
        harness.monitor.onPress?()
        for _ in 0..<400 where state.dictationState != .listening { await settle(1) }
        XCTAssertEqual(state.dictationState, .listening)
        harness.monitor.onEscape?()
        for _ in 0..<400 where state.dictationState != .idle { await settle(1) }
        state.pasteLastTake()
        for _ in 0..<400 where state.dictationState != .idle { await settle(1) }
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
        state.keepWaitingWordsForLater()
        XCTAssertEqual(block.outcomes.count, 2)
        XCTAssertEqual(block.outcomes.last, .kept(inHistory: false, chord: "⌃⌘V"))

        await harness.inserter.setError(nil)
        state.pasteLastTake()
        for _ in 0..<400 where state.dictationState != .idle { await settle(1) }
        let pasted = await harness.inserter.insertedTexts
        XCTAssertEqual(pasted, ["Ping test"])
        XCTAssertTrue(state.history.isEmpty)
    }

    /// The same for History switched off and on again meanwhile. Words that
    /// did not land are not lost for it: the block still has them.
    func testHistoryOffAndOnDuringAFailingPasteFilesNothing() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        await harness.inserter.holdInsertions()
        await dictate(state)
        for _ in 0..<400 where state.dictationState != .inserting { await settle(1) }
        XCTAssertEqual(state.dictationState, .inserting)

        state.historyRetention = .never
        state.historyRetention = .forever
        await harness.inserter.setError(.targetChanged)
        await harness.inserter.releaseInsertions()
        await settle()

        XCTAssertEqual(state.dictationState, .idle)
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
    }

    /// Escape gives back the words of a cancelled take. Not of one that was
    /// deleted with everything else first.
    func testEscapeAfterDeleteAllLeavesNoDraftOfTheTake() async throws {
        try harness.installModelMarker()
        harness.transcription.delay = .seconds(2)
        let state = harness.makeState()
        await state.refreshModelState()
        state.history = try XCTUnwrap(state.historyStore).record(text: "Older", audio: nil, limit: 0)
        harness.monitor.onPress?()
        for _ in 0..<400 where state.dictationState != .listening { await settle(1) }
        state.recordRecoveryCheckpoint(partialTranscript: "Said before")
        harness.monitor.onRelease?()
        for _ in 0..<400 where state.dictationState != .transcribing { await settle(1) }
        XCTAssertEqual(state.dictationState, .transcribing)

        state.clearHistory()
        state.cancelCurrentDictation()
        await settle()

        XCTAssertEqual(state.dictationState, .idle)
        XCTAssertTrue(state.pendingRecoveryDrafts.isEmpty)
        XCTAssertEqual(state.crashRecoveryDraftStore?.loadAll().count, 0)
    }

    func testHistoryCannotReopenWithAnIndexThatOptOutFailedToDelete() async throws {
        let state = harness.makeState()
        let store = try XCTUnwrap(state.historyStore)
        state.history = try store.record(text: "Private", audio: nil, limit: 0)
        let index = try AppPaths(root: harness.root).support().appending(path: "History/history.json")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: index.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: index.path) }
        state.historyRetention = .never
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertTrue(state.canClearHistory)
        state.historyRetention = .forever
        XCTAssertEqual(state.historyRetention, .never)
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: index.path)
        state.historyRetention = .forever
        XCTAssertEqual(state.historyRetention, .forever)
        XCTAssertEqual(try store.record(text: "New", audio: nil, limit: 0).map(\.text), ["New"])
    }

    /// The hourly look at the sounds may have begun before History was
    /// switched off. It does not bring back a list the disk refused to delete.
    func testPackingDoesNotReopenAListThatCouldNotBeDeleted() async throws {
        let state = harness.makeState()
        let store = try XCTUnwrap(state.historyStore)
        state.history = try store.record(text: "Private", audio: nil, limit: 0)
        let index = try AppPaths(root: harness.root).support().appending(path: "History/history.json")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: index.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: index.path) }

        let packing = Task { await state.packSounds() }
        // It looks at the files off the main actor now.
        await Task.yield()
        state.historyRetention = .never
        await packing.value

        XCTAssertTrue(state.history.isEmpty)
    }

    /// A history that silently stops recording looks exactly like a history
    /// of someone who stopped dictating.
    func testAHistoryWriteFailureIsShown() async throws {
        try harness.installModelMarker()
        // A file where the History folder should be: every write fails.
        let support = try AppPaths(root: harness.root).support()
        FileManager.default.createFile(atPath: support.appending(path: "History").path, contents: Data())
        let state = harness.makeState()
        await state.refreshModelState()

        await dictate(state)

        let notice = try XCTUnwrap(state.lastNotice)
        XCTAssertEqual(notice.kind, .warning)
        XCTAssertEqual(notice.message, "This dictation couldn’t be saved.")
        XCTAssertFalse(notice.wordsDidNotLand, "the words reached the field; only the record of them failed")
        let shown = await harness.overlay.notices
        XCTAssertTrue(shown.contains { $0.message == notice.message })
    }

    /// A file where the History folder should be: every write fails.
    private func breakHistory() throws {
        let support = try AppPaths(root: harness.root).support()
        FileManager.default.createFile(atPath: support.appending(path: "History").path, contents: Data())
    }

    private var notSaved: String { L10n.mac("This dictation couldn’t be saved.") }

    /// The take is over and the panel has had time for anything late.
    private func waitForTheTakeToEnd(_ state: AppState) async throws {
        for _ in 0..<400 {
            let shown = await harness.overlay.notices
            if state.dictationState == .idle, !shown.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(400))
    }

    func testAMicrophoneGapIsShownOnceWithoutSound() async throws {
        try harness.installModelMarker()
        await harness.capture.setLostAudio(.milliseconds(2_600))
        let state = harness.makeState()
        await state.refreshModelState()

        await dictate(state)
        try await waitForTheTakeToEnd(state)

        let inserted = await harness.inserter.insertedTexts
        let shown = await harness.overlay.notices.map(\.message)
        XCTAssertEqual(inserted, ["Ping test"])
        XCTAssertEqual(state.history.first?.text, "Ping test")
        XCTAssertEqual(shown, ["The microphone cut out for 3 s. Check the text."])
        XCTAssertEqual(harness.sounds.playCount, 0)
    }

    /// One notice per take. When History cannot keep a take that has its own
    /// notice, History's sentence joins that notice: the panel gets one
    /// notice and VoiceOver says it once.
    func testAHistoryFailureJoinsAFailedInsertionsNotice() async throws {
        try harness.installModelMarker()
        try breakHistory()
        let state = harness.makeState()
        await state.refreshModelState()
        await harness.inserter.setError(.accessibilityPermissionDenied)

        await dictate(state)
        try await waitForTheTakeToEnd(state)

        let notice = try XCTUnwrap(state.lastNotice)
        XCTAssertEqual(notice.topic, .notPasted)
        XCTAssertTrue(notice.message.hasSuffix(notSaved))
        XCTAssertEqual(notice.recoverableText, "Ping test")
        XCTAssertTrue(notice.wordsDidNotLand)
        XCTAssertEqual(state.recoveredText, "Ping test")
        let shown = await harness.overlay.notices.map(\.message)
        XCTAssertEqual(shown, [notice.message], "one notice per take")
    }

    func testManualPasteAfterHistoryFailedDoesNotLeaveAnUnfinishedTake() async throws {
        try harness.installModelMarker()
        try breakHistory()
        let state = harness.makeState()
        await state.refreshModelState()
        await harness.inserter.setError(.accessibilityPermissionDenied)
        await dictate(state)
        try await waitForTheTakeToEnd(state)
        let sound = try AppPaths(root: harness.root).takes().appending(path: "test-take.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sound.path))
        XCTAssertEqual(state.recoveredText, "Ping test")

        await harness.inserter.setError(nil)
        state.pasteLastTake()
        for _ in 0..<12_000 where FileManager.default.fileExists(atPath: sound.path) {
            try await Task.sleep(for: .milliseconds(5))
        }
        let pasted = await harness.inserter.insertedTexts
        XCTAssertEqual(pasted, ["Ping test"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: sound.path))
        XCTAssertTrue(state.history.isEmpty)
    }

    /// A take whose heard words are now kept nowhere is no longer mere info.
    func testAHistoryFailureJoinsATakenBackTakesNotice() async throws {
        try harness.installModelMarker()
        try breakHistory()
        harness.transcription.text = "Scratch that."
        let state = harness.makeState()
        await state.refreshModelState()

        await dictate(state)
        try await waitForTheTakeToEnd(state)

        let notice = try XCTUnwrap(state.lastNotice)
        XCTAssertTrue(notice.message.hasSuffix(notSaved))
        XCTAssertEqual(notice.kind, .warning)
        let shown = await harness.overlay.notices.map(\.message)
        XCTAssertEqual(shown, [notice.message], "one notice per take")
    }

    /// A full disk stops the take and keeps History from copying it. Both are
    /// said, in one notice.
    func testAHistoryFailureJoinsTheDiskStopNotice() async throws {
        try harness.installModelMarker()
        try breakHistory()
        let state = harness.makeState()
        await state.refreshModelState()
        harness.monitor.onPress?()
        for _ in 0..<12_000 where state.dictationState != .listening {
            try await Task.sleep(for: .milliseconds(5))
        }
        let active = await harness.capture.session
        let session = try XCTUnwrap(active)
        let signalLimit = try XCTUnwrap(harness.captureMemoryLimit)

        signalLimit(session)
        try await waitForTheTakeToEnd(state)

        let notice = try XCTUnwrap(state.lastNotice)
        XCTAssertEqual(notice.topic, .stoppedEarly)
        XCTAssertTrue(notice.message.hasSuffix(notSaved))
        XCTAssertEqual(notice.kind, .warning)
        let shown = await harness.overlay.notices.map(\.message)
        XCTAssertEqual(shown, [notice.message], "one notice per take")
    }

    /// The Mac sleeping stops the take; History failing too is the same take.
    func testAHistoryFailureJoinsTheSleepStopNotice() async throws {
        try harness.installModelMarker()
        try breakHistory()
        let state = harness.makeState()
        await state.refreshModelState()
        harness.monitor.onPress?()
        for _ in 0..<12_000 where state.dictationState != .listening {
            try await Task.sleep(for: .milliseconds(5))
        }

        harness.workspaceNotifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await waitForTheTakeToEnd(state)

        let notice = try XCTUnwrap(state.lastNotice)
        XCTAssertEqual(notice.topic, .stoppedEarly)
        XCTAssertTrue(notice.message.hasSuffix(notSaved))
        XCTAssertEqual(notice.kind, .warning)
        let shown = await harness.overlay.notices.map(\.message)
        XCTAssertEqual(shown, [notice.message], "one notice per take")
    }

    /// The panel can draw late, which is why the controller queues its
    /// commands in order. History's sentence rides in that queue, so a slow
    /// draw cannot put the take's notice on top of it.
    func testAHistoryFailureSurvivesASlowPanel() async throws {
        try harness.installModelMarker()
        try breakHistory()
        await harness.overlay.drawSlowly(.transcribing, taking: .milliseconds(300))
        let state = harness.makeState()
        await state.refreshModelState()
        await harness.inserter.setError(.accessibilityPermissionDenied)

        await dictate(state)
        try await waitForTheTakeToEnd(state)

        let notice = try XCTUnwrap(state.lastNotice)
        XCTAssertTrue(notice.message.hasSuffix(notSaved))
        let shown = await harness.overlay.notices.map(\.message)
        XCTAssertEqual(shown, [notice.message], "one notice per take, and the last one on screen")
    }

    func testStreamLongTakesSwitchDefaultsOffAndPropagatesWhenEnabled() async throws {
        try harness.installModelMarker()
        // Only a take that is read from its samples can be read in pieces.
        harness.recognizer = ReadinessControlledRecognizer()
        let state = harness.makeState()
        await state.refreshModelState()

        XCTAssertFalse(harness.defaults.bool(forKey: AppState.streamLongTakesKey))
        await dictate(state)
        let firstHistory = await harness.capture.streamsUnbrokenSpeechHistory
        XCTAssertEqual(firstHistory, [false], "unbroken streaming must stay off by default")

        harness.defaults.set(true, forKey: AppState.streamLongTakesKey)
        await dictate(state)
        XCTAssertEqual(state.controller?.streamsUnbrokenTakes, true, "the switch counts from the next take on")
        XCTAssertEqual(state.controller?.streamsUnbrokenEnglishTakes, true)
        let updatedHistory = await harness.capture.streamsUnbrokenSpeechHistory
        XCTAssertEqual(updatedHistory, [false, false], "no second recognizer leads here, so the take is read whole")
    }
}
