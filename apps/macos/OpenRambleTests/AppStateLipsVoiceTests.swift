import DictationCore
import Foundation
import os
import XCTest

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
        cameraPermission: Permissions.CaptureState = .granted
    ) throws -> AppState {
        harness = try AppHarness()
        try harness.installModelMarker()
        harness.permissions.microphoneGranted = true
        harness.permissions.accessibilityGranted = true
        harness.defaults.set(true, forKey: AppState.systemAudioDeclinedKey)
        harness.screenCameraPermission = cameraPermission
        harness.lipsVoiceBuildEnabled = lipsVoiceBuildEnabled
        harness.activeInputDeviceUIDOverride = { _ in "test-mic" }
        harness.transcription.usedSpeakerConditioning = voiceLockOn
        if lipsOnInDefaults {
            harness.defaults.set(true, forKey: "lipsVoiceEnabled")
        }
        let state = harness.makeState()
        if voiceLockOn {
            let profile = makeReadyProfile(deviceUID: "test-mic")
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
        let authState = OSAllocatedUnfairLock(initialState: (checked: false, onMainThread: false))
        let capture = LipCameraCapture(
            faceFinder: UnavailableLipFaceFinder(),
            isCameraAuthorized: {
                let onMain = Thread.isMainThread
                authState.withLock {
                    $0.checked = true
                    $0.onMainThread = onMain
                }
                return false
            }
        )
        capture.start(session: DictationSessionID())
        try await waitUntil { authState.withLock { $0.checked } }
        XCTAssertFalse(authState.withLock { $0.onMainThread }, "camera authorization must run off the main thread")
    }
}
