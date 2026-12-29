import CryptoKit
@testable import DictationCore
import Foundation
@testable import LocalASR
import XCTest

/// Mac app wiring and Settings tests for personal lip adaptation
/// ("Learns your lips", `in/FORM.md`).
@MainActor
final class LearnLipsAppTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    // MARK: - Helpers

    private final class StubLipLearner: LipMapAdapting, @unchecked Sendable {
        let isFormLoaded = true
        let halfInputDimension: Int
        let targetDimension: Int
        let tapLayers: [Int]
        let formCRC32: UInt32 = 0xCAFEBABE

        private let lock = NSLock()
        var learnedSeconds: Double = 0
        var isPersonalActive = false
        var hasStoredSums = false
        var forgetCalls = 0
        var personalPath: LipReadingPolicy.LocalModelPath?
        var lessonCalls = 0
        var enteredLesson: DispatchSemaphore?
        var releaseLesson: DispatchSemaphore?
        var interruptedCount = 0

        init(halfInputDimension: Int = 512, targetDimension: Int = 256, tapLayers: [Int] = [16, -1]) {
            self.halfInputDimension = halfInputDimension
            self.targetDimension = targetDimension
            self.tapLayers = tapLayers
        }

        func personalEyesModelPath(
            cameraKey: String, mode: LearnLipsPolicy.SpeechMode
        ) -> LipReadingPolicy.LocalModelPath? {
            lock.withLock { isPersonalActive ? personalPath : nil }
        }

        func runLesson(
            _ input: LearnLipsLessonInput,
            isCancelled: @escaping @Sendable () -> Bool
        ) -> LearnLipsLessonOutcome {
            let (enter, gate): (DispatchSemaphore?, DispatchSemaphore?) = lock.withLock {
                lessonCalls += 1
                return (enteredLesson, releaseLesson)
            }
            enter?.signal()
            if let gate {
                _ = gate.wait(timeout: .now() + .seconds(2))
            }
            if isCancelled() {
                lock.withLock { interruptedCount += 1 }
                return .interrupted
            }
            let st: LearnLipsStatus = lock.withLock {
                learnedSeconds += Double(input.stepCount) * 0.08
                hasStoredSums = true
                return LearnLipsStatus(
                    learnedSeconds: learnedSeconds,
                    effectiveSeconds: learnedSeconds,
                    isPersonalMapInUse: isPersonalActive,
                    takeCount: UInt64(lessonCalls),
                    lastDateDays: input.dateDays,
                    cameraKey: input.cameraKey,
                    mode: input.mode
                )
            }
            return .learned(status: st, wentToHoldout: false)
        }

        func summary(forCameraKey cameraKey: String?) -> LearnLipsSummary {
            lock.withLock {
                LearnLipsSummary(
                    learnedSeconds: learnedSeconds,
                    isPersonalMapInUse: isPersonalActive,
                    hasAnyStoredSums: hasStoredSums
                )
            }
        }

        func status(cameraKey: String, mode: LearnLipsPolicy.SpeechMode) -> LearnLipsStatus {
            lock.withLock {
                LearnLipsStatus(
                    learnedSeconds: learnedSeconds,
                    effectiveSeconds: learnedSeconds,
                    isPersonalMapInUse: isPersonalActive,
                    takeCount: UInt64(lessonCalls),
                    lastDateDays: 20_812,
                    cameraKey: cameraKey,
                    mode: mode
                )
            }
        }

        func forgetAll() throws {
            lock.withLock {
                learnedSeconds = 0
                isPersonalActive = false
                hasStoredSums = false
                forgetCalls += 1
            }
        }
    }

    private func writeStubFormFile() throws -> String {
        let url = harness.root.appending(path: "mouth.ormine", directoryHint: .notDirectory)
        try Data("ORMINE01".utf8).write(to: url)
        return url.path
    }

    // MARK: - Switch defaults & zero-cost when off or no form file

    func testSwitchDefaultsOffUntilTurnedOnAndKeepsStoredPreference() throws {
        harness.lipReadingBuildEnabled = true

        // Camera switch OFF -> learnsYourLipsEnabled is OFF and Learn row is hidden.
        harness.defaults.set(false, forKey: AppState.lipReadingEnabledKey)
        let stateOff = harness.makeState()
        XCTAssertFalse(stateOff.learnsYourLipsEnabled)
        XCTAssertFalse(stateOff.lipLearningConfiguration().isActive)
        XCTAssertFalse(stateOff.showsLearnMyLipsSetting)

        // Camera switch ON (with no explicit learn-lips preference) -> stays OFF until turned on!
        harness.defaults.set(true, forKey: AppState.lipReadingEnabledKey)
        harness.defaults.set(true, forKey: AppState.lipsWereAskedForKey)
        let stateOn = harness.makeState()
        XCTAssertFalse(stateOn.learnsYourLipsEnabled)
        XCTAssertFalse(stateOn.showsLearnMyLipsSetting, "without the file to learn with it would do nothing")
        harness.defaults.set(try writeStubFormFile(), forKey: AppState.lipLearningFormPathKey)
        XCTAssertTrue(stateOn.showsLearnMyLipsSetting)
        harness.defaults.removeObject(forKey: AppState.lipLearningFormPathKey)
        XCTAssertFalse(stateOn.lipLearningConfiguration().isActive)
        XCTAssertNil(stateOn.controller?.onTakeLandedForLearning)

        // Stored user preference `true` from earlier settings keeps its meaning when camera is ON.
        harness.defaults.set(true, forKey: AppState.learnsYourLipsKey)
        let stateStoredOn = harness.makeState()
        XCTAssertTrue(stateStoredOn.learnsYourLipsEnabled)
        // Without a form file, configuration stays inactive (zero tap, zero files).
        XCTAssertFalse(stateStoredOn.lipLearningConfiguration().isActive)
        XCTAssertNil(stateStoredOn.controller?.onTakeLandedForLearning)

        // Release build (`lipReadingBuildEnabled == false`) -> completely off and hidden.
        harness.lipReadingBuildEnabled = false
        let stateRelease = harness.makeState()
        XCTAssertFalse(stateRelease.learnsYourLipsEnabled)
        XCTAssertFalse(stateRelease.lipLearningConfiguration().isActive)
        XCTAssertFalse(stateRelease.showsLearnMyLipsSetting)
    }

    private struct Clock: CameraOffsetTracking {
        let isAvailable = true

        func snapshot(cameraUID: String?, microphoneUID: String?) -> CameraOffsetSnapshot {
            CameraOffsetSnapshot(isActive: true, appliedShiftMs: 120, spreadMs: 10, count: 25)
        }

        func observeAndPersist(
            samples: [Float], sampleRate: Int, capture: EyesLearningCapture, microphoneUID: String?,
            allowPersist: @escaping @Sendable () -> Bool
        ) -> CameraOffsetObservation? { nil }

        func forgetAll() throws {}
    }

    func testCameraTimingRespectsSeparateLearningConsentAndVoiceLock() throws {
        harness.lipReadingBuildEnabled = true
        harness.defaults.set(true, forKey: AppState.lipReadingEnabledKey)
        harness.defaults.set(true, forKey: AppState.lipsWereAskedForKey)
        let state = harness.makeState()
        let clock = Clock()
        state.voiceLockProfiles = ["mic": VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        )]
        state.voiceLockEnabled = true
        XCTAssertTrue(state.isVoiceLockActive)
        XCTAssertEqual(state.currentCameraClockOffsetSeconds(using: clock), 0)
        state.learnsYourLipsEnabled = true
        XCTAssertEqual(abs(state.currentCameraClockOffsetSeconds(using: clock)), 0.12, accuracy: 0.0001)
        state.voiceLockEnabled = false
        XCTAssertEqual(state.currentCameraClockOffsetSeconds(using: clock), 0)
        state.voiceLockEnabled = true
        let saved = state.voiceLockProfiles
        state.voiceLockProfiles = [:]
        XCTAssertEqual(state.currentCameraClockOffsetSeconds(using: clock), 0)
        XCTAssertFalse(state.mayPersonalizeLips)
        state.voiceLockProfiles = saved
        XCTAssertTrue(state.mayPersonalizeLips)
        state.learnsYourLipsEnabled = false
        XCTAssertEqual(state.currentCameraClockOffsetSeconds(using: clock), 0)
        XCTAssertTrue(state.readsMyLips)
    }

    /// A timing worker can check permission on a background queue after a complete
    /// off/on cycle. Only the next recording may take advantage of renewed consent.
    private func checkOutstandingLesson(_ change: (AppState) -> Void) async throws {
        harness.lipReadingBuildEnabled = true
        harness.defaults.set(true, forKey: AppState.lipReadingEnabledKey)
        harness.defaults.set(true, forKey: AppState.lipsWereAskedForKey)
        let state = harness.makeState()
        await state.refreshModelState()
        state.voiceLockProfiles = ["mic": VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        )]
        state.voiceLockEnabled = true
        state.learnsYourLipsEnabled = true
        XCTAssertTrue(state.mayPersonalizeLips)
        let controller = try XCTUnwrap(state.controller)
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true, destination: { nil })
        defer { controller.cancel() }
        let take = try XCTUnwrap(controller.currentSessionID)
        let maySave: @Sendable () -> Bool = { controller.mayLearnLips(from: take) }
        XCTAssertTrue(maySave())
        change(state)
        XCTAssertTrue(state.mayPersonalizeLips)
        let allowed = await Task.detached { maySave() }.value
        XCTAssertFalse(allowed, "A change to consent or the enrolled person invalidates the old take")
    }

    func testLearningOffThenOnDoesNotAuthorizeAnEarlierTake() async throws {
        try await checkOutstandingLesson { state in
            state.learnsYourLipsEnabled = false
            state.learnsYourLipsEnabled = true
        }
    }

    func testVoiceLockOffThenOnDoesNotAuthorizeAnEarlierTake() async throws {
        try await checkOutstandingLesson { state in
            state.voiceLockEnabled = false
            state.voiceLockEnabled = true
        }
    }

    func testRemovingThenRestoringAVoiceDoesNotAuthorizeAnEarlierTake() async throws {
        try await checkOutstandingLesson { state in
            let saved = state.voiceLockProfiles
            state.voiceLockProfiles = [:]
            state.voiceLockProfiles = saved
        }
    }

    func testSettingsRowVisibilityAndHintWords() {
        let withCameraOff = SettingsPlan.rows(
            of: .dictation, showsReadsMyLips: true, showsLearnMyLips: false, hasAudioProcesses: true
        )
        let withCameraOn = SettingsPlan.rows(
            of: .dictation, showsReadsMyLips: true, showsLearnMyLips: true, hasAudioProcesses: true
        )
        let withoutRow = SettingsPlan.rows(
            of: .dictation, showsReadsMyLips: false, showsLearnMyLips: true, hasAudioProcesses: true
        )
        XCTAssertTrue(withCameraOff.contains(.readsMyLips))
        XCTAssertFalse(withCameraOff.contains(.learnMyLips))
        XCTAssertTrue(withCameraOn.contains(.readsMyLips))
        XCTAssertTrue(withCameraOn.contains(.learnMyLips))
        XCTAssertFalse(withoutRow.contains(.readsMyLips))
        XCTAssertFalse(withoutRow.contains(.learnMyLips))
        if let voiceIdx = withCameraOn.firstIndex(of: .voice),
           let lipsIdx = withCameraOn.firstIndex(of: .readsMyLips),
           let learnIdx = withCameraOn.firstIndex(of: .learnMyLips) {
            XCTAssertEqual(lipsIdx, voiceIdx + 1, "placed right under My voice")
            XCTAssertEqual(learnIdx, lipsIdx + 1, "Learn my lips sits directly under Read my lips")
        } else {
            XCTFail("expected .voice, .readsMyLips, and .learnMyLips in dictation group")
        }
        XCTAssertTrue(Setting.matching("lips", showsReadsMyLips: true, showsLearnMyLips: false).contains(.readsMyLips))
        XCTAssertFalse(Setting.matching("lips", showsReadsMyLips: true, showsLearnMyLips: false).contains(.learnMyLips))
        XCTAssertTrue(Setting.matching("lips", showsReadsMyLips: true, showsLearnMyLips: true).contains(.learnMyLips))
        XCTAssertFalse(Setting.matching("lips", showsReadsMyLips: false, showsLearnMyLips: true).contains(.readsMyLips))

        let empty = LearnLipsSummary.empty
        XCTAssertNil(LipLearningWords.hint(for: empty))
        XCTAssertEqual(
            ReadsMyLipsCopy.privacyNote,
            "Camera pictures stay in memory on this Mac and are never saved."
        )
        XCTAssertEqual(
            LearnMyLipsCopy.settingsHint(for: empty),
            "Saves measurements of how your lips move, only on this Mac."
        )

        let learning = LearnLipsSummary(learnedSeconds: 210, isPersonalMapInUse: false, hasAnyStoredSums: true)
        XCTAssertEqual(LipLearningWords.hint(for: learning), "Learned from 3 min · not in use yet")

        let active = LearnLipsSummary(learnedSeconds: 900, isPersonalMapInUse: true, hasAnyStoredSums: true)
        XCTAssertEqual(LipLearningWords.hint(for: active), "Learned from 15 min · in use")
        XCTAssertEqual(
            LearnMyLipsCopy.settingsHint(for: active),
            "Saves measurements of how your lips move, only on this Mac.\nLearned from 15 min · in use"
        )
    }

    // MARK: - Alignment of h(t) and 1 or 2 encoder taps

    func testAlignHalfInputsAndTwoTapsHandlesPositiveZeroAndNegativeShifts() {
        let d = 4
        let t0 = EncoderTapFrames(frames: (0..<(5 * 2)).map(Float.init), frameCount: 5, dim: 2)
        let t1 = EncoderTapFrames(frames: (0..<(5 * 3)).map(Float.init), frameCount: 5, dim: 3)

        // shift = audioStepShift - baseStep = +1 -> drop first step of h, keep first 4 of taps.
        let capPos = EyesLearningCapture(
            cameraUID: "cam-1",
            halfInputs: (0..<(5 * d)).map(Float.init),
            halfInputDimension: d,
            totalSteps: 5,
            baseStep: 2,
            audioStepShift: 3,
            stepSeenMask: [1, 1, 0, 1, 1],
            audioStartTime: 0,
            syncFrames: []
        )
        let resPos = AppState.alignHalfInputsAndTaps(capture: capPos, taps: [t0, t1])
        XCTAssertEqual(resPos.stepCount, 4)
        XCTAssertEqual(resPos.halfInputs.first, 4)
        XCTAssertEqual(resPos.mask, [1, 0, 1, 1])
        XCTAssertEqual(resPos.taps.count, 2)
        XCTAssertEqual(resPos.taps[0].frameCount, 4)
        XCTAssertEqual(resPos.taps[0].frames.first, 0)
        XCTAssertEqual(resPos.taps[1].frameCount, 4)

        // shift = -2 -> drop first 2 frames of taps, keep first 3 of h.
        let capNeg = EyesLearningCapture(
            cameraUID: "cam-1",
            halfInputs: (0..<(5 * d)).map(Float.init),
            halfInputDimension: d,
            totalSteps: 5,
            baseStep: 4,
            audioStepShift: 2,
            stepSeenMask: [1, 1, 1, 1, 1],
            audioStartTime: 0,
            syncFrames: []
        )
        let resNeg = AppState.alignHalfInputsAndTaps(capture: capNeg, taps: [t0, t1])
        XCTAssertEqual(resNeg.stepCount, 3)
        XCTAssertEqual(resNeg.halfInputs.first, 0)
        XCTAssertEqual(resNeg.taps[0].frames.first, 4)
        XCTAssertEqual(resNeg.taps[1].frames.first, 6)
    }

    // MARK: - Forget and Delete All clear sums & personal eyes

    /// A yes or no in the settings, gone with every button that forgets lips or the voice.
    func testAKnownMouthIsKeptAsOneWordAndForgotten() throws {
        harness.lipReadingBuildEnabled = true
        let state = harness.makeState()
        XCTAssertFalse(state.knowsYourMouth)
        let buttons: [(AppState) -> Void] = [
            { $0.forgetYourMouth() }, { $0.forgetLearnedLips() }, { $0.clearHistory() }, { $0.resetVoiceLockProfile() },
        ]
        for forget in buttons {
            state.knowsYourMouth = true
            XCTAssertEqual(harness.defaults.object(forKey: AppState.knowsYourMouthKey) as? Bool, true)
            XCTAssertTrue(harness.makeState().knowsYourMouth, "after a restart")
            XCTAssertTrue(state.canClearHistory, "also where nothing else is kept")
            XCTAssertTrue(state.showsReadsMyLipsSetting, "its row has the button, also without the lip reader's file")
            forget(state)
            XCTAssertFalse(state.knowsYourMouth)
            XCTAssertNil(harness.defaults.object(forKey: AppState.knowsYourMouthKey))
        }
    }

    /// A whisper that proves the mouth just before "Forget" doesn't bring it back afterwards.
    func testForgettingTheMouthBeatsALateProof() async throws {
        let state = harness.makeState()
        let mouth = state.resolvedLipTakeCoordinator().mouth
        let says = "send the new file today"
        XCTAssertTrue(mouth.mayCount(lips: says, locked: says, english: says, likeness: 0.45))
        state.forgetYourMouth()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertFalse(state.knowsYourMouth)
        XCTAssertFalse(mouth.mayCount(lips: says, locked: says, english: says, likeness: 0.45))
        for _ in 0..<10 { await Task.yield() }
        XCTAssertFalse(state.knowsYourMouth)
    }

    func testTheLipSwitchBringsAlongWhatTheLipsNeed() throws {
        harness.lipReadingBuildEnabled = true
        harness.defaults.set(false, forKey: "checksWordsTwice")
        let state = harness.makeState()
        state.readsMyLips = true
        XCTAssertFalse(state.checksWordsTwice, "without the lip reader's file nothing else changes")
        state.readsMyLips = false

        let file = try AppPaths(root: harness.root).models().appending(path: AppState.lipReaderFile)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("lips".utf8).write(to: file)
        state.readsMyLips = true
        XCTAssertTrue(state.checksWordsTwice)
        XCTAssertFalse(state.early.isOn, "nobody gets early versions without being asked")
        XCTAssertEqual(state.isTrying(.aimAtMe), EarlyAccess.isOffered, "the lips can't do without it")
        // Somebody turned it off by hand, and wants their lips read now.
        state.readsMyLips = false
        state.early.choices[Experiment.aimAtMe.id] = false
        XCTAssertFalse(state.isTrying(.aimAtMe))
        state.readsMyLips = true
        XCTAssertEqual(state.isTrying(.aimAtMe), EarlyAccess.isOffered)
        XCTAssertFalse(state.early.isOn)
        XCTAssertFalse(state.isTrying(.whisperOwner), "it makes whispers wait in a chair that it doesn't know")
        XCTAssertFalse(state.voiceLockEnabled, "whose voice counts is the person's choice")
        XCTAssertEqual(state.missingLips, ReadsMyLipsCopy.missing(VoicePackRowPlan.itemName(.englishHelper)), "and no taught voice is")

        state.readsMyLips = false
        XCTAssertTrue(state.checksWordsTwice, "each has a switch of its own")
    }

    /// The older reader of the mouth went on with the camera while the lip reader was missing,
    /// and everything looked as if the lips were read.
    func testTheCameraStaysShutWhileTheLipReaderIsMissing() async throws {
        let state = state(Reader(), shared: try putOwnReader().shared)
        XCTAssertNotNil(state.eyesTakeSource(), "where nobody can have the lip reader")
        XCTAssertNil(state.lipsObstacle)

        state.voicePack.isMacBook = true
        state.voicePack.open(VoicePackStore(
            modelsRoot: try AppPaths(root: harness.root).models(),
            manifests: [.lipReader: ModelManifest(
                modelID: "lip-reader-test", repository: "example/lips", revision: String(repeating: "a", count: 40),
                runtimeVersion: "test", quantization: "test", license: "MIT",
                files: [.init(path: "lips.gguf", byteCount: 4, sha256: String(repeating: "1", count: 64))]
            )],
            downloader: OneFile(data: Data("lips".utf8), folder: harness.root), retryDelay: .zero, memory: 16 << 30
        ))
        await state.voicePack.refresh()
        XCTAssertNil(state.eyesTakeSource())
        XCTAssertNil(state.lipReadingSource())
        XCTAssertEqual(state.missingLips, "Missing: lip reading. Dictation keeps working without it.")
        XCTAssertEqual(state.lipsObstacle, .noReader)
        XCTAssertEqual(state.lipReaderDownload?.action, .download(megabytes: 1), "and here is the way to it")
        state.readsMyLips = false
        XCTAssertNil(state.lipsObstacle)
    }

    /// The switch alone loads nothing. After the press the lips have what they need, and
    /// after Remove there is no reader and no camera any more.
    func testADownloadedLipReaderWorksLikeOnePutThereByHand() async throws {
        #if !arch(arm64)
        throw XCTSkip("The lips need Apple silicon")
        #endif
        harness.lipReadingBuildEnabled = true
        harness.defaults.set(false, forKey: "checksWordsTwice")
        let state = harness.makeState()
        let models = try AppPaths(root: harness.root).models()
        let reader = Data("lips".utf8)
        let someSum = String(repeating: "1", count: 64)
        state.voicePack.isMacBook = true
        state.voicePack.open(VoicePackStore(
            modelsRoot: models,
            manifests: [.lipReader: ModelManifest(
                modelID: "lip-reader-test", repository: "example/lips", revision: String(repeating: "a", count: 40),
                runtimeVersion: "test", quantization: "test", license: "MIT",
                files: [.init(
                    path: "lips.gguf", byteCount: Int64(reader.count),
                    sha256: SHA256.hash(data: reader).map { String(format: "%02x", $0) }.joined()
                )]
            ), .englishHelper: ModelManifest(
                modelID: "english-test", repository: "example/english", revision: String(repeating: "b", count: 40),
                runtimeVersion: "test", quantization: "test", license: "test",
                files: [.init(path: "english.gguf", byteCount: 994_000_000, sha256: someSum)]
            )],
            downloader: OneFile(data: reader, folder: harness.root), retryDelay: .zero, memory: 16 << 30
        ))
        await state.voicePack.refresh()
        XCTAssertFalse(state.early.isOn)
        XCTAssertTrue(state.showsReadsMyLipsSetting, "on a MacBook everybody can have it")
        XCTAssertNil(state.lipReaderDownload, "off until somebody switches it on")
        XCTAssertEqual(state.lipsHelp, .nothing)

        state.readsMyLips = true
        XCTAssertEqual(state.lipReaderDownload?.action, .download(megabytes: 1))
        XCTAssertEqual(state.lipsHelp, .download(megabytes: 994), "the better English is in it, so nobody is asked twice")
        XCTAssertFalse(state.checksWordsTwice)
        XCTAssertNil(state.lipReadingConfiguration().developerModelPath)

        state.voicePack.perform(.download(megabytes: 1))
        for _ in 0..<1000 where !state.checksWordsTwice { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(state.checksWordsTwice)
        XCTAssertNil(state.lipReaderDownload)
        let path = try XCTUnwrap(state.lipReadingConfiguration().developerModelPath)
        XCTAssertTrue(path.hasSuffix("/lips/lips.gguf"), path)
        XCTAssertFalse(models.appending(path: "PersonalLips").path.hasPrefix(
            URL(filePath: path).deletingLastPathComponent().path
        ), "a lesson isn't deleted together with the reader")
        XCTAssertEqual(state.lipsHelp, .download(megabytes: 994), "a row that only says what is missing leads nowhere")

        for _ in 0..<1000 where !state.voicePack.asked.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        state.voicePack.removeInstalled()
        for _ in 0..<1000 where state.voicePack.readyFiles[.lipReader] != nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertNil(state.lipReadingConfiguration().developerModelPath)
    }

    /// Hands over the same bytes whatever is asked for.
    private struct OneFile: ModelDownloading {
        let data: Data
        let folder: URL
        func download(
            from url: URL, expectedBytes: Int64, onProgress: @escaping @Sendable (Int64) -> Void
        ) async throws -> URL {
            let file = folder.appending(path: "download-\(UUID().uuidString)")
            try data.write(to: file)
            return file
        }
    }

    func testForgetAndDeleteAllClearLipLearningSumsAndStatus() throws {
        harness.lipReadingBuildEnabled = true
        let formPath = try writeStubFormFile()
        harness.defaults.set(true, forKey: AppState.lipReadingEnabledKey)
        harness.defaults.set(true, forKey: AppState.lipsWereAskedForKey)
        harness.defaults.set(true, forKey: AppState.learnsYourLipsKey)
        harness.defaults.set(formPath, forKey: AppState.lipLearningFormPathKey)

        let stub = StubLipLearner()
        stub.learnedSeconds = 600
        stub.isPersonalActive = true
        stub.hasStoredSums = true
        harness.makeLipLearnerOverride = { _, _ in stub }

        let state = harness.makeState()
        // The active indicator requires a confirmed owner. Switching to
        // Everyone afterwards must still leave both deletion paths available.
        state.voiceLockProfiles = ["mic": VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        )]
        state.voiceLockEnabled = true
        XCTAssertTrue(state.mayPersonalizeLips)
        state.syncLipLearningRuntime()
        XCTAssertTrue(state.lipLearningConfiguration().isActive)
        XCTAssertEqual(state.learnsYourLipsSummary.learnedMinutes, 10)
        XCTAssertTrue(state.learnsYourLipsSummary.isPersonalMapInUse)
        XCTAssertTrue(state.canClearHistory)

        state.voiceLockEnabled = false
        XCTAssertFalse(state.learnsYourLipsSummary.isPersonalMapInUse)
        XCTAssertEqual(state.learnsYourLipsSummary.learnedMinutes, 10)
        XCTAssertTrue(state.canClearHistory)

        // "Forget" clears sums immediately.
        state.forgetLearnedLips()
        XCTAssertEqual(stub.forgetCalls, 1)
        XCTAssertEqual(state.learnsYourLipsSummary, .empty)

        // Re-populate sums and verify "Delete all" (`clearHistory()`) forgets them too.
        stub.learnedSeconds = 300
        stub.hasStoredSums = true
        state.syncLipLearningRuntime()
        XCTAssertTrue(state.learnsYourLipsSummary.hasAnyStoredSums)
        XCTAssertTrue(state.canClearHistory)

        // Delete all clears lip sums synchronously so canClearHistory has no race with SettingsPrivacy.
        state.clearHistory()
        XCTAssertFalse(state.canClearHistory)
        XCTAssertEqual(stub.forgetCalls, 2)
        XCTAssertEqual(state.learnsYourLipsSummary, .empty)
    }

    // MARK: - A reader made for this person outside the app

    /// Which mouth reader every take asked for. Voice 5.1 is not needed for it.
    private final class Reader: DictationRecognizing, @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        var refused: String?
        var opened: [String] { lock.withLock { paths } }
        let hasEncoderHints = true, encoderHintDimension = 256
        let isPrepared = true, isBusy = false
        func prepare(modelDirectory _: URL) async throws {}
        func warmUpInference() async throws {}
        func unload() async {}
        func unloadIfIdle() async -> Bool { false }
        func transcribe(fileURL _: URL) async throws -> ASRResult { ASRResult(text: "", audioDuration: 1, processingDuration: 0) }
        func transcribe(samples _: [Float]) async throws -> ASRResult { ASRResult(text: "", audioDuration: 1, processingDuration: 0) }
        func openEyesEngine(at path: LipReadingPolicy.LocalModelPath) -> (any EyesEngineRunning)? {
            lock.withLock { paths.append(path.path) }
            return path.path == refused ? nil : Eyes()
        }
    }

    private struct Eyes: EyesEngineRunning {
        let dimension = 256
        func begin() -> Bool { true }
        func feed(pixels _: [UInt8], seen _: [UInt8], count _: Int) -> Bool { true }
        func finish(maxSteps _: Int) -> [Float]? { nil }
    }

    private struct Camera: LipCameraCapturing {
        let isTheMacsOwn: Bool
        func startCapture(session _: DictationSessionID, audioStartTimestamp _: Double) async -> (any LipCameraTake)? { nil }
        func cancelAll() {}
    }

    /// The shared reader and one's own beside the sums, with the engine's cache of it.
    private func putOwnReader(madeFrom text: String = "shared") throws -> (shared: String, own: URL) {
        let shared = harness.root.appending(path: "mouth.eyes")
        try Data("shared".utf8).write(to: shared)
        let sums = try AppPaths(root: harness.root).lipSums()
        try FileManager.default.createDirectory(at: sums, withIntermediateDirectories: true)
        let base = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        let own = sums.appending(path: "own-\(base.prefix(12)).eyes")
        try Data("own".utf8).write(to: own)
        try Data("cache".utf8).write(to: own.appendingPathExtension("e1"))
        return (shared.path, own)
    }

    private func state(
        _ reader: Reader, shared: String, camera isTheMacsOwn: Bool = true, isOn: Bool = true, personal: Bool = false
    ) -> AppState {
        harness.recognizer = reader
        harness.lipReadingBuildEnabled = true
        harness.makeLipCameraOverride = { Camera(isTheMacsOwn: isTheMacsOwn) }
        harness.defaults.set(isOn, forKey: AppState.lipReadingEnabledKey)
        harness.defaults.set(true, forKey: AppState.lipsWereAskedForKey)
        harness.defaults.set(shared, forKey: AppState.eyesModelPathKey)
        if personal { harness.defaults.set(true, forKey: AppState.learnsYourLipsKey) }
        let state = harness.makeState()
        state.lipsMaySeeForTests = true
        if personal { allowOnlyMyVoice(in: state) }
        return state
    }

    private func allowOnlyMyVoice(in state: AppState) {
        state.voiceLockProfiles = ["mic": VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        )]
        state.voiceLockEnabled = true
        XCTAssertTrue(state.isVoiceLockActive)
    }

    func testOutsideReaderNeedsBothPermissionsAndKeepsTheFileWhenOff() throws {
        let files = try putOwnReader(), reader = Reader()
        let state = state(reader, shared: files.shared)
        func check(_ path: String) {
            XCTAssertNotNil(state.eyesTakeSource()?.makeLiveEngine())
            XCTAssertEqual(reader.opened.last, path)
        }
        check(files.shared)
        allowOnlyMyVoice(in: state)
        check(files.shared)
        state.learnsYourLipsEnabled = true
        check(files.own.path)
        let waiting = try XCTUnwrap(state.eyesTakeSource())
        state.voiceLockEnabled = false
        check(files.shared)
        state.voiceLockEnabled = true
        XCTAssertNotNil(waiting.makeLiveEngine())
        XCTAssertEqual(reader.opened.last, files.shared, "renewing permission cannot reopen the old take")
        check(files.own.path)
        state.learnsYourLipsEnabled = false
        check(files.shared)
        XCTAssertTrue(state.readsMyLips)
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.own.path))
    }

    func testQueuedPersonalReaderIsRevokedEvenWhenConsentIsRestored() throws {
        let files = try putOwnReader(), reader = Reader(), learner = StubLipLearner()
        learner.isPersonalActive = true
        learner.personalPath = LipReadingPolicy.LocalModelPath(files.own.path)
        harness.defaults.set(try writeStubFormFile(), forKey: AppState.lipLearningFormPathKey)
        harness.makeLipLearnerOverride = { _, _ in learner }
        let state = state(reader, shared: files.shared, personal: true)
        state.activeLipLearningCameraKey = "camera"
        let waiting = try XCTUnwrap(state.eyesTakeSource())
        XCTAssertTrue(waiting.captureForLearning)
        state.learnsYourLipsEnabled = false
        state.learnsYourLipsEnabled = true
        XCTAssertNotNil(waiting.makeLiveEngine())
        XCTAssertEqual(reader.opened, [files.shared])
        XCTAssertNotNil(state.eyesTakeSource()?.makeLiveEngine())
        XCTAssertEqual(reader.opened.last, files.own.path)
    }

    func testOnesOwnReaderOpensInPlaceOfTheSharedOne() throws {
        let files = try putOwnReader()
        let reader = Reader()
        let state = state(reader, shared: files.shared, personal: true)
        XCTAssertNotNil(state.eyesTakeSource()?.makeLiveEngine())
        XCTAssertEqual(reader.opened, [files.own.path])

        reader.refused = files.own.path
        XCTAssertNotNil(state.eyesTakeSource()?.makeLiveEngine())
        XCTAssertEqual(reader.opened, [files.own.path, files.own.path, files.shared], "a broken one gives way")
    }

    /// The English helper's camera knows the shared one only. While its files
    /// are here one's own waits beside it, and without them Settings say so.
    func testTheEnglishHelpersCameraKeepsTheSharedOneOpen() async throws {
        #if !arch(arm64)
        throw XCTSkip("only Apple silicon is fast enough for a second one")
        #else
        let files = try putOwnReader()
        let models = try AppPaths(root: harness.root).models()
        let folder = CohereSecondEar.folder(inModels: models)
        let lips = models.appending(path: "Eyes", directoryHint: .isDirectory)
        for folder in [folder, lips] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        /// Of the right length and empty inside, so it takes no room on the disk.
        func put(_ name: String, _ bytes: UInt64) throws {
            let url = folder.appending(path: name)
            _ = FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: bytes)
            try handle.close()
        }
        let helper = CohereSecondEar.published[0]
        try put(helper.path, UInt64(helper.byteCount))
        let reader = Reader()
        let state = state(reader, shared: files.shared, personal: true)
        state.secondEars.memory = 24 << 30
        state.secondEars.makeEar = { _, file in Helper(file: file) }
        await state.refreshModelState()
        XCTAssertEqual(state.missingLips, "Missing: lip reading. Dictation keeps working without it.")

        try LipFile.write(to: lips.appending(path: "mouth.eyes"))
        await state.refreshModelState()
        XCTAssertEqual(state.missingLips, "Missing: lip reading (English). Dictation keeps working without it.")
        XCTAssertNotNil(state.eyesTakeSource()?.makeLiveEngine())
        XCTAssertEqual(reader.opened, [files.own.path])

        try put("second-ear-en-eyes.ormouth", 13_057_216)
        try put("guard.orguard", 1_865_344)
        await state.refreshModelState()
        XCTAssertNil(state.missingLips)
        XCTAssertNotNil(state.eyesTakeSource()?.makeLiveEngine())
        XCTAssertEqual(reader.opened, [files.own.path, files.shared])
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.own.path), "it is kept for later")

        state.secondEars.englishEyesOpened(false)
        XCTAssertNotNil(state.missingLips, "files that do not open are as good as none")
        state.secondEars.englishEyesOpened(true)
        XCTAssertNil(state.missingLips)
        state.readsMyLips = false
        XCTAssertNil(state.missingLips)
        #endif
    }

    func testFirstTakeAfterAddingOrRemovingTheEnglishCameraFiles() async throws {
        #if arch(arm64)
        let files = try putOwnReader(), reader = Reader()
        let models = try AppPaths(root: harness.root).models()
        let folder = CohereSecondEar.folder(inModels: models)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func put(_ name: String, _ length: UInt64) throws {
            let url = folder.appending(path: name)
            try Data().write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: length)
        }
        let helper = CohereSecondEar.published[0]
        try put(helper.path, UInt64(helper.byteCount))
        let state = state(reader, shared: files.shared, personal: true)
        state.secondEars.memory = 24 << 30
        state.secondEars.makeEar = { _, file in Helper(file: file) }
        await state.refreshModelState()
        try put("second-ear-en-eyes.ormouth", 13_057_216)
        try put("guard.orguard", 1_865_344)
        XCTAssertNotNil(state.eyesTakeSource()?.makeLiveEngine())
        try FileManager.default.removeItem(at: folder.appending(path: "guard.orguard"))
        XCTAssertNotNil(state.eyesTakeSource()?.makeLiveEngine())
        XCTAssertEqual(reader.opened, [files.shared, files.own.path])
        #else
        throw XCTSkip("The English helper needs Apple silicon")
        #endif
    }

    /// An English helper that follows the person's voice.
    private final class Helper: SecondEarReading {
        let file: URL
        init(file: URL) { self.file = file }
        var hearsVoices: Bool { true }
        func prepare(isWhole tell: (@Sendable (Bool) -> Void)?) { tell?(true) }
        func read(_: [Float], knowing _: String) async -> String? { nil }
        func rest() {}
    }

    func testAnotherReaderAnotherCameraOrTheRowOffLeaveTheSharedOne() throws {
        let files = try putOwnReader(madeFrom: "the one before")
        let wrongBase = Reader()
        XCTAssertNotNil(state(wrongBase, shared: files.shared, personal: true).eyesTakeSource()?.makeLiveEngine())
        XCTAssertEqual(wrongBase.opened, [files.shared])

        _ = try putOwnReader()
        let otherCamera = Reader()
        XCTAssertNotNil(state(otherCamera, shared: files.shared, camera: false, personal: true).eyesTakeSource()?.makeLiveEngine())
        XCTAssertEqual(otherCamera.opened, [files.shared])

        let rowOff = Reader()
        XCTAssertNil(state(rowOff, shared: files.shared, isOn: false).eyesTakeSource())
        XCTAssertTrue(rowOff.opened.isEmpty)
    }

    func testForgetAndDeleteAllTakeOnesOwnReaderAway() throws {
        for deletesAll in [false, true] {
            let files = try putOwnReader()
            let reader = Reader()
            let state = state(reader, shared: files.shared)
            if deletesAll {
                state.clearHistory()
            } else {
                state.forgetLearnedLips()
            }
            for file in [files.own, files.own.appendingPathExtension("e1")] {
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            }
            XCTAssertNotNil(state.eyesTakeSource()?.makeLiveEngine())
            XCTAssertEqual(reader.opened, [files.shared])
        }
    }

    /// With no dictation at all, it is still something to delete.
    func testDeleteAllIsThereForOnesOwnReaderAlone() throws {
        let empty = state(Reader(), shared: "/nowhere/mouth.eyes", isOn: false)
        empty.syncLipLearningRuntime()
        XCTAssertFalse(empty.canClearHistory)

        let files = try putOwnReader()
        try Data("half a cache".utf8).write(to: files.own.appendingPathExtension("e1.00000001.tmp"))
        let state = state(Reader(), shared: files.shared, isOn: false)
        state.syncLipLearningRuntime()
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertTrue(state.canClearHistory)

        state.clearHistory()
        XCTAssertFalse(state.canClearHistory, "or Settings say that it could not be deleted")
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.own.deletingLastPathComponent().path))
    }

    /// Nothing here learned anything, so nothing may say so.
    func testOnesOwnReaderIsNeverCalledLearning() throws {
        let files = try putOwnReader()
        let state = state(Reader(), shared: files.shared)
        state.syncLipLearningRuntime()
        XCTAssertNil(LipLearningWords.hint(for: state.learnsYourLipsSummary))
        XCTAssertFalse(state.learnsYourLipsSummary.isPersonalMapInUse)
        XCTAssertTrue(state.learnsYourLipsSummary.hasAnyStoredSums, "but it can be forgotten")
        XCTAssertFalse(state.lipLearningConfiguration().isActive)
        XCTAssertEqual(state.eyesTakeSource()?.captureForLearning, false)
    }

    func testCameraOffsetsOnlyExposesForgetAndDeleteAllAndExpiresAfter90Days() throws {
        harness.lipReadingBuildEnabled = true
        harness.defaults.set(false, forKey: AppState.lipReadingEnabledKey)

        let lipSumsDir = try AppPaths(root: harness.root).lipSums()
        try FileManager.default.createDirectory(at: lipSumsDir, withIntermediateDirectories: true)
        let orsoURL = lipSumsDir.appending(path: OreCameraOffsetTracker.storeFilename, directoryHint: .notDirectory)
        try Data("ORSO01-stub".utf8).write(to: orsoURL)

        let now = Date(timeIntervalSince1970: 1_750_000_000)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: orsoURL.path)

        // Fresh camera_offsets.orso alone (no .ormsum, camera OFF, History empty) still offers Forget and Delete all.
        harness.lipLearningDateProviderOverride = { now }
        let state = harness.makeState()
        XCTAssertTrue(state.learnsYourLipsSummary.hasAnyStoredSums)
        XCTAssertTrue(state.canClearHistory)

        // Forget removes camera_offsets.orso and hides Forget / Delete all.
        state.forgetLearnedLips()
        XCTAssertFalse(FileManager.default.fileExists(atPath: orsoURL.path))
        XCTAssertFalse(state.learnsYourLipsSummary.hasAnyStoredSums)
        XCTAssertFalse(state.canClearHistory)

        // Put camera_offsets.orso back and verify Delete all removes it too.
        try FileManager.default.createDirectory(at: lipSumsDir, withIntermediateDirectories: true)
        try Data("ORSO01-stub".utf8).write(to: orsoURL)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: orsoURL.path)
        state.refreshLipLearningSummaryFromDiskIfNeeded()
        XCTAssertTrue(state.canClearHistory)
        state.clearHistory()
        XCTAssertFalse(state.canClearHistory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orsoURL.path))
        XCTAssertFalse(state.learnsYourLipsSummary.hasAnyStoredSums)

        // Expired camera_offsets.orso (>= 90 days unused) is pruned cleanly.
        try FileManager.default.createDirectory(at: lipSumsDir, withIntermediateDirectories: true)
        try Data("ORSO01-stub".utf8).write(to: orsoURL)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-90 * 86_400)],
            ofItemAtPath: orsoURL.path
        )
        XCTAssertTrue(OreCameraOffsetTracker.pruneIfExpired(in: lipSumsDir, now: now))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orsoURL.path))
    }

    func testStoredLipSumsKeepStandaloneForgetAvailableWithoutModelOrSwitch() throws {
        let lipSumsDir = try AppPaths(root: harness.root).lipSums()

        // Where the camera row can be shown, what was learned keeps it in sight, and its own Forget
        // takes everything. Where it can't, a row of its own does.
        for buildEnabled in [true, false] {
            try FileManager.default.createDirectory(at: lipSumsDir, withIntermediateDirectories: true)
            let sumsURL = lipSumsDir.appending(path: "cam-0123456789abcdef-normal.ormsum", directoryHint: .notDirectory)
            try Data("ORMSUM".utf8).write(to: sumsURL)

            harness.lipReadingBuildEnabled = buildEnabled
            harness.defaults.set(false, forKey: AppState.lipReadingEnabledKey)
            harness.defaults.removeObject(forKey: AppState.eyesModelPathKey)
            harness.defaults.removeObject(forKey: AppState.lipLearningFormPathKey)

            let state = harness.makeState()
            XCTAssertTrue(state.learnsYourLipsSummary.hasAnyStoredSums)
            XCTAssertEqual(state.showsReadsMyLipsSetting, buildEnabled)
            XCTAssertFalse(state.showsLearnMyLipsSetting)
            XCTAssertEqual(state.showsForgetLearnedLipsSetting, !buildEnabled)

            let rows = SettingsPlan.rows(
                of: .dictation,
                showsReadsMyLips: state.showsReadsMyLipsSetting,
                showsLearnMyLips: state.showsLearnMyLipsSetting,
                showsForgetLips: state.showsForgetLearnedLipsSetting,
                hasAudioProcesses: true
            )
            XCTAssertEqual(rows.contains(.readsMyLips), buildEnabled)
            XCTAssertEqual(rows.contains(.learnMyLips), !buildEnabled)

            let matches = Setting.matching(
                "lips",
                showsReadsMyLips: state.showsReadsMyLipsSetting,
                showsLearnMyLips: state.showsLearnMyLipsSetting,
                showsForgetLips: state.showsForgetLearnedLipsSetting
            )
            XCTAssertEqual(matches.contains(.readsMyLips), buildEnabled)
            XCTAssertEqual(matches.contains(.learnMyLips), !buildEnabled)

            let finds = ListFind.matching(
                "lips",
                words: [],
                snippets: [],
                showsReadsMyLips: state.showsReadsMyLipsSetting,
                showsLearnMyLips: state.showsLearnMyLipsSetting,
                showsForgetLips: state.showsForgetLearnedLipsSetting
            )
            XCTAssertEqual(finds.contains(.setting(.readsMyLips)), buildEnabled)
            XCTAssertEqual(finds.contains(.setting(.learnMyLips)), !buildEnabled)

            let voiceHits = VoiceCommand.parse(
                "Show me learn my lips",
                showsReadsMyLips: state.showsReadsMyLipsSetting,
                showsLearnMyLips: state.showsLearnMyLipsSetting,
                showsForgetLips: state.showsForgetLearnedLipsSetting
            )
            XCTAssertEqual(voiceHits.contains(.setting(.learnMyLips)), !buildEnabled)

            XCTAssertTrue(state.forgetLearnedLips())
            XCTAssertFalse(state.learnsYourLipsSummary.hasAnyStoredSums)
            XCTAssertFalse(state.showsReadsMyLipsSetting)
            XCTAssertFalse(state.showsForgetLearnedLipsSetting)
            let afterForget = SettingsPlan.rows(
                of: .dictation,
                showsReadsMyLips: state.showsReadsMyLipsSetting,
                showsLearnMyLips: state.showsLearnMyLipsSetting,
                showsForgetLips: state.showsForgetLearnedLipsSetting,
                hasAudioProcesses: true
            )
            XCTAssertFalse(afterForget.contains(.learnMyLips))
        }

        // When the camera row itself is visible, its own Forget button handles stored sums.
        try FileManager.default.createDirectory(at: lipSumsDir, withIntermediateDirectories: true)
        try Data("ORMSUM".utf8).write(
            to: lipSumsDir.appending(path: "cam-0123456789abcdef-normal.ormsum", directoryHint: .notDirectory)
        )
        harness.lipReadingBuildEnabled = true
        harness.defaults.set(false, forKey: AppState.lipReadingEnabledKey)
        harness.defaults.set(
            harness.root.appending(path: "mouth.eyes", directoryHint: .notDirectory).path,
            forKey: AppState.eyesModelPathKey
        )
        let withCameraRow = harness.makeState()
        XCTAssertTrue(withCameraRow.showsReadsMyLipsSetting)
        XCTAssertFalse(withCameraRow.showsLearnMyLipsSetting)
        XCTAssertFalse(withCameraRow.showsForgetLearnedLipsSetting)
    }
}
