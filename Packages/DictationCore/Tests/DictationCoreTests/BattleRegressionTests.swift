import XCTest
@testable import DictationCore

/// Regression tests for concurrency, timeout, and file-lifecycle bugs found by
/// battle-testing `DictationController`.
@MainActor
final class BattleRegressionTests: XCTestCase {
    private let speechSamples = [Float](repeating: 0.2, count: 32_000)

    private func waitUntil(
        timeout: Duration = .seconds(60),
        _ predicate: () -> Bool
    ) async -> Bool {
        let end = ContinuousClock.now + timeout
        while !predicate(), ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return predicate()
    }

    // MARK: - SW-BUG-2: Unbounded Eyes awaits hang forever

    func testHungEyesHintsDoesNotHangControllerForever() async throws {
        let capture = BattleRegCapture(samples: speechSamples)
        let inserter = BattleRegInserter()
        let overlay = FakeOverlay()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                ASRResult(
                    text: "the quick report for this day is that we have one",
                    words: [
                        ASRResult.Word(text: "the", start: 0, end: 0.2),
                        ASRResult.Word(text: "quick", start: 0.2, end: 0.4),
                        ASRResult.Word(text: "report", start: 0.4, end: 0.6),
                    ],
                    audioDuration: 2.0,
                    processingDuration: 0.01,
                    usedSpeakerConditioning: true
                )
            },
            inserter: inserter,
            overlay: overlay,
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(allowPressReturnCommand: true) }
        )
        controller.voiceCleaner = { VoiceCleanerSource { StubCleanerTake(cleanedText: nil) } }
        controller.encoderHints = {
            let cfg = EyesHintsPolicy.Configuration(
                isSwitchOn: true,
                isPlatformSupported: true,
                modelHasEncoderHints: true,
                modelHintDimension: 8,
                eyesModelPath: "/tmp/stub.eyes",
                isEyesModelFilePresent: true,
                keyUpWaitLimit: .milliseconds(10)
            )
            return EyesTakeSource(
                config: cfg,
                camera: NullLipCamera(),
                makeLiveEngine: { nil },
                customTake: { sid in HungEyesProvider(sessionID: sid, hangHints: true, hangLearning: false) },
                isEnglish: { _ in true }
            )
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let listening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(listening)
        controller.stop()

        let settled = await waitUntil(timeout: .seconds(20)) { controller.state == .idle }
        XCTAssertTrue(settled, "Hung Eyes hints provider must not wedge DictationController in .transcribing")
        let inserted = await inserter.texts
        XCTAssertEqual(inserted, ["The quick report for this day is that we have one"])
    }

    func testHungEyesMouthMatchAndLearningCaptureDoNotHangForever() async throws {
        let capture = BattleRegCapture(samples: speechSamples)
        let inserter = BattleRegInserter()
        let overlay = FakeOverlay()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                ASRResult(
                    text: "ship it friday",
                    words: [ASRResult.Word(text: "ship", start: 0, end: 0.5)],
                    audioDuration: 2.0,
                    processingDuration: 0.01,
                    usedSpeakerConditioning: true
                )
            },
            inserter: inserter,
            overlay: overlay,
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(allowPressReturnCommand: true) }
        )
        controller.onTakeLandedForLearning = { _ in }
        controller.voiceCleaner = {
            VoiceCleanerSource {
                StubCleanerTake(cleanedText: "", withLipsDoor: true)
            }
        }
        controller.encoderHints = {
            let cfg = EyesHintsPolicy.Configuration(
                isSwitchOn: true,
                isPlatformSupported: true,
                modelHasEncoderHints: true,
                modelHintDimension: 8,
                eyesModelPath: "/tmp/stub.eyes",
                isEyesModelFilePresent: true,
                keyUpWaitLimit: .milliseconds(10)
            )
            return EyesTakeSource(
                config: cfg,
                camera: NullLipCamera(),
                makeLiveEngine: { nil },
                customTake: { sid in HungEyesProvider(sessionID: sid, hangHints: false, hangLearning: true) },
                isEnglish: { _ in true },
                mouthMatch: { _, _ in
                    try? await Task.sleep(for: .seconds(60))
                    return 0
                }
            )
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let listening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(listening)
        let release = ContinuousClock.now - (VoiceCleanerSource.postKeyUpLimit - VoiceCleanerSource.timeToInsert - .milliseconds(30))
        controller.stop(releasedAt: release)

        let settled = await waitUntil(timeout: .seconds(20)) { controller.state == .idle }
        XCTAssertTrue(settled, "Hung Eyes learningCapture/mouthMatch must not wedge DictationController")
    }

    // MARK: - SW-BUG-3: Late failed wordless locked take vanishes silently & leaks on Delete All

    func testLateFailedWordlessLockedTakeEmitsNoticeAndDeletesOnDeleteAll() async throws {
        let tracker = DisposedTracker()
        let readableGate = Gate()
        let capture = BattleRegCapture(
            samples: speechSamples,
            readableGate: readableGate,
            disposer: tracker.disposer
        )
        let inserter = BattleRegInserter()
        let overlay = FakeOverlay()
        var notices: [DictationNotice] = []
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                ASRResult(
                    text: "", words: [], audioDuration: 2.0, processingDuration: 0.01,
                    usedSpeakerConditioning: true
                )
            },
            inserter: inserter,
            overlay: overlay,
            sounds: FakeSounds(),
            disposer: tracker.disposer,
            recoveryForegroundGrace: .milliseconds(15)
        )
        controller.onNotice = { notices.append($0) }
        controller.onTakeFinished = { _, _, _, _, _ in false } // Full disk!

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let listening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(listening)
        controller.stop()
        let idle = await waitUntil { controller.state == .idle }
        XCTAssertTrue(idle)

        // File arrives AFTER foreground grace, and History rejects it (disk full).
        await readableGate.open()
        let gotNotice = await waitUntil { !notices.isEmpty }
        XCTAssertTrue(gotNotice, "Late wordless Voice-Locked take rejected by History must emit a visible notice")
        XCTAssertEqual(notices.last?.wordsDidNotLand, true)

        // Clicking Delete All must delete the stranded recording.
        controller.deleteTakesLeftForRecovery()
        let deleted = await waitUntil { tracker.contains(capture.url) }
        XCTAssertTrue(deleted, "Delete All must delete wordless take rejected by History")
    }

    func testLateWordlessTakeIsReportedWhileTheNextOneListens() async throws {
        let file = Gate(), overlay = FakeOverlay()
        let controller = DictationController(
            capture: BattleRegCapture(samples: speechSamples, readableGate: file),
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in ASRResult(text: "", audioDuration: 2, processingDuration: 0.01) },
            inserter: BattleRegInserter(), overlay: overlay, sounds: FakeSounds(),
            recoveryForegroundGrace: .milliseconds(10)
        )
        var archived = false
        controller.onFinishedTake = { archived = $0.isLate; return true }
        func begin() async {
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            let listening = await waitUntil { controller.state == .listening }
            XCTAssertTrue(listening)
        }
        await begin()
        controller.stop()
        let idle = await waitUntil { controller.state == .idle }
        XCTAssertTrue(idle)
        await begin()
        await file.open()
        let kept = await waitUntil { archived }
        XCTAssertTrue(kept)
        XCTAssertEqual(controller.state, .listening)
        let before = await overlay.dismissCount
        controller.cancel()
        let done = await waitUntil { controller.state == .idle }
        XCTAssertTrue(done)
        let end = ContinuousClock.now + .seconds(5)
        while await overlay.dismissCount == before, ContinuousClock.now < end { await Task.yield() }
        let shown = await overlay.notices
        XCTAssertEqual(shown.map(\.topic), [.nothingRecognized])
        XCTAssertEqual(shown.map(\.isOfEarlierTake), [true])
    }

    // MARK: - SW-BUG-4: Delete All misses late rebuild after preserveForRetry or readableFile timeout

    func testDeleteAllDeletesLateRebuiltFileAfterPreserveTimeout() async throws {
        let tracker = DisposedTracker()
        let neverReadable = Gate()
        let materializeGate = Gate()
        let capture = BattleRegCapture(
            samples: speechSamples,
            readableGate: neverReadable,
            materializeGate: materializeGate,
            disposer: tracker.disposer
        )
        let overlay = FakeOverlay()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in throw CancellationError() },
            inserter: BattleRegInserter(),
            overlay: overlay,
            sounds: FakeSounds(),
            disposer: tracker.disposer,
            recordingReadableDeadline: .milliseconds(25),
            recordingPreserveDeadline: .milliseconds(25),
            recoveryForegroundGrace: .milliseconds(10)
        )

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let listening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(listening)
        controller.preserveActiveRecording(reason: "Mic disconnected")
        let idle = await waitUntil { controller.state == .idle }
        XCTAssertTrue(idle)

        // Wait until preserveForRetry's recoverySourceURL has timed out on both readable and materialize.
        try await Task.sleep(for: .milliseconds(90))
        controller.deleteTakesLeftForRecovery()

        // Now the slow/deaf materialize finishes AFTER Delete All.
        await materializeGate.open()
        let rebuiltDeleted = await waitUntil {
            capture.disposition.state == .deleteRequested && tracker.contains(capture.rebuiltURL)
        }
        XCTAssertTrue(rebuiltDeleted, "Late-rebuilt file after preserveForRetry timeout must be deleted by Delete All")
    }

    func testDeleteAllDeletesFileAfterReadableFileTimeout() async throws {
        let tracker = DisposedTracker()
        let neverReadable = Gate()
        let capture = BattleRegCapture(
            samples: nil, // file-backed long take
            readableGate: neverReadable,
            disposer: tracker.disposer
        )
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "never", audioDuration: 2, processingDuration: 0) },
            transcribeSamples: nil,
            inserter: BattleRegInserter(),
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            disposer: tracker.disposer,
            recordingReadableDeadline: .milliseconds(25)
        )

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let listening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(listening)
        controller.stop()
        let idle = await waitUntil { controller.state == .idle }
        XCTAssertTrue(idle)

        controller.deleteTakesLeftForRecovery()
        let deleted = await waitUntil {
            capture.disposition.state == .deleteRequested && tracker.contains(capture.url)
        }
        XCTAssertTrue(deleted, "Delete All must delete file left behind by .readableFile timeout")
    }

    // MARK: - SW-BUG-5: Dispositions use controller's injected disposer

    func testPrimaryAndNextTakeDispositionsUseInjectedDisposer() async throws {
        let tracker = DisposedTracker()
        let capture = DispositionCapturingStub()
        let asrGate = Gate()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in
                await asrGate.pass()
                return ASRResult(text: "first", audioDuration: 2, processingDuration: 0.01)
            },
            inserter: BattleRegInserter(),
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            disposer: tracker.disposer
        )

        // 1. Primary take cancelled -> its registered file must go to injected disposer.
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let listening1 = await waitUntil { controller.state == .listening }
        XCTAssertTrue(listening1)
        let url1 = capture.lastURL!
        controller.cancel()
        let deleted1 = await waitUntil { tracker.contains(url1) }
        XCTAssertTrue(deleted1, "Primary take RecordingDisposition must route deletes through controller's disposer")

        // 2. Next take cancelled while Take 1 is transcribing -> must also route through injected disposer.
        let idle1 = await waitUntil { controller.state == .idle }
        XCTAssertTrue(idle1)
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let listening2 = await waitUntil { controller.state == .listening }
        XCTAssertTrue(listening2)
        controller.stop()
        let transcribing = await waitUntil { controller.state == .transcribing }
        XCTAssertTrue(transcribing)

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let started3 = await waitUntil { capture.startCountSync == 3 }
        XCTAssertTrue(started3)
        let url3 = capture.lastURL!
        controller.cancel()
        let deleted3 = await waitUntil { tracker.contains(url3) }
        XCTAssertTrue(deleted3, "NextTake RecordingDisposition must route deletes through controller's disposer")

        await asrGate.open()
        _ = await waitUntil { controller.state == .idle }
    }

    // MARK: - SW-BUG-6: Queued NextTake during .inserting must not be dropped on Return failure

    func testNextTakeDuringInsertingIsNotDroppedWhenPressReturnFails() async throws {
        let capture = MultiTakeCapture()
        let returnGate = Gate()
        let inserter = FailingReturnInserter(returnGate: returnGate)
        let overlay = FakeOverlay()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in
                let n = capture.callCount
                return n == 1
                    ? ASRResult(text: "First take. Send it.", audioDuration: 2, processingDuration: 0.01)
                    : ASRResult(text: "Second take.", audioDuration: 2, processingDuration: 0.01)
            },
            inserter: inserter,
            overlay: overlay,
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(allowPressReturnCommand: true) }
        )

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let listening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(listening)
        controller.stop()

        // Wait until Take 1's text is inserted and pressReturn is in flight.
        let inReturn = await waitUntil { inserter.inPressReturnSync }
        XCTAssertTrue(inReturn)
        XCTAssertEqual(controller.state, .inserting)

        // User starts Take 2 during .inserting; Take 1's pressReturn immediately fails (< 20ms).
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await returnGate.open()

        // Take 2 must NOT be silently dropped: it must open the mic and transition to .listening.
        let secondListening = await waitUntil {
            capture.startCountSync == 2 && controller.state == .listening
        }
        XCTAssertTrue(secondListening, "Take 2 begun during .inserting must not be forgotten when Take 1's pressReturn fails")

        controller.stop()
        let done = await waitUntil { controller.state == .idle }
        XCTAssertTrue(done)
        let texts = inserter.inserted
        XCTAssertEqual(texts.count, 2, "Both Take 1 and Take 2 must insert their words")
    }

    // MARK: - SW-BUG-7: Overlapping take ending via notice after inserting must dismiss previous overlay

    func testOverlappingTakeTimingOutAfterInsertingDismissesPreviousOverlay() async throws {
        let capture = SlowSecondStartCapture()
        let inserter = BattleRegInserter()
        let overlay = StateTrackingOverlay()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "first take", audioDuration: 2, processingDuration: 0.01) },
            inserter: inserter,
            overlay: overlay,
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() },
            preparingStopDeadline: .milliseconds(20),
            microphoneStartDeadline: .milliseconds(30)
        )

        var startedSecond = false
        controller.onStateChange = { state in
            if state == .inserting, !startedSecond {
                startedSecond = true
                // Press key for Take 2 synchronously as Take 1 enters .inserting
                controller.begin(handsFree: true, isEnabled: true, isModelReady: true)
            }
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let listening = await waitUntil { controller.state == .listening }
        XCTAssertTrue(listening)
        controller.stop()

        // Wait for Take 1 to finish inserting and Take 2 to hit microphoneStartDeadline timeout
        let settled = await waitUntil {
            startedSecond && controller.state == .idle && !controller.isTakeWaiting
        }
        XCTAssertTrue(settled)
        // Let overlay dispatcher drain
        let dismissed = await waitUntil { overlay.isDismissed }
        XCTAssertTrue(
            dismissed,
            "Overlay must be dismissed after overlapping Take 2 ends via notice (stuck in \(String(describing: overlay.visibleState)))"
        )
    }
}

// MARK: - Local test doubles

private final class DisposedTracker: @unchecked Sendable {
    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var urls: Set<URL> = []
    }
    private let store = Store()
    let disposer: RecordingFileDisposer

    init() {
        let s = store
        disposer = RecordingFileDisposer(
            remove: { url in s.lock.withLock { _ = s.urls.insert(url) } },
            exists: { _ in false },
            intentPersistence: { $0 }
        )
    }

    func contains(_ url: URL) -> Bool { store.lock.withLock { store.urls.contains(url) } }
}

private final class BattleRegCapture: AudioCapturing, @unchecked Sendable {
    let url = URL(fileURLWithPath: "/tmp/battle-reg-take.wav")
    let rebuiltURL = URL(fileURLWithPath: "/tmp/battle-reg-rebuilt.wav")
    let disposition: RecordingDisposition
    private let samples: [Float]?
    private let readableGate: Gate?
    private let materializeGate: Gate?

    init(
        samples: [Float]?,
        readableGate: Gate? = nil,
        materializeGate: Gate? = nil,
        disposer: RecordingFileDisposer = .shared
    ) {
        self.samples = samples
        self.readableGate = readableGate
        self.materializeGate = materializeGate
        disposition = RecordingDisposition(dispose: { disposer.submit($0) })
        disposition.register([url])
    }

    func startRecording() async throws -> URL { url }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 2.0) }
    func abortRecording() async {}

    func freezeRecording() async throws -> CapturedRecording {
        let u = url
        let rGate = readableGate
        let mGate = materializeGate
        let disp = disposition
        let rebuilt = rebuiltURL
        let readableTask = Task<URL, Error> {
            if let rGate { await rGate.pass() }
            return u
        }
        return CapturedRecording(
            url: u,
            duration: 2.0,
            samples: samples,
            disposition: disp,
            readableTask: readableTask,
            durableTask: readableTask,
            materializeRecovery: {
                if let mGate { await mGate.pass() }
                disp.register([rebuilt])
                return rebuilt
            }
        )
    }
}

private actor BattleRegInserter: TextInserting {
    private(set) var texts: [String] = []
    func insert(_ text: String, into target: TargetApplication?) async throws { texts.append(text) }
    func pressReturn() async throws {}
    nonisolated func frontmostApplication() -> TargetApplication? { nil }
}

private final class StubCleanerTake: VoiceCleanerTakeRunning, @unchecked Sendable {
    private let cleanedText: String?
    private let withLipsDoor: Bool
    var isOwnerValid: Bool { true }
    var touchedRecognizer: Bool { false }
    init(cleanedText: String?, withLipsDoor: Bool = false) {
        self.cleanedText = cleanedText
        self.withLipsDoor = withLipsDoor
    }
    func hear(_ samples: [Float]) {}
    func stopLiveChecks() {}
    func takeIsOver(_ samples: [Float], isReadWhole: Bool) {}
    func finish(plainSamples: [Float], plainResult: ASRResult) async -> CleanedTakeReading? {
        guard let cleanedText else { return nil }
        return CleanedTakeReading(
            result: ASRResult(text: cleanedText, words: [], audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true),
            cleanedSamples: plainSamples,
            lips: withLipsDoor ? CleanedTakeReading.Lips(door: 0.15) : nil
        )
    }
    func cancel() {}
}

private final class NullLipCamera: LipCameraCapturing, @unchecked Sendable {
    func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? { nil }
    func cancelAll() {}
}

private final class HungEyesProvider: TakeEncoderHintsProviding, @unchecked Sendable {
    let sessionID: DictationSessionID
    private let hangHints: Bool
    private let hangLearning: Bool
    init(sessionID: DictationSessionID, hangHints: Bool, hangLearning: Bool) {
        self.sessionID = sessionID
        self.hangHints = hangHints
        self.hangLearning = hangLearning
    }
    func keyUp(at monotonicSeconds: Double) {}
    func hints(for stretch: TakeHintsStretch) async -> EncoderHints? {
        if hangHints {
            try? await Task.sleep(for: .seconds(60))
            return nil
        }
        return EncoderHints(takeID: sessionID, dimension: 8, values: [Float](repeating: 0.5, count: 64), stepCount: 8, isFinal: true)
    }
    func learningCapture() async -> EyesLearningCapture? {
        if hangLearning {
            try? await Task.sleep(for: .seconds(60))
        }
        return EyesLearningCapture(
            cameraUID: "cam-0", halfInputs: [], halfInputDimension: 0, totalSteps: 0,
            baseStep: 0, audioStepShift: 0, stepSeenMask: [], audioStartTime: 0, syncFrames: []
        )
    }
    func end() {}
}

private final class DispositionCapturingStub: AudioCapturing, @unchecked Sendable {
    private let lock = NSLock()
    private var starts = 0
    private var latestURL: URL?
    var startCountSync: Int { lock.withLock { starts } }
    var lastURL: URL? { lock.withLock { latestURL } }

    func startRecording() async throws -> URL {
        try await startRecording(session: DictationSessionID(), disposition: RecordingDisposition())
    }

    func startRecording(session: DictationSessionID, disposition: RecordingDisposition) async throws -> URL {
        let url: URL = lock.withLock {
            starts += 1
            let u = URL(fileURLWithPath: "/tmp/battle-disp-\(starts).wav")
            latestURL = u
            return u
        }
        disposition.register([url])
        return url
    }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        (lastURL ?? URL(fileURLWithPath: "/tmp/battle-disp.wav"), 2.0)
    }

    func abortRecording() async {}
}

private final class MultiTakeCapture: AudioCapturing, @unchecked Sendable {
    private let lock = NSLock()
    private var starts = 0
    private var calls = 0
    var startCountSync: Int { lock.withLock { starts } }
    var callCount: Int { lock.withLock { calls += 1; return calls } }

    func startRecording() async throws -> URL {
        let n = lock.withLock { () -> Int in starts += 1; return starts }
        return URL(fileURLWithPath: "/tmp/battle-multi-\(n).wav")
    }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        (URL(fileURLWithPath: "/tmp/battle-multi.wav"), 2.0)
    }
    func abortRecording() async {}
}

private final class FailingReturnInserter: TextInserting, @unchecked Sendable {
    private let returnGate: Gate
    private let lock = NSLock()
    private var inReturn = false
    private var insertedList: [String] = []
    var inPressReturnSync: Bool { lock.withLock { inReturn } }
    var inserted: [String] { lock.withLock { insertedList } }

    init(returnGate: Gate) { self.returnGate = returnGate }

    func insert(_ text: String, into target: TargetApplication?) async throws {
        lock.withLock { insertedList.append(text) }
    }

    func pressReturn() async throws {
        lock.withLock { inReturn = true }
        await returnGate.pass()
        throw TextInsertionError.modifiersStillHeld
    }

    func frontmostApplication() -> TargetApplication? { nil }
}

private final class SlowSecondStartCapture: AudioCapturing, @unchecked Sendable {
    private let lock = NSLock()
    private var starts = 0

    func startRecording() async throws -> URL {
        let n = lock.withLock { () -> Int in starts += 1; return starts }
        if n >= 2 {
            try? await Task.sleep(for: .milliseconds(120))
        }
        return URL(fileURLWithPath: "/tmp/battle-slow2-\(n).wav")
    }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        (URL(fileURLWithPath: "/tmp/battle-slow2-1.wav"), 2.0)
    }

    func abortRecording() async {}
}

private final class StateTrackingOverlay: OverlayPresenting, @unchecked Sendable {
    private let lock = NSLock()
    private var dismissed = true
    private var state: DictationState?
    var isDismissed: Bool { lock.withLock { dismissed } }
    var visibleState: DictationState? { lock.withLock { state } }

    func present(_ state: DictationState, elapsed: TimeInterval) async {
        lock.withLock { self.state = state; dismissed = false }
    }
    func dismiss() async {
        lock.withLock { self.state = nil; dismissed = true }
    }
    func presentNotice(_ notice: DictationNotice) async {}
}

extension BattleRegressionTests {
    func testDeleteAllWhileStoppingOrAfterInterruptionReachesTheWriter() async throws {
        for stage in [StalledCapture.Stage.freeze, .readable, .interrupted] {
            let capture = StalledCapture(stage: stage)
            let controller = DictationController(
                capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
                inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
                captureFreezeDeadline: .milliseconds(100), recordingReadableDeadline: .milliseconds(100)
            )
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            let listening = await waitUntil { controller.state == .listening }
            XCTAssertTrue(listening)
            let file = try XCTUnwrap(capture.file.get())
            if stage == .interrupted {
                controller.interrupt(reason: "Disconnected")
                let idle = await waitUntil { controller.state == .idle }
                XCTAssertTrue(idle)
                XCTAssertEqual(file.state, .keepInBackground)
            } else {
                controller.stop()
            }
            controller.deleteTakesLeftForRecovery()
            let settled = await waitUntil { controller.state == .idle && !controller.isDeletingRecovery }
            XCTAssertTrue(settled)
            XCTAssertEqual(file.state, .deleteRequested, "\(stage)")
            XCTAssertFalse(controller.hasTakesLeftForRecovery)
            await capture.gate.open()
        }
    }
}

private struct StalledCapture: AudioCapturing {
    enum Stage { case freeze, readable, interrupted }
    let stage: Stage
    let gate = Gate()
    let file = MeasurementBox<RecordingDisposition>()
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".wav")

    func startRecording() async throws -> URL { url }
    func startRecording(session: DictationSessionID, disposition: RecordingDisposition) async throws -> URL {
        file.set(disposition)
        disposition.register([url])
        return url
    }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 2) }
    func abortRecording() async {}
    func containRecording(session: DictationSessionID, expectedURL: URL?) async { await gate.pass() }
    func freezeRecording() async throws -> CapturedRecording {
        if stage == .freeze { await gate.pass() }
        let writer = Task<URL, Error> { await gate.pass(); return url }
        return CapturedRecording(
            url: url, duration: 2, samples: nil, disposition: try XCTUnwrap(file.get()),
            readableTask: writer, durableTask: writer
        )
    }
}

extension BattleRegressionTests {
    func testLateRebuildStaysOnlyAsTheLastCopy() async throws {
        enum Outcome { case saved, deleted, failed }
        for outcome in [Outcome.saved, .deleted, .failed] {
            let tracker = DisposedTracker()
            let raw = Gate(), rebuild = Gate()
            let capture = BattleRegCapture(
                samples: speechSamples, readableGate: raw, materializeGate: rebuild, disposer: tracker.disposer
            )
            let inserter = FakeInserter()
            if outcome == .failed { await inserter.setError(.accessibilityPermissionDenied) }
            let controller = DictationController(
                capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
                transcribeSamples: { _ in ASRResult(text: "Bring the lantern.", audioDuration: 2, processingDuration: 0) },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), disposer: tracker.disposer,
                recordingReadableDeadline: .milliseconds(50), recordingPreserveDeadline: .milliseconds(50)
            )
            var archiving = false
            var copies = 0
            controller.onFinishedTake = { take in
                if outcome != .deleted { XCTAssertFalse(take.hasWholeAudio) }
                copies += 1
                return outcome != .failed
            }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            let listening = await waitUntil { controller.state == .listening }
            XCTAssertTrue(listening)
            controller.historyEndsWithApp = { archiving = true; return false }
            controller.stop()
            if outcome == .deleted {
                let waiting = await waitUntil { archiving }
                XCTAssertTrue(waiting)
                controller.deleteTakesLeftForRecovery()
            }
            let idle = await waitUntil { controller.state == .idle }
            XCTAssertTrue(idle)
            XCTAssertEqual(copies, 1)
            await raw.open()
            await rebuild.open()
            let done = await waitUntil { !controller.hasUnfinishedTakes }
            XCTAssertTrue(done)
            await tracker.disposer.waitUntilIdle()
            XCTAssertTrue(capture.disposition.owns(capture.rebuiltURL))
            XCTAssertEqual(tracker.contains(capture.rebuiltURL), outcome != .failed)
        }
    }
}
