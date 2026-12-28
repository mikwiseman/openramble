import Foundation
import XCTest
@testable import DictationCore

final class LearnLipsTests: XCTestCase {
    // MARK: - Helpers

    private func makeGoodSignals(
        cameraUID: String? = "cam-builtin",
        voiceOverRoomDB: Double = 22.0,
        voicing: Double = 0.80,
        meanConf: Double? = 0.96,
        minConf: Double? = 0.88,
        ownerFrac: Double? = 0.98,
        minOwnerLike: Double? = 0.65,
        syncScore: Double? = 1.2,
        syncCondition: LipReadingPolicy.AcousticCondition? = .speech
    ) -> LearnLipsPolicy.TakeSignals {
        LearnLipsPolicy.TakeSignals(
            textLanded: true,
            cameraWasOnForTake: true,
            cameraUID: cameraUID,
            isSingleSegment: true,
            hadTimeStretch: false,
            hasRawEyesVectors: true,
            stepCount: 40,
            seenStepCount: 38,
            totalSteps: 40,
            voiceOverRoomDB: voiceOverRoomDB,
            voicing: voicing,
            hasAudioSignal: true,
            wordCount: 5,
            meanWordConfidence: meanConf,
            minWordConfidence: minConf,
            ownerVoiceFraction: ownerFrac,
            minOwnerVoiceLikeness: minOwnerLike,
            strangerVoiceDetected: false,
            syncAvailable: true,
            syncMouthMatchScore: syncScore,
            syncAcousticCondition: syncCondition
        )
    }

    private let activeConfig = LearnLipsPolicy.Configuration(
        isPlatformSupported: true,
        isCameraSwitchOn: true,
        isLearnLipsSwitchOn: true,
        isFormFilePresent: true
    )

    // MARK: - Switch default & zero-cost off gate

    func testSwitchDefaultsOffUntilTurnedOnAndKeepsStoredPreference() {
        XCTAssertFalse(LearnLipsPolicy.effectiveSwitchValue(cameraSwitchOn: false, userPreference: nil))
        XCTAssertFalse(LearnLipsPolicy.effectiveSwitchValue(cameraSwitchOn: false, userPreference: true))
        XCTAssertFalse(LearnLipsPolicy.effectiveSwitchValue(cameraSwitchOn: true, userPreference: nil))
        XCTAssertFalse(LearnLipsPolicy.effectiveSwitchValue(cameraSwitchOn: true, userPreference: false))
        XCTAssertTrue(LearnLipsPolicy.effectiveSwitchValue(cameraSwitchOn: true, userPreference: true))
    }

    func testNoFormFileOrSwitchOffDisablesCompletely() {
        let noForm = LearnLipsPolicy.Configuration(
            isPlatformSupported: true, isCameraSwitchOn: true, isLearnLipsSwitchOn: true, isFormFilePresent: false
        )
        let camOff = LearnLipsPolicy.Configuration(
            isPlatformSupported: true, isCameraSwitchOn: false, isLearnLipsSwitchOn: true, isFormFilePresent: true
        )
        let learnOff = LearnLipsPolicy.Configuration(
            isPlatformSupported: true, isCameraSwitchOn: true, isLearnLipsSwitchOn: false, isFormFilePresent: true
        )
        for cfg in [noForm, camOff, learnOff, .off] {
            XCTAssertFalse(cfg.isActive)
            XCTAssertEqual(LearnLipsPolicy.shouldLearn(config: cfg, signals: makeGoodSignals()), .skip(.disabled))
            XCTAssertFalse(LearnLipsPolicy.shouldApplyMap(
                config: cfg, isPersonalMapActive: true, mapCameraKey: "cam-builtin", activeCameraKey: "cam-builtin"
            ))
        }
    }

    // MARK: - Which takes teach

    func testCleanQuietOwnerSyncedTakeTeachesNormal() {
        let decision = LearnLipsPolicy.shouldLearn(config: activeConfig, signals: makeGoodSignals())
        XCTAssertEqual(decision, .teach(mode: .normal, cameraKey: "cam-builtin"))
    }

    func testWhisperedTakeIsSkippedAndNeverTeachesWhisperMode() {
        let whisperByVoicing = makeGoodSignals(
            voiceOverRoomDB: 10.5,
            voicing: 0.28,
            syncCondition: .whisper
        )
        XCTAssertEqual(
            LearnLipsPolicy.shouldLearn(config: activeConfig, signals: whisperByVoicing),
            .skip(.whisperNotLearned)
        )
        let whisperByLowVoicingAlone = makeGoodSignals(
            voiceOverRoomDB: 22.0,
            voicing: 0.25,
            syncCondition: .speech
        )
        XCTAssertEqual(
            LearnLipsPolicy.shouldLearn(config: activeConfig, signals: whisperByLowVoicingAlone),
            .skip(.whisperNotLearned)
        )
        // Silent mouthing (no clean sound) must NOT teach.
        let silent = makeGoodSignals(voiceOverRoomDB: 10.0, voicing: 0.20, syncCondition: .silentMouthing)
        XCTAssertEqual(LearnLipsPolicy.shouldLearn(config: activeConfig, signals: silent), .skip(.silentMouthing))
    }

    func testRejectsEveryDisqualifyingTakeCondition() {
        // Camera was off (never switch camera on for a lesson)
        var s = makeGoodSignals()
        s = LearnLipsPolicy.TakeSignals(
            textLanded: s.textLanded, cameraWasOnForTake: false, cameraUID: s.cameraUID,
            isSingleSegment: s.isSingleSegment, hadTimeStretch: s.hadTimeStretch,
            hasRawEyesVectors: s.hasRawEyesVectors, stepCount: s.stepCount,
            seenStepCount: s.seenStepCount, totalSteps: s.totalSteps,
            voiceOverRoomDB: s.voiceOverRoomDB, voicing: s.voicing, hasAudioSignal: s.hasAudioSignal,
            wordCount: s.wordCount, meanWordConfidence: s.meanWordConfidence, minWordConfidence: s.minWordConfidence,
            ownerVoiceFraction: s.ownerVoiceFraction, minOwnerVoiceLikeness: s.minOwnerVoiceLikeness,
            strangerVoiceDetected: s.strangerVoiceDetected, syncAvailable: s.syncAvailable,
            syncMouthMatchScore: s.syncMouthMatchScore, syncAcousticCondition: s.syncAcousticCondition
        )
        XCTAssertEqual(LearnLipsPolicy.shouldLearn(config: activeConfig, signals: s), .skip(.cameraWasOff))

        // Noisy room
        XCTAssertEqual(
            LearnLipsPolicy.shouldLearn(config: activeConfig, signals: makeGoodSignals(voiceOverRoomDB: 7.0)),
            .skip(.roomNotQuiet)
        )

        // Low recognizer confidence
        XCTAssertEqual(
            LearnLipsPolicy.shouldLearn(config: activeConfig, signals: makeGoodSignals(meanConf: 0.72)),
            .skip(.recognizerNotSure)
        )
        XCTAssertEqual(
            LearnLipsPolicy.shouldLearn(config: activeConfig, signals: makeGoodSignals(minConf: 0.50)),
            .skip(.recognizerNotSure)
        )

        // Not only the owner speaking (Voice Lock numbers low or absent)
        XCTAssertEqual(
            LearnLipsPolicy.shouldLearn(config: activeConfig, signals: makeGoodSignals(ownerFrac: 0.50)),
            .skip(.ownerVoiceNotConfirmed)
        )
        XCTAssertEqual(
            LearnLipsPolicy.shouldLearn(config: activeConfig, signals: makeGoodSignals(ownerFrac: nil, minOwnerLike: nil)),
            .skip(.ownerVoiceNotConfirmed)
        )

        // Mouth out of time with sound (ore_sync)
        XCTAssertEqual(
            LearnLipsPolicy.shouldLearn(config: activeConfig, signals: makeGoodSignals(syncScore: -0.4)),
            .skip(.mouthNotInSync)
        )
        XCTAssertEqual(
            LearnLipsPolicy.shouldLearn(config: activeConfig, signals: makeGoodSignals(syncScore: nil)),
            .skip(.mouthNotInSync)
        )

        // Missing camera identity
        XCTAssertEqual(
            LearnLipsPolicy.shouldLearn(config: activeConfig, signals: makeGoodSignals(cameraUID: "   ")),
            .skip(.noCameraIdentity)
        )
    }

    func testASecondSpeakerCannotHideBehindTheLongVoiceWindow() {
        let summary = LearnLipsPolicy.ownerVoiceSummary(from: .init(
            shortWindow: [0.73, 0.14, 0.09, 0.11, 0.81], longWindow: Array(repeating: 0.82, count: 5),
            voiced: [true, true, true, true, true]
        ), minLikeness: 0.5)
        XCTAssertEqual(summary?.fraction ?? 0, 0.4, accuracy: 0.00001)
        XCTAssertLessThan(summary?.minLikeness ?? 1, 0.5)
    }

    func testUnpairedVoiceWindowsAndCorruptFramesSkipPersonalLearning() {
        for scores in [
            LipVoiceMatchGate.VoiceLikeness(shortWindow: [0.7, 0.8], longWindow: [0.8]),
            .init(shortWindow: [0.7, 0.8], voiced: [true]),
            .init(shortWindow: [0.7, 0.8], longWindow: [.nan, 0.8]),
            .init(shortWindow: [.infinity, 0.8], longWindow: [0.7, 0.8]),
        ] {
            XCTAssertNil(LearnLipsPolicy.ownerVoiceSummary(from: scores))
        }
    }

    func testShortIntrusionInALongTakeAndPauseAreDifferent() {
        var scores = Array(repeating: Float(0.78), count: 80)
        scores[4...6] = [0.1, 0.2, 0.1]
        let overlap = LearnLipsPolicy.ownerVoiceSummary(from: .init(shortWindow: scores))
        XCTAssertEqual(overlap?.hasOtherVoice, true)
        XCTAssertGreaterThan(overlap?.fraction ?? 0, 0.95)
        var mask = Array(repeating: true, count: scores.count)
        mask[5] = false
        XCTAssertEqual(LearnLipsPolicy.ownerVoiceSummary(from: .init(
            shortWindow: scores, voiced: mask
        ))?.hasOtherVoice, false)
    }

    func testTeachingNeedsAnActualScoreForEveryWord() throws {
        func word(_ confidence: Double?) -> ASRResult.Word {
            .init(text: "example", start: 0, end: 0.5, confidence: confidence)
        }
        XCTAssertNil(LearnLipsPolicy.confidenceForLearning([]))
        for broken in [nil, Double.nan, .infinity, -0.01, 1.01] as [Double?] {
            XCTAssertNil(LearnLipsPolicy.confidenceForLearning([word(1), word(broken)]))
        }
        let score = try XCTUnwrap(LearnLipsPolicy.confidenceForLearning([word(0.86), word(1)]))
        XCTAssertEqual(score.mean, 0.93, accuracy: 1e-6)
        XCTAssertEqual(score.least, 0.86)
    }

    func testOwnerVoiceSummaryComputesFromVoiceLockLikeness() {
        let likeness = LipVoiceMatchGate.VoiceLikeness(
            shortWindow: [0.60, 0.70, 0.20, 0.55],
            longWindow: [0.62, 0.68, 0.15, 0.58],
            voiced: [true, true, false, true]
        )
        let summary = LearnLipsPolicy.ownerVoiceSummary(from: likeness)
        XCTAssertNotNil(summary)
        XCTAssertEqual(summary?.fraction ?? 0, 1.0, accuracy: 1e-9)
        XCTAssertEqual(summary?.minLikeness ?? 0, 0.55, accuracy: 1e-6)
    }

    // MARK: - When the map is used (camera isolation)

    func testMapUsedOnlyForMatchingActiveCamera() {
        XCTAssertTrue(LearnLipsPolicy.shouldApplyMap(
            config: activeConfig, isPersonalMapActive: true, mapCameraKey: "cam-A", activeCameraKey: "cam-A"
        ))
        XCTAssertFalse(LearnLipsPolicy.shouldApplyMap(
            config: activeConfig, isPersonalMapActive: true, mapCameraKey: "cam-A", activeCameraKey: "cam-B"
        ))
        XCTAssertFalse(LearnLipsPolicy.shouldApplyMap(
            config: activeConfig, isPersonalMapActive: false, mapCameraKey: "cam-A", activeCameraKey: "cam-A"
        ))
    }

    // MARK: - Calendar day never stores time of day

    func testUTCCalendarDayIgnoresTimeOfDay() {
        let morning = Date(timeIntervalSince1970: 20_812 * 86_400 + 60)       // 00:01:00 UTC
        let night   = Date(timeIntervalSince1970: 20_812 * 86_400 + 86_399)   // 23:59:59 UTC
        XCTAssertEqual(LearnLipsPolicy.utcCalendarDay(for: morning), 20_812)
        XCTAssertEqual(LearnLipsPolicy.utcCalendarDay(for: night), 20_812)
    }

    // MARK: - Coordinator: off main thread, key-down interruption, two takes at once, forget

    private final class MockLipAdapter: LipMapAdapting, @unchecked Sendable {
        let isFormLoaded = true
        let halfInputDimension = 512
        let targetDimension = 256
        let tapLayers = [16, -1]
        let formCRC32: UInt32 = 0x12345678

        private let lock = NSLock()
        var startedCount = 0
        var completedCount = 0
        var interruptedCount = 0
        var forgetCount = 0
        var ranOffMainThread = false
        var blockInLesson: DispatchSemaphore?
        var enteredLesson: DispatchSemaphore?

        func personalEyesModelPath(
            cameraKey: String, mode: LearnLipsPolicy.SpeechMode
        ) -> LipReadingPolicy.LocalModelPath? {
            nil
        }

        func runLesson(
            _ input: LearnLipsLessonInput,
            isCancelled: @escaping @Sendable () -> Bool
        ) -> LearnLipsLessonOutcome {
            let onMain = Thread.isMainThread
            let (enter, gate): (DispatchSemaphore?, DispatchSemaphore?) = lock.withLock {
                startedCount += 1
                ranOffMainThread = !onMain
                return (enteredLesson, blockInLesson)
            }
            enter?.signal()
            if let gate {
                _ = gate.wait(timeout: .now() + .seconds(2))
            }
            if isCancelled() {
                lock.withLock { interruptedCount += 1 }
                return .interrupted
            }
            let status = lock.withLock { () -> LearnLipsStatus in
                completedCount += 1
                return LearnLipsStatus(
                    learnedSeconds: Double(completedCount) * 60.0,
                    effectiveSeconds: Double(completedCount) * 60.0,
                    isPersonalMapInUse: completedCount >= 2,
                    takeCount: UInt64(completedCount),
                    lastDateDays: input.dateDays,
                    cameraKey: input.cameraKey,
                    mode: input.mode
                )
            }
            return .learned(status: status, wentToHoldout: false)
        }

        func summary(forCameraKey cameraKey: String?) -> LearnLipsSummary {
            lock.withLock {
                LearnLipsSummary(
                    learnedSeconds: Double(completedCount) * 60.0,
                    isPersonalMapInUse: completedCount >= 2,
                    hasAnyStoredSums: completedCount > 0
                )
            }
        }

        func status(cameraKey: String, mode: LearnLipsPolicy.SpeechMode) -> LearnLipsStatus {
            lock.withLock {
                LearnLipsStatus(
                    learnedSeconds: Double(completedCount) * 60.0,
                    effectiveSeconds: Double(completedCount) * 60.0,
                    isPersonalMapInUse: completedCount >= 2,
                    takeCount: UInt64(completedCount),
                    lastDateDays: 20_812,
                    cameraKey: cameraKey,
                    mode: mode
                )
            }
        }

        func forgetAll() throws {
            lock.withLock {
                completedCount = 0
                forgetCount += 1
            }
        }
    }

    private func makeLessonInput(session: DictationSessionID = DictationSessionID()) -> LearnLipsLessonInput {
        let tap0 = EncoderTapFrames(frames: [Float](repeating: 0.25, count: 10 * 64), frameCount: 10, dim: 64)
        let tap1 = EncoderTapFrames(frames: [Float](repeating: 0.5, count: 10 * 64), frameCount: 10, dim: 64)
        return LearnLipsLessonInput(
            sessionID: session,
            engineRun: 1,
            cameraKey: "cam-builtin",
            mode: .normal,
            halfInputs: [Float](repeating: 0.5, count: 10 * 512),
            halfInputDimension: 512,
            stepCount: 10,
            seenMask: [UInt8](repeating: 1, count: 10),
            encoderTaps: [tap0, tap1],
            dateDays: 20_812
        )
    }

    private final class Box<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: T
        init(_ initial: T) { storage = initial }
        var value: T {
            get { lock.withLock { storage } }
            set { lock.withLock { storage = newValue } }
        }
    }

    func testLessonRunsOffMainThreadAndReportsOutcome() async {
        let adapter = MockLipAdapter()
        let coordinator = LearnLipsCoordinator(adapter: adapter)
        let exp = expectation(description: "lesson completed")
        let outcome = Box<LearnLipsLessonOutcome?>(nil)

        let scheduled = coordinator.scheduleLesson(
            makeLessonInput(),
            isEngineIdle: true,
            isKeyDown: false,
            isDictationActive: false
        ) { result in
            outcome.value = result
            exp.fulfill()
        }
        XCTAssertTrue(scheduled)
        await fulfillment(of: [exp], timeout: 2.0)

        XCTAssertTrue(adapter.ranOffMainThread)
        XCTAssertEqual(adapter.completedCount, 1)
        if case let .learned(status, _) = outcome.value {
            XCTAssertEqual(status.learnedMinutes, 1)
        } else {
            XCTFail("Expected .learned, got \(String(describing: outcome.value))")
        }
    }

    func testKeyDownInMiddleOfLessonStopsItImmediatelyWithoutDelay() async {
        let adapter = MockLipAdapter()
        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        adapter.enteredLesson = entered
        adapter.blockInLesson = gate
        let coordinator = LearnLipsCoordinator(adapter: adapter)
        let exp = expectation(description: "lesson interrupted")
        let outcome = Box<LearnLipsLessonOutcome?>(nil)

        let scheduled = coordinator.scheduleLesson(
            makeLessonInput(),
            isEngineIdle: true,
            isKeyDown: false,
            isDictationActive: false
        ) { result in
            outcome.value = result
            exp.fulfill()
        }
        XCTAssertTrue(scheduled)
        XCTAssertEqual(entered.wait(timeout: .now() + .seconds(2)), .success)

        // Key goes down mid-lesson: must return immediately (< 10 ms) without blocking on the lesson!
        let start = ContinuousClock.now
        coordinator.interruptForKeyDown()
        let elapsed = start.duration(to: .now)
        XCTAssertLessThan(elapsed, .milliseconds(10))

        // Release worker to observe cancellation.
        gate.signal()
        await fulfillment(of: [exp], timeout: 2.0)

        XCTAssertEqual(outcome.value, .interrupted)
        XCTAssertEqual(adapter.interruptedCount, 1)
        XCTAssertEqual(adapter.completedCount, 0)
    }

    func testTwoTakesAtOnceSupersedeEarlierLessonCleanly() async {
        let adapter = MockLipAdapter()
        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        adapter.enteredLesson = entered
        adapter.blockInLesson = gate
        let coordinator = LearnLipsCoordinator(adapter: adapter)

        let exp1 = expectation(description: "first interrupted")
        let exp2 = expectation(description: "second completed")
        let out1 = Box<LearnLipsLessonOutcome?>(nil)
        let out2 = Box<LearnLipsLessonOutcome?>(nil)

        coordinator.scheduleLesson(makeLessonInput(), isEngineIdle: true, isKeyDown: false, isDictationActive: false) {
            out1.value = $0
            exp1.fulfill()
        }
        XCTAssertEqual(entered.wait(timeout: .now() + .seconds(2)), .success)

        // Second take arrives while first is still running: first is superseded, second runs cleanly once unblocked.
        adapter.enteredLesson = nil
        adapter.blockInLesson = nil
        coordinator.scheduleLesson(makeLessonInput(), isEngineIdle: true, isKeyDown: false, isDictationActive: false) {
            out2.value = $0
            exp2.fulfill()
        }
        gate.signal()

        await fulfillment(of: [exp1, exp2], timeout: 2.0)
        XCTAssertEqual(out1.value, .interrupted)
        if case .learned = out2.value {
            // ok
        } else {
            XCTFail("Expected second take to complete cleanly, got \(String(describing: out2.value))")
        }
        XCTAssertEqual(adapter.completedCount, 1)
    }

    func testForgetInterruptsInFlightLessonAndNeverResurrectsSums() async throws {
        let adapter = MockLipAdapter()
        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        adapter.enteredLesson = entered
        adapter.blockInLesson = gate
        let coordinator = LearnLipsCoordinator(adapter: adapter)

        let lessonExp = expectation(description: "lesson interrupted by forget")
        let lessonOutcome = Box<LearnLipsLessonOutcome?>(nil)
        coordinator.scheduleLesson(makeLessonInput(), isEngineIdle: true, isKeyDown: false, isDictationActive: false) {
            lessonOutcome.value = $0
            lessonExp.fulfill()
        }
        XCTAssertEqual(entered.wait(timeout: .now() + .seconds(2)), .success)

        // Trigger forget while lesson is mid-flight, wait for it to bump generation, then unblock lesson.
        let forgetTask = Task { try await coordinator.forgetAll() }
        try await Task.sleep(for: .milliseconds(20))
        gate.signal()
        try await forgetTask.value
        await fulfillment(of: [lessonExp], timeout: 2.0)

        XCTAssertEqual(lessonOutcome.value, .interrupted)
        XCTAssertEqual(adapter.forgetCount, 1)
        XCTAssertEqual(adapter.completedCount, 0)
        XCTAssertFalse(adapter.summary(forCameraKey: "cam-builtin").hasAnyStoredSums)
    }

    func testForgetAllSynchronouslyClearsBeforeReturning() throws {
        let adapter = MockLipAdapter()
        let coordinator = LearnLipsCoordinator(adapter: adapter)
        _ = adapter.runLesson(makeLessonInput()) { false }
        XCTAssertTrue(adapter.summary(forCameraKey: "cam-builtin").hasAnyStoredSums)

        try coordinator.forgetAllSynchronously()
        XCTAssertEqual(adapter.forgetCount, 1)
        XCTAssertFalse(adapter.summary(forCameraKey: "cam-builtin").hasAnyStoredSums)
    }
}
