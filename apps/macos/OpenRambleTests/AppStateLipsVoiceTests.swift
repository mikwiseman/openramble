import AppKit
@preconcurrency import AVFoundation
import CoreVideo
import DictationCore
import Foundation
import os
import SwiftUI
import XCTest

private struct StubLipFaceFinder: LipFaceFinding {
    func findLips(in pixelBuffer: CVPixelBuffer) -> LipPicture? { nil }
}

private final class FakeLipCameraBackend: LipCameraHardwareBackend, @unchecked Sendable {
    struct Counters {
        var authChecks = 0
        var authCheckedOnMainThread = false
        var startCount = 0
        var stopCount = 0
        var runningCount = 0
    }

    let authorized: Bool
    let failStart: Bool
    let cameraUID: String
    private let counters = OSAllocatedUnfairLock(initialState: Counters())

    init(authorized: Bool = true, failStart: Bool = false, cameraUID: String = "FaceTime-HD-Test") {
        self.authorized = authorized
        self.failStart = failStart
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
        if failStart {
            counters.withLock { $0.startCount += 1 }
            return nil
        }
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

    func testLipsFDDTNeededTracksInitialDefaultAndToggleInDevAndStaysFalseInRelease() throws {
        do {
            let state = try makeState(lipsVoiceBuildEnabled: true, voiceLockOn: true, lipsOnInDefaults: true)
            defer { harness.tearDown() }
            XCTAssertTrue(state.isLipsFDDTNeeded, "dev build with My lips saved on must enable FDDT capture on init")
            XCTAssertNotNil(state.controller?.filterLipsVoiceWords)

            state.lipsVoiceEnabled = false
            XCTAssertFalse(state.isLipsFDDTNeeded)
            XCTAssertNil(state.controller?.filterLipsVoiceWords)

            state.lipsVoiceEnabled = true
            XCTAssertTrue(state.isLipsFDDTNeeded)
            XCTAssertNotNil(state.controller?.filterLipsVoiceWords)
        }

        do {
            let state = try makeState(lipsVoiceBuildEnabled: false, voiceLockOn: true, lipsOnInDefaults: true)
            defer { harness.tearDown() }
            XCTAssertFalse(state.isLipsFDDTNeeded)
            state.lipsVoiceEnabled = false
            state.lipsVoiceEnabled = true
            XCTAssertFalse(state.isLipsFDDTNeeded, "release build must keep FDDT capture disabled even when toggled")
            XCTAssertNil(state.controller?.filterLipsVoiceWords)
        }
    }

    func testLipCameraCaptureDoesNotCheckCameraAuthorizationSynchronouslyOnStart() async throws {
        let backend = FakeLipCameraBackend(authorized: false)
        let capture = LipCameraCapture(faceFinder: StubLipFaceFinder(), backend: backend)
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

        // 6. App quit (`NSApplication.willTerminateNotification`) cancels active lip camera.
        try await beginListening()
        let cancelsBeforeQuit = harness.lipCamera.cancelCount
        harness.notifications.post(name: NSApplication.willTerminateNotification, object: nil)
        try await waitUntil { self.harness.lipCamera.cancelCount > cancelsBeforeQuit }
        try await cancelDictationToIdle()
    }

    func testAppStateDeinitCancelsActiveLipCamera() async throws {
        var state: AppState? = try makeState(lipsVoiceBuildEnabled: true, voiceLockOn: true)
        defer { harness.tearDown() }
        state?.lipsVoiceEnabled = true

        await harness.capture.setBufferedSamples([Float](repeating: 0.25, count: 32_000))
        state?.controller?.begin(handsFree: true, isEnabled: true, isModelReady: true)
        try await waitUntil { state?.dictationState == .listening }
        XCTAssertEqual(harness.lipCamera.startCount, 1)
        let cancelsBeforeDeinit = harness.lipCamera.cancelCount

        final class WeakStateBox {
            weak var value: AppState?
            init(_ value: AppState?) { self.value = value }
        }
        let weakState = WeakStateBox(state)
        state = nil
        XCTAssertNil(state)
        try await waitUntil { weakState.value == nil && self.harness.lipCamera.cancelCount > cancelsBeforeDeinit }
    }

    func testLipCameraCaptureStaleFinishDoesNotStopNewerSessionAndDeinitStopsRunningSession() async throws {
        let backend = FakeLipCameraBackend(authorized: true)
        var capture: LipCameraCapture? = LipCameraCapture(faceFinder: StubLipFaceFinder(), backend: backend)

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
        let captureForCancel = LipCameraCapture(faceFinder: StubLipFaceFinder(), backend: backend)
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
            let tone: Double = sin(2.0 * Double.pi * 160.0 * t)
            return Float(0.35 * tone)
        }
        let pictures: [TimedLipPicture] = (0..<nPictures).map { i -> TimedLipPicture in
            let wave: Double = sin(Double(i) * 0.4)
            let opening = Float(0.05 + 0.1 * wave)
            let grey = UInt8(100 + (i % 40))
            let picture = LipPicture(
                seen: true,
                opening: opening,
                width: 0.35,
                mouthPixels: [UInt8](repeating: grey, count: LipVoiceWeights.mouthPixelCount)
            )
            return TimedLipPicture(capturedAt: start + .milliseconds(i * 40 + 20), picture: picture)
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
            await harness.capture.setSoundBeganAt(start)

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
            await harness.capture.setSoundBeganAt(start)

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
            let env: Double = 0.5 + 0.5 * sin(2.0 * Double.pi * 3.5 * t)
            let tone: Double = sin(2.0 * Double.pi * 160.0 * t)
            return Float(0.35 * env * tone)
        }
        let pictures: [TimedLipPicture] = (0..<nPictures).map { i in
            let wave: Double = sin(2.0 * Double.pi * 3.5 * Double(i) / 25.0)
            let open = Float(0.05 + 0.1 * (0.5 + 0.5 * wave))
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
        await harness.capture.setSoundBeganAt(start)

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

    /// A person whose lips are proven says "Hello", then a stranger says "stranger".
    @discardableResult
    private func prepareProvenTake(_ state: AppState) async throws -> (
        store: LipDelayCalibrationStore, pair: LipVoiceDevicePair, proven: LipDelayCalibration
    ) {
        // Seed a proven prior calibration (750 frames, interior delay 0) for ("FaceTime-HD", "test-mic").
        let store = try XCTUnwrap(state.lipDelayStore)
        let pair = LipVoiceDevicePair(cameraUID: "FaceTime-HD", microphoneUID: "test-mic")
        var proven = LipDelayCalibration()
        var seedRows: [[Float]] = []
        for t in 0..<150 {
            seedRows.append((0..<8).map { (c: Int) -> Float in
                let speed: Double = 0.25 + 0.05 * Double(c)
                let turn: Double = Double(t) * speed + Double(c)
                return Float(sin(turn))
            })
        }
        let seedEmb = LipAudioEmbedding(rows: seedRows)
        for _ in 0..<5 {
            proven.add(lips: seedEmb, ear: seedEmb, seen: [Bool](repeating: true, count: 150))
        }
        XCTAssertTrue(proven.isProven())
        try store.save(proven, for: pair)

        // 6.0 s take: first 2.0 s owner (teaches 50 pictures), last 4.0 s stranger with closed still mouth.
        let start = ContinuousClock.now
        let nPictures = 150
        let samples = (0..<(nPictures * LipVoiceMatcher.samplesPerPicture)).map { i -> Float in
            let t = Double(i) / 16_000.0
            let env: Double = 0.5 + 0.5 * sin(2.0 * Double.pi * 3.5 * t)
            let tone: Double = sin(2.0 * Double.pi * 160.0 * t)
            return Float(0.35 * env * tone)
        }
        let pictures: [TimedLipPicture] = (0..<nPictures).map { i in
            let isOwner = i < 50
            let wave: Double = sin(2.0 * Double.pi * 3.5 * Double(i) / 25.0)
            let open: Float = isOwner ? Float(0.05 + 0.1 * (0.5 + 0.5 * wave)) : 0.0
            let pixelVal: UInt8 = isOwner ? UInt8(100 + (i % 40)) : 120
            return TimedLipPicture(
                capturedAt: start + .milliseconds(i * 40 + 20),
                picture: LipPicture(
                    seen: true,
                    opening: open,
                    width: 0.35,
                    mouthPixels: [UInt8](repeating: pixelVal, count: LipVoiceWeights.mouthPixelCount)
                )
            )
        }
        let ownerStep = VoiceConditioningStep(shortSimilarity: 0.85, longSimilarity: 0.85, loudness: 0.0, voiced: 1.0)
        let strangerStep = VoiceConditioningStep(shortSimilarity: -0.35, longSimilarity: -0.35, loudness: 0.0, voiced: 1.0)

        harness.lipCamera.setSnapshot(LipCameraTakeSnapshot(cameraUID: "FaceTime-HD", pictures: pictures))
        harness.transcription.text = "Hello stranger"
        harness.transcription.words = [
            ASRResult.Word(text: "Hello", start: 0.16, end: 0.80),
            ASRResult.Word(text: "stranger", start: 4.40, end: 5.20),
        ]
        harness.transcription.speakerConditioningFDDT =
            Array(repeating: ownerStep, count: 25) + Array(repeating: strangerStep, count: 50)
        await harness.capture.setBufferedSamples(samples)
        await harness.capture.setSoundBeganAt(start)
        return (store, pair, proven)
    }

    func testEndToEndEvaluationDropsStrangerWordAndPersistsUpdatedCalibration() async throws {
        let state = try makeState(lipsVoiceBuildEnabled: true, voiceLockOn: true)
        defer { harness.tearDown() }
        state.lipsVoiceEnabled = true

        let (store, pair, proven) = try await prepareProvenTake(state)

        state.controller?.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await waitUntil { state.dictationState == .listening }
        state.controller?.stop()
        try await waitUntil { state.dictationState == .idle }

        XCTAssertEqual(harness.lipVoiceWeightsLoadCount, 1, "weights should load lazily on first real lips evaluation")
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Hello"], "proven end-to-end evaluation must drop the stranger word")
        let persisted = try XCTUnwrap(store.load(for: pair))
        XCTAssertGreaterThan(persisted.totalFrames, proven.totalFrames, "qualifying owner moments must update saved delay calibration")
    }

    func testAPauseTurnsTheCameraOffAndLeavesTheWholeTakeUntouched() async throws {
        let state = try makeState(lipsVoiceBuildEnabled: true, voiceLockOn: true)
        defer { harness.tearDown() }
        state.lipsVoiceEnabled = true
        try await prepareProvenTake(state)

        state.controller?.begin(handsFree: true, isEnabled: true, isModelReady: true)
        try await waitUntil { state.dictationState == .listening }
        XCTAssertEqual(harness.lipCamera.startCount, 1)
        XCTAssertTrue(state.handleHandsFreeSpacebar())
        XCTAssertEqual(harness.lipCamera.cancelCount, 1, "paused means that the camera is off too")
        XCTAssertTrue(state.handleHandsFreeSpacebar())
        state.controller?.stopHandsFree()
        try await waitUntil { state.dictationState == .idle }

        XCTAssertEqual(harness.lipCamera.startCount, 1, "it does not come back within the take")
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Hello stranger"])
    }

    func testSoundWithAHoleIsNotLaidBesidePictures() async throws {
        let state = try makeState(lipsVoiceBuildEnabled: true, voiceLockOn: true)
        defer { harness.tearDown() }
        state.lipsVoiceEnabled = true
        let (store, pair, proven) = try await prepareProvenTake(state)
        await harness.capture.setSoundBeganAt(nil)

        state.controller?.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await waitUntil { state.dictationState == .listening }
        state.controller?.stop()
        try await waitUntil { state.dictationState == .idle }

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Hello stranger"])
        XCTAssertEqual(store.load(for: pair), proven, "and it teaches nothing")
    }

    func testEachTakeGetsThePicturesMadeWhileItWasHeard() {
        let start = ContinuousClock.now
        func at(_ seconds: Double) -> ContinuousClock.Instant { start + .seconds(seconds) }
        func take(_ camera: String, _ from: Double, _ to: Double) -> LipCameraTakeSnapshot {
            LipCameraTakeSnapshot(cameraUID: camera, pictures: [
                TimedLipPicture(capturedAt: at(from), picture: .unseen),
                TimedLipPicture(capturedAt: at(to), picture: .unseen),
            ])
        }
        var queue = LipTakeQueue()
        queue.add(take("no words", 0.4, 2))
        queue.add(.empty)
        queue.add(take("second", 3.4, 6))
        queue.add(take("third", 7.4, 9))
        XCTAssertEqual(queue.take(from: at(3), to: at(6.1))?.cameraUID, "second")
        XCTAssertNil(queue.take(from: at(6.2), to: at(7)), "a take without pictures leaves the next one's alone")
        XCTAssertEqual(queue.take(from: at(7), to: at(9))?.cameraUID, "third")
        XCTAssertNil(queue.take(from: at(10), to: at(11)))
    }

    func testDictatingDuringActiveScreenRecordingNeverStartsLipCameraAndLeavesTextUntouched() async throws {
        let state = try makeState(lipsVoiceBuildEnabled: true, voiceLockOn: true)
        defer { harness.tearDown() }
        state.lipsVoiceEnabled = true

        state.prepareScreenRecording()
        try await waitUntil { !state.isLoadingScreenDisplays && !state.screenDisplays.isEmpty }
        state.screenRecordingOptions.cameraEnabled = true
        state.startScreenRecording()
        try await waitUntil { state.meetingState == .recording }

        harness.transcription.text = "Screen take words stay."
        harness.transcription.words = [
            ASRResult.Word(text: "Screen", start: 0.10, end: 0.40),
            ASRResult.Word(text: "take", start: 0.40, end: 0.70),
            ASRResult.Word(text: "words", start: 0.70, end: 1.00),
            ASRResult.Word(text: "stay.", start: 1.00, end: 1.30),
        ]

        try await runDictation(state)

        XCTAssertEqual(harness.lipCamera.startCount, 0, "dictating during screen recording must never start the lips camera")
        XCTAssertEqual(harness.lipCamera.finishCount, 0)
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Screen take words stay."])

        state.stopRecording()
        try await waitUntil { state.meetingState == .idle }
    }

    func testEnablingMyLipsPromptsWhenNotDeterminedAndReflectsDeniedHintUntilGrantedOrDisabled() async throws {
        let state = try makeState(
            lipsVoiceBuildEnabled: true,
            voiceLockOn: true,
            cameraPermission: .notDetermined
        )
        defer { harness.tearDown() }
        harness.cameraAccessGranted = false

        XCTAssertFalse(state.isLipsCameraDenied, "denied hint must stay hidden while My lips is off")

        state.lipsVoiceEnabled = true
        try await waitUntil { self.harness.cameraAccessRequestCount == 1 && state.lipsCameraPermission == .denied }
        XCTAssertTrue(state.isLipsCameraDenied, "refused camera permission must trigger the System Settings hint while enabled")
        XCTAssertFalse(state.shouldStartLipCamera)

        // Turning My lips off clears the denied hint immediately.
        state.lipsVoiceEnabled = false
        XCTAssertFalse(state.isLipsCameraDenied)

        // Turning it back on while still denied shows the hint again without re-prompting.
        state.lipsVoiceEnabled = true
        XCTAssertEqual(harness.cameraAccessRequestCount, 1, "denied permission must not re-prompt")
        XCTAssertTrue(state.isLipsCameraDenied)

        // Granting camera in System Settings and refreshing permissions clears the hint.
        harness.screenCameraPermission = .granted
        state.refreshPermissions()
        XCTAssertEqual(state.lipsCameraPermission, .granted)
        XCTAssertFalse(state.isLipsCameraDenied)
        XCTAssertTrue(state.shouldStartLipCamera)
    }

    func testLipsRowDisablesToggleDuringDictationAndHidesWhenIneligible() async throws {
        let state = try makeState(lipsVoiceBuildEnabled: true, voiceLockOn: true)
        defer { harness.tearDown() }
        state.lipsVoiceEnabled = true

        let row = LipsRow(state: state)
        XCTAssertFalse(row.isDisabled)
        XCTAssertGreaterThan(NSHostingView(rootView: row.fixedSize()).fittingSize.height, 0)
        XCTAssertEqual(
            row.hint,
            L10n.mac("The camera is on while you dictate, to tell your voice from others. No picture is kept.")
        )

        // While idle, LipsRow's toggle binding mutates state.lipsVoiceEnabled.
        row.toggleBinding.wrappedValue = false
        XCTAssertFalse(state.lipsVoiceEnabled)
        row.toggleBinding.wrappedValue = true
        XCTAssertTrue(state.lipsVoiceEnabled)

        // While dictating, LipsRow disables itself and ignores toggle writes.
        await harness.capture.setBufferedSamples([Float](repeating: 0.25, count: 32_000))
        state.controller?.begin(handsFree: true, isEnabled: true, isModelReady: true)
        try await waitUntil { state.dictationState == .listening }

        XCTAssertTrue(row.isDisabled, "LipsRow must be disabled while dictation is running")
        row.toggleBinding.wrappedValue = false
        XCTAssertTrue(state.lipsVoiceEnabled, "LipsRow must reject toggle changes during active dictation")

        state.controller?.cancel()
        try await waitUntil { state.dictationState == .idle }
        XCTAssertFalse(row.isDisabled)
        row.toggleBinding.wrappedValue = false
        XCTAssertFalse(state.lipsVoiceEnabled)

        // When denied while enabled, LipsRow switches to the System Settings hint.
        harness.screenCameraPermission = .denied
        state.lipsVoiceEnabled = true
        XCTAssertEqual(
            row.hint,
            L10n.mac("Ramble may not use the camera. Allow it in System Settings.")
        )

        // When ineligible (Voice Lock off), LipsRow renders nothing.
        state.voiceLockEnabled = false
        XCTAssertEqual(NSHostingView(rootView: row.fixedSize()).fittingSize.height, 0)
    }

    func testVisionFaceCutsMouthMatcherFrameBridgesToLipPictureWith252GreyPixels() throws {
        // Synthetic 96x96 upright grey image: bright skin (180), dark open mouth cavity (30) around (48, 62).
        let width = 96
        let height = 96
        var pixels = [UInt8](repeating: 180, count: width * height)
        for y in 58...66 {
            for x in 40...56 {
                pixels[y * width + x] = 30
            }
        }
        let gray = GrayImage(width: width, height: height, pixels: pixels)
        let raw = RawFaceLandmarks(
            boundingBox: Rect2D(x: 16, y: 12, width: 64, height: 72),
            leftEye: [Point2D(x: 34, y: 34), Point2D(x: 38, y: 34)],
            rightEye: [Point2D(x: 58, y: 34), Point2D(x: 62, y: 34)],
            outerLips: [
                Point2D(x: 36, y: 62), Point2D(x: 44, y: 57), Point2D(x: 48, y: 56),
                Point2D(x: 52, y: 57), Point2D(x: 60, y: 62), Point2D(x: 48, y: 68),
            ],
            innerLips: [
                Point2D(x: 40, y: 62), Point2D(x: 48, y: 58),
                Point2D(x: 56, y: 62), Point2D(x: 48, y: 66),
            ]
        )
        let detection = try XCTUnwrap(FaceDetection.from(raw: raw))
        let cut = MouthMatcherCutter().cutSingleFrame(frame: gray, detection: detection)
        let lipPicture = try XCTUnwrap(cut.lipPicture)

        XCTAssertTrue(lipPicture.seen)
        XCTAssertEqual(lipPicture.mouthPixels.count, LipVoiceWeights.mouthPixelCount)
        XCTAssertEqual(lipPicture.opening, Float(detection.normalizedOpening), accuracy: 1e-6)
        XCTAssertEqual(lipPicture.width, Float(detection.normalizedWidth), accuracy: 1e-6)
        XCTAssertGreaterThan(lipPicture.opening, 0)
        XCTAssertGreaterThan(lipPicture.width, 0)
        // Center of 18x14 mouth crop (row 6, col 9) lands inside the dark cavity; top-left corner (0, 0) is bright skin.
        XCTAssertLessThan(lipPicture.mouthPixels[6 * 18 + 9], lipPicture.mouthPixels[0])
    }

    func testAFaceMeasuresTheSameWhicheverEyeIsCalledTheLeftOne() throws {
        let eyes = ([Point2D(x: 36, y: 34)], [Point2D(x: 60, y: 34)])
        func face(_ left: [Point2D], _ right: [Point2D]) -> FaceDetection? {
            FaceDetection.from(raw: RawFaceLandmarks(
                boundingBox: Rect2D(x: 16, y: 12, width: 64, height: 72),
                leftEye: left,
                rightEye: right,
                outerLips: [Point2D(x: 36, y: 62), Point2D(x: 48, y: 56), Point2D(x: 60, y: 62), Point2D(x: 48, y: 68)],
                innerLips: [Point2D(x: 40, y: 62), Point2D(x: 48, y: 58), Point2D(x: 56, y: 62), Point2D(x: 48, y: 66)],
                faceContour: [Point2D(x: 16, y: 40), Point2D(x: 48, y: 84), Point2D(x: 80, y: 40)]
            ))
        }
        let straight = try XCTUnwrap(face(eyes.0, eyes.1))
        XCTAssertEqual(straight.faceHeight, 80, accuracy: 1e-9, "1.6 times from the eyes to the chin")
        XCTAssertEqual(face(eyes.1, eyes.0), straight)
    }

    func testVisionFaceFinderSelectsLargestFaceDeterministically() throws {
        func makeDetection(box: Rect2D, confidence: Float = 0.9) throws -> FaceDetection {
            let cx = box.x + box.width * 0.5
            let cy = box.y + box.height * 0.5
            let raw = RawFaceLandmarks(
                boundingBox: box,
                confidence: confidence,
                leftEye: [Point2D(x: cx - box.width * 0.2, y: cy - box.height * 0.15)],
                rightEye: [Point2D(x: cx + box.width * 0.2, y: cy - box.height * 0.15)],
                outerLips: [
                    Point2D(x: cx - box.width * 0.2, y: cy + box.height * 0.2),
                    Point2D(x: cx, y: cy + box.height * 0.15),
                    Point2D(x: cx + box.width * 0.2, y: cy + box.height * 0.2),
                    Point2D(x: cx, y: cy + box.height * 0.25),
                ],
                innerLips: [
                    Point2D(x: cx - box.width * 0.15, y: cy + box.height * 0.2),
                    Point2D(x: cx, y: cy + box.height * 0.18),
                    Point2D(x: cx + box.width * 0.15, y: cy + box.height * 0.2),
                    Point2D(x: cx, y: cy + box.height * 0.22),
                ]
            )
            return try XCTUnwrap(FaceDetection.from(raw: raw))
        }

        let smallBackground = try makeDetection(box: Rect2D(x: 10, y: 10, width: 40, height: 40), confidence: 1.0)
        let largeForeground = try makeDetection(box: Rect2D(x: 100, y: 40, width: 120, height: 120), confidence: 0.85)
        XCTAssertEqual(
            VisionFaceFinder.selectPrimaryFace(from: [smallBackground, largeForeground]),
            largeForeground
        )
        XCTAssertEqual(
            VisionFaceFinder.selectPrimaryFace(from: [largeForeground, smallBackground]),
            largeForeground
        )
    }

    func testGrayImageFromPixelBufferConverts32BGRAUprightWithoutMirroring() throws {
        let width = 8
        let height = 4
        var maybeBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &maybeBuffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let pixelBuffer = try XCTUnwrap(maybeBuffer)

        XCTAssertEqual(CVPixelBufferLockBaseAddress(pixelBuffer, []), kCVReturnSuccess)
        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let dst = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                for x in 0..<width {
                    let p = y * bytesPerRow + x * 4
                    let r: UInt8 = x < 4 ? 200 : 20
                    let g: UInt8 = y < 2 ? 150 : 50
                    let b: UInt8 = 40
                    dst[p] = b
                    dst[p + 1] = g
                    dst[p + 2] = r
                    dst[p + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        let gray = try XCTUnwrap(GrayImage.fromPixelBuffer(pixelBuffer))
        XCTAssertEqual(gray.width, width)
        XCTAssertEqual(gray.height, height)
        // Exact BT.601 conversion in upright, non-mirrored coordinates:
        XCTAssertEqual(gray[0, 0], 152)
        XCTAssertEqual(gray[7, 0], 99)
        XCTAssertEqual(gray[0, 3], 94)
    }

    func testLipCameraThrottlePreserves30FPSAnd60FPSWebcamsAcross25HzGridAndDiscardsInactiveFrames() async throws {
        struct ConstantLipFaceFinder: LipFaceFinding {
            func findLips(in pixelBuffer: CVPixelBuffer) -> LipPicture? {
                LipPicture(
                    seen: true,
                    opening: 0.08,
                    width: 0.35,
                    mouthPixels: [UInt8](repeating: 120, count: LipVoiceWeights.mouthPixelCount)
                )
            }
        }

        var maybeBuffer: CVPixelBuffer?
        XCTAssertEqual(
            CVPixelBufferCreate(kCFAllocatorDefault, 8, 8, kCVPixelFormatType_32BGRA, nil, &maybeBuffer),
            kCVReturnSuccess
        )
        let pixelBuffer = try XCTUnwrap(maybeBuffer)

        for fps in [30.0, 60.0] {
            let backend = FakeLipCameraBackend(authorized: true)
            let capture = LipCameraCapture(faceFinder: ConstantLipFaceFinder(), backend: backend)
            let session = DictationSessionID()
            let start = ContinuousClock.now
            capture.start(session: session)
            try await waitUntil { backend.snapshot.startCount == 1 }

            let totalFrames = Int(2.0 * fps)
            for i in 0..<totalFrames {
                let offsetMicros = Int((Double(i) * (1_000_000.0 / fps)).rounded())
                capture.processPixelBuffer(pixelBuffer, capturedAt: start + .microseconds(offsetMicros))
            }

            let snapshot = capture.finish(session: session)
            try await waitUntil { backend.snapshot.stopCount == 1 }

            let grid = try XCTUnwrap(LipPictureGrid.place(snapshot.pictures, audioStart: start, sampleCount: 32_000))
            XCTAssertEqual(grid.count, 50)
            let seenCount = grid.filter(\.seen).count
            XCTAssertGreaterThanOrEqual(seenCount, 48, "\(Int(fps)) fps camera must keep 25 Hz slots full (got \(seenCount)/50)")
            let runs = LipSyncMetrics.faceSeenRuns(seen: grid.map(\.seen))
            XCTAssertFalse(runs.isEmpty, "\(Int(fps)) fps camera must exceed the 85% seen-run threshold for calibration")

            // Frames arriving after finish must be discarded silently.
            capture.processPixelBuffer(pixelBuffer, capturedAt: start + .seconds(3))
            XCTAssertEqual(capture.finish(session: session), .empty)
        }
    }

    func testLiveVisionFaceFinderPreventsVowelZoomSnapsOnJumpAndResetsBetweenTakes() async throws {
        func makeDet(mx: Double, my: Double, faceWidth: Double, mouthWidth: Double) throws -> FaceDetection {
            let box = Rect2D(
                x: mx - faceWidth * 0.5,
                y: my - faceWidth * 0.7,
                width: faceWidth,
                height: faceWidth * 1.15
            )
            let halfMouth = mouthWidth * 0.5
            let raw = RawFaceLandmarks(
                boundingBox: box,
                leftEye: [Point2D(x: mx - faceWidth * 0.2, y: my - faceWidth * 0.3)],
                rightEye: [Point2D(x: mx + faceWidth * 0.2, y: my - faceWidth * 0.3)],
                outerLips: [
                    Point2D(x: mx - halfMouth, y: my),
                    Point2D(x: mx, y: my - 5),
                    Point2D(x: mx + halfMouth, y: my),
                    Point2D(x: mx, y: my + 5),
                ],
                innerLips: [
                    Point2D(x: mx - halfMouth * 0.8, y: my),
                    Point2D(x: mx, y: my - 3),
                    Point2D(x: mx + halfMouth * 0.8, y: my),
                    Point2D(x: mx, y: my + 3),
                ]
            )
            return try XCTUnwrap(FaceDetection.from(raw: raw))
        }

        let gray = GrayImage(width: 640, height: 480, pixels: [UInt8](repeating: 140, count: 640 * 480))
        let liveFinder = LiveVisionFaceFinder()
        let statelessCutter = MouthMatcherCutter()

        // Feed 15 neutral frames so running median ratio locks onto neutral mouth/face ratio.
        let neutral = try makeDet(mx: 300, my: 260, faceWidth: 140, mouthWidth: 52)
        var neutralBoxWidth = 0.0
        for _ in 0..<15 {
            neutralBoxWidth = liveFinder.cutFrame(frame: gray, detection: neutral).sourceBox.width
        }

        // Rounded "oo" vowel narrows mouthWidth by 35% while faceWidth stays 140.
        let rounded = try makeDet(mx: 300, my: 260, faceWidth: 140, mouthWidth: 33.8)
        let statelessRounded = statelessCutter.cutSingleFrame(frame: gray, detection: rounded)
        let liveRounded = liveFinder.cutFrame(frame: gray, detection: rounded)
        // Stateless zooms in by ~35%; LiveVisionFaceFinder must keep the box width stable (< 2% change).
        XCTAssertLessThan(statelessRounded.sourceBox.width, neutralBoxWidth * 0.70)
        XCTAssertEqual(liveRounded.sourceBox.width, neutralBoxWidth, accuracy: neutralBoxWidth * 0.02)

        // Sudden large face jump (> 0.5 * faceWidth) resets width/center history immediately.
        let jumped = try makeDet(mx: 470, my: 210, faceWidth: 165, mouthWidth: 61)
        let liveJumped = liveFinder.cutFrame(frame: gray, detection: jumped)
        let jumpedCenterX = liveJumped.sourceBox.x + liveJumped.sourceBox.width * 0.5
        XCTAssertEqual(jumpedCenterX, 470, accuracy: 0.5, "large face jump must reset mouthCenter history immediately")

        // resetTake clears all per-take history so picture 0 of the next take matches cutSingleFrame.
        liveFinder.resetTake()
        let freshTake = try makeDet(mx: 220, my: 240, faceWidth: 120, mouthWidth: 36)
        let liveFirst = liveFinder.cutFrame(frame: gray, detection: freshTake)
        let statelessFirst = statelessCutter.cutSingleFrame(frame: gray, detection: freshTake)
        XCTAssertEqual(liveFirst.sourceBox.width, statelessFirst.sourceBox.width, accuracy: 1e-6)

        // LipCameraCapture must call resetTake() when a session stops.
        final class ResetCountingFinder: LipFaceFinding, @unchecked Sendable {
            private let count = OSAllocatedUnfairLock(initialState: 0)
            var resetCount: Int { count.withLock { $0 } }
            func findLips(in pixelBuffer: CVPixelBuffer) -> LipPicture? { nil }
            func resetTake() { count.withLock { $0 += 1 } }
        }
        let countingFinder = ResetCountingFinder()
        let backend = FakeLipCameraBackend(authorized: true)
        let capture = LipCameraCapture(faceFinder: countingFinder, backend: backend)
        let session = DictationSessionID()
        capture.start(session: session)
        try await waitUntil { backend.snapshot.startCount == 1 }
        _ = capture.finish(session: session)
        try await waitUntil { backend.snapshot.stopCount == 1 && countingFinder.resetCount >= 2 }
    }

    func testCameraStartFailureCleansUpImmediatelyReturnsEmptySnapshotAndStopAlwaysDetachesDelegate() async throws {
        // 1. AVFoundation startup contract: if startRunning() leaves isRunning == false,
        //    verifyStarted must detach the delegate, call stopRunning(), and return nil.
        let failCounters = OSAllocatedUnfairLock(initialState: (detached: 0, stopped: 0))
        let failed = AVFoundationLipCameraBackend.verifyStarted(
            cameraUID: "FaceTime-HD",
            isRunning: { false },
            detachDelegate: { failCounters.withLock { $0.detached += 1 } },
            stopRunning: { failCounters.withLock { $0.stopped += 1 } }
        )
        XCTAssertNil(failed, "a session that is not running after startRunning() must return nil")
        XCTAssertEqual(failCounters.withLock { $0.detached }, 1, "failed start must detach sampleBufferDelegate")
        XCTAssertEqual(failCounters.withLock { $0.stopped }, 1, "failed start must call stopRunning()")

        // 2. When start succeeds, stop() must unconditionally detach delegate and call stopRunning()
        //    (even if the session was interrupted and isRunning later became false).
        let stopCounters = OSAllocatedUnfairLock(initialState: (detached: 0, stopped: 0))
        let started = try XCTUnwrap(AVFoundationLipCameraBackend.verifyStarted(
            cameraUID: "FaceTime-HD",
            isRunning: { true },
            detachDelegate: { stopCounters.withLock { $0.detached += 1 } },
            stopRunning: { stopCounters.withLock { $0.stopped += 1 } }
        ))
        XCTAssertEqual(started.cameraUID, "FaceTime-HD")
        started.stop()
        XCTAssertEqual(stopCounters.withLock { $0.detached }, 1)
        XCTAssertEqual(stopCounters.withLock { $0.stopped }, 1)

        // 3. End-to-end LipCameraCapture with a backend whose camera fails to start:
        //    clears session state, returns .empty (nil cameraUID, zero pictures), and leaves dictation fail-open.
        let failingBackend = FakeLipCameraBackend(authorized: true, failStart: true)
        let capture = LipCameraCapture(faceFinder: StubLipFaceFinder(), backend: failingBackend)
        let session = DictationSessionID()
        capture.start(session: session)
        try await waitUntil { failingBackend.snapshot.startCount == 1 }
        // Drain camera queue via a second check so startOnCameraQueue's failure cleanup has completed.
        try await Task.sleep(for: .milliseconds(25))
        let snapshot = capture.finish(session: session)
        XCTAssertEqual(snapshot, .empty, "failed camera start must not stamp cameraUID or retain a session")
        XCTAssertEqual(failingBackend.snapshot.runningCount, 0)
    }

    func testReleaseSkipsScreenLockObserversAndLazyCameraStaysNilWhileOffOrInRelease() async throws {
        // 1. Release build registers no lips screen-lock/unlock observers and never constructs LipCameraCapture.
        let releaseHarness = try AppHarness()
        defer { releaseHarness.tearDown() }
        try releaseHarness.installModelMarker()
        releaseHarness.permissions.microphoneGranted = true
        releaseHarness.permissions.accessibilityGranted = true
        releaseHarness.defaults.set(true, forKey: AppState.systemAudioDeclinedKey)
        releaseHarness.defaults.set(true, forKey: "lipsVoiceEnabled")
        releaseHarness.lipsVoiceBuildEnabled = false
        releaseHarness.injectFakeLipCamera = false
        let releaseState = releaseHarness.makeState()

        // 2. Dev build with My lips OFF does not construct LipCameraCapture even across a dictation.
        let devHarness = try AppHarness()
        defer { devHarness.tearDown() }
        try devHarness.installModelMarker()
        devHarness.permissions.microphoneGranted = true
        devHarness.permissions.accessibilityGranted = true
        devHarness.defaults.set(true, forKey: AppState.systemAudioDeclinedKey)
        devHarness.lipsVoiceBuildEnabled = true
        devHarness.injectFakeLipCamera = false
        let devState = devHarness.makeState()

        XCTAssertEqual(
            devState.systemObserverCount - releaseState.systemObserverCount,
            3,
            "release build must not register lips screen-lock/unlock/termination observers"
        )
        XCTAssertFalse(releaseState.hasLipCameraCapture, "release build must never construct LipCameraCapture")
        XCTAssertFalse(devState.hasLipCameraCapture, "dev build with My lips off must not construct LipCameraCapture on launch")

        // Dictating in dev build with My lips off still keeps lipCameraCapture nil.
        await devHarness.capture.setBufferedSamples([Float](repeating: 0.25, count: 32_000))
        devState.controller?.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await waitUntil { devState.dictationState == .listening }
        devState.controller?.stop()
        try await waitUntil { devState.dictationState == .idle }
        XCTAssertFalse(devState.hasLipCameraCapture, "dictating with My lips off must never construct LipCameraCapture")
    }
}
