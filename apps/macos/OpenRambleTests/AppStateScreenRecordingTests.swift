import AVFoundation
import AppKit
import CoreVideo
import DictationCore
import XCTest

@MainActor
final class AppStateScreenRecordingTests: XCTestCase {
    private var harness: AppHarness!

    private func makeState() throws -> AppState {
        harness = try AppHarness()
        harness.permissions.microphoneGranted = true
        harness.defaults.set(true, forKey: AppState.systemAudioDeclinedKey)
        return harness.makeState()
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool,
        timeout: Duration = .seconds(60),
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline {
                XCTFail("timed out waiting", file: file, line: line)
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testReturningFromSettingsRefreshesLiveStateWithoutStartingCapture() async throws {
        let state = try makeState()
        defer { harness.tearDown() }

        state.prepareScreenRecording()
        try await waitForDisplayLoad(state)
        XCTAssertEqual(state.screenDisplays.count, 1)
        XCTAssertEqual(state.meetingState, .idle)
        XCTAssertEqual(state.screenRecordingHint, .done)

        harness.screenCameraPermission = .denied
        state.retryScreenRecordingSetup()
        try await waitUntil { state.screenCameraPermission == .denied }

        XCTAssertEqual(state.meetingState, .idle)
        XCTAssertEqual(state.screenSetupIssue, nil)
        XCTAssertEqual(harness.screenCapture.startCount, 0)
    }

    func testMissingPreviewIsReportedAndCanBeTriedAgain() async throws {
        let state = try makeState()
        defer { harness.tearDown() }
        state.prepareScreenRecording()
        try await waitForDisplayLoad(state)
        state.screenRecordingOptions.cameraEnabled = true
        XCTAssertTrue(state.screenPreviewIsLive)
        state.screenPreviewUnavailable()
        XCTAssertFalse(state.screenPreviewIsLive)
        XCTAssertEqual(state.lastNotice?.topic, .recordingTrouble)
        XCTAssertEqual(state.screenCameraPermission, .granted)
        state.screenRecordingOptions.cameraEnabled = false
        state.screenRecordingOptions.cameraEnabled = true
        XCTAssertTrue(state.screenPreviewIsLive)
    }

    func testSleepingDisplaysAndLockEndTheSetupCameraEvenWithoutARedraw() async throws {
        let state = try makeState()
        defer { harness.tearDown() }
        state.prepareScreenRecording()
        try await waitForDisplayLoad(state)
        state.screenRecordingOptions.cameraEnabled = true
        var stops = 0
        state.stopScreenPreview = { stops += 1 }
        XCTAssertTrue(state.screenPreviewIsLive)
        harness.workspaceNotifications.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        XCTAssertFalse(state.screenPreviewIsLive)
        XCTAssertEqual(stops, 1)
        harness.keyboardNotifications.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        XCTAssertEqual(stops, 2)
        harness.workspaceNotifications.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        XCTAssertFalse(state.screenPreviewIsLive)
        harness.keyboardNotifications.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        XCTAssertTrue(state.screenPreviewIsLive)
        state.dismissScreenRecordingSetup()
        XCTAssertFalse(state.screenPreviewIsLive)
        XCTAssertEqual(stops, 3)
    }

    func testLeavingCameraPreviewForAnAudioRecordingReleasesTheCameraForLips() async throws {
        let state = try makeState()
        defer { harness.tearDown() }
        state.prepareScreenRecording()
        try await waitForDisplayLoad(state)
        state.screenRecordingOptions.cameraEnabled = true
        XCTAssertTrue(state.isScreenRecordingUsingCamera)

        state.startRecording(includingSystemAudio: false)
        try await waitUntil { state.meetingState == .recording }
        state.dismissScreenRecordingSetup() // ScreenPage disappeared when the live page opened.
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle }
        XCTAssertFalse(state.isScreenRecordingSetupPresented)
        XCTAssertFalse(state.isScreenRecordingUsingCamera)
        XCTAssertTrue(state.screenRecordingOptions.cameraEnabled)
    }

    func testNotDeterminedMicrophoneIsRequestedInContextAndDoesNotStart() async throws {
        let state = try makeState()
        defer { harness.tearDown() }
        harness.screenMicrophonePermission = .notDetermined

        state.prepareScreenRecording()
        try await waitForDisplayLoad(state)
        state.startScreenRecording()
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(state.meetingState, .idle)
        XCTAssertEqual(state.screenSetupIssue, .microphonePermission)
        XCTAssertEqual(harness.microphonePermissionFlow.requestCount, 1)
        XCTAssertEqual(harness.screenCapture.startCount, 0)
    }

    func testDeniedOptionalCameraMustBeResolvedBeforeStart() async throws {
        let state = try makeState()
        defer { harness.tearDown() }
        harness.screenCameraPermission = .denied

        state.prepareScreenRecording()
        try await waitForDisplayLoad(state)
        state.screenRecordingOptions.cameraEnabled = true
        state.refreshScreenRecordingPermissions()
        state.startScreenRecording()
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(state.meetingState, .idle)
        XCTAssertEqual(state.screenSetupIssue, .cameraPermission)
        XCTAssertEqual(harness.screenCapture.startCount, 0)
    }

    func testAFrameReceivedDuringPauseCannotReappearInTheMovie() throws {
        var image: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 8, 8, kCVPixelFormatType_32BGRA, nil, &image), kCVReturnSuccess)
        let frame = try XCTUnwrap(image)
        let media = ScreenMediaState()
        media.setCameraEnabled(true)
        media.setAccepting(true)
        media.setCameraBuffer(frame)
        XCTAssertTrue(media.hasCameraFrame)
        media.setAccepting(false)
        XCTAssertFalse(media.hasCameraFrame)
        media.setCameraBuffer(frame)
        media.setAccepting(true)
        XCTAssertFalse(media.hasCameraFrame, "a screen frame can arrive before the next camera picture")
        media.setCameraBuffer(frame)
        XCTAssertTrue(media.hasCameraFrame)
        media.setCameraEnabled(false)
        media.setCameraBuffer(frame)
        XCTAssertFalse(media.hasCameraFrame)
    }

    func testScreenRecordingPauseResumeAndStopKeepsVideoAlongsideAudio() async throws {
        let state = try makeState()
        defer { harness.tearDown() }

        state.prepareScreenRecording()
        try await waitForDisplayLoad(state)
        state.screenRecordingOptions.cameraEnabled = false
        state.screenVideoQuality = .sharp
        state.startScreenRecording()
        try await waitUntil { state.meetingState == .recording }

        state.screenVideoQuality = .best
        state.setRecordingBubblePosition(NormalizedPoint(x: 0.6, y: 0.8))
        XCTAssertEqual(state.screenVideoQuality, .best)
        XCTAssertEqual(harness.screenCapture.preparedCount, 1)
        XCTAssertEqual(harness.screenCapture.startCount, 1)
        state.pauseRecording()
        try await waitUntil { state.meetingState == .paused }
        state.resumeRecording()
        try await waitUntil { state.meetingState == .recording }
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle && !state.recordings.isEmpty }

        let recording = try XCTUnwrap(state.recordings.first)
        XCTAssertEqual(recording.captureKind, .screen)
        XCTAssertEqual(recording.screenOptions?.videoQuality, .sharp)
        XCTAssertEqual(harness.screenCapture.pauseCount, 1)
        XCTAssertEqual(harness.screenCapture.resumeCount, 1)
        XCTAssertEqual(harness.screenCapture.stopCount, 1)
        XCTAssertNotNil(state.recordingVideoURL(recording.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: state.recordingVideoURL(recording.id)?.path ?? ""))
    }

    /// Somebody talks over one still picture. The display went dark, and the
    /// recording ended with it.
    func testTheDisplayIsKeptOnOnlyWhileTheScreenIsRecorded() async throws {
        let state = try makeState()
        defer { harness.tearDown() }
        state.prepareScreenRecording()
        try await waitForDisplayLoad(state)
        XCTAssertNil(state.filmActivity)
        state.startScreenRecording()
        try await waitUntil { state.meetingState == .recording }
        XCTAssertNotNil(state.filmActivity)
        state.pauseRecording()
        try await waitUntil { state.meetingState == .paused }
        XCTAssertNil(state.filmActivity)
        state.resumeRecording()
        try await waitUntil { state.meetingState == .recording }
        XCTAssertNotNil(state.filmActivity)
        state.stopRecording()
        XCTAssertNil(state.filmActivity)
        try await waitUntil { state.meetingState == .idle && !state.recordings.isEmpty }

        // Sound alone needs no display.
        state.startRecording(includingSystemAudio: false)
        try await waitUntil { state.meetingState == .recording }
        XCTAssertNil(state.filmActivity)
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle }
    }

    /// The display was unplugged during the pause. The microphone went on
    /// recording while the page said "Paused".
    func testAScreenThatDoesNotComeBackLeavesTheMicrophonePaused() async throws {
        let state = try makeState()
        defer { harness.tearDown() }
        state.prepareScreenRecording()
        try await waitForDisplayLoad(state)
        state.startScreenRecording()
        try await waitUntil { state.meetingState == .recording }
        state.pauseRecording()
        try await waitUntil { state.meetingState == .paused }

        harness.screenCapture.resumeError = CocoaError(.featureUnsupported)
        state.resumeRecording()
        try await waitUntil { state.lastNotice?.reason == .recordingResume }
        XCTAssertEqual(state.meetingState, .paused)
        let sound = await harness.meetingCapture.state
        XCTAssertEqual(sound, .paused)

        harness.screenCapture.resumeError = nil
        state.resumeRecording()
        try await waitUntil { state.meetingState == .recording }
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle && !state.recordings.isEmpty }
    }

    func testLosingTheScreenWhileAudioStartsEndsBothCaptures() async throws {
        let state = try makeState()
        defer { harness.tearDown() }
        state.prepareScreenRecording()
        try await waitForDisplayLoad(state)
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        defer { release.finish() }
        var audioIsStarting = false
        harness.meetingCapture.duringStart = {
            audioIsStarting = true
            for await _ in gate { break }
        }
        state.startScreenRecording()
        try await waitUntil { audioIsStarting }
        XCTAssertEqual(state.meetingState, .starting)
        XCTAssertEqual(harness.screenCapture.startCount, 1)
        harness.screenCapture.onFailure?("lost display")
        try await waitUntil { self.harness.screenCapture.cameraEnded }
        release.yield()
        try await waitUntil { state.meetingState == .idle }
        XCTAssertEqual(harness.screenCapture.stopCount, 1)
        XCTAssertEqual(harness.meetingCapture.stopCount, 1)
        XCTAssertEqual(state.recordings.count, 1)
        XCTAssertNil(state.filmActivity)
    }

    func testCancelOnTheStillVisiblePageAbandonsOnlyAScreenStart() async throws {
        let state = try makeState()
        defer { harness.tearDown() }
        state.prepareScreenRecording()
        try await waitForDisplayLoad(state)
        state.startScreenRecording()
        XCTAssertEqual(state.meetingState, .starting)
        state.cancelScreenRecordingSetup()
        try await waitUntil { state.meetingState != .starting }
        XCTAssertEqual(state.meetingState, .idle)
        XCTAssertEqual(harness.screenCapture.startCount, 0)
        XCTAssertEqual(harness.meetingCapture.startCount, 0)

        state.prepareScreenRecording()
        try await waitForDisplayLoad(state)
        state.startRecording(includingSystemAudio: false)
        state.cancelScreenRecordingSetup()
        try await waitUntil { state.meetingState != .starting }
        XCTAssertEqual(state.meetingState, .recording)
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle }
    }

    func testConfirmedQuitWhilePreparingTheScreenDoesNotStartAudio() async throws {
        let state = try makeState()
        defer { harness.tearDown() }
        state.prepareScreenRecording()
        try await waitForDisplayLoad(state)
        state.screenRecordingOptions.cameraEnabled = true
        state.startScreenRecording()
        XCTAssertEqual(state.meetingState, .starting)
        var answer: Bool?
        _ = state.prepareForTermination(confirmStop: { true }) { answer = $0 }
        XCTAssertTrue(harness.screenCapture.cameraEnded)
        try await waitUntil { answer != nil }
        XCTAssertEqual(answer, true)
        XCTAssertEqual(state.meetingState, .idle)
        XCTAssertEqual(harness.screenCapture.startCount, 0)
        XCTAssertEqual(harness.meetingCapture.startCount, 0)
    }

    func testCameraLossWarnsAndKeepsTheRestOfTheRecording() async throws {
        let state = try makeState()
        defer { harness.tearDown() }
        state.prepareScreenRecording()
        try await waitForDisplayLoad(state)
        state.screenRecordingOptions.cameraEnabled = true
        state.startScreenRecording()
        try await waitUntil { state.meetingState == .recording }
        // The camera went away without anyone pressing the HUD button.
        try await harness.screenCapture.updateCameraEnabled(false)
        XCTAssertEqual(state.lastNotice?.topic, .recordingTrouble)
        XCTAssertFalse(state.screenRecordingOptions.cameraEnabled)
        XCTAssertEqual(state.meetingState, .recording)
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle }
        XCTAssertEqual(state.recordings.count, 1)
    }

    func testCameraSessionFailureDropsTheBubbleAndAllowsAnotherCamera() async throws {
        var changes: [Bool] = []
        let capture = ScreenRecordingCapture(
            directory: FileManager.default.temporaryDirectory, options: ScreenRecordingOptions(),
            onBubbleChange: { changes.append($0.cameraEnabled) }
        )
        defer { capture.endCamera() }
        let first = AVCaptureSession(), second = AVCaptureSession()
        let queue = DispatchQueue(label: "test.camera.failure")
        try await capture.updateCameraEnabled(true) {
            try await capture.startCamera(first, on: queue) { _ in true }
        }
        NotificationCenter.default.post(name: AVCaptureSession.runtimeErrorNotification, object: first)
        try await waitUntil { !capture.options.cameraEnabled }
        try await capture.updateCameraEnabled(true) {
            try await capture.startCamera(second, on: queue) { _ in true }
        }
        NotificationCenter.default.post(name: AVCaptureSession.didStopRunningNotification, object: first)
        await Task.yield()
        XCTAssertTrue(capture.options.cameraEnabled)
        XCTAssertEqual(changes, [true, false, true])
    }

    func testFailedOverlayLeavesCameraOffAndRetryReallyOpensIt() async throws {
        var changes: [Bool] = []
        let capture = ScreenRecordingCapture(
            directory: FileManager.default.temporaryDirectory, options: ScreenRecordingOptions(),
            onBubbleChange: { changes.append($0.cameraEnabled) }
        )
        do {
            try await capture.updateCameraEnabled(true) { throw ScreenRecordingError.noDisplay }
            XCTFail("the display is gone")
        } catch ScreenRecordingError.noDisplay {}
        XCTAssertFalse(capture.options.cameraEnabled)
        XCTAssertTrue(changes.isEmpty)
        var opened = false
        try await capture.updateCameraEnabled(true) { opened = true }
        XCTAssertTrue(opened)
        XCTAssertTrue(capture.options.cameraEnabled)
        XCTAssertEqual(changes, [true])
    }

    func testStopCanOvertakeACameraStartWaitingOnTheDriverQueue() async throws {
        let capture = ScreenRecordingCapture(
            directory: FileManager.default.temporaryDirectory, options: ScreenRecordingOptions()
        )
        let queue = DispatchQueue(label: "test.camera.busy")
        queue.suspend()
        Task { @MainActor in
            capture.endCamera()
            queue.resume()
        }
        do {
            try await capture.startCamera(AVCaptureSession(), on: queue) { _ in
                XCTFail("Stop came before the driver was available")
                return true
            }
            XCTFail("the change was cancelled")
        } catch is CancellationError {}
    }

    func testAConfiguredCameraThatNeverRunsFailsTheChange() async {
        let capture = ScreenRecordingCapture(
            directory: FileManager.default.temporaryDirectory, options: ScreenRecordingOptions()
        )
        do {
            try await capture.startCamera(AVCaptureSession(), on: DispatchQueue(label: "test.camera")) { _ in
                XCTAssertFalse(Thread.isMainThread)
                return false
            }
            XCTFail("the session did not start")
        } catch ScreenRecordingError.cameraUnavailable {
            XCTAssertFalse(capture.options.cameraEnabled)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testStopEndsCameraUseBeforeTheAudioDrain() async throws {
        let state = try makeState()
        defer { harness.tearDown() }
        state.prepareScreenRecording()
        try await waitForDisplayLoad(state)
        state.screenRecordingOptions.cameraEnabled = false
        state.startScreenRecording()
        try await waitUntil { state.meetingState == .recording }
        state.setRecordingCameraEnabled(true)
        state.stopRecording()
        XCTAssertTrue(harness.screenCapture.cameraEnded)
        XCTAssertEqual(harness.screenCapture.stopCount, 0)
        try await waitUntil { state.meetingState == .idle }
        XCTAssertEqual(harness.screenCapture.cameraUpdates, [])
        XCTAssertFalse(state.screenRecordingOptions.cameraEnabled)
        XCTAssertEqual(harness.screenCapture.stopCount, 1)
    }

    /// macOS asks about the camera for as long as nobody answers. A yes after the recording is over opened a
    /// camera that nothing in Ramble could shut.
    func testAYesAfterTheRecordingIsOverOpensNoCamera() async throws {
        try await checkLateCameraAnswer(whileDraining: false)
        try await checkLateCameraAnswer(whileDraining: true)
    }

    private func checkLateCameraAnswer(whileDraining: Bool) async throws {
        let (answers, answer) = AsyncStream.makeStream(of: Bool.self)
        let (questions, question) = AsyncStream.makeStream(of: Void.self)
        let capture = ScreenRecordingCapture(
            directory: FileManager.default.temporaryDirectory, options: ScreenRecordingOptions()
        )
        capture.cameraPermission = .init(status: { .notDetermined }, ask: {
            question.yield()
            return await answers.first { _ in true } ?? false
        })
        let turnsOn = Task { try await capture.updateCameraEnabled(true) }
        for await _ in questions { break }
        if whileDraining { capture.endCamera() }
        else { try? await capture.stop() }
        answer.yield(true)

        do {
            try await turnsOn.value
            XCTFail("the camera is on")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    private func waitForDisplayLoad(_ state: AppState) async throws {
        try await waitUntil {
            !state.isLoadingScreenDisplays
                && (!state.screenDisplays.isEmpty || state.screenSetupIssue != nil)
        }
    }
}
