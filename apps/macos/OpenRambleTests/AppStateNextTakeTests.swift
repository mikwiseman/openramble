import AppKit
import DictationCore
import os
import XCTest

private struct TestSpeakers: SoundVolumeDriving {
    private let level = OSAllocatedUnfairLock(initialState: 0.8)
    private let starts = OSAllocatedUnfairLock(initialState: 0)
    var current: Double { level.withLock { $0 } }
    var checks: Int { starts.withLock { $0 } }

    func output(isMusicPaused: Bool) -> SoundOutput? {
        starts.withLock { $0 += 1 }
        let volume = current
        return SoundOutput(device: "speakers", volume: volume, sound: PlayingSound(
            route: .speakers, isPlaying: true, isInCall: false, volume: volume * 100 - 100, softest: -100
        ))
    }

    func stillCurrent(_ output: SoundOutput) -> Bool { isSpeakerOutput(output.device) && current == output.volume }
    func isSpeakerOutput(_ device: String) -> Bool { device == "speakers" }
    func volume(of device: String) -> Double? { current }
    func levels(at position: Double, of device: String) -> (volume: Double, softest: Double)? {
        (position * 100 - 100, -100)
    }
    func volume(at decibels: Double, of device: String) -> Double? { decibels / 100 + 1 }
    func setVolume(_ volume: Double, of device: String) { level.withLock { $0 = volume } }
}

/// The person presses the key again while their last words are still being
/// written. What the key, Escape and the block do then.
@MainActor
final class AppStateNextTakeTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
        harness.transcription.delay = .milliseconds(300)
        harness.inserter.frontmost = app("Letter")
    }

    override func tearDown() async throws { harness.tearDown() }

    private func app(_ name: String) -> TargetApplication {
        TargetApplication(bundleIdentifier: "test.\(name)", processIdentifier: 7, localizedName: name)
    }

    private func until(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () async -> Bool
    ) async throws {
        for _ in 0..<1_000 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("waited in vain for \(what)", file: file, line: line)
        throw CancellationError()
    }

    /// The first take is said and not written yet.
    private func firstTakeIsBeingWritten() async throws -> AppState {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        harness.monitor.onPress?()
        try await until("the microphone") { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await until("the recognizer") { state.dictationState == .transcribing }
        // The microphone is free again.
        try await until("the microphone to close") { await harness.capture.stopCount == 1 }
        return state
    }

    private func pressAgain() async throws {
        harness.monitor.onPress?()
        try await until("the second microphone") { await harness.capture.startCount == 2 }
    }

    func testQueuedWakeKeepsSoundDownAndBothDotsRedUntilSleep() async throws {
        let speakers = TestSpeakers()
        harness.soundVolumeDriver = speakers
        try harness.installModelMarker()
        let state = harness.makeState()
        state.autoPauseMedia = false
        state.quieterSound = true
        await state.refreshModelState()

        harness.monitor.onPress?()
        try await until("the first red dot") { await harness.overlay.presentedStates.last == .listening }
        try await until("quieter sound") { speakers.current < 0.8 }
        harness.monitor.onRelease?()
        try await until("the first microphone to close") { await harness.capture.stopCount == 1 }
        await harness.capture.holdWake()
        try await pressAgain()
        try await until("the second microphone to wait for sound") { await harness.capture.isWaitingForWake }
        XCTAssertNotEqual(state.menuBarState, .listening)
        XCTAssertEqual(speakers.checks, 1)

        await harness.capture.releaseWake()
        try await until("the second red dot") {
            await harness.overlay.presentedStates.filter { $0 == .listening }.count == 2
        }
        XCTAssertEqual(state.menuBarState, .listening)
        // The first take would restore the volume after 350 ms.
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(state.dictationState, .transcribing)
        XCTAssertEqual(state.menuBarState, .listening)
        XCTAssertEqual(speakers.current, 0.65, accuracy: 0.001)

        harness.workspaceNotifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await until("the second microphone to close") { await harness.capture.stopCount == 2 }
        XCTAssertNotEqual(state.menuBarState, .listening)
        try await until("both takes") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
        try await until("the original volume") { speakers.current == 0.8 }
        XCTAssertEqual(speakers.checks, 2, "handover of a stopped take must leave the sound alone")
        XCTAssertEqual(state.menuBarState, .idle)
    }

    func testSoundSwitchFollowsTheAwakeQueuedMicrophone() async throws {
        let speakers = TestSpeakers()
        harness.soundVolumeDriver = speakers
        harness.defaults.set(false, forKey: RoadmapKeys.quieterSound)
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        try await until("the second red dot") { state.menuBarState == .listening }
        XCTAssertEqual(state.dictationState, .transcribing)
        XCTAssertEqual(speakers.checks, 0)

        state.quieterSound = true
        state.quieterSoundController.settleForTests()
        XCTAssertEqual(speakers.current, 0.65, accuracy: 0.001)
        state.quieterSound = false
        state.quieterSound = true
        state.quieterSoundController.macWoke()
        state.quieterSoundController.settleForTests()
        XCTAssertEqual(speakers.current, 0.65, accuracy: 0.001)

        harness.monitor.onRelease?()
        try await until("both takes") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
        try await until("the original volume") { speakers.current == 0.8 }
    }

    func testBothTakesLandInTheirOwnWindows() async throws {
        let state = try await firstTakeIsBeingWritten()
        harness.inserter.frontmost = app("Chat")
        try await pressAgain()
        XCTAssertEqual(state.dictationState, .transcribing)
        harness.monitor.onRelease?()
        try await until("both") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
        let destinations = await harness.inserter.destinations
        XCTAssertEqual(destinations.map { $0?.localizedName }, ["Letter", "Chat"])
        let isRecording = await harness.capture.isRecording
        XCTAssertFalse(isRecording)
    }

    /// Words that go to the app they were started in go there take by take:
    /// the app of the take being written is not the next one's.
    func testTheAppOfTheFirstTakeIsNotTheNextOnes() async throws {
        let state = try await firstTakeIsBeingWritten()
        // Turned on while the first take runs, or before it: the same.
        state.targetAppLockEnabled = true
        state.lockOriginTargetIfNeeded(app("Letter"))
        harness.inserter.frontmost = app("Chat")
        try await pressAgain()
        harness.monitor.onRelease?()
        // The person looks at a third window before either text is there.
        harness.inserter.frontmost = app("Reading")
        try await until("the second to be the one that runs") {
            state.lockedOriginTarget?.localizedName != "Letter" && state.lockedOriginTarget != nil
        }
        XCTAssertEqual(state.lockedOriginTarget?.localizedName, "Chat")
        try await until("both") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
        let destinations = await harness.inserter.destinations
        XCTAssertEqual(destinations.map { $0?.localizedName }, ["Letter", "Chat"])
    }

    /// Right ⌘ and Return, pressed long enough after the first take for a
    /// microphone to be open.
    func testAShortcutDropsOnlyWhatItsKeyBegan() async throws {
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        harness.monitor.onAbortShortcut?()
        try await until("the first") { state.dictationState == .idle }
        let (inserted, isRecording) = await (harness.inserter.insertedTexts, harness.capture.isRecording)
        XCTAssertEqual(inserted, ["Ping test"])
        XCTAssertFalse(isRecording)
    }

    func testEscapeTakesBackTheTakeSaidLast() async throws {
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        harness.monitor.onEscape?()
        XCTAssertEqual(state.dictationState, .transcribing)
        XCTAssertEqual(state.lastNotice?.message, L10n.tr("Dictation cancelled."))
        try await until("the first") { state.dictationState == .idle }
        let (inserted, isRecording) = await (harness.inserter.insertedTexts, harness.capture.isRecording)
        XCTAssertEqual(inserted, ["Ping test"])
        XCTAssertFalse(isRecording)
    }

    func testADoubleTapListensHandsFree() async throws {
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        harness.monitor.onDoubleTap?()
        XCTAssertTrue(state.isHandsFreeActive)
        XCTAssertTrue(harness.monitor.isHandsFreeActive, "the next press has to stop it")
        try await until("the second to be the one that runs") { state.dictationState == .listening }
        XCTAssertTrue(harness.monitor.isHandsFreeActive)
        harness.monitor.onSingleTapWhileHandsFree?()
        XCTAssertFalse(harness.monitor.isHandsFreeActive, "the next press is a new take")
        try await until("both") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
    }

    /// The release never comes on a Mac that sleeps, and the microphone must
    /// not stay on.
    func testSleepEndsTheTakeThatIsBeingSaid() async throws {
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        harness.workspaceNotifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await until("both") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
        let isRecording = await harness.capture.isRecording
        XCTAssertFalse(isRecording)
    }

    /// The first words cannot land while the second take is on its way. Nobody
    /// has seen them, so the block shows them when that one is over.
    func testWordsThatCouldNotLandMeanwhileAreShownAfterwards() async throws {
        await harness.inserter.setError(.pasteNotRead)
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        harness.monitor.onRelease?()
        try await until("the first to fail") { state.recoveredText != nil }
        await harness.inserter.setError(nil)
        harness.transcription.text = "Second take"
        try await until("the second") { await harness.inserter.insertedTexts.count == 1 && state.dictationState == .idle }
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
        XCTAssertEqual(state.recoveredText, "Ping test")
        XCTAssertEqual(Set(state.history.map(\.text)), ["Ping test", "Second take"])
    }
}
