import AppKit
import AVFoundation
import DictationAudio
import DictationCore
import Darwin
import LocalASR
import XCTest

/// Application life between dictations.
///
/// It sits in the menu bar for weeks and does nothing. Everything it does in
/// this time is a pure cost, and everything that it does not do upon awakening
/// computer or turning off the headphones - stuck dictation with
/// microphone.
@MainActor
final class AppStateIdleTests: XCTestCase {
    private var harness: AppHarness!

    private var monitor: FakeHotkeyMonitor { harness.monitor }
    private var capture: FakeCapture { harness.capture }
    private var overlay: FakeOverlay { harness.overlay }

    override func setUp() async throws {
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    // MARK: - Poll for permissions

    /// The survey is ongoing and when everything is issued, it was decided deliberately: access cannot be revoked
    /// sends events, and a silent key is indistinguishable from a breakdown. Details
    /// solutions - in the `PermissionPollPolicy` header.
    func testScenario001() {
        harness.permissionPollInterval = 1

        let state = harness.makeState()

        XCTAssertEqual(state.permissionPollingInterval, 1)
        XCTAssertTrue(state.isPollingPermissions)
    }

    /// While there is no permission, the person stands in the system settings and waits for
    /// the screen will respond.
    func testScenario002() {
        harness.permissionPollInterval = 1
        harness.permissions.microphoneGranted = false

        let state = harness.makeState()

        XCTAssertEqual(state.permissionPollingInterval, 1)
    }

    func testScenario003() {
        harness.permissionPollInterval = 1
        harness.permissions.accessibilityGranted = false
        let state = harness.makeState()
        XCTAssertEqual(state.permissionPollingInterval, 1)

        harness.permissions.accessibilityGranted = true
        state.refreshPermissions()

        XCTAssertEqual(state.permissionPollingInterval, 1)
    }

    func testScenario004() {
        harness.permissionPollInterval = 0

        let state = harness.makeState()

        XCTAssertEqual(state.permissionPollingInterval, 0)
        XCTAssertFalse(state.isPollingPermissions)
    }

    /// With the displays asleep nobody sees the icon, so nothing is asked.
    /// What changed in the dark is there the moment they light up.
    func testNoPollingWhileTheDisplaysSleep() async throws {
        harness.permissionPollInterval = 1
        let state = harness.makeState()
        XCTAssertTrue(state.isPollingPermissions)

        harness.workspaceNotifications.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        try await waitFor("polling rests") { !state.isPollingPermissions }

        harness.permissions.accessibilityGranted = false
        harness.workspaceNotifications.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        try await waitFor("polling goes on") { state.isPollingPermissions }

        XCTAssertFalse(state.accessibilityGranted, "the change made in the dark was not noticed at once")
        XCTAssertEqual(state.permissionPollingInterval, 1)
    }

    /// At rest the app looks at its permissions and for unfinished recordings.
    /// While both stay the same, nothing on the screen is drawn again.
    func testNothingIsPublishedAtRest() async throws {
        harness.permissionPollInterval = 0.02
        harness.recordingRecoveryIdleScanInterval = 0.02
        let state = try await makeReadyState()
        // What a start publishes comes first.
        try await Task.sleep(for: .milliseconds(500))

        let watch = StateWatch(state)
        try await Task.sleep(for: .milliseconds(500))

        XCTAssertEqual(watch.changes, 0)
    }

    /// The loudness comes ten times a second for as long as a recording goes.
    /// Only the reeds follow it; the page around them is told once a second how
    /// long the recording is.
    func testALoudnessIsNoNewsForThePage() async throws {
        harness.permissions.microphoneGranted = true
        let state = try await makeReadyState()
        // Without the question that comes before the first one.
        state.startRecording(includingSystemAudio: false)
        try await waitFor("recording has started") { state.meetingState == .recording }
        try await Task.sleep(for: .milliseconds(100))

        let watch = StateWatch(state)
        for count in 0..<40 {
            harness.meetingCapture.onLevels?(MeetingCapture.Levels(microphone: Float(count) / 40, system: 0))
            try await Task.sleep(for: .milliseconds(10))
        }
        try await waitFor("the last loudness is known") { state.liveLevels.microphone > 0.9 }

        XCTAssertLessThan(watch.changes, 5, "the clock may have struck meanwhile")
    }

    /// Woken by a person, whether or not the displays say so.
    func testWakingTheMacBringsPollingBack() async throws {
        harness.permissionPollInterval = 1
        let state = harness.makeState()
        harness.workspaceNotifications.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        try await waitFor("polling rests") { !state.isPollingPermissions }

        harness.workspaceNotifications.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await waitFor("polling goes on") { state.isPollingPermissions }
    }

    /// A take without a held key goes on when the displays go dark, and must
    /// still end when the microphone is taken away.
    func testATakeKeepsPollingWithTheDisplaysOff() async throws {
        harness.permissionPollInterval = 0.05
        let state = try await makeReadyState()
        monitor.onDoubleTap?()
        try await waitFor("recording has started") { state.dictationState == .listening }

        harness.workspaceNotifications.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(state.isPollingPermissions)

        monitor.onEscape?()
        try await waitFor("dictation ended") { state.dictationState == .idle }
        try await waitFor("polling rests") { !state.isPollingPermissions }
    }

    // MARK: - Timers at rest

    /// Recording runs without a single repeating timer.
    ///
    /// The hour-limit watchdog used to tick every five seconds through every
    /// dictation. The cap is gone, and with it the tick: a session is the
    /// person's to end, and the app's only clocks during recording are the
    /// ones drawing the panel.
    func testScenario005() async throws {
        let state = try await makeReadyState()

        monitor.onPress?()
        try await waitFor("recording has started") { state.dictationState == .listening }

        monitor.onRelease?()
        try await waitFor("dictation ended") { state.dictationState == .idle }
    }

    // MARK: - Microphone

    /// Direct product promise: The recording light turns off when we're not listening.
    func testScenario006() async throws {
        let state = try await makeReadyState()

        monitor.onPress?()
        try await waitFor("recording has started") { state.dictationState == .listening }
        monitor.onRelease?()
        try await waitFor("dictation ended") { state.dictationState == .idle }

        let recording = await capture.isRecording
        XCTAssertFalse(recording)
    }

    func testScenario007() async throws {
        let state = try await makeReadyState()

        monitor.onPress?()
        try await waitFor("recording has started") { state.dictationState == .listening }
        monitor.onEscape?()
        try await waitFor("dictation cancelled") { state.dictationState == .idle }

        let recording = await capture.isRecording
        XCTAssertFalse(recording)
    }

    // MARK: - Sleep and awakening

    func testScreenLockEndsAHoldWithoutPastingEvenAfterAQuickUnlock() async throws {
        harness.lipReadingBuildEnabled = false
        let state = try await makeReadyState(recordingDuration: 2)
        state.isHistoryInFront = { false }
        monitor.onPress?()
        try await waitFor("the microphone") { state.dictationState == .listening }

        harness.keyboardNotifications.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        state.refreshPermissions()
        XCTAssertFalse(state.isDictationReady)
        XCTAssertFalse(monitor.isRunning)
        harness.keyboardNotifications.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        XCTAssertTrue(monitor.isRunning)
        try await waitFor("the words") { state.dictationState == .idle }
        let (stops, aborts, typed) = await (capture.stopCount, capture.abortCount, harness.inserter.insertedTexts)
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(aborts, 0)
        XCTAssertEqual(typed, [])
        XCTAssertEqual(state.waitingWords, WaitingWords(words: "Ping test", cause: .noTextField, isCopied: true))
        XCTAssertEqual(state.history.map(\.text), ["Ping test"])
        XCTAssertEqual(harness.copied, ["Ping test"])

        harness.transcription.text = "new take"
        try await runCycle(state)
        let pasted = await harness.inserter.insertedTexts
        XCTAssertEqual(pasted, ["New take"])
    }

    func testMouseTakeStopsOnLockAndKeysWaitForUnlockAndSessionReturn() async throws {
        let state = try await makeReadyState(recordingDuration: 2)
        let buttons = state.hardwareTriggers
        buttons.setMouseSideButtonsEnabled(true)
        defer { buttons.stopMonitoring() }
        let back = HardwareTriggerSource.mouseSideButton(buttonNumber: 3)
        buttons.process(.down(source: back, timestamp: 1), isRecording: false)
        XCTAssertEqual(state.dictationState, .preparing)
        harness.keyboardNotifications.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        harness.workspaceNotifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        harness.workspaceNotifications.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertFalse(monitor.isRunning)
        harness.workspaceNotifications.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        harness.keyboardNotifications.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        try await waitFor("the mouse take") { state.dictationState == .idle }
        XCTAssertEqual(state.recoveredText, "Ping test")
        XCTAssertFalse(monitor.isRunning)

        harness.workspaceNotifications.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        monitor.onPress?()
        try await waitFor("the next microphone") { state.dictationState == .listening }
        XCTAssertEqual(buttons.process(.up(source: back, timestamp: 2), isRecording: true), .ignore)
        monitor.onRelease?()
        try await waitFor("the next take") { state.dictationState == .idle }
    }

    func testSwitchingUsersEndsHandsFreeButKeepsTheMeetingRecording() async throws {
        let state = try await makeReadyState(recordingDuration: 2)
        state.startRecording(includingSystemAudio: true)
        try await waitFor("the meeting") { state.meetingState == .recording }
        monitor.onDoubleTap?()
        try await waitFor("hands-free") { state.dictationState == .listening && state.isHandsFreeActive }

        harness.workspaceNotifications.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        try await waitFor("dictation to end") { state.dictationState == .idle }
        XCTAssertFalse(monitor.isHandsFreeActive)
        XCTAssertFalse(monitor.isRunning)
        XCTAssertEqual(state.recoveredText, "Ping test")
        state.retryRecoveredText()
        XCTAssertEqual(state.dictationState, .idle)
        let typed = await harness.inserter.insertedTexts
        XCTAssertTrue(typed.isEmpty)
        XCTAssertEqual(state.meetingState, .recording)
        XCTAssertEqual(harness.meetingCapture.stopCount, 0)

        harness.workspaceNotifications.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        XCTAssertTrue(monitor.isRunning)
        state.stopRecording()
        try await waitFor("the meeting to end") { state.meetingState == .idle }
    }

    func testLessonThatLosesItsInputExplainsWhyItStopped() {
        let state = harness.makeState()
        let ring = VoiceLockTeachingRing()
        let start = Date()
        var last = start
        state.voiceLockTeachingSource = LessonMicrophone(preferredInputDeviceID: nil)
        _ = ring.poll(at: start, lastActivity: &last, minimumDBFS: -45)
        let observation = ring.poll(at: start.addingTimeInterval(6), lastActivity: &last, minimumDBFS: -45)
        if observation.gone { state.lessonLostMicrophone(enrolled: 3.5, required: 12, line: 1) }
        XCTAssertNil(state.voiceLockTeachingSource)
        XCTAssertEqual(VoiceStage(state.voiceLockTeachingState, isModelReady: true), .stopped(.noMicrophone))
        state.stopVoiceLockTeaching()
        XCTAssertEqual(state.voiceLockTeachingState, .idle)
    }

    /// The voice lesson has a microphone of its own. It closes with the others,
    /// and the page is back at Start.
    func testALessonEndsWhenTheMacLocksSwitchesUsersOrSleeps() {
        let state = harness.makeState()
        for (center, name) in [
            (harness.keyboardNotifications, Notification.Name("com.apple.screenIsLocked")),
            (harness.workspaceNotifications, NSWorkspace.sessionDidResignActiveNotification),
            (harness.workspaceNotifications, NSWorkspace.willSleepNotification),
        ] {
            let lesson = Task { _ = try? await Task.sleep(for: .seconds(60)) }
            state.voiceLockTeachingTask = lesson
            state.voiceLockTeachingSource = LessonMicrophone(preferredInputDeviceID: nil)
            state.voiceLockTeachingState = .listening(
                enrolledSeconds: 3.5, requiredSeconds: 12, level: 0, promptIndex: 1, feedback: nil
            )

            center.post(name: name, object: nil)

            XCTAssertTrue(lesson.isCancelled, name.rawValue)
            XCTAssertNil(state.voiceLockTeachingSource, name.rawValue)
            XCTAssertEqual(state.voiceLockTeachingState, .idle, name.rawValue)
        }
    }

    /// Mac fell asleep in the middle of dictation.
    ///
    /// The release of a key that happened in a dream will not reach us. Non-stop
    /// the session remains in “listening” forever: microphone is on, recording indicator
    /// is lit, and the only way out of this is via Escape.
    func testScenario008() async throws {
        let state = try await makeReadyState()
        monitor.onPress?()
        try await waitFor("recording has started") { state.dictationState == .listening }

        harness.workspaceNotifications.post(name: NSWorkspace.willSleepNotification, object: nil)

        try await waitFor("dictation ended") { state.dictationState == .idle }
        let recording = await capture.isRecording
        XCTAssertFalse(recording, "microphone left on on sleeping machine")
    }

    /// What is written down before bed is not thrown away: the person has already said it.
    func testScenario009() async throws {
        // A tenth of a second holds no word, and the end of such a take has its own reason.
        let state = try await makeReadyState(recordingDuration: 2)
        monitor.onPress?()
        try await waitFor("recording has started") { state.dictationState == .listening }

        harness.workspaceNotifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await waitFor("dictation ended") { state.dictationState == .idle }

        let stops = await capture.stopCount
        let aborts = await capture.abortCount
        XCTAssertEqual(stops, 1, "the recording was terminated instead of being written to disk")
        XCTAssertEqual(aborts, 0)
        XCTAssertEqual(state.lastNotice?.topic, .stoppedEarly)

        // The explanation must reach the screen. Said in the middle of stopping him
        // does not reach: the kernel immediately redraws the panel under “recognize”.
        try await waitFor("explanation reached the panel") {
            await self.overlay.notices.contains { $0.topic == .stoppedEarly }
        }
    }

    /// Sleeping in the middle of dictation without holding down a key.
    ///
    /// In this mode, releasing the key does not mean anything: recording continues until
    /// next click. It cannot be stopped in the usual way - appeal
    /// will pass by, and the microphone will remain on until the hour limit.
    func testScenario010() async throws {
        let state = try await makeReadyState()
        monitor.onDoubleTap?()
        try await waitFor("recording has started") { state.dictationState == .listening }
        XCTAssertTrue(state.isHandsFreeActive)

        harness.workspaceNotifications.post(name: NSWorkspace.willSleepNotification, object: nil)

        try await waitFor("dictation ended") { state.dictationState == .idle }
        let recording = await capture.isRecording
        XCTAssertFalse(recording, "non-hold recording survived computer sleep")
    }

    /// The application caught the dream before the first frame of sound - there was nothing to record.
    func testScenario011() async throws {
        let state = try await makeReadyState()
        monitor.onPress?()
        XCTAssertEqual(state.dictationState, .preparing)

        harness.workspaceNotifications.post(name: NSWorkspace.willSleepNotification, object: nil)

        try await waitFor("session closed") { state.dictationState == .idle }
        let recording = await capture.isRecording
        XCTAssertFalse(recording)
    }

    /// A slow microphone hears before it says that it is open. Sleep in
    /// between keeps those words.
    func testSleepWhileTheMicrophoneOpensKeepsWhatItHeard() async throws {
        let state = try await makeReadyState(recordingDuration: 2)
        await capture.holdStarts()
        monitor.onPress?()
        XCTAssertEqual(state.dictationState, .preparing)

        harness.workspaceNotifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        await capture.releaseStarts()

        try await waitFor("dictation ended") { state.dictationState == .idle }
        let (stops, aborts) = await (capture.stopCount, capture.abortCount)
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(aborts, 0, "the sound was thrown away")
        XCTAssertEqual(state.history.map(\.text), ["Ping test"])
    }

    func testScenario012() async throws {
        let state = try await makeReadyState()

        harness.workspaceNotifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(state.dictationState, .idle)
        XCTAssertNil(state.lastNotice)
        let starts = await capture.startCount
        XCTAssertEqual(starts, 0)
    }

    /// After waking up, tracking starts again.
    ///
    /// The key was released during sleep, but there was no event about it:
    /// the monitor still considers it clamped and will swallow the next press.
    func testScenario013() async throws {
        let state = harness.makeState()
        XCTAssertTrue(monitor.isRunning)
        let stopsBefore = monitor.stopCount

        harness.workspaceNotifications.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await waitFor("monitoring restarted") { self.monitor.stopCount > stopsBefore }

        XCTAssertTrue(monitor.isRunning, "after waking up, the key stopped responding")
        XCTAssertTrue(state.accessibilityGranted)
    }

    // MARK: - Change audio device

    /// The headphones were taken out mid-sentence.
    ///
    /// The microphone says so itself, for its own take. The person would
    /// otherwise speak into silence and only learn of it by the empty result.
    /// The recording is longer than the recognition minimum — otherwise there
    /// is nothing to rescue.
    func testScenario014() async throws {
        let state = try await makeReadyState(recordingDuration: 2)
        monitor.onPress?()
        try await waitFor("recording has started") { state.dictationState == .listening }

        let recordedSession = await capture.session
        let session = try XCTUnwrap(recordedSession)
        harness.captureFailure?(session, .deviceDisconnected)

        try await waitFor("dictation ended") { state.dictationState == .idle }
        try await waitFor("the take is in the list, with its sound") {
            state.history.first.flatMap { state.historyAudioURL(for: $0) } != nil
        }
        XCTAssertEqual(state.history.first?.isUnfinished, true)
        // On a busy Mac the sound is saved after this was said, and a second notice says where it is.
        try await waitFor("the reason is said") {
            await self.overlay.notices.contains {
                $0.kind == .failure && $0.message.contains("microphone was disconnected")
            }
        }
        let recording = await capture.isRecording
        XCTAssertFalse(recording)
    }

    /// The Mac was too busy to take in all of the sound.
    func testASoundWithAHoleIsKeptAndSaidOnce() async throws {
        let state = try await makeReadyState(recordingDuration: 2)
        monitor.onPress?()
        try await waitFor("recording has started") { state.dictationState == .listening }
        let running = await capture.session
        harness.captureFailure?(try XCTUnwrap(running), .soundLost)

        try await waitFor("the take is in the list, with its sound") {
            state.dictationState == .idle && state.history.first.flatMap { state.historyAudioURL(for: $0) } != nil
        }
        XCTAssertEqual(state.history.first?.isUnfinished, true)
        // On a busy Mac the one message waits until it is known where the sound is.
        try await waitFor("it is said") { await !self.overlay.notices.isEmpty }
        let notices = await overlay.notices
        XCTAssertEqual(notices.map(\.topic), [.microphoneStopped], "one dictation, one message")
    }

    /// After disconnect, recognition does not start on the trimmed audio, and
    /// not on the sound that went into the list either. The calls are counted:
    /// one that succeeds would say nothing anywhere.
    func testScenario015() async throws {
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        try harness.installModelMarker()
        await capture.setDuration(2)
        let state = harness.makeState()
        await state.refreshModelState()
        try await waitFor("engine ready") { state.isDictationReady && state.isEngineReady }

        monitor.onPress?()
        try await waitFor("recording has started") { state.dictationState == .listening }
        let recordedSession = await capture.session
        let session = try XCTUnwrap(recordedSession)
        harness.captureFailure?(session, .deviceDisconnected)
        try await waitFor("dictation ended") { state.dictationState == .idle }

        try await waitFor("exact stop reason") {
            await self.overlay.notices.contains {
                $0.message.contains("microphone was disconnected")
            }
        }
        try await waitFor("the take is in the list, with its sound") {
            state.history.first.flatMap { state.historyAudioURL(for: $0) } != nil
        }
        XCTAssertEqual(harness.transcription.calls, 0, "after disconnect ASR should not start")
        XCTAssertEqual(state.history.first?.text, "")

        // The next dictation is the first that is recognized: the count works,
        // and none came late.
        try await runCycle(state)
        XCTAssertEqual(harness.transcription.calls, 1)
        let fileDecodes = await recognizer.fileDecodes
        let sampleDecodes = await recognizer.sampleDecodes
        XCTAssertEqual(fileDecodes + sampleDecodes, 0, "nobody asked for the kept sound to be recognized")
    }

    /// Bluetooth headset SCO link drops mid-take (digital zeros): stops live
    /// instead of letting the person talk for minutes into nothing, preserves
    /// whatever was spoken before the drop, and explains why.
    func testNoAudioArrivingPreservesActiveTakeAndExplainsHeadsetIssue() async throws {
        let state = try await makeReadyState(recordingDuration: 2)
        monitor.onPress?()
        try await waitFor("recording has started") { state.dictationState == .listening }

        let recordedSession = await capture.session
        let session = try XCTUnwrap(recordedSession)
        harness.captureFailure?(session, .noAudioArriving)

        try await waitFor("dictation ended") { state.dictationState == .idle }
        try await waitFor("the take is in the list, with its sound") {
            state.history.first.flatMap { state.historyAudioURL(for: $0) } != nil
        }
        XCTAssertEqual(state.history.first?.isUnfinished, true)
        // On a busy Mac the sound is saved after this was said, and a second notice says where it is.
        try await waitFor("the reason is said") {
            await self.overlay.notices.contains {
                $0.kind == .failure && $0.message.contains("No audio is arriving")
            }
        }
    }

    /// Another audio engine in the process changed its route: History
    /// playback, or the recorder, when headphones come and go. That says
    /// nothing about the microphone of the take being spoken, and used to end
    /// it with "disconnected".
    func testScenario016() async throws {
        let state = try await makeReadyState()
        monitor.onPress?()
        try await waitFor("recording has started") { state.dictationState == .listening }

        harness.notifications.post(name: .AVAudioEngineConfigurationChange, object: nil)
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertNil(state.lastNotice)
        XCTAssertEqual(state.dictationState, .listening)
        monitor.onRelease?()
        try await waitFor("dictation ended") { state.dictationState == .idle }
    }

    // MARK: - Loading the model

    /// Open settings should not erase a download in progress.
    ///
    /// The Model tab inspects the disk when it appears. Ready marks in
    /// there is no loading time yet, so the inspection declared the model uninstalled -
    /// and the person who came to look at the progress saw a button instead
    /// “Download model”.
    func testScenario017() async throws {
        let state = harness.makeState()
        state.installModel()
        try await waitFor("download has started") {
            if case .downloading = state.modelState { return true }
            return false
        }

        await state.refreshModelState()

        guard case .downloading = state.modelState else {
            XCTFail("disk scan erased loading in progress: \(state.modelState)")
            return
        }

        harness.downloader.release()
        try await waitFor("download finished") { state.modelState == .notInstalled }
    }

    /// A failed install must keep its exact error and Retry action on screen.
    /// Refreshing the empty install directory used to replace this state with
    /// “Model not installed” immediately, making the real network error flash by.
    func testFailedModelDownloadRemainsVisible() async throws {
        let state = harness.makeState()
        state.installModel()
        try await waitFor("download has started") { self.harness.downloader.hasStarted }

        // A permanent failure, deliberately: transient ones are retried now, and
        // a retried download is still a download — it must not flash "failed"
        // between attempts. 404 is not retried, so it surfaces immediately, and
        // that is what this test is about: the failure stays on screen instead
        // of silently resetting to "not installed".
        harness.downloader.release(throwing: .httpStatus(404))
        try await waitFor("install finished") { !state.isInstalling }

        guard case let .failed(.download(detail)) = state.modelState else {
            XCTFail("the download ended without its reason: \(state.modelState)")
            return
        }
        XCTAssertTrue(detail.contains("404"), "the reason must reach the user: \(detail)")

        // Settings looks at the disk when it opens, and so does every
        // switch of keyboards. Neither may take the reason away.
        await state.refreshModelState()
        XCTAssertEqual(state.modelState, .failed(.download(detail)))
    }

    // MARK: - Many cycles in a row

    /// Two hundred dictations in a row.
    ///
    /// The application lives for weeks, and the leak is the size of one object per dictation
    /// is not visible either in the second or in the tenth.
    func testScenario018() async throws {
        let state = try await makeReadyState()

        // Warm-up: the first laps raise internal buffers and caches, and without it
        // their one-time price would look like a leak.
        for _ in 0..<20 { try await runCycle(state) }
        let before = residentBytes()

        for _ in 0..<200 { try await runCycle(state) }

        let after = residentBytes()
        let grown = after > before ? after - before : 0
        XCTAssertLessThan(
            grown,
            4 * 1024 * 1024,
            "over 200 dictations the application grew by \(grown / 1024) KB"
        )

        // Each started recording must be closed - otherwise the microphone remains
        // would be turned on, and the number would invisibly move apart.
        let starts = await capture.startCount
        let stops = await capture.stopCount
        let aborts = await capture.abortCount
        XCTAssertEqual(starts, 220)
        XCTAssertEqual(stops + aborts, starts)

        XCTAssertEqual(state.dictationState, .idle)
    }

    /// After work, the entire application is released.
    ///
    /// The closures at the edges of the system hold it weakly; it's worth taking one of them
    /// it is strong - and everything remains alive: the controller, the capture, the timers.
    func testScenario019() async throws {
        weak var weakState: AppState?

        try await autoreleasepoolAsync {
            let state = try await makeReadyState()
            weakState = state
            for _ in 0..<5 { try await runCycle(state) }
        }

        // Task tails hold their state for a moment after leaving the area.
        try await waitFor("state released") { weakState == nil }
        XCTAssertNil(weakState)
    }

    // MARK: - GPU keep-awake lifecycle

    /// GPU keep-awake runs only while `.listening`, hands off to key-up
    /// prewarm on `.transcribing`, and does zero work while `.idle`.
    func testGPUKeepAwakeRunsOnlyWhileListeningAndPrewarmsAtKeyUp() async throws {
        let spy = SpyGPURecognizer()
        harness.recognizer = spy
        try harness.installModelMarker()
        await capture.setDuration(1.0)
        let state = harness.makeState()
        state.gpuKeepAwakeInterval = .milliseconds(25)
        await state.refreshModelState()
        try await waitFor("engine ready") { state.isDictationReady }

        // At rest before any take: strictly zero GPU calls.
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(spy.wakeCount, 0)
        XCTAssertEqual(spy.prewarmCount, 0)

        // While holding key (.listening): immediate wake + periodic ticks.
        monitor.onPress?()
        try await waitFor("recording has started") { state.dictationState == .listening }
        try await waitFor("multiple wake pulses while listening") { spy.wakeCount >= 3 }
        XCTAssertEqual(spy.prewarmCount, 0)

        // On key-up (.transcribing -> .idle): prewarm fires once and wake stops.
        monitor.onRelease?()
        try await waitFor("dictation ended") { state.dictationState == .idle }
        XCTAssertEqual(spy.prewarmCount, 1)

        let wakesAtIdle = spy.wakeCount
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(spy.wakeCount, wakesAtIdle, "idle app must never fire GPU wakeups")
        XCTAssertEqual(spy.prewarmCount, 1)
    }

    /// A paused ramble has nothing to decode, however long the pause is.
    func testAPausedRambleLetsTheGPUSleep() async throws {
        let spy = SpyGPURecognizer()
        harness.recognizer = spy
        try harness.installModelMarker()
        await capture.setDuration(1.0)
        let state = harness.makeState()
        state.gpuKeepAwakeInterval = .milliseconds(25)
        await state.refreshModelState()
        try await waitFor("engine ready") { state.isDictationReady }

        monitor.onDoubleTap?()
        try await waitFor("recording has started") { state.dictationState == .listening }
        try await waitFor("wake pulses while listening") { spy.wakeCount >= 2 }

        state.handleHandsFreeSpacebar()
        XCTAssertTrue(state.isRamblePaused)
        let wakesAtPause = spy.wakeCount
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(spy.wakeCount, wakesAtPause, "a paused ramble must not keep the GPU awake")

        state.handleHandsFreeSpacebar()
        try await waitFor("wake pulses go on") { spy.wakeCount > wakesAtPause }
        monitor.onEscape?()
        try await waitFor("dictation cancelled") { state.dictationState == .idle }
    }

    /// Cancelling a take with Escape stops the listening GPU keep-awake
    /// immediately without triggering key-up prewarm or idle wakes.
    func testGPUKeepAwakeStopsOnCancelWithZeroIdleActivity() async throws {
        let spy = SpyGPURecognizer()
        harness.recognizer = spy
        try harness.installModelMarker()
        await capture.setDuration(1.0)
        let state = harness.makeState()
        state.gpuKeepAwakeInterval = .milliseconds(25)
        await state.refreshModelState()
        try await waitFor("engine ready") { state.isDictationReady }

        monitor.onPress?()
        try await waitFor("recording has started") { state.dictationState == .listening }
        try await waitFor("initial wake pulse") { spy.wakeCount >= 1 }

        monitor.onEscape?()
        try await waitFor("dictation cancelled") { state.dictationState == .idle }
        XCTAssertEqual(spy.prewarmCount, 0)

        let wakesAtIdle = spy.wakeCount
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(spy.wakeCount, wakesAtIdle, "cancelled take must not leave GPU keep-awake running")
    }

    // MARK: - Auxiliary

    /// Application with permissions granted and model decomposed.
    ///
    /// The recording duration is below the limit - the session is closed without logging in
    /// recognition: the real model is still not on the disk.
    private func makeReadyState(recordingDuration: TimeInterval = 0.1) async throws -> AppState {
        try harness.installModelMarker()
        await capture.setDuration(recordingDuration)
        let state = harness.makeState()
        await state.refreshModelState()
        XCTAssertTrue(state.isDictationReady)
        return state
    }

    private func runCycle(_ state: AppState) async throws {
        monitor.onPress?()
        try await waitFor("recording has started") { state.dictationState == .listening }
        monitor.onRelease?()
        try await waitFor("dictation ended") { state.dictationState == .idle }
    }

    private func waitFor(
        _ what: String,
        timeout: Duration = .seconds(60),
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTFail("didn't wait: \(what)", file: file, line: line)
    }

    /// How much memory is occupied by the process right now.
    private func residentBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.resident_size : 0
    }

    /// `autoreleasepool` does not pass through `await`, so the area
    /// The life of the object here is set by a regular function.
    private func autoreleasepoolAsync(_ body: () async throws -> Void) async rethrows {
        try await body()
    }
}

private final class SpyGPURecognizer: DictationRecognizing, @unchecked Sendable {
    private let lock = NSLock()
    private var _wakeCount = 0
    private var _prewarmCount = 0
    private var _prepared = false

    var wakeCount: Int { lock.withLock { _wakeCount } }
    var prewarmCount: Int { lock.withLock { _prewarmCount } }

    var isPrepared: Bool { get async { lock.withLock { _prepared } } }
    var isBusy: Bool { get async { false } }

    func prepare(modelDirectory _: URL) async throws { lock.withLock { _prepared = true } }
    func warmUpInference() async throws {}
    func unload() async { lock.withLock { _prepared = false } }
    func unloadIfIdle() async -> Bool { false }

    func transcribe(fileURL _: URL) async throws -> ASRResult {
        ASRResult(text: "hello", audioDuration: 1.0, processingDuration: 0.01)
    }

    func transcribe(samples: [Float]) async throws -> ASRResult {
        ASRResult(text: "hello", audioDuration: Double(samples.count) / 16_000, processingDuration: 0.01)
    }

    nonisolated func wakeGPUImmediately() {
        lock.withLock { _wakeCount += 1 }
    }

    nonisolated func prewarmGPUImmediately() {
        lock.withLock { _prewarmCount += 1 }
    }
}
