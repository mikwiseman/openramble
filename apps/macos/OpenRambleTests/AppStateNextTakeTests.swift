import AppKit
import DictationCore
import os
import XCTest

struct TestSpeakers: SoundVolumeDriving {
    private let level = OSAllocatedUnfairLock(initialState: 0.8)
    private let starts = OSAllocatedUnfairLock(initialState: 0)
    var current: Double { level.withLock { $0 } }
    var checks: Int { starts.withLock { $0 } }
    var isInCall: Bool { false }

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
        for _ in 0..<12_000 {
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

    private func startHandsFree(on speakers: TestSpeakers) async throws -> AppState {
        harness.soundVolumeDriver = speakers
        try harness.installModelMarker()
        let state = harness.makeState()
        state.quieterSound = true
        await state.refreshModelState()
        harness.monitor.onDoubleTap?()
        try await until("hands-free") { state.isHandsFreeActive && state.dictationState == .listening }
        return state
    }

    func testSpaceGivesBackTheSpeakersAndResumeUsesTheirNewLevel() async throws {
        let speakers = TestSpeakers()
        let state = try await startHandsFree(on: speakers)
        try await until("quieter sound") { speakers.current < 0.8 }
        XCTAssertTrue(state.handleHandsFreeSpacebar())
        try await until("the music during the pause") { speakers.current == 0.8 }

        state.quieterSound = false
        state.quieterSound = true
        state.quieterSoundController.settleForTests()
        XCTAssertEqual(speakers.checks, 1, "the switch must respect the pause")
        speakers.setVolume(0.7, of: "speakers")
        XCTAssertTrue(state.handleHandsFreeSpacebar())
        state.quieterSoundController.settleForTests()
        XCTAssertEqual(speakers.current, 0.55, accuracy: 0.001)

        harness.monitor.onSingleTapWhileHandsFree?()
        try await until("the new volume") { speakers.current == 0.7 && state.dictationState == .idle }
    }

    func testMicrophoneWakingDuringAPauseLeavesSoundAloneUntilResume() async throws {
        let speakers = TestSpeakers()
        await harness.capture.holdWake()
        let state = try await startHandsFree(on: speakers)
        try await until("the wait for sound") { await harness.capture.isWaitingForWake }
        XCTAssertTrue(state.handleHandsFreeSpacebar())
        XCTAssertTrue(state.handleHandsFreeSpacebar())
        state.quieterSoundController.settleForTests()
        XCTAssertEqual(speakers.checks, 0, "resume must still wait for the microphone")

        XCTAssertTrue(state.handleHandsFreeSpacebar())
        await harness.capture.releaseWake()
        try await until("the awake microphone") { state.menuBarState == .listening }
        state.quieterSoundController.settleForTests()
        XCTAssertEqual(speakers.checks, 0)

        XCTAssertTrue(state.handleHandsFreeSpacebar())
        state.quieterSoundController.settleForTests()
        XCTAssertEqual(speakers.current, 0.65, accuracy: 0.001)
        state.cancelCurrentDictation()
        try await until("the original volume") { speakers.current == 0.8 }
    }

    func testEndingWhilePausedDoesNotLeaveTheNextTakeAtFullVolume() async throws {
        let speakers = TestSpeakers()
        let state = try await startHandsFree(on: speakers)
        try await until("quieter sound") { speakers.current < 0.8 }
        XCTAssertTrue(state.handleHandsFreeSpacebar())
        try await until("the original volume") { speakers.current == 0.8 }
        harness.monitor.onSingleTapWhileHandsFree?()
        try await until("the first microphone to close") { await harness.capture.stopCount == 1 }
        try await pressAgain()
        try await until("the second microphone") { state.menuBarState == .listening }
        state.quieterSoundController.settleForTests()
        XCTAssertEqual(speakers.current, 0.65, accuracy: 0.001)
        harness.monitor.onRelease?()
        try await until("both takes") { state.dictationState == .idle && speakers.current == 0.8 }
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

    func testEditingProgressDoesNotReplaceTheNextTakesPreview() async throws {
        try harness.installModelMarker()
        let panel = EditPreviews()
        harness.overlayOverride = panel
        harness.focusedField.selected = "A sentence to edit."
        let state = harness.makeState()
        await state.refreshModelState()
        state.refreshPermissions()
        harness.editSelectionMonitor.onPress?()
        try await until("editing") { state.dictationState == .listening }
        XCTAssertEqual(panel.previews.count, 1)
        harness.editSelectionMonitor.onPress?()
        XCTAssertEqual(state.dictationState, .transcribing)
        try await pressAgain()
        harness.monitor.onRelease?()
        try await until("both pastes") { await self.harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
        XCTAssertNotNil(harness.intelligence.lastRewrite)
        XCTAssertEqual(panel.previews.count, 1, "only the initial instruction belongs to this window")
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

    /// Use the app's callbacks without installing system event monitors.
    private func makeButtons(for state: AppState) -> HardwareTriggerController {
        let buttons = HardwareTriggerController(defaults: harness.defaults, isTrusted: { false })
        buttons.setMouseSideButtonsEnabled(true)
        buttons.setBluetoothClickerEnabled(true)
        buttons.onCommand = state.hardwareTriggers.onCommand
        buttons.isRecordingProvider = state.hardwareTriggers.isRecordingProvider
        return buttons
    }

    func testMouseHoldStartsAndEndsTheNextTakeWhileTheFirstIsTranscribing() async throws {
        let state = try await firstTakeIsBeingWritten()
        let buttons = makeButtons(for: state)
        let back = HardwareTriggerSource.mouseSideButton(buttonNumber: 3)
        harness.inserter.frontmost = app("Chat")

        buttons.process(.down(source: back, timestamp: 1), isRecording: buttons.isRecordingProvider())
        XCTAssertTrue(buttons.isRecordingProvider())
        try await until("the second microphone") { await harness.capture.startCount == 2 }
        XCTAssertEqual(state.dictationState, .transcribing)
        XCTAssertFalse(state.isHandsFreeActive)

        let release = HardwareTriggerEvent.up(source: back, timestamp: 2)
        XCTAssertEqual(buttons.process(release, isRecording: buttons.isRecordingProvider()), .stop)
        XCTAssertFalse(buttons.isRecordingProvider())
        try await until("both") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
        let destinations = await harness.inserter.destinations
        XCTAssertEqual(destinations.map { $0?.localizedName }, ["Letter", "Chat"])
    }

    /// The dictation key can be the ⌘ of ⌘C, pressed while a side button is held.
    func testTheKeyboardLeavesATakeOfTheMouseAlone() async throws {
        let state = try await firstTakeIsBeingWritten()
        let buttons = makeButtons(for: state)
        let back = HardwareTriggerSource.mouseSideButton(buttonNumber: 3)
        buttons.process(.down(source: back, timestamp: 1), isRecording: buttons.isRecordingProvider())
        try await until("the second microphone") { await harness.capture.startCount == 2 }

        harness.monitor.onPress?()
        harness.monitor.onAbortShortcut?()
        XCTAssertTrue(buttons.isRecordingProvider(), "the shortcut began nothing, so it drops nothing")
        harness.monitor.onPress?()
        harness.monitor.onRelease?()
        XCTAssertTrue(buttons.isRecordingProvider(), "the side button is still held")

        let release = HardwareTriggerEvent.up(source: back, timestamp: 2)
        XCTAssertEqual(buttons.process(release, isRecording: buttons.isRecordingProvider()), .stop)
        try await until("both") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
    }

    func testClickerStartsAndEndsTheNextTakeWhileTheFirstIsInserting() async throws {
        await harness.inserter.holdInsertions()
        defer { Task { await harness.inserter.releaseInsertions() } }
        let state = try await firstTakeIsBeingWritten()
        let buttons = makeButtons(for: state)
        let clicker = HardwareTriggerSource.bluetoothClicker(keyCode: 0x74)
        try await until("the first paste") { state.dictationState == .inserting }

        buttons.process(.down(source: clicker, timestamp: 1), isRecording: buttons.isRecordingProvider())
        buttons.process(.up(source: clicker, timestamp: 1.1), isRecording: buttons.isRecordingProvider())
        XCTAssertTrue(buttons.isRecordingProvider())
        XCTAssertTrue(state.isHandsFreeActive)
        try await until("the second microphone") { await harness.capture.startCount == 2 }

        let stop = HardwareTriggerEvent.down(source: clicker, timestamp: 2)
        XCTAssertEqual(buttons.process(stop, isRecording: buttons.isRecordingProvider()), .stop)
        XCTAssertFalse(buttons.isRecordingProvider())
        XCTAssertFalse(state.isHandsFreeActive)
        try await until("the second microphone to close") { await harness.capture.stopCount == 2 }
        XCTAssertEqual(state.dictationState, .inserting)
        await harness.inserter.releaseInsertions()
        try await until("both") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
    }

    /// Paste Last also shows .inserting, but the dictation controller is idle.
    func testMouseTapDuringPasteLastDoesNotOpenTheMicrophone() async throws {
        let state = try await firstTakeIsBeingWritten()
        try await until("the first") { state.dictationState == .idle && state.lastTakeText != nil }
        let buttons = makeButtons(for: state)
        let back = HardwareTriggerSource.mouseSideButton(buttonNumber: 3)

        state.pasteLastTake()
        XCTAssertTrue(state.isRecoveryOperationActive)
        buttons.process(.down(source: back, timestamp: 1), isRecording: buttons.isRecordingProvider())
        XCTAssertEqual(state.dictationState, .inserting)
        buttons.process(.up(source: back, timestamp: 1.1), isRecording: buttons.isRecordingProvider())

        try await until("the paste") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
        let starts = await harness.capture.startCount
        XCTAssertEqual(starts, 1)
    }

    /// Words go to the app they were started in, take by take, also when the person
    /// looks at a third window meanwhile.
    func testTheAppOfTheFirstTakeIsNotTheNextOnes() async throws {
        let state = try await firstTakeIsBeingWritten()
        harness.inserter.frontmost = app("Chat")
        try await pressAgain()
        harness.monitor.onRelease?()
        // Before either text is there.
        harness.inserter.frontmost = app("Reading")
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

    /// A short answer, then the key again for ⌘C. The app was busy, so the first
    /// key-up and the second key-down arrive together.
    func testAShortcutAfterALateReleaseKeepsTheShortAnswer() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        let source = FakeHotkeyEventSource()
        let keys = GlobalHotkeyMonitor(source: source)
        keys.onPress = harness.monitor.onPress
        keys.onRelease = harness.monitor.onRelease
        keys.onAbortShortcut = harness.monitor.onAbortShortcut
        keys.start()
        defer { keys.stop() }
        let key = keys.hotkey
        let start = Date(timeIntervalSinceReferenceDate: 100)
        func send(down: Bool, after seconds: TimeInterval) {
            source.sendFlags(HotkeyEvent(
                keyCode: key.keyCode, rawFlags: down ? key.sideMask : 0, at: start.addingTimeInterval(seconds)
            ))
        }

        send(down: true, after: 0)
        try await until("the microphone") { state.dictationState == .listening }
        send(down: false, after: 0.3)
        send(down: true, after: 0.5)
        source.sendKeyDown(HotkeyEvent(keyCode: 8, rawFlags: key.sideMask, at: start.addingTimeInterval(0.7)))
        send(down: false, after: 0.8)

        try await until("the answer") { state.dictationState == .idle }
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

    /// The second take has its first words when Escape comes.
    private func escapeAfterTheFirstWordsOfTheSecondTake() async throws -> AppState {
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setSamplesText("Second take")
        harness.recognizer = recognizer
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        await harness.capture.commit([Float](repeating: 0.1, count: 32_000))
        try await until("the words of the second") { state.controller?.waitingTakeDraft != nil }
        harness.monitor.onEscape?()
        try await until("the first") { state.dictationState == .idle }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ping test"])
        return state
    }

    /// Pressed by accident, Escape takes back the second take, and its words can
    /// be had again like those of any other take.
    func testEscapeKeepsTheWordsOfTheSecondTakeAsADraft() async throws {
        let state = try await escapeAfterTheFirstWordsOfTheSecondTake()
        XCTAssertEqual(state.pendingRecoveryDrafts.map(\.partialTranscript), ["Second take"])
        XCTAssertEqual(state.pendingRecoveryDrafts.map(\.status), [.canceledRecoverable])
    }

    func testWithoutHistoryEscapeKeepsNoWordsOfTheSecondTake() async throws {
        harness.defaults.set("never", forKey: "historyRetention")
        let state = try await escapeAfterTheFirstWordsOfTheSecondTake()
        XCTAssertEqual(state.crashRecoveryDraftStore?.loadAll().count, 0)
    }

    func testTheNextHandsFreeTakeStaysPausedThroughTheFirstPaste() async throws {
        await harness.inserter.holdInsertions()
        let state = try await firstTakeIsBeingWritten()
        try await until("the first paste") { state.dictationState == .inserting }
        try await pressAgain()
        try await until("the second microphone") { state.microphoneHears }
        harness.monitor.onDoubleTap?()
        let first = state.ramblePauseState
        XCTAssertTrue(state.handleHandsFreeSpacebar())
        XCTAssertTrue(harness.capture.pause.withLock { $0 })
        XCTAssertTrue(state.isRamblePaused)
        XCTAssertEqual(state.ramblePauseState, first, "the first draft has no new pause")

        await harness.inserter.releaseInsertions()
        try await until("handover") { state.dictationState == .listening }
        XCTAssertTrue(state.isRamblePaused)
        XCTAssertTrue(state.ramblePauseState.isPaused)
        XCTAssertTrue(state.handleHandsFreeSpacebar())
        XCTAssertFalse(harness.capture.pause.withLock { $0 })
        XCTAssertFalse(state.isRamblePaused)
        harness.monitor.onSingleTapWhileHandsFree?()
        try await until("both takes") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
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

    /// Which key finishes a take without holding is news once, and once more for another key.
    func testTheKeyThatFinishesIsShownOnce() async throws {
        let overlay = DictationOverlay(announcer: FakeAnnouncer())
        harness.overlayOverride = overlay
        await harness.capture.holdWake()
        let state = try await startHandsFree(on: TestSpeakers())
        try await until("the wait for sound") { await harness.capture.isWaitingForWake }
        state.cancelCurrentDictation()
        await harness.capture.releaseWake()
        try await until("the cancelled take") {
            state.dictationState == .idle && !state.isHandsFreeActive && overlay.shownTake.state == .idle
        }
        XCTAssertNil(harness.defaults.object(forKey: "shownFinishKey"))
        func showsTheKey() async throws -> Bool {
            if !state.isHandsFreeActive { harness.monitor.onDoubleTap?() }
            try await until("the window") { overlay.shownTake.content.mark == .handsFree }
            let shows = overlay.shownTake.content.showsKeyCap
            if shows {
                try await until("the drawn key") {
                    harness.defaults.stringArray(forKey: "shownFinishKey")?.contains(state.hotkey.rawValue) == true
                }
            }
            harness.monitor.onSingleTapWhileHandsFree?()
            try await until("the end") { state.dictationState == .idle && overlay.shownTake.handsFreeFinishKey == nil }
            return shows
        }
        var shows: [Bool] = []
        for key in [state.hotkey, state.hotkey, .rightOption, .rightOption, state.hotkey] {
            state.hotkey = key
            shows.append(try await showsTheKey())
        }
        XCTAssertEqual(shows, [true, false, true, false, false])
    }

    func testSilenceEndsHandsFreeWhileThePreviousPausedTakeIsBeingWritten() async throws {
        let state = try await startHandsFree(on: TestSpeakers())
        state.handsFreeEnd = .two
        XCTAssertTrue(state.handleHandsFreeSpacebar())
        harness.monitor.onSingleTapWhileHandsFree?()
        try await until("the first microphone to close") { await harness.capture.stopCount == 1 }
        try await pressAgain()
        try await until("the second microphone to hear") { state.microphoneHears }
        harness.monitor.onDoubleTap?()
        XCTAssertEqual(state.dictationState, .transcribing)

        let start = ContinuousClock.now
        state.registerInputLevel(0.3, at: start)
        state.registerInputLevel(0, at: start + .seconds(1))
        state.registerInputLevel(0, at: start + .seconds(3))
        XCTAssertFalse(state.microphoneHears)
        XCTAssertFalse(state.isHandsFreeActive)
        try await until("both takes") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
    }

    /// The second one listens while the paused one is written. No window may say "Paused" or "Writing" then.
    func testTheNextTakeLooksLikeListeningAfterAPausedOne() async throws {
        let overlay = DictationOverlay(announcer: FakeAnnouncer())
        harness.overlayOverride = overlay
        let state = try await startHandsFree(on: TestSpeakers())
        XCTAssertTrue(state.handleHandsFreeSpacebar())
        XCTAssertTrue(overlay.shownTake.isRamblePaused)
        harness.monitor.onSingleTapWhileHandsFree?()
        try await until("the first microphone to close") { await harness.capture.stopCount == 1 }
        try await pressAgain()
        try await until("the second microphone to hear") { state.microphoneHears }
        XCTAssertEqual(state.dictationState, .transcribing)
        XCTAssertFalse(overlay.shownTake.isRamblePaused)
        harness.monitor.onRelease?()
        try await until("both takes") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
    }

    func testTheQuietBeforeHandoverCountsTowardsTheSamePause() async throws {
        await harness.inserter.holdInsertions()
        let state = try await firstTakeIsBeingWritten()
        state.handsFreeEnd = .five
        try await until("the first paste") { state.dictationState == .inserting }
        try await pressAgain()
        try await until("the second microphone to hear") { state.microphoneHears }
        harness.monitor.onDoubleTap?()
        XCTAssertEqual(state.dictationState, .inserting)

        let start = ContinuousClock.now
        state.registerInputLevel(0.3, at: start)
        let quiet = start + .milliseconds(100)
        state.registerInputLevel(0, at: quiet)
        await harness.inserter.releaseInsertions()
        try await until("handover") { state.dictationState == .listening }
        state.registerInputLevel(0, at: quiet + .milliseconds(4_999))
        XCTAssertTrue(state.microphoneHears)
        state.registerInputLevel(0, at: quiet + .seconds(5))
        XCTAssertFalse(state.microphoneHears)
        try await until("both takes") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
    }

    func testLevelsBeforeTheMicrophoneWakesCannotStartTheSilenceTimer() async throws {
        await harness.capture.holdWake()
        let state = try await startHandsFree(on: TestSpeakers())
        state.handsFreeEnd = .two
        let start = ContinuousClock.now
        state.registerInputLevel(0.3, at: start)
        await harness.capture.releaseWake()
        try await until("the microphone to hear") { state.microphoneHears }
        state.registerInputLevel(0, at: start + .seconds(1))
        state.registerInputLevel(0, at: start + .seconds(3))
        XCTAssertTrue(state.isHandsFreeActive)
        harness.monitor.onSingleTapWhileHandsFree?()
        try await until("the take") { state.dictationState == .idle }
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
        try await until("stop notice") { await self.harness.overlay.notices.contains { $0.topic == .stoppedEarly } }
        let shown = await harness.overlay.notices
        XCTAssertEqual(shown.filter { $0.topic == .stoppedEarly }.map(\.isOfEarlierTake), [false])
    }

    func testDeleteAllForgetsWordsHiddenBehindTheSecondTake() async throws {
        await harness.inserter.setError(.pasteNotRead)
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        harness.monitor.onRelease?()
        try await until("the second take") {
            state.recoveredText != nil && state.dictationState == .transcribing && state.waitingWords == nil
        }
        state.clearHistory()
        await harness.inserter.setError(nil)
        try await until("the second paste") {
            await harness.inserter.insertedTexts.count == 1 && state.dictationState == .idle
        }
        XCTAssertNil(state.waitingWords)
        XCTAssertNil(state.recoveredText)
        XCTAssertTrue(state.history.isEmpty)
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

        // Now it was seen, and the dictation after it takes it away for good.
        harness.transcription.text = "Third take"
        harness.monitor.onPress?()
        try await until("the third to be heard") { state.dictationState == .listening }
        XCTAssertNil(state.waitingWords)
        harness.monitor.onRelease?()
        try await until("the third") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
        XCTAssertNil(state.waitingWords)
        XCTAssertEqual(menuRows(state), [])
    }

    private func twoTakesThatCannotLand(_ failure: TextInsertionError = .clipboardWriteFailed) async throws -> AppState {
        await harness.inserter.setError(failure)
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        harness.monitor.onRelease?()
        try await until("the first to fail") { state.recoveredText != nil }
        harness.transcription.text = "Second take"
        try await until("both takes") { state.dictationState == .idle && state.waitingWords != nil }
        return state
    }

    func testWithoutHistoryBothTakesWaitInOrder() async throws {
        harness.defaults.set("never", forKey: "historyRetention")
        let block = RecordingWaitingOverlay()
        harness.overlayOverride = block
        let state = try await twoTakesThatCannotLand()
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
        XCTAssertEqual(state.recoveredText, "Ping test")
        XCTAssertEqual(block.shown.compactMap { $0?.words }, ["Ping test"])

        block.onWaitingLater?()
        XCTAssertEqual(state.waitingWords?.words, "Second take")
        XCTAssertEqual(state.recoveredText, "Second take")
        XCTAssertEqual(block.shown.last, state.waitingWords)
        harness.monitor.onEscape?()
        XCTAssertNil(state.waitingWords)
    }

    func testWithoutHistoryTheMenuKeepsBothTakesPutOff() async throws {
        harness.defaults.set("never", forKey: "historyRetention")
        let state = try await twoTakesThatCannotLand()
        state.keepWaitingWordsForLater()
        state.keepWaitingWordsForLater()
        XCTAssertNil(state.waitingWords)
        XCTAssertEqual(menuRows(state), ["Second take"])
        state.copyTake(at: try XCTUnwrap(menuIndices(state).first))
        XCTAssertEqual(harness.copied, ["Second take"])

        XCTAssertEqual(menuRows(state), ["Ping test"], "putting off the second must not lose the first")
        await harness.inserter.setError(nil)
        state.pasteTake(at: try XCTUnwrap(menuIndices(state).first))
        try await until("the first words") {
            await harness.inserter.insertedTexts == ["Ping test"] && state.dictationState == .idle
        }
        XCTAssertEqual(menuRows(state), [])
    }

    func testWithoutHistoryTheShortcutPastesBothTakesPutOffWhereTheMenuIsHidden() async throws {
        harness.defaults.set("never", forKey: "historyRetention")
        harness.defaults.set(AppPresence.dock.rawValue, forKey: "presence")
        let state = try await twoTakesThatCannotLand()
        state.keepWaitingWordsForLater()
        state.keepWaitingWordsForLater()
        await harness.inserter.setError(nil)
        state.pasteLastTake()
        try await until("the second words") { state.dictationState == .idle }
        state.pasteLastTake()
        try await until("the first words") { state.dictationState == .idle }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Second take", "Ping test"])
    }

    func testWithoutHistoryPastingTheFirstTakeRevealsTheSecond() async throws {
        harness.defaults.set("never", forKey: "historyRetention")
        let state = try await twoTakesThatCannotLand(.pasteNotRead)
        state.performWaitingAction()
        try await until("the failed retry") { state.dictationState == .idle }
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
        XCTAssertTrue(harness.copied.isEmpty)

        await harness.inserter.setError(nil)
        state.performWaitingAction()
        try await until("the first paste") { state.dictationState == .idle }
        XCTAssertEqual(state.waitingWords?.words, "Second take")
        state.performWaitingAction()
        try await until("the second paste") { state.dictationState == .idle }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ping test", "Second take"])
        XCTAssertNil(state.waitingWords)
    }

    func testWithoutHistoryCopyingTheFirstTakeLeavesTheSecondForMe() async throws {
        harness.defaults.set("never", forKey: "historyRetention")
        let state = try await twoTakesThatCannotLand(.pasteNotRead)
        XCTAssertTrue(harness.copied.isEmpty)
        harness.copyFailure = TextInsertionError.clipboardWriteFailed
        state.copyWaitingWords()
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
        XCTAssertEqual(state.waitingWords?.isCopied, false)
        harness.copyFailure = nil
        state.copyWaitingWords()
        XCTAssertEqual(harness.copied.last, "Ping test")
        XCTAssertEqual(state.waitingWords?.words, "Second take")
        XCTAssertEqual(state.waitingWords?.isCopied, false)
        state.copyWaitingWords()
        XCTAssertEqual(harness.copied.last, "Second take")
    }

    func testANewTakeLeavesTheOldestUnsavedWordsFirst() async throws {
        harness.defaults.set("never", forKey: "historyRetention")
        harness.waitingTapLimit = .milliseconds(50)
        let state = try await twoTakesThatCannotLand()
        harness.transcription.text = "Third take"
        harness.monitor.onPress?()
        try await until("the third microphone") { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await until("the third take") { state.dictationState == .idle }
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
        state.copyTake(at: try XCTUnwrap(state.menuTake))
        XCTAssertEqual(harness.copied.last, "Ping test")
        XCTAssertEqual(state.waitingWords?.words, "Second take")
        state.keepWaitingWordsForLater()
        XCTAssertEqual(state.waitingWords?.words, "Third take")
        state.keepWaitingWordsForLater()
        XCTAssertNil(state.waitingWords)
    }

    func testAnotherTakeWhileTheAutomaticCopyIsShowingCannotReplaceIt() async throws {
        harness.defaults.set("never", forKey: "historyRetention")
        await harness.inserter.setError(.pasteNotRead)
        let state = try await firstTakeIsBeingWritten()
        try await until("the first copy") { state.dictationState == .idle && state.waitingWords?.isCopied == true }
        harness.transcription.text = "Second take"
        try await pressAgain()
        harness.monitor.onRelease?()
        try await until("the second take") { state.dictationState == .idle }
        XCTAssertEqual(harness.copied, ["Ping test"])
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
        XCTAssertEqual(state.waitingWords?.isCopied, false)
        state.keepWaitingWordsForLater()
        XCTAssertEqual(state.waitingWords?.words, "Second take")
    }

    func testDeleteAllForgetsBothWaitingTakesWithoutHistory() async throws {
        harness.defaults.set("never", forKey: "historyRetention")
        let state = try await twoTakesThatCannotLand()
        state.clearHistory()
        try await until("deletion") { !state.isClearingHistory }
        XCTAssertNil(state.waitingWords)
        XCTAssertNil(state.recoveredText)
        XCTAssertNil(state.lastNotice?.recoverableText)
        XCTAssertTrue(state.menuTakes.isEmpty)
        XCTAssertFalse(state.canClearHistory)
    }

    func testQuittingForgetsBothWaitingTakesWithoutHistory() async throws {
        harness.defaults.set("never", forKey: "historyRetention")
        let state = try await twoTakesThatCannotLand()
        state.forgetWhatStaysUntilQuit()
        XCTAssertNil(state.waitingWords)
        XCTAssertNil(state.recoveredText)
        XCTAssertTrue(state.menuTakes.isEmpty)
        XCTAssertFalse(state.canClearHistory)
    }

    func testWithHistoryOnlyTheSecondTakeWaits() async throws {
        let state = try await twoTakesThatCannotLand(.pasteNotRead)
        XCTAssertEqual(Set(state.history.map(\.text)), ["Ping test", "Second take"])
        XCTAssertEqual(harness.copied, ["Ping test", "Second take"])
        XCTAssertEqual(state.waitingWords?.words, "Second take")
        state.keepWaitingWordsForLater()
        XCTAssertNil(state.waitingWords)
    }

    func testAFailedPasteLastCannotReplaceAnOlderUnsavedCard() async throws {
        harness.defaults.set("never", forKey: "historyRetention")
        let state = try await earlierCardWaits()
        await harness.inserter.setError(.pasteNotRead)
        state.pasteLastTake()
        try await until("the failed paste") { state.dictationState == .idle }
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
        XCTAssertEqual(state.lastTakeText, "Second take")
    }

    /// The card that comes back shows the first words; its button and the menu's row give
    /// those. The shortcut stays on the newest, and nothing promises more.
    func testTheCardThatComesBackActsOnItsOwnWords() async throws {
        try await earlierCardComesBack(isInHistory: true)
    }

    func testTheCardThatComesBackActsOnItsOwnWordsWithoutHistory() async throws {
        harness.defaults.set("never", forKey: "historyRetention")
        try await earlierCardComesBack(isInHistory: false)
    }

    /// Its copy, on Home too, and once more after it was copied.
    func testCopyOnTheCardThatComesBackCopiesWhatItShows() async throws {
        await harness.inserter.setError(.pasteNotRead)
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        harness.monitor.onRelease?()
        try await until("the first to fail") { state.recoveredText != nil }
        await harness.inserter.setError(nil)
        harness.transcription.text = "Second take"
        try await until("the second") { await harness.inserter.insertedTexts.count == 1 && state.dictationState == .idle }
        XCTAssertEqual(state.waitingWords?.isCopied, true)
        state.copyLastDictation()
        XCTAssertEqual(harness.copied.last, "Second take")
        state.copyWaitingWords()
        XCTAssertEqual(harness.copied.last, "Ping test")
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
    }

    private func earlierCardComesBack(isInHistory: Bool) async throws {
        let block = RecordingWaitingOverlay()
        harness.overlayOverride = block
        let state = try await earlierCardWaits()
        XCTAssertEqual(state.history.isEmpty, !isInHistory)

        XCTAssertEqual(menuRows(state), ["Ping test"], "the menu's row is for the words that wait")
        XCTAssertEqual(state.lastTakeText, "Second take")

        block.onWaitingLater?()
        XCTAssertNil(state.waitingWords)
        guard !isInHistory else {
            XCTAssertEqual(block.outcomes, [.kept(inHistory: true, chord: nil)], "the shortcut pastes the second take")
            return XCTAssertEqual(menuRows(state), [], "they are in History")
        }
        XCTAssertEqual(block.outcomes, [.kept(inHistory: false, chord: nil)], "the menu pastes it")
        XCTAssertEqual(state.lastTakeText, "Second take")
        XCTAssertEqual(menuRows(state), ["Ping test"])

        // The take after them lands, and they are still nowhere but here.
        harness.transcription.text = "Third take"
        harness.monitor.onPress?()
        try await until("the third to be heard") { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await until("the third") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
        XCTAssertEqual(state.lastTakeText, "Third take")
        XCTAssertEqual(menuRows(state), ["Ping test"])

        // A failed copy keeps the row, and so does a failed paste that is put off again.
        state.copyTake(at: try XCTUnwrap(menuIndices(state).first))
        XCTAssertEqual(menuRows(state), ["Ping test"])
        await harness.inserter.setError(.pasteNotRead)
        state.pasteTake(at: try XCTUnwrap(menuIndices(state).first))
        try await until("the card again") { state.waitingWords?.words == "Ping test" && state.dictationState == .idle }
        block.onWaitingLater?()
        XCTAssertEqual(menuRows(state), ["Ping test"])
        await harness.inserter.setError(nil)
        state.pasteTake(at: try XCTUnwrap(menuIndices(state).first))
        try await until("the first words") {
            await harness.inserter.insertedTexts == ["Second take", "Third take", "Ping test"] && state.dictationState == .idle
        }
        XCTAssertEqual(menuRows(state), [], "they have landed")
    }

    func testTheMenusRowPastesTheWordsThatWaitAndTheirCardGoes() async throws {
        let state = try await earlierCardWaits()
        state.pasteTake(at: try XCTUnwrap(menuIndices(state).first))
        try await until("the first words") {
            await harness.inserter.insertedTexts == ["Second take", "Ping test"] && state.dictationState == .idle
        }
        XCTAssertNil(state.waitingWords)
        XCTAssertEqual(menuRows(state), [])
    }

    /// Without the menu's icon only the shortcut is left, and the sentence names it.
    func testTheShortcutPastesWordsPutOffWithoutHistoryWhereTheMenuIsHidden() async throws {
        harness.defaults.set("never", forKey: "historyRetention")
        let block = RecordingWaitingOverlay()
        harness.overlayOverride = block
        harness.defaults.set(AppPresence.dock.rawValue, forKey: "presence")
        let state = try await earlierCardWaits()
        XCTAssertFalse(state.presence.showsMenuBarIcon)
        let chord = try XCTUnwrap(state.lastTakeShortcut).displayString
        block.onWaitingLater?()
        XCTAssertEqual(block.outcomes, [.kept(inHistory: false, chord: chord)])
        XCTAssertEqual(state.lastTakeText, "Ping test")
        state.pasteLastTake()
        try await until("the first words") { await harness.inserter.insertedTexts == ["Second take", "Ping test"] }
    }

    private func earlierCardWaits() async throws -> AppState {
        harness.copyFailure = CocoaError(.fileWriteUnknown)
        await harness.inserter.setError(.pasteNotRead)
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        harness.monitor.onRelease?()
        try await until("the first to fail") { state.recoveredText != nil }
        await harness.inserter.setError(nil)
        harness.transcription.text = "Second take"
        try await until("the second") { await harness.inserter.insertedTexts.count == 1 && state.dictationState == .idle }
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
        return state
    }

    /// Words that no History has leave the menu's row once they are copied, and with
    /// everything that is deleted.
    func testWordsPutOffWithoutHistoryStayInTheMenuUntilTheyAreCopied() async throws {
        let state = try await wordsPutOffWithoutHistory()
        state.copyTake(at: try XCTUnwrap(menuIndices(state).first))
        XCTAssertEqual(harness.copied, ["Ping test"])
        XCTAssertEqual(menuRows(state), [])
    }

    func testDeleteAllForgetsWordsPutOffWithoutHistory() async throws {
        let state = try await wordsPutOffWithoutHistory()
        state.clearHistory()
        XCTAssertEqual(menuRows(state), [])
        XCTAssertNil(state.lastTakeText)
    }

    private func wordsPutOffWithoutHistory() async throws -> AppState {
        harness.defaults.set("never", forKey: "historyRetention")
        let block = RecordingWaitingOverlay()
        harness.overlayOverride = block
        harness.copyFailure = CocoaError(.fileWriteUnknown)
        await harness.inserter.setError(.pasteNotRead)
        let state = try await firstTakeIsBeingWritten()
        try await until("the words to wait") { state.waitingWords != nil && state.dictationState == .idle }
        block.onWaitingLater?()
        XCTAssertEqual(menuRows(state), ["Ping test"])
        harness.copyFailure = nil
        return state
    }

    private func menuIndices(_ state: AppState) -> [Int] {
        MenuSections.sections(for: state).joined().compactMap { if case let .take(index) = $0 { index } else { nil } }
    }

    /// What the menu's rows paste, not only what it could.
    private func menuRows(_ state: AppState) -> [String] { menuIndices(state).map { state.menuTakes[$0] } }
}

extension AppStateNextTakeTests {
    func testDeletingAContinuedRowCancelsTheRetryOfItsLastSegment() async throws {
        let state = try await firstTakeIsBeingWritten()
        try await until("the first row") { state.dictationState == .idle && !state.history.isEmpty }
        let first = try XCTUnwrap(state.history.first)
        harness.transcription.text = "Blue lantern"
        await harness.inserter.setError(.clipboardWriteFailed)
        state.beginContinueLastTake(entry: first)
        try await until("the continuation") { state.dictationState == .listening }
        state.controller?.stopHandsFree()
        try await until("the failed paste") { state.dictationState == .idle && state.waitingWords != nil }
        let joined = try XCTUnwrap(state.history.first)
        XCTAssertEqual(joined.id, first.id)
        XCTAssertTrue(joined.text.hasSuffix("Blue lantern"))
        XCTAssertEqual(state.recoveredText, "Blue lantern")

        await harness.inserter.setError(nil)
        state.retryRecoveredText()
        state.deleteHistoryEntry(joined)
        XCTAssertNil(state.waitingWords)
        XCTAssertNil(state.lastTakeText)
        XCTAssertFalse(state.isRecoveryOperationActive)
        XCTAssertEqual(state.dictationState, .idle)
    }

    func testDeletingARowWhileItsContinuationIsTranscribingStopsDeliveryAndCreation() async throws {
        harness.transcription.delay = .milliseconds(400)
        let state = try await firstTakeIsBeingWritten()
        try await until("the first row") { state.dictationState == .idle && !state.history.isEmpty }
        let first = try XCTUnwrap(state.history.first)

        harness.transcription.text = "Continued secret"
        state.beginContinueLastTake(entry: first)
        try await until("the continuation") { state.dictationState == .listening }
        state.controller?.stopHandsFree()
        try await until("continuation transcribing") { state.dictationState == .transcribing }

        state.deleteHistoryEntry(first)
        try await until("continuation cancelled") { state.dictationState == .idle }
        try await Task.sleep(for: .milliseconds(500))

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ping test"])
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertNil(state.waitingWords)
        XCTAssertNil(state.recoveredText)
        XCTAssertNil(state.lastTakeText)
        let paths = AppPaths(root: harness.root)
        let takesDir = try paths.takes()
        let recoveryDir = try paths.audioRecovery()
        try await until("continuation sound disposed") {
            let takes = ((try? FileManager.default.contentsOfDirectory(atPath: takesDir.path)) ?? [])
                .filter { $0.hasSuffix(".wav") }
            let recovered = ((try? FileManager.default.contentsOfDirectory(atPath: recoveryDir.path)) ?? [])
                .filter { $0.hasSuffix(".wav") }
            return takes.isEmpty && recovered.isEmpty
        }
    }

    func testUndoAfterDeletingContinuedRowRestoresRowWithoutDeliveringContinuation() async throws {
        harness.transcription.delay = .milliseconds(400)
        let state = try await firstTakeIsBeingWritten()
        try await until("the first row") { state.dictationState == .idle && !state.history.isEmpty }
        let first = try XCTUnwrap(state.history.first)

        harness.transcription.text = "Continued secret"
        state.beginContinueLastTake(entry: first)
        try await until("the continuation") { state.dictationState == .listening }
        state.controller?.stopHandsFree()
        try await until("continuation transcribing") { state.dictationState == .transcribing }

        state.deleteHistoryEntry(first)
        XCTAssertEqual(state.putBackDeleted(), [first.id])
        try await until("continuation cancelled") { state.dictationState == .idle }
        try await Task.sleep(for: .milliseconds(500))

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ping test"])
        XCTAssertEqual(state.history.map(\.text), ["Ping test"])
    }

    func testDeletingContinuedRowWhileNextTakeIsQueuedCancelsOnlyContinuation() async throws {
        harness.transcription.delay = .milliseconds(400)
        let state = try await firstTakeIsBeingWritten()
        try await until("the first row") { state.dictationState == .idle && !state.history.isEmpty }
        let first = try XCTUnwrap(state.history.first)

        harness.transcription.text = "Continued secret"
        state.beginContinueLastTake(entry: first)
        try await until("the continuation") { state.dictationState == .listening }
        state.controller?.stopHandsFree()
        try await until("continuation transcribing") {
            await harness.capture.stopCount == 2 && state.dictationState == .transcribing
        }

        // Queue a new independent take while the continuation is still recognizing.
        harness.monitor.onPress?()
        try await until("queued next microphone") { await harness.capture.startCount == 3 }
        harness.transcription.text = "Independent take"
        harness.monitor.onRelease?()

        XCTAssertEqual(state.dictationState, .transcribing)
        state.deleteHistoryEntry(first)
        try await until("independent take lands") {
            state.dictationState == .idle && !state.history.isEmpty
        }

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ping test", "Independent take"])
        XCTAssertEqual(state.history.map(\.text), ["Independent take"])
    }

    func testRestoredCardAndPasteLastUseTheirOwnWords() async throws {
        await harness.inserter.setError(.clipboardWriteFailed)
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        harness.monitor.onRelease?()
        try await until("the failed paste") { state.recoveredText != nil }
        await harness.inserter.setError(nil)
        harness.transcription.text = "Later take"
        try await until("the later take") { state.dictationState == .idle && state.lastDictation != nil }
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
        XCTAssertEqual(state.lastTakeText, "Later take")
        state.pasteLastTake()
        try await until("the shortcut") { state.dictationState == .idle }
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
        state.performWaitingAction()
        try await until("the card") { state.dictationState == .idle }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Later take", "Later take", "Ping test"])
        XCTAssertNil(state.waitingWords)
        XCTAssertEqual(state.lastTakeText, "Later take")
    }
}

@MainActor
private final class EditPreviews: OverlayPresenting, LivePreviewPresenting {
    private(set) var previews: [String] = []
    func setLivePreview(_ text: String?) {
        if let text { previews.append(text) }
    }
    nonisolated func present(_ state: DictationState, elapsed: TimeInterval) async {}
    nonisolated func dismiss() async {}
    nonisolated func presentNotice(_ notice: DictationNotice) async {}
}
