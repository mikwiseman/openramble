import AppKit
@preconcurrency import AVFoundation
import DictationCore
import Foundation
import os
import XCTest

private final class FakeLipCameraBackend: LipCameraHardwareBackend, @unchecked Sendable {
    struct Counters {
        var authChecks = 0
        var authCheckedOnMainThread = false
        var startCount = 0
        var stopCount = 0
        var runningCount = 0
    }

    let authorized: Bool
    let cameraUID: String
    private let counters = OSAllocatedUnfairLock(initialState: Counters())

    init(authorized: Bool = true, cameraUID: String = "FaceTime-HD-Test") {
        self.authorized = authorized
        self.cameraUID = cameraUID
    }

    var snapshot: Counters { counters.withLock { $0 } }

    func isAuthorized() -> Bool {
        let onMain = Thread.isMainThread
        counters.withLock {
            $0.authChecks += 1
            if onMain { $0.authCheckedOnMainThread = true }
        }
        return authorized
    }

    func startSession(
        delegate: any AVCaptureVideoDataOutputSampleBufferDelegate,
        queue: DispatchQueue
    ) -> (cameraUID: String, stop: @Sendable () -> Void)? {
        counters.withLock {
            $0.startCount += 1
            $0.runningCount += 1
        }
        let stoppedOnce = OSAllocatedUnfairLock(initialState: false)
        return (
            cameraUID: cameraUID,
            stop: { [counters] in
                let shouldStop = stoppedOnce.withLock { already -> Bool in
                    guard !already else { return false }
                    already = true
                    return true
                }
                guard shouldStop else { return }
                counters.withLock {
                    $0.stopCount += 1
                    $0.runningCount -= 1
                }
            }
        )
    }
}

@MainActor
final class AppStateLipsVoiceTests: XCTestCase {
    private var harness: AppHarness!

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool,
        timeout: Duration = .seconds(2),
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

    private func makeReadyProfile(deviceUID: String? = "test-mic") -> VoiceLockProfile {
        var emb = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
        emb[0] = 1
        return VoiceLockProfile(
            embedding: emb,
            enrolledSeconds: 15,
            sampleCount: 3,
            enrolledDeviceUID: deviceUID
        )
    }

    private func makeState(
        lipsVoiceBuildEnabled: Bool = true,
        voiceLockOn: Bool = true,
        lipsOnInDefaults: Bool = false,
        cameraPermission: Permissions.CaptureState = .granted,
        activeInputDeviceUID: String? = "test-mic"
    ) throws -> AppState {
        harness = try AppHarness()
        try harness.installModelMarker()
        harness.permissions.microphoneGranted = true
        harness.permissions.accessibilityGranted = true
        harness.defaults.set(true, forKey: AppState.systemAudioDeclinedKey)
        harness.screenCameraPermission = cameraPermission
        harness.lipsVoiceBuildEnabled = lipsVoiceBuildEnabled
        harness.activeInputDeviceUIDOverride = { _ in activeInputDeviceUID }
        harness.transcription.usedSpeakerConditioning = voiceLockOn
        if lipsOnInDefaults {
            harness.defaults.set(true, forKey: "lipsVoiceEnabled")
        }
        let state = harness.makeState()
        if voiceLockOn {
            let profile = makeReadyProfile(deviceUID: activeInputDeviceUID)
            let store = try XCTUnwrap(state.voiceLockStore)
            try store.save(profile)
            state.voiceLockProfiles = store.loadAll()
            state.voiceLockProfile = store.load()
            state.voiceLockEnabled = true
        }
        return state
    }

    private func runDictation(_ state: AppState) async throws {
        await harness.capture.setBufferedSamples([Float](repeating: 0.25, count: 32_000))
        state.controller?.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await waitUntil { state.dictationState == .listening }
        state.controller?.stop()
        try await waitUntil { state.dictationState == .idle }
    }

    func testMyLipsIsOffByDefaultAndLeavesTakeIdenticalWithoutTouchingCamera() async throws {
        let state = try makeState(lipsVoiceBuildEnabled: true, voiceLockOn: true)
        defer { harness.tearDown() }

        XCTAssertFalse(state.lipsVoiceEnabled, "My lips must be off by default")
        XCTAssertTrue(state.showsLipsSetting, "development build with Only me shows My lips")
        XCTAssertFalse(state.shouldStartLipCamera)

        harness.transcription.text = "Keep every word."
        harness.transcription.words = [
            ASRResult.Word(text: "Keep", start: 0.1, end: 0.4),
            ASRResult.Word(text: "every", start: 0.4, end: 0.8),
            ASRResult.Word(text: "word.", start: 0.8, end: 1.2),
        ]

        try await runDictation(state)

        XCTAssertEqual(harness.lipCamera.startCount, 0, "switch off must never touch the camera")
        XCTAssertEqual(harness.lipCamera.finishCount, 0)
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Keep every word."])
    }

    func testReleaseBuildHidesRowAndNeverStartsCameraEvenIfSettingIsOn() async throws {
        let state = try makeState(
            lipsVoiceBuildEnabled: false,
            voiceLockOn: true,
            lipsOnInDefaults: true
        )
        defer { harness.tearDown() }

        XCTAssertTrue(state.lipsVoiceEnabled, "precondition: default was forced on")
        XCTAssertFalse(state.showsLipsSetting, "release build must hide My lips until Job 2 passes")
        XCTAssertFalse(state.shouldStartLipCamera, "release build must never start this camera")

        harness.transcription.text = "Release take stays unchanged."
        try await runDictation(state)

        XCTAssertEqual(harness.lipCamera.startCount, 0, "release build must never touch this camera")
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Release take stays unchanged."])
    }

    func testRowIsHiddenWhenVoiceLockIsOffOrUnknown() throws {
        let state = try makeState(lipsVoiceBuildEnabled: true, voiceLockOn: false)
        defer { harness.tearDown() }

        XCTAssertFalse(state.isVoiceLockActive)
        XCTAssertFalse(state.showsLipsSetting, "My lips must not appear unless Ramble hears Only me")
        XCTAssertFalse(state.shouldStartLipCamera)
    }

    func testScreenRecordingOwnsCameraFirstSoLipsCameraDoesNotStart() async throws {
        let state = try makeState(lipsVoiceBuildEnabled: true, voiceLockOn: true)
        defer { harness.tearDown() }

        state.lipsVoiceEnabled = true
        XCTAssertTrue(state.shouldStartLipCamera)

        state.prepareScreenRecording()
        try await waitUntil { !state.isLoadingScreenDisplays && !state.screenDisplays.isEmpty }
        state.screenRecordingOptions.cameraEnabled = true
        state.startScreenRecording()
        try await waitUntil { state.meetingState == .recording }

        XCTAssertFalse(state.shouldStartLipCamera, "screen recording has the camera first")

        state.stopRecording()
        try await waitUntil { state.meetingState == .idle }
    }

    func testTurningMyLipsOffAndForgettingVoiceDeleteSavedDelayCalibration() throws {
        let state = try makeState(lipsVoiceBuildEnabled: true, voiceLockOn: true)
        defer { harness.tearDown() }

        let store = try XCTUnwrap(state.lipDelayStore)
        let pair = LipVoiceDevicePair(cameraUID: "FaceTime-HD", microphoneUID: "test-mic")

        state.lipsVoiceEnabled = true
        try store.save(LipDelayCalibration(), for: pair)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL.path))

        // Turning My lips off deletes the saved delay numbers.
        state.lipsVoiceEnabled = false
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))

        // Saving again and choosing "Forget my voice" deletes them too and turns My lips off.
        state.lipsVoiceEnabled = true
        try store.save(LipDelayCalibration(), for: pair)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL.path))

        state.resetVoiceLockProfile()
        XCTAssertFalse(state.lipsVoiceEnabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    func testCameraStartsAndStopsOnlyDuringDictationWhenEnabledInDevBuild() async throws {
        let state = try makeState(lipsVoiceBuildEnabled: true, voiceLockOn: true)
        defer { harness.tearDown() }

        state.lipsVoiceEnabled = true
        XCTAssertEqual(harness.lipCamera.startCount, 0, "camera must not run while idle")

        try await runDictation(state)

        XCTAssertEqual(harness.lipCamera.startCount, 1)
        XCTAssertEqual(harness.lipCamera.finishCount, 1)
    }

    func testSwitchOffDoesZeroCameraTCCReadsZeroWeightLoadsAndInstallsNoLipsHook() async throws {
        let state = try makeState(lipsVoiceBuildEnabled: true, voiceLockOn: true, lipsOnInDefaults: false)
        defer { harness.tearDown() }

        XCTAssertEqual(harness.screenCapturePermissionReadCount, 0, "init/setUp must not query camera TCC while My lips is off")
        XCTAssertEqual(harness.lipVoiceWeightsLoadCount, 0, "weights must not load while My lips is off")
        XCTAssertNil(state.controller?.filterLipsVoiceWords, "lips hook must stay uninstalled while My lips is off")
        XCTAssertFalse(state.isLipsFDDTNeeded, "FDDT extraction must stay off while My lips is off")

        state.refreshPermissions()
        XCTAssertEqual(harness.screenCapturePermissionReadCount, 0, "refreshPermissions must not query camera TCC while My lips is off")

        try await runDictation(state)

        XCTAssertEqual(harness.screenCapturePermissionReadCount, 0, "dictating with My lips off must never query camera TCC")
        XCTAssertEqual(harness.lipVoiceWeightsLoadCount, 0, "dictating with My lips off must never load lip weights")
        XCTAssertNil(state.controller?.filterLipsVoiceWords)
        XCTAssertEqual(harness.lipCamera.startCount, 0)
    }

    func testReleaseBuildWithSwitchForcedOnDoesZeroCameraTCCReadsZeroWeightLoadsAndInstallsNoLipsHook() async throws {
        let state = try makeState(lipsVoiceBuildEnabled: false, voiceLockOn: true, lipsOnInDefaults: true)
        defer { harness.tearDown() }

        XCTAssertEqual(harness.screenCapturePermissionReadCount, 0, "release build must never query camera TCC")
        XCTAssertEqual(harness.lipVoiceWeightsLoadCount, 0, "release build must never load lip weights")
        XCTAssertNil(state.controller?.filterLipsVoiceWords, "release build must never install lips hook")
        XCTAssertFalse(state.isLipsFDDTNeeded, "release build must never request FDDT for lips")

        state.refreshPermissions()
        XCTAssertEqual(harness.screenCapturePermissionReadCount, 0)

        try await runDictation(state)

        XCTAssertEqual(harness.screenCapturePermissionReadCount, 0)
        XCTAssertEqual(harness.lipVoiceWeightsLoadCount, 0)
        XCTAssertEqual(harness.lipCamera.startCount, 0)
    }

    func testLipCameraCaptureDoesNotCheckCameraAuthorizationSynchronouslyOnStart() async throws {
        let backend = FakeLipCameraBackend(authorized: false)
        let capture = LipCameraCapture(faceFinder: UnavailableLipFaceFinder(), backend: backend)
        capture.start(session: DictationSessionID())
        try await waitUntil { backend.snapshot.authChecks == 1 }
        XCTAssertFalse(backend.snapshot.authCheckedOnMainThread, "camera authorization must run off the main thread")
        XCTAssertEqual(backend.snapshot.startCount, 0, "unauthorized camera must never start a capture session")
    }

    func testScreenLockDisplaySleepUserSwitchSystemSleepScreenRecordingAndQuitTurnOffLipCamera() async throws {
        let state = try makeState(lipsVoiceBuildEnabled: true, voiceLockOn: true)
        defer { harness.tearDown() }
        state.lipsVoiceEnabled = true

        func beginListening() async throws {
            await harness.capture.setBufferedSamples([Float](repeating: 0.25, count: 32_000))
            state.controller?.begin(handsFree: true, isEnabled: true, isModelReady: true)
            try await waitUntil { state.dictationState == .listening }
        }

        func cancelDictationToIdle() async throws {
            state.controller?.cancel()
            try await waitUntil { state.dictationState == .idle }
        }

        // 1. Screen lock (`com.apple.screenIsLocked`) cancels active lip camera immediately.
        try await beginListening()
        let startsBeforeLock = harness.lipCamera.startCount
        let cancelsBeforeLock = harness.lipCamera.cancelCount
        XCTAssertEqual(startsBeforeLock, 1)
        harness.keyboardNotifications.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        try await waitUntil { self.harness.lipCamera.cancelCount > cancelsBeforeLock }
        XCTAssertFalse(state.shouldStartLipCamera, "locked screen must not allow lip camera start")
        harness.keyboardNotifications.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        try await waitUntil { state.shouldStartLipCamera }
        try await cancelDictationToIdle()

        // 2. Display sleep (`screensDidSleepNotification`) cancels active lip camera.
        try await beginListening()
        let cancelsBeforeDisplaySleep = harness.lipCamera.cancelCount
        harness.workspaceNotifications.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        try await waitUntil { self.harness.lipCamera.cancelCount > cancelsBeforeDisplaySleep }
        XCTAssertFalse(state.shouldStartLipCamera, "asleep display must not allow lip camera start")
        harness.workspaceNotifications.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        try await waitUntil { state.shouldStartLipCamera }
        try await cancelDictationToIdle()

        // 3. Fast user switch (`sessionDidResignActiveNotification`) cancels active lip camera.
        try await beginListening()
        let cancelsBeforeSwitch = harness.lipCamera.cancelCount
        harness.workspaceNotifications.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        try await waitUntil { self.harness.lipCamera.cancelCount > cancelsBeforeSwitch }
        XCTAssertFalse(state.shouldStartLipCamera, "inactive user session must not allow lip camera start")
        harness.workspaceNotifications.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        try await waitUntil { state.shouldStartLipCamera }
        try await cancelDictationToIdle()

        // 4. Mac sleep (`willSleepNotification`) cancels active lip camera.
        try await beginListening()
        let cancelsBeforeSleep = harness.lipCamera.cancelCount
        harness.workspaceNotifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await waitUntil { self.harness.lipCamera.cancelCount > cancelsBeforeSleep }
        try await waitUntil { state.dictationState == .idle }
        harness.workspaceNotifications.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await waitUntil { state.shouldStartLipCamera }

        // 5. Screen recording starting mid-dictation cancels active lip camera.
        state.prepareScreenRecording()
        try await waitUntil { !state.isLoadingScreenDisplays && !state.screenDisplays.isEmpty }
        state.screenRecordingOptions.cameraEnabled = false
        state.dismissScreenRecordingSetup()
        try await beginListening()
        let cancelsBeforeScreenRec = harness.lipCamera.cancelCount
        state.startScreenRecording()
        try await waitUntil { state.meetingState == .recording }
        XCTAssertGreaterThan(harness.lipCamera.cancelCount, cancelsBeforeScreenRec, "starting screen recording must cancel lip camera")
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle }
        try await cancelDictationToIdle()

        // 6. App quit path (`applicationWillTerminate` -> `cancelLipCameraCapture()`) cancels active lip camera.
        try await beginListening()
        let cancelsBeforeQuit = harness.lipCamera.cancelCount
        state.cancelLipCameraCapture()
        XCTAssertGreaterThan(harness.lipCamera.cancelCount, cancelsBeforeQuit)
        try await cancelDictationToIdle()
    }

    func testLipCameraCaptureStaleFinishDoesNotStopNewerSessionAndDeinitStopsRunningSession() async throws {
        let backend = FakeLipCameraBackend(authorized: true)
        var capture: LipCameraCapture? = LipCameraCapture(faceFinder: UnavailableLipFaceFinder(), backend: backend)

        let session1 = DictationSessionID()
        let session2 = DictationSessionID()
        capture?.start(session: session1)
        try await waitUntil { backend.snapshot.startCount == 1 && backend.snapshot.runningCount == 1 }

        // Starting session 2 stops session 1 and starts session 2.
        capture?.start(session: session2)
        try await waitUntil { backend.snapshot.startCount == 2 && backend.snapshot.stopCount == 1 && backend.snapshot.runningCount == 1 }

        // Stale finish for session 1 must return empty and MUST NOT stop session 2!
        let stale = capture?.finish(session: session1)
        XCTAssertEqual(stale, .empty)
        // Queue a no-op cancel for an unrelated session to drain earlier queue items if any,
        // and confirm session 2 is still running.
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(backend.snapshot.stopCount, 1, "stale finish(session1) must not stop session 2's camera")
        XCTAssertEqual(backend.snapshot.runningCount, 1)

        // Deallocating LipCameraCapture while running MUST stop the capture session.
        capture = nil
        XCTAssertNil(capture)
        try await waitUntil { backend.snapshot.stopCount == 2 && backend.snapshot.runningCount == 0 }

        // Explicit cancel(session:) also stops a running session cleanly.
        let captureForCancel = LipCameraCapture(faceFinder: UnavailableLipFaceFinder(), backend: backend)
        let session3 = DictationSessionID()
        captureForCancel.start(session: session3)
        try await waitUntil { backend.snapshot.startCount == 3 && backend.snapshot.runningCount == 1 }
        captureForCancel.cancel(session: session3)
        try await waitUntil { backend.snapshot.stopCount == 3 && backend.snapshot.runningCount == 0 }
    }

    func testUnidentifiedCameraOrMicrophoneFailsOpenWithoutSavingDefaultCalibration() async throws {
        let start = ContinuousClock.now
        let nPictures = 50
        let samples = (0..<(nPictures * LipVoiceMatcher.samplesPerPicture)).map { i -> Float in
            let t = Double(i) / 16_000.0
            return Float(0.35 * sin(2.0 * .pi * 160.0 * t))
        }
        let pictures: [TimedLipPicture] = (0..<nPictures).map { i in
            TimedLipPicture(
                capturedAt: start + .milliseconds(i * 40 + 20),
                picture: LipPicture(
                    seen: true,
                    opening: Float(0.05 + 0.1 * sin(Double(i) * 0.4)),
                    width: 0.35,
                    mouthPixels: [UInt8](repeating: UInt8(100 + (i % 40)), count: LipVoiceWeights.mouthPixelCount)
                )
            )
        }
        let ownerStep = VoiceConditioningStep(shortSimilarity: 0.85, longSimilarity: 0.85, loudness: 0.0, voiced: 1.0)
        let fddt: [VoiceConditioningStep?] = Array(repeating: ownerStep, count: 25)

        // 1. Missing camera UID fails open and never writes a `__default__` calibration entry.
        do {
            let state = try makeState(lipsVoiceBuildEnabled: true, voiceLockOn: true)
            defer { harness.tearDown() }
            state.lipsVoiceEnabled = true
            harness.lipCamera.setSnapshot(LipCameraTakeSnapshot(cameraUID: nil, pictures: pictures))
            harness.transcription.text = "Hello there"
            harness.transcription.words = [ASRResult.Word(text: "Hello", start: 0.16, end: 0.80)]
            harness.transcription.speakerConditioningFDDT = fddt
            await harness.capture.setBufferedSamples(samples)
            await harness.capture.setFirstFrameAt(start)

            state.controller?.begin(handsFree: false, isEnabled: true, isModelReady: true)
            try await waitUntil { state.dictationState == .listening }
            state.controller?.stop()
            try await waitUntil { state.dictationState == .idle }

            let store = try XCTUnwrap(state.lipDelayStore)
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path), "nil camera UID must never save a calibration")
            XCTAssertEqual(harness.lipVoiceWeightsLoadCount, 0, "unidentified camera must fail open before loading weights")
            let inserted = await harness.inserter.insertedTexts
            XCTAssertEqual(inserted, ["Hello there"])
        }

        // 2. Unidentified microphone UID (`nil` -> `__default__`) fails open too.
        do {
            let state = try makeState(
                lipsVoiceBuildEnabled: true,
                voiceLockOn: true,
                activeInputDeviceUID: nil
            )
            defer { harness.tearDown() }
            state.lipsVoiceEnabled = true
            harness.lipCamera.setSnapshot(LipCameraTakeSnapshot(cameraUID: "FaceTime-HD", pictures: pictures))
            harness.transcription.text = "Hello mic"
            harness.transcription.words = [ASRResult.Word(text: "Hello", start: 0.16, end: 0.80)]
            harness.transcription.speakerConditioningFDDT = fddt
            await harness.capture.setBufferedSamples(samples)
            await harness.capture.setFirstFrameAt(start)

            state.controller?.begin(handsFree: false, isEnabled: true, isModelReady: true)
            try await waitUntil { state.dictationState == .listening }
            state.controller?.stop()
            try await waitUntil { state.dictationState == .idle }

            let store = try XCTUnwrap(state.lipDelayStore)
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path), "default/unidentified mic UID must never save a calibration")
            XCTAssertEqual(harness.lipVoiceWeightsLoadCount, 0)
            let inserted = await harness.inserter.insertedTexts
            XCTAssertEqual(inserted, ["Hello mic"])
        }
    }

    func testResettingMyLipsWhileEvaluationIsInFlightDoesNotResurrectDeletedCalibrationFile() async throws {
        actor EvaluationGate {
            private var arrived = false
            private var released = false
            private var continuation: CheckedContinuation<Void, Never>?

            var isWaiting: Bool { arrived }

            func pause() async {
                arrived = true
                guard !released else { return }
                await withCheckedContinuation { continuation = $0 }
            }

            func release() {
                released = true
                continuation?.resume()
                continuation = nil
            }
        }

        let state = try makeState(lipsVoiceBuildEnabled: true, voiceLockOn: true)
        defer { harness.tearDown() }
        state.lipsVoiceEnabled = true

        let start = ContinuousClock.now
        let nPictures = 50
        let samples = (0..<(nPictures * LipVoiceMatcher.samplesPerPicture)).map { i -> Float in
            let t = Double(i) / 16_000.0
            let env = 0.5 + 0.5 * sin(2.0 * .pi * 3.5 * t)
            return Float(0.35 * env * sin(2.0 * .pi * 160.0 * t))
        }
        let pictures: [TimedLipPicture] = (0..<nPictures).map { i in
            let open = Float(0.05 + 0.1 * (0.5 + 0.5 * sin(2.0 * .pi * 3.5 * Double(i) / 25.0)))
            let pixels = [UInt8](repeating: UInt8(100 + (i % 40)), count: LipVoiceWeights.mouthPixelCount)
            return TimedLipPicture(
                capturedAt: start + .milliseconds(i * 40 + 20),
                picture: LipPicture(seen: true, opening: open, width: 0.35, mouthPixels: pixels)
            )
        }
        let ownerStep = VoiceConditioningStep(shortSimilarity: 0.85, longSimilarity: 0.85, loudness: 0.0, voiced: 1.0)
        harness.lipCamera.setSnapshot(LipCameraTakeSnapshot(cameraUID: "FaceTime-HD", pictures: pictures))
        harness.transcription.text = "Hello"
        harness.transcription.words = [ASRResult.Word(text: "Hello", start: 0.16, end: 0.80)]
        harness.transcription.speakerConditioningFDDT = Array(repeating: ownerStep, count: 25)
        await harness.capture.setBufferedSamples(samples)
        await harness.capture.setFirstFrameAt(start)

        // Seed an existing calibration file so turning My lips off genuinely deletes it.
        let store = try XCTUnwrap(state.lipDelayStore)
        let pair = LipVoiceDevicePair(cameraUID: "FaceTime-HD", microphoneUID: "test-mic")
        try store.save(LipDelayCalibration(), for: pair)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL.path))

        let gate = EvaluationGate()
        state.lipTakeEvaluationHook = { await gate.pause() }

        state.controller?.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await waitUntil { state.dictationState == .listening }
        state.controller?.stop()

        // Wait until the detached evaluation has computed updatedCalibration and paused.
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await gate.isWaiting) {
            if ContinuousClock.now > deadline {
                XCTFail("timed out waiting for in-flight lip evaluation")
                await gate.release()
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        // Toggle My lips off (deletes lips-voice-delay.json) and back on BEFORE the
        // in-flight evaluation returns. Without the reset-generation check, the stale
        // result sees lipsVoiceEnabled == true and resurrects lips-voice-delay.json!
        state.lipsVoiceEnabled = false
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))
        state.lipsVoiceEnabled = true

        await gate.release()
        try await waitUntil { state.dictationState == .idle }

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: store.fileURL.path),
            "in-flight calibration from before reset must not resurrect deleted lips-voice-delay.json"
        )
    }
}
