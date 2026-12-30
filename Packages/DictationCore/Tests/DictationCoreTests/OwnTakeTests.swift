import Foundation
import XCTest
@testable import DictationCore

/// Failing-first regression tests for take ownership, session-bound callbacks,
/// crash-draft handover, cleanup isolation, camera clock anchoring, honest
/// save reporting, worker cancellation, and unified optional post-key-up budgets.
@MainActor
final class OwnTakeTests: XCTestCase {
    private func waitUntil(
        timeout: Duration = .seconds(60),
        _ predicate: @escaping () async -> Bool
    ) async -> Bool {
        let end = ContinuousClock.now + timeout
        while !(await predicate()), ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await predicate()
    }

    // MARK: - Point 1 (BLOCKERS 14): Cancelled take's last pause reaches next take's reader

    /// Reproduces BLOCKERS 14: Take A queues its last pause, then Escape returns
    /// the controller to idle before detached abort reaches capture. Take B starts
    /// while A's capture context is still active. If B installs its live segment
    /// sink via the separate `setLiveSegmentSink` call before `startRecording`
    /// admission, A's still-active context is rebound to B's sink and A's queued
    /// pause feeds A's speculative transcript into B's recognizer.
    func testCancelledTakesLatePauseCannotReachNextTakesReader() async throws {
        let capture = RacyPauseCapture()
        let inserter = FakeInserter()
        let overlay = FakeOverlay()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { samples in
                let label = (samples.first ?? 0) > 0 ? "alpha" : "beta"
                return ASRResult(
                    text: label,
                    audioDuration: Double(samples.count) / 16_000,
                    processingDuration: 0.005
                )
            },
            inserter: inserter,
            overlay: overlay,
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )

        // Take A begins and listens.
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let aListening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(aListening)

        // Hold A's abort so Escape -> idle -> B.begin runs while A's capture
        // context is still active (the exact BLOCKERS 14 interleaving).
        await capture.holdNextAbort()
        controller.cancel()
        let becameIdle = await waitUntil { controller.state == .idle }
        XCTAssertTrue(becameIdle)

        // Start Take B while A's abort has not yet run.
        // When B calls setLiveSegmentSink (old racy path), RacyPauseCapture
        // immediately delivers A's queued pause to A's context sink (which was
        // just overwritten with B's sink!).
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let bListening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(bListening)
        await capture.releaseAbort()

        // Finish Take B with B's negative-valued samples (same 38,400 length as A's pause).
        controller.stop()
        let bDone = await waitUntil { controller.state == .idle }
        XCTAssertTrue(bDone)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Beta"], "Take B must never accept cancelled Take A's queued speculative pause")
    }

    /// Even if an event from session A is delivered directly to session B's
    /// bound callbacks or recognizer, B refuses events of another take.
    func testForeignSessionEventDeliveredToCallbacksIsRefused() async throws {
        let foreignCapture = ForeignEventInjectingCapture()
        let inserter = FakeInserter()
        let overlay = FakeOverlay()
        let controller = DictationController(
            capture: foreignCapture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { samples in
                let label = (samples.first ?? 0) > 0 ? "alpha" : "beta"
                return ASRResult(
                    text: label,
                    audioDuration: Double(samples.count) / 16_000,
                    processingDuration: 0.005
                )
            },
            inserter: inserter,
            overlay: overlay,
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let listening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(listening)
        controller.stop()
        let idle = await waitUntil { controller.state == .idle }
        XCTAssertTrue(idle)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Beta"], "Foreign session event delivered to B's callback must be refused")
    }

    func testStreamedSegmentRecognizerRefusesForeignSessionEvents() async throws {
        let sessionA = DictationSessionID()
        let sessionB = DictationSessionID()
        let recognizer = StreamedSegmentRecognizer(
            session: sessionB,
            transcribe: { samples in
                ASRResult(
                    text: (samples.first ?? 0) > 0 ? "A" : "B",
                    audioDuration: Double(samples.count) / 16_000,
                    processingDuration: 0.001
                )
            }
        )
        recognizer.submit(.startSpeculative(samples: [Float](repeating: 0.1, count: 32_000), baseOffset: 0), session: sessionA)
        recognizer.submit(.commit([Float](repeating: 0.1, count: 32_000)), session: sessionA)
        guard case let .recognized(texts) = await recognizer.finish() else {
            return XCTFail("Expected recognized outcome")
        }
        XCTAssertTrue(texts.isEmpty, "Foreign session commits must be refused")
        XCTAssertNil(recognizer.finishedSpeculativeResult, "Foreign session speculative result must be refused")
    }

    // MARK: - Point 2 (BLOCKERS 8): Late file of Take A finishes crash draft of Take B

    /// Reproduces BLOCKERS 8: Take A ends wordless with sound and its file misses
    /// `recoveryForegroundGrace`. Take B starts and saves a crash-recovery draft.
    /// When Take A's file later arrives, A's handover must only archive Take A and
    /// must never finish Take B's active crash-recovery draft or clobber B's words.
    func testLateWordlessFileOfTakeADoesNotFinishTakeBCrashDraft() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "own-take-draft-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let draftStore = CrashRecoveryDraftStore(indexURL: dir.appending(path: "drafts.json"))

        let aFileGate = Gate()
        let capture = TwoTakeDelayedFileCapture(directory: dir, firstFileGate: aFileGate)
        let inserter = FakeInserter()
        let overlay = FakeOverlay()
        let callIndex = UncheckedBox(0)

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                callIndex.value += 1
                if callIndex.value == 1 {
                    // Take A: wordless with audible sound.
                    return ASRResult(text: "", words: [], audioDuration: 2.0, processingDuration: 0.005)
                }
                return ASRResult(
                    text: "second take words",
                    words: [ASRResult.Word(text: "second", start: 0, end: 0.5)],
                    audioDuration: 2.0,
                    processingDuration: 0.005
                )
            },
            inserter: inserter,
            overlay: overlay,
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() },
            recoveryForegroundGrace: .milliseconds(15)
        )

        // Mirrors fixed AppState crash-draft tracking (`AppState.swift` + `AppState+Roadmap.swift`):
        // bound by controller.currentSessionID and finished by session ID.
        var pauseState = RamblePauseState()
        var timerActive = false
        var archived: [FinishedTake] = []

        func finishTracking(sessionID: UUID) {
            guard pauseState.isActive, pauseState.sessionID == sessionID else {
                try? draftStore.markCleanFinish(id: sessionID)
                return
            }
            timerActive = false
            _ = pauseState.finish(at: Date())
            try? draftStore.markCleanFinish(id: sessionID)
        }

        controller.onStateChange = { state in
            if state == .listening {
                pauseState.start(sessionID: controller.currentSessionID?.rawValue ?? UUID(), at: Date())
                timerActive = true
            } else if state == .idle {
                if pauseState.isActive { finishTracking(sessionID: pauseState.sessionID) }
                timerActive = false
                pauseState = RamblePauseState()
            }
        }
        controller.onFinishedTake = { finished in
            finishTracking(sessionID: finished.session.rawValue)
            archived.append(finished)
            return true
        }

        // Take A: wordless take whose WAV arrives after the 15 ms foreground grace.
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let aListening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(aListening)
        let aSession = try XCTUnwrap(controller.currentSessionID)
        try draftStore.saveCheckpoint(CrashRecoveryDraft(
            id: aSession.rawValue,
            startedAt: Date(),
            lastCheckpointAt: Date(),
            activeSpeechDuration: 1.0,
            partialTranscript: "A preview",
            status: .inProgress
        ))
        controller.stop()
        let aIdle = await waitUntil { controller.state == .idle }
        XCTAssertTrue(aIdle)
        XCTAssertTrue(archived.isEmpty, "Take A's file has not arrived yet")
        XCTAssertTrue(draftStore.loadAll().isEmpty, "Take A's own draft finished at foreground completion")

        // Take B begins and saves a crash-recovery checkpoint.
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let bListening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(bListening)
        let bSession = try XCTUnwrap(controller.currentSessionID)
        let bDraftID = pauseState.sessionID
        XCTAssertEqual(bDraftID, bSession.rawValue)
        try draftStore.saveCheckpoint(CrashRecoveryDraft(
            id: bDraftID,
            startedAt: Date(),
            lastCheckpointAt: Date(),
            activeSpeechDuration: 1.0,
            partialTranscript: "B live preview",
            status: .inProgress
        ))
        XCTAssertEqual(draftStore.loadAll().map(\.id), [bDraftID])
        XCTAssertTrue(timerActive)

        // Take A's late file now arrives while Take B is actively listening!
        await aFileGate.open()
        let aArchived = await waitUntil { archived.count == 1 }
        XCTAssertTrue(aArchived, "Take A's late file must still be archived")
        XCTAssertEqual(archived.first?.session, aSession)
        XCTAssertEqual(archived.first?.isLate, true)

        // Take B's crash draft and active tracking must remain completely intact!
        XCTAssertTrue(pauseState.isActive, "Take A's late file must not finish Take B's pause/draft state")
        XCTAssertTrue(timerActive, "Take A's late file must not stop Take B's checkpoint timer")
        XCTAssertEqual(draftStore.loadAll().map(\.id), [bDraftID], "Take B's crash draft must survive Take A's late file")

        // Take B can still checkpoint and complete cleanly afterwards.
        try draftStore.saveCheckpoint(CrashRecoveryDraft(
            id: bDraftID,
            startedAt: Date(),
            lastCheckpointAt: Date(),
            activeSpeechDuration: 2.0,
            partialTranscript: "B live preview 2",
            status: .inProgress
        ))
        XCTAssertEqual(draftStore.loadAll().first?.partialTranscript, "B live preview 2")

        controller.stop()
        let bIdle = await waitUntil { controller.state == .idle }
        XCTAssertTrue(bIdle)
        XCTAssertEqual(archived.count, 2)
        XCTAssertEqual(archived.last?.session, bSession)
        XCTAssertEqual(archived.last?.isLate, false)
        XCTAssertEqual(archived.last?.text, "Second take words")
        XCTAssertTrue(draftStore.loadAll().isEmpty, "Take B's draft is cleanly finished when B ends")
    }

    /// Late wordless handover from Take A must not clobber `lastTakeWords` of Take B.
    func testLateWordlessFileOfTakeADoesNotClobberTakeBLastTakeWords() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "own-take-words-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let aFileGate = Gate()
        let capture = TwoTakeDelayedFileCapture(directory: dir, firstFileGate: aFileGate)
        let callIndex = UncheckedBox(0)
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                callIndex.value += 1
                if callIndex.value == 1 {
                    return ASRResult(text: "", words: [], audioDuration: 2.0, processingDuration: 0.005)
                }
                return ASRResult(
                    text: "second words",
                    words: [ASRResult.Word(text: "second", start: 0, end: 0.4)],
                    audioDuration: 2.0,
                    processingDuration: 0.005
                )
            },
            inserter: FakeInserter(),
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() },
            recoveryForegroundGrace: .milliseconds(15)
        )
        var archivedCount = 0
        controller.onTakeFinished = { _, _, _, _, _ in
            archivedCount += 1
            return true
        }

        // Take A ends wordless with delayed file.
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let aListening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(aListening)
        controller.stop()
        let aIdle = await waitUntil { controller.state == .idle }
        XCTAssertTrue(aIdle)

        // Take B runs and completes, setting `lastTakeWords`.
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let bListening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(bListening)
        controller.stop()
        let bIdle = await waitUntil { controller.state == .idle }
        XCTAssertTrue(bIdle)
        XCTAssertEqual(controller.lastTakeWords.map(\.text), ["second"])

        // Now Take A's late file arrives: it must NOT wipe Take B's `lastTakeWords`.
        await aFileGate.open()
        let bothArchived = await waitUntil { archivedCount == 2 }
        XCTAssertTrue(bothArchived)
        XCTAssertEqual(controller.lastTakeWords.map(\.text), ["second"], "Late wordless A must not overwrite B's lastTakeWords")
    }

    // MARK: - Point 3 (FINDINGS): Late work from Take A can end Take B's recovery or cleaning

    /// Reproduces FINDINGS "late work can end B's recovery or cleaning":
    /// Escape interrupts Take A while it is awaiting `whisperFromSilenceOrOrdinary`.
    /// Take B starts with its own voice cleaner. When Take A's whisper check
    /// returns `nil`, Take A must NOT cancel or nil out Take B's cleaner.
    func testCancelledTakeAInWhisperWaitCannotCancelTakeBCleaner() async throws {
        let whisperEntered = Gate()
        let whisperRelease = Gate()
        let cleanerA = TrackingCleanerTake(cleanedText: "cleaned A")
        let cleanerB = TrackingCleanerTake(cleanedText: "cleaned B")
        let cleanerCount = UncheckedBox(0)
        let recognizeCount = UncheckedBox(0)
        let capture = FakeCapture()
        await capture.setBufferedSamples([Float](repeating: 0.2, count: 32_000))
        let inserter = FakeInserter()

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                recognizeCount.value += 1
                if recognizeCount.value == 1 {
                    // Take A: locked empty take -> enters whisperFromSilenceOrOrdinary.
                    return ASRResult(text: "", words: [], audioDuration: 2.0, processingDuration: 0.005, usedSpeakerConditioning: true)
                }
                return ASRResult(text: "plain B", words: [], audioDuration: 2.0, processingDuration: 0.005, usedSpeakerConditioning: true)
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        controller.voiceCleaner = {
            VoiceCleanerSource {
                cleanerCount.value += 1
                return cleanerCount.value == 1 ? cleanerA : cleanerB
            }
        }
        controller.whisperVoice = { _ in
            await whisperEntered.open()
            await whisperRelease.pass()
            // Return nil (not a whisper) so pre-fix code skips `if let recovered`!
            return nil
        }

        // Take A begins, stops, and suspends inside whisperFromSilenceOrOrdinary.
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let aListening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(aListening)
        controller.stop()
        await whisperEntered.pass()

        // Escape cancels Take A. Start Take B immediately when controller returns
        // to `.idle` (before Take A's cancelled finalize continuation runs on MainActor).
        var startedB = false
        controller.onStateChange = { state in
            if state == .idle, !startedB {
                startedB = true
                controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            }
        }
        controller.cancel()
        let bListening = await waitUntil { startedB && controller.state == .listening }
        XCTAssertTrue(bListening)
        XCTAssertGreaterThanOrEqual(cleanerA.cancelCount, 1)

        // Let Take A's resumed whisper continuation finish running on MainActor while Take B is live!
        await whisperRelease.open()
        try await Task.sleep(for: .milliseconds(40))

        // Take B's cleaner MUST NOT have been cancelled by Take A's stale continuation!
        XCTAssertEqual(cleanerB.cancelCount, 0, "Stale Take A resuming from whisper wait must not cancel Take B's cleaner")

        await capture.setBufferedSamples([Float](repeating: 0.2, count: 32_000))
        controller.stop()
        let bIdle = await waitUntil { controller.state == .idle }
        XCTAssertTrue(bIdle)
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Cleaned B"], "Take B must still run its own cleaner to completion")
    }

    /// Escape interrupts Take A while it is awaiting Eyes `hints(for:)`.
    /// Take B starts with its own cleaner and camera. When Take A's hints wait
    /// resumes, Take A must not cancel Take B's cleaner or camera.
    func testCancelledTakeAInEyesWaitCannotCancelTakeBCleanerOrCamera() async throws {
        let hintsEntered = Gate()
        let hintsRelease = Gate()
        let cleanerA = TrackingCleanerTake(cleanedText: "cleaned A")
        let cleanerB = TrackingCleanerTake(cleanedText: "cleaned B")
        let cleanerCount = UncheckedBox(0)
        let eyesCount = UncheckedBox(0)
        let eyesBEnded = UncheckedBox(0)
        let capture = FakeCapture()
        await capture.setBufferedSamples([Float](repeating: 0.2, count: 32_000))
        let inserter = FakeInserter()

        let recognizeCount = UncheckedBox(0)
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                recognizeCount.value += 1
                return ASRResult(
                    text: recognizeCount.value == 1 ? "" : "plain B",
                    words: [],
                    audioDuration: 2.0,
                    processingDuration: 0.005,
                    usedSpeakerConditioning: true
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        controller.voiceCleaner = {
            VoiceCleanerSource {
                cleanerCount.value += 1
                return cleanerCount.value == 1 ? cleanerA : cleanerB
            }
        }
        controller.encoderHints = {
            let cfg = EyesHintsPolicy.Configuration(
                isSwitchOn: true,
                isPlatformSupported: true,
                modelHasEncoderHints: true,
                modelHintDimension: 8,
                eyesModelPath: "/tmp/own-take.eyes",
                isEyesModelFilePresent: true,
                keyUpWaitLimit: .milliseconds(500)
            )
            return EyesTakeSource(
                config: cfg,
                camera: OwnTakeNullCamera(),
                makeLiveEngine: { nil },
                customTake: { sid in
                    eyesCount.value += 1
                    if eyesCount.value == 1 {
                        return GatedEyesProvider(sessionID: sid, entered: hintsEntered, release: hintsRelease, onEnd: {})
                    }
                    return GatedEyesProvider(sessionID: sid, entered: nil, release: nil, onEnd: { eyesBEnded.value += 1 })
                },
                isEnglish: { _ in true }
            )
        }

        // Take A enters Eyes hints wait.
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let aListening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(aListening)
        controller.stop()
        await hintsEntered.pass()

        // Cancel Take A -> start Take B immediately on `.idle` before A's
        // cancelled finalize continuation runs on MainActor.
        var startedB = false
        controller.onStateChange = { state in
            if state == .idle, !startedB {
                startedB = true
                controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            }
        }
        controller.cancel()
        let bListening = await waitUntil { startedB && controller.state == .listening }
        XCTAssertTrue(bListening)

        // Release Take A's suspended Eyes hints wait while Take B is live!
        await hintsRelease.open()
        try await Task.sleep(for: .milliseconds(40))

        XCTAssertEqual(cleanerB.cancelCount, 0, "Stale Take A resuming from Eyes hints wait must not cancel Take B's cleaner")
        XCTAssertEqual(eyesBEnded.value, 0, "Stale Take A resuming from Eyes hints wait must not end Take B's camera")

        await capture.setBufferedSamples([Float](repeating: 0.2, count: 32_000))
        controller.stop()
        let bIdle = await waitUntil { controller.state == .idle }
        XCTAssertTrue(bIdle)
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Cleaned B"])
    }

    // MARK: - Point 4 (FINDINGS): Camera can use Take A's clock

    /// Reproduces FINDINGS "the camera can use A's clock" (`check-clocks.sh`):
    /// Take A ends with host start time 100.0 s. Take B starts 10 s later
    /// (110.0 s) while B's `startRecording` hasn't yet cleared A's stale
    /// `firstBufferAt`/`firstBufferHostSeconds`. Take B's camera must anchor to
    /// Take B's own timestamp (slot 2 for picture at 110.08 s), never Take A's
    /// 100.0 s (slot 252).
    func testCameraAnchorsToTakeBsOwnClockNeverTakeAsStaleClock() async throws {
        let capture = StaleClockCapture()
        let anchoredB = UncheckedBox<Double?>(nil)
        let takeNumber = UncheckedBox(0)

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                ASRResult(text: "hello", words: [], audioDuration: 2.0, processingDuration: 0.005)
            },
            inserter: FakeInserter(),
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        controller.encoderHints = {
            let cfg = EyesHintsPolicy.Configuration(
                isSwitchOn: true,
                isPlatformSupported: true,
                modelHasEncoderHints: true,
                modelHintDimension: 8,
                eyesModelPath: "/tmp/own-take.eyes",
                isEyesModelFilePresent: true,
                keyUpWaitLimit: .milliseconds(50)
            )
            return EyesTakeSource(
                config: cfg,
                camera: OwnTakeNullCamera(),
                makeLiveEngine: { nil },
                customTake: { sid in
                    takeNumber.value += 1
                    let idx = takeNumber.value
                    return ClockRecordingEyesProvider(sessionID: sid) { seconds in
                        if idx == 2 { anchoredB.value = seconds }
                    }
                },
                isEnglish: { _ in true }
            )
        }

        // Take A runs at t = 100.0 s and finishes, leaving stale firstBufferHostSeconds = 100.0.
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let aListening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(aListening)
        controller.stop()
        let aIdle = await waitUntil { controller.state == .idle }
        XCTAssertTrue(aIdle)

        // Take B starts at t = 110.0 s. Hold B's startRecording briefly so a
        // racy parallel `waitForFirstFrame()` task hits capture BEFORE B is admitted!
        await capture.delayNextStart(by: .milliseconds(35))
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let bListening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(bListening)
        let gotAnchor = await waitUntil { anchoredB.value != nil }
        XCTAssertTrue(gotAnchor, "Take B's camera must receive Take B's first-frame timestamp")

        let bStart = try XCTUnwrap(anchoredB.value)
        var timeline = EyesTakeTimeline(audioStartTime: 110.0)
        timeline.reanchorAudioStart(to: bStart)
        let slot = timeline.pictureSlot(forCameraTime: 110.08)?.slot
        XCTAssertEqual(bStart, 110.0, accuracy: 1e-6, "Take B's camera anchored to Take A's stale clock (\(bStart))")
        XCTAssertEqual(slot, 2, "Picture at 110.08 s must map to slot 2, not slot 252 from Take A's 100 s clock")

        controller.cancel()
        _ = await waitUntil { controller.state == .idle }
    }
}

// MARK: - Test doubles for OwnTakeTests

/// Models `MicrophoneCapture`'s pre-fix context rebinding bug:
/// - Calling `setLiveSegmentSink(_:)` while an older session's context is still
///   active overwrites that active context's sink (just like
///   `MicrophoneCapture.swift:3219` `activeContext?.segmentAttachment.setLiveSink(sink)`).
/// - Once `DictationController` binds callbacks atomically at admission via
///   `startRecording(session:disposition:callbacks:)`, a new session never
///   touches the superseded session's context and A's late pause cannot reach B.
private actor RacyPauseCapture: AudioCapturing {
    private final class Context: @unchecked Sendable {
        let session: DictationSessionID
        let url: URL
        var liveSink: (@Sendable (LiveSegmentEvent) -> Void)?
        init(session: DictationSessionID, url: URL, liveSink: (@Sendable (LiveSegmentEvent) -> Void)?) {
            self.session = session
            self.url = url
            self.liveSink = liveSink
        }
    }

    private var activeContext: Context?
    private var defaultLiveSink: (@Sendable (LiveSegmentEvent) -> Void)?
    private var startIndex = 0
    private var holdAbort = false
    private var abortGate: Gate?
    private var deliveredAPause = false

    func holdNextAbort() {
        holdAbort = true
        abortGate = Gate()
    }

    func releaseAbort() async {
        await abortGate?.open()
    }

    func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) async {
        defaultLiveSink = sink
        // Reproduces MicrophoneCapture.swift:3219: mutating activeContext before admission!
        if let active = activeContext, !deliveredAPause {
            active.liveSink = sink
            deliveredAPause = true
            // A's queued pause runs on A's attachment queue right after B overwrote A's sink.
            let aSamples = [Float](repeating: 0.1, count: 32_000)
            active.liveSink?(.startSpeculative(samples: aSamples, baseOffset: 0))
        }
    }

    func startRecording() async throws -> URL {
        try await startRecording(session: DictationSessionID())
    }

    func startRecording(session: DictationSessionID) async throws -> URL {
        startIndex += 1
        let url = URL(fileURLWithPath: "/tmp/own-take-racy-\(startIndex).wav")
        // Supersede any old context cleanly on admission.
        activeContext = Context(session: session, url: url, liveSink: defaultLiveSink)
        return url
    }

    func startRecording(
        session: DictationSessionID,
        disposition: RecordingDisposition,
        callbacks: CaptureCallbacks
    ) async throws -> URL {
        startIndex += 1
        let url = URL(fileURLWithPath: "/tmp/own-take-racy-\(startIndex).wav")
        disposition.register([url])
        // Atomic admission: detach superseded A without rebinding A's sink, and
        // fire A's queued pause on A's own original sink (which is now dead).
        if let old = activeContext, !deliveredAPause {
            deliveredAPause = true
            let aSamples = [Float](repeating: 0.1, count: 32_000)
            old.liveSink?(.startSpeculative(samples: aSamples, baseOffset: 0))
            old.liveSink = nil
        }
        let bound = callbacks.liveSegmentSink.map { sink in
            { @Sendable (event: LiveSegmentEvent) in sink(session, event) }
        }
        activeContext = Context(session: session, url: url, liveSink: bound)
        return url
    }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        let url = activeContext?.url ?? URL(fileURLWithPath: "/tmp/own-take-racy.wav")
        activeContext = nil
        return (url, 2.4)
    }

    func freezeRecording(session: DictationSessionID, expectedURL: URL) async throws -> CapturedRecording {
        guard let active = activeContext, active.session == session else {
            throw AudioCaptureError.notRecording
        }
        activeContext = nil
        // B's 38,400 samples: 32,000 negative speech + 6,400 silence tail (matches A's speculative cut!).
        let bSamples = [Float](repeating: -0.1, count: 32_000) + [Float](repeating: 0, count: 6_400)
        return CapturedRecording(
            url: active.url,
            duration: Double(bSamples.count) / 16_000,
            samples: bSamples,
            consumedSampleCount: 0
        )
    }

    func abortRecording() async {}

    func abortRecording(session: DictationSessionID, expectedURL: URL?) async {
        if holdAbort {
            holdAbort = false
            await abortGate?.pass()
        }
        if activeContext?.session == session {
            activeContext = nil
        }
    }
}

/// Injects an event tagged with a different session ID into the active take's
/// bound `CaptureCallbacks` to verify foreign-session rejection.
private actor ForeignEventInjectingCapture: AudioCapturing {
    private let url = URL(fileURLWithPath: "/tmp/own-take-foreign.wav")
    private var activeSession: DictationSessionID?

    func startRecording() async throws -> URL { url }

    func startRecording(
        session: DictationSessionID,
        disposition: RecordingDisposition,
        callbacks: CaptureCallbacks
    ) async throws -> URL {
        disposition.register([url])
        activeSession = session
        let foreignSession = DictationSessionID()
        let foreignSamples = [Float](repeating: 0.1, count: 32_000)
        callbacks.liveSegmentSink?(foreignSession, .startSpeculative(samples: foreignSamples, baseOffset: 0))
        return url
    }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 2.4) }

    func freezeRecording(session: DictationSessionID, expectedURL: URL) async throws -> CapturedRecording {
        guard activeSession == session else { throw AudioCaptureError.notRecording }
        activeSession = nil
        let bSamples = [Float](repeating: -0.1, count: 32_000) + [Float](repeating: 0, count: 6_400)
        return CapturedRecording(
            url: url,
            duration: Double(bSamples.count) / 16_000,
            samples: bSamples,
            consumedSampleCount: 0
        )
    }

    func abortRecording() async {}
}

/// Two-take capture where Take 1's readable file waits behind `firstFileGate`
/// while Take 2 starts and runs normally.
private actor TwoTakeDelayedFileCapture: AudioCapturing {
    private let directory: URL
    private let firstFileGate: Gate
    private var starts = 0
    private var currentURL: URL?
    private let audible = [Float](repeating: 0.1, count: 32_000)

    init(directory: URL, firstFileGate: Gate) {
        self.directory = directory
        self.firstFileGate = firstFileGate
    }

    func startRecording() async throws -> URL {
        starts += 1
        let url = directory.appending(path: "take-\(starts).wav")
        _ = FileManager.default.createFile(atPath: url.path, contents: Data(count: 64_044))
        currentURL = url
        return url
    }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        (currentURL ?? directory.appending(path: "take.wav"), 2.0)
    }

    func freezeRecording(session: DictationSessionID, expectedURL: URL) async throws -> CapturedRecording {
        let isFirst = starts == 1
        let gate = firstFileGate
        let url = expectedURL
        let readableTask = Task<URL, Error> {
            if isFirst { await gate.pass() }
            return url
        }
        return CapturedRecording(
            url: url,
            duration: 2.0,
            samples: audible,
            readableTask: readableTask,
            durableTask: readableTask
        )
    }

    func abortRecording() async {}
}

private final class TrackingCleanerTake: VoiceCleanerTakeRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var cancels = 0
    private let cleanedText: String
    var isOwnerValid: Bool { true }
    var touchedRecognizer: Bool { false }
    var cancelCount: Int { lock.withLock { cancels } }

    init(cleanedText: String) { self.cleanedText = cleanedText }
    func hear(_ samples: [Float]) {}
    func stopLiveChecks() {}
    func takeIsOver(_ samples: [Float], isReadWhole: Bool) {}
    func finish(plainSamples: [Float], plainResult: ASRResult) async -> CleanedTakeReading? {
        guard cancelCount == 0 else { return nil }
        return CleanedTakeReading(
            result: ASRResult(
                text: cleanedText,
                words: [],
                audioDuration: 2.0,
                processingDuration: 0.005,
                usedSpeakerConditioning: true
            ),
            cleanedSamples: plainSamples
        )
    }
    func cancel() { lock.withLock { cancels += 1 } }
}

private final class OwnTakeNullCamera: LipCameraCapturing, @unchecked Sendable {
    func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? { nil }
    func cancelAll() {}
}

private final class GatedEyesProvider: TakeEncoderHintsProviding, @unchecked Sendable {
    let sessionID: DictationSessionID
    private let entered: Gate?
    private let release: Gate?
    private let onEnd: @Sendable () -> Void

    init(
        sessionID: DictationSessionID,
        entered: Gate?,
        release: Gate?,
        onEnd: @escaping @Sendable () -> Void
    ) {
        self.sessionID = sessionID
        self.entered = entered
        self.release = release
        self.onEnd = onEnd
    }

    func keyUp(at monotonicSeconds: Double) {}

    func hints(for stretch: TakeHintsStretch) async -> EncoderHints? {
        if let entered { await entered.open() }
        if let release { await release.pass() }
        return nil
    }

    func learningCapture() async -> EyesLearningCapture? { nil }
    func end() { onEnd() }
}

private final class ClockRecordingEyesProvider: TakeEncoderHintsProviding, @unchecked Sendable {
    let sessionID: DictationSessionID
    private let onAnchor: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var anchored = false

    init(sessionID: DictationSessionID, onAnchor: @escaping @Sendable (Double) -> Void) {
        self.sessionID = sessionID
        self.onAnchor = onAnchor
    }

    func noteAudioStart(at monotonicSeconds: Double) {
        let shouldReport: Bool = lock.withLock {
            guard !anchored else { return false }
            anchored = true
            return true
        }
        if shouldReport { onAnchor(monotonicSeconds) }
    }

    func keyUp(at monotonicSeconds: Double) {}
    func hints(for stretch: TakeHintsStretch) async -> EncoderHints? { nil }
    func learningCapture() async -> EyesLearningCapture? { nil }
    func end() {}
}

/// Models `MicrophoneCapture`'s pre-fix stale first-frame clock:
/// Take 1 records `firstBufferHostSeconds = 100.0` and leaves it set after stop
/// until Take 2's `startRecording` runs (where Take 2 records `110.0`).
private actor StaleClockCapture: AudioCapturing {
    private var starts = 0
    private var firstBufferHostSeconds: Double?
    private var hostTimeBySession: [DictationSessionID: Double] = [:]
    private var nextStartDelay: Duration = .zero
    private let url = URL(fileURLWithPath: "/tmp/own-take-clock.wav")

    func delayNextStart(by delay: Duration) { nextStartDelay = delay }

    func startRecording() async throws -> URL {
        try await startRecording(session: DictationSessionID())
    }

    func startRecording(session: DictationSessionID) async throws -> URL {
        let delay = nextStartDelay
        nextStartDelay = .zero
        if delay > .zero { try? await Task.sleep(for: delay) }
        starts += 1
        let t = starts == 1 ? 100.0 : 110.0
        firstBufferHostSeconds = t
        hostTimeBySession[session] = t
        return url
    }

    func waitForFirstFrame() async -> Bool {
        firstBufferHostSeconds != nil
    }

    func firstFrameHostTimeSeconds() async -> Double? {
        firstBufferHostSeconds
    }

    func firstFrame(for session: DictationSessionID) async -> FirstFrameArrival {
        if let host = hostTimeBySession[session] {
            return .arrived(hostTimeSeconds: host)
        }
        return .ended
    }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 2.0) }

    func freezeRecording(session: DictationSessionID, expectedURL: URL) async throws -> CapturedRecording {
        CapturedRecording(url: url, duration: 2.0, samples: [Float](repeating: 0.1, count: 32_000))
    }

    func abortRecording() async {}
}
