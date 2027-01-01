import XCTest
@testable import DictationCore

/// One sender, one waiter. Finishing before the waiter arrives also works.
private struct LipSignal: Sendable {
    private let pair = AsyncStream.makeStream(of: Void.self)

    func send() { pair.continuation.finish() }
    func wait() async { for await _ in pair.stream {} }
}

/// Independent of both host speed and the capture timestamps. A watchdog
/// which starts after advance() still observes the same absolute deadline.
private final class ManualLipClock: LipDeadlineClock, @unchecked Sendable {
    typealias Instant = ContinuousClock.Instant
    let minimumResolution: Duration = .nanoseconds(1)
    private let lock = NSLock()
    private var fired: [Instant] = []
    var expiredDeadlines: [Instant] { lock.withLock { fired } }

    private var instant = ContinuousClock.now
    private var nextRead: Instant?
    private var sleepers: [UUID: (deadline: Instant, signal: LipSignal)] = [:]

    var now: Instant {
        lock.withLock {
            if let nextRead {
                instant = nextRead
                self.nextRead = nil
            }
            return instant
        }
    }

    /// The answer wins the race. Time passes before the recipient checks
    /// the clock, without first giving the watchdog a turn.
    func delayPickup(by duration: Duration) {
        lock.withLock { nextRead = instant.advanced(by: duration) }
    }

    func advance(by duration: Duration) {
        let due = lock.withLock {
            instant = instant.advanced(by: duration)
            return sleepers.values.filter { $0.deadline <= instant }.map { $0.signal }
        }
        for signal in due { signal.send() }
    }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let id = UUID()
        let signal = LipSignal()
        let waiting = lock.withLock {
            guard instant < deadline else { return false }
            sleepers[id] = (deadline, signal)
            return true
        }
        if waiting {
            // AsyncStream also ends on task cancellation.
            await signal.wait()
            _ = lock.withLock { sleepers.removeValue(forKey: id) }
        }
        try Task.checkCancellation()
        lock.withLock { fired.append(deadline) }
    }
}

private extension LipReadingSource {
    func withClock(_ clock: any LipDeadlineClock) -> Self {
        var source = self
        source.deadlineClock = clock
        return source
    }
}

/// End-to-end `DictationController` and `LipReadingCoordinator` tests with a
/// made-up camera and made-up reader (REVIEW-1 #5, #6, #7, #8, #9, #10).
///
/// Proves the rule above all: in every failure today's text comes out byte for
/// byte, pasted once, and not later than one second after today.
@MainActor
final class LipReadingControllerTests: XCTestCase {
    private let sampleRate = 16_000

    // MARK: - Deterministic Audio & Clock Helpers

    private final class ManualClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Double = 100.0

        var now: Double { lock.withLock { current } }
        func advance(by seconds: Double) { lock.withLock { current += seconds } }
    }

    private struct NoiseGen {
        private var state: UInt64 = 0x517C_C1B7_2722_0A95
        mutating func next() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(Double(state >> 11) / Double(1 << 53) * 2.0 - 1.0)
        }
    }

    private func makeAudio(seconds: Double, loudRoom: Bool, whisper: Bool = false) -> [Float] {
        let count = Int(seconds * Double(sampleRate))
        var out = [Float](repeating: 0, count: count)
        var rng = NoiseGen()
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            let phase = t.truncatingRemainder(dividingBy: 0.40)
            var s: Float = 0
            if phase < 0.25 {
                let env = Float(sin(Double.pi * phase / 0.25))
                if whisper {
                    s = 0.35 * env * rng.next()
                } else {
                    let h = 0.50 * sin(2 * Double.pi * 140 * t)
                        + 0.30 * sin(2 * Double.pi * 280 * t)
                        + 0.20 * sin(2 * Double.pi * 420 * t)
                    s = 0.45 * env * Float(h)
                }
            }
            if loudRoom {
                s += 0.25 * rng.next()
            } else {
                s += 0.0005 * rng.next()
            }
            out[i] = s
        }
        return out
    }

    // MARK: - Made-up Camera, Made-up Reader, and Made-up Audio Capture

    private actor ScriptedAudioCapture: AudioCapturing {
        private var duration: TimeInterval
        private var samples: [Float]
        private(set) var startCount = 0
        /// The paces that takes were asked to be looked at, one for each take.
        private(set) var looks: [LiveLooks.Parameters?] = []
        private var liveSink: (@Sendable (LiveSegmentEvent) -> Void)?
        private let file = URL(fileURLWithPath: "/tmp/lip-reading-controller-test.wav")

        init(duration: TimeInterval, samples: [Float]) {
            self.duration = duration
            self.samples = samples
        }

        func setTake(duration: TimeInterval, samples: [Float]) {
            self.duration = duration
            self.samples = samples
        }

        func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) { liveSink = sink }
        func setLiveLooks(_ looks: LiveLooks.Parameters?) { self.looks.append(looks) }
        nonisolated func setPaused(_ paused: Bool) -> Bool { true }
        /// The person has said this so far.
        func hear(_ samples: [Float]) { liveSink?(.look(samples: samples, baseOffset: 0)) }

        func startRecording() async throws -> URL {
            startCount += 1
            return file
        }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, duration) }
        func takeBufferedSamples() async -> [Float]? { samples }
        func freezeRecording() async throws -> CapturedRecording {
            CapturedRecording(url: file, duration: duration, samples: samples)
        }
        func abortRecording() async {}
    }

    private final class ScriptedLipCamera: LipCameraCapturing, @unchecked Sendable {
        enum Mode: Sendable {
            case noPermission
            case failedStart
            case noFace
            case normal(delaySeconds: Double, durationSeconds: Double)
            /// Never answers when the key comes up, until it is cancelled.
            case stuck
        }

        private final class Take: LipCameraTake, @unchecked Sendable {
            let sessionID: DictationSessionID
            let cuts: AsyncStream<LipCutFrame>
            private let continuation: AsyncStream<LipCutFrame>.Continuation
            private let wasCancelled = Gate()
            private weak var owner: ScriptedLipCamera?

            init(sessionID: DictationSessionID, owner: ScriptedLipCamera) {
                self.sessionID = sessionID
                self.owner = owner
                let (stream, cont) = AsyncStream.makeStream(of: LipCutFrame.self)
                self.cuts = stream
                self.continuation = cont
            }

            func yieldCut(_ cut: LipCutFrame) {
                continuation.yield(cut)
            }

            func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
                if owner?.isStuck == true { await wasCancelled.pass() }
                continuation.finish()
                return owner?.finishTake(session: sessionID, endTimestamp: audioEndTimestamp) ?? .empty
            }

            func cancel() async {
                continuation.finish()
                owner?.cancelTake(session: sessionID)
                await wasCancelled.open()
            }
        }

        private let lock = NSLock()
        private var mode: Mode
        private var activeSession: DictationSessionID?
        private var activeStart: Double = 0
        private var _startCount = 0
        private var _finishCount = 0
        private var _cancelCount = 0
        private var _cancelAllCount = 0

        init(mode: Mode) { self.mode = mode }

        func setMode(_ mode: Mode) { lock.withLock { self.mode = mode } }

        var startCount: Int { lock.withLock { _startCount } }
        var finishCount: Int { lock.withLock { _finishCount } }
        var cancelCount: Int { lock.withLock { _cancelCount } }
        var cancelAllCount: Int { lock.withLock { _cancelAllCount } }
        var isActive: Bool { lock.withLock { activeSession != nil } }
        var isStuck: Bool { lock.withLock { if case .stuck = mode { true } else { false } } }
        var activeSessionID: DictationSessionID? { lock.withLock { activeSession } }

        func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
            let currentMode: Mode = lock.withLock {
                _startCount += 1
                if case .noPermission = mode { return mode }
                activeSession = session
                activeStart = audioStartTimestamp
                return mode
            }
            if case .noPermission = currentMode { return nil }
            let take = Take(sessionID: session, owner: self)
            if case let .normal(delaySeconds, _) = currentMode {
                // One live cut, so that a test sees whether the reader is given it.
                take.yieldCut(LipCutFrame(
                    timestampSeconds: audioStartTimestamp + delaySeconds,
                    lip: [UInt8](repeating: 7, count: LipCutFrame.pixelsPerCrop),
                    face: [UInt8](repeating: 7, count: LipCutFrame.pixelsPerCrop),
                    faceSeen: true
                ))
            }
            return take
        }

        fileprivate func finishTake(session: DictationSessionID, endTimestamp: Double) -> LipCutTakeSnapshot {
            let (isCurrent, startTimestamp, currentMode): (Bool, Double, Mode) = lock.withLock {
                _finishCount += 1
                guard activeSession == session else {
                    return (false, 0, mode)
                }
                let start = activeStart
                activeSession = nil
                return (true, start, mode)
            }
            guard isCurrent else { return .empty }
            let cuts: [LipCutFrame]
            switch currentMode {
            case .failedStart:
                return .empty
            case .noPermission, .stuck:
                cuts = []
            case .noFace:
                cuts = (0..<25).map { LipCutFrame.unseen(at: startTimestamp + Double($0) / 25.0) }
            case let .normal(delaySeconds, durationSeconds):
                var out: [LipCutFrame] = []
                let span = max(durationSeconds, max(0, endTimestamp - startTimestamp))
                var idx = 0
                while true {
                    let t = startTimestamp + delaySeconds + Double(idx) / 25.0
                    if t >= startTimestamp + span - 1e-9 { break }
                    let marker = UInt8(((idx + 1) % 200) + 1)
                    out.append(LipCutFrame(
                        timestampSeconds: t,
                        lip: [UInt8](repeating: marker, count: LipCutFrame.pixelsPerCrop),
                        face: [UInt8](repeating: marker, count: LipCutFrame.pixelsPerCrop),
                        faceSeen: true
                    ))
                    idx += 1
                }
                cuts = out
            }
            return LipCutTakeSnapshot(
                cameraUID: "fake-cam",
                audioStartTimestamp: startTimestamp,
                audioEndTimestamp: endTimestamp,
                cuts: cuts
            )
        }

        fileprivate func cancelTake(session: DictationSessionID) {
            lock.withLock {
                _cancelCount += 1
                if activeSession == session {
                    activeSession = nil
                }
            }
        }

        func cancelAll() {
            lock.withLock {
                _cancelAllCount += 1
                activeSession = nil
            }
        }
    }

    private struct FakeReaderError: Error {}

    private final class ScriptedLipJoiner: LipPieceJoining, @unchecked Sendable {
        enum Behavior: Sendable {
            case rewrite(from: String, to: String)
            case fixed(String)
            case cancellationDeaf(Duration, clock: ManualLipClock, entered: LipSignal)
            case throwError
            case returnNil
            case gated(Gate, replacement: String)
            case delayedPickup(Duration, clock: ManualLipClock)
        }

        private let lock = NSLock()
        private var ready: Bool
        private var behavior: Behavior
        private var _requests: [LipPieceJoinRequest] = []
        private var _isReadyCalls = 0
        private var _beginTakeCalls = 0
        private var _feedCutCalls = 0
        private var _gridStarts: [Double] = []
        private var _cancelledSessions: [DictationSessionID] = []
        private var _stalledSession: DictationSessionID?
        let cancelledWhileStalled = LipSignal()
        private let cancelTakes: Duration

        init(
            ready: Bool = true, behavior: Behavior = .rewrite(from: "bat", to: "cat"), cancelTakes: Duration = .zero
        ) {
            self.ready = ready
            self.behavior = behavior
            self.cancelTakes = cancelTakes
        }

        var isReady: Bool {
            lock.withLock {
                _isReadyCalls += 1
                return ready
            }
        }
        var isReadyCalls: Int { lock.withLock { _isReadyCalls } }
        var beginTakeCalls: Int { lock.withLock { _beginTakeCalls } }
        var feedCutCalls: Int { lock.withLock { _feedCutCalls } }
        var gridStarts: [Double] { lock.withLock { _gridStarts } }
        var requests: [LipPieceJoinRequest] { lock.withLock { _requests } }
        var cancelCount: Int { lock.withLock { _cancelledSessions.count } }
        var cancelledSessions: [DictationSessionID] { lock.withLock { _cancelledSessions } }
        var stalledSession: DictationSessionID? { lock.withLock { _stalledSession } }

        func setBehavior(_ behavior: Behavior) { lock.withLock { self.behavior = behavior } }

        func beginTake(session: DictationSessionID, gridStart: Double) async {
            lock.withLock {
                _beginTakeCalls += 1
                _gridStarts.append(gridStart)
            }
        }

        func feedCut(_ cut: LipCutFrame, session: DictationSessionID) async {
            lock.withLock { _feedCutCalls += 1 }
        }

        func cancelTake(session: DictationSessionID) async {
            let stalled = lock.withLock {
                _cancelledSessions.append(session)
                return _stalledSession == session
            }
            if stalled { cancelledWhileStalled.send() }
            if cancelTakes > .zero { try? await Task.sleep(for: cancelTakes) }
        }

        func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? {
            let current: Behavior = lock.withLock {
                _requests.append(request)
                return behavior
            }
            switch current {
            case let .rewrite(from, to):
                let joined = request.todayText.replacingOccurrences(of: from, with: to)
                return LipPieceJoinResult(joinedText: joined, lipsBest: joined)
            case let .fixed(text):
                return LipPieceJoinResult(joinedText: text, lipsBest: text)
            case let .cancellationDeaf(delay, clock, entered):
                let end = clock.now.advanced(by: delay)
                // The caller cannot cancel this separate sleep. Only the test
                // advances to its end, after checking the fallback.
                let stall = Task.detached { try await clock.sleep(until: end, tolerance: nil) }
                lock.withLock { _stalledSession = request.sessionID }
                defer { lock.withLock { _stalledSession = nil } }
                entered.send()
                try await stall.value
                return LipPieceJoinResult(joinedText: "late result", lipsBest: nil)
            case .throwError:
                throw FakeReaderError()
            case .returnNil:
                return nil
            case let .gated(gate, replacement):
                await gate.pass()
                try Task.checkCancellation()
                return LipPieceJoinResult(joinedText: replacement, lipsBest: replacement)
            case let .delayedPickup(delay, clock):
                let joined = request.todayText.replacingOccurrences(of: "bat", with: "cat")
                let answer = LipPieceJoinResult(joinedText: joined, lipsBest: joined)
                clock.delayPickup(by: delay)
                return answer
            }
        }
    }

    // MARK: - Helpers

    private let readyConfig = LipReadingPolicy.Configuration(
        isSwitchOn: true,
        developerModelPath: "/tmp/local-flare-q8.gguf",
        isModelFilePresent: true,
        isPlatformSupported: true,
        deadline: .seconds(30)
    )

    private func waitUntil(_ condition: @MainActor () async -> Bool) async {
        for _ in 0..<30_000 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("timed out waiting for condition")
    }

    /// Same three-second deadlock guard as waitUntil. Only the manual clock
    /// decides whether a lip answer is early or late.
    private func expectSignal(_ signal: LipSignal, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await withTranscriptionDeadline(.seconds(3)) { await signal.wait() }
        } catch {
            XCTFail("missing signal", file: file, line: line)
        }
    }

    private func waitForState(_ state: DictationState, of controller: DictationController) async {
        guard controller.state != state else { return }
        let reached = LipSignal()
        let previous = controller.onStateChange
        controller.onStateChange = { next in
            previous?(next)
            if next == state { reached.send() }
        }
        defer { controller.onStateChange = previous }
        await expectSignal(reached)
        XCTAssertEqual(controller.state, state)
    }

    /// The voice cleaner with an answer that comes `after` it was asked, or none.
    private final class SlowCleaner: VoiceCleanerTakeRunning, @unchecked Sendable {
        let after: Duration, text: String?
        private let lock = NSLock()
        private var _stopped: Duration?
        /// How long it was let work, where somebody stopped it.
        var stopped: Duration? { lock.withLock { _stopped } }
        init(after: Duration, text: String?) { (self.after, self.text) = (after, text) }
        var isOwnerValid: Bool { true }
        var touchedRecognizer: Bool { false }
        func hear(_: [Float]) {}
        func finish(plainSamples: [Float], plainResult _: ASRResult) async -> CleanedTakeReading? {
            let began = ContinuousClock.now
            do { try await Task.sleep(for: after) } catch { lock.withLock { _stopped = began.duration(to: .now) } }
            return text.map {
                CleanedTakeReading(result: ASRResult(text: $0, words: [], audioDuration: 2, processingDuration: 0.1), cleanedSamples: plainSamples)
            }
        }
        func cancel() {}
    }

    /// With the voice cleaner on, everything after the key used to end with it after 1.3 s, and the
    /// Russian reader, which may take six seconds, had its answer thrown away.
    func testRussianReaderHasItsOwnTimeBesideTheVoiceCleaner() async {
        let limit = VoiceCleanerSource.postKeyUpLimit
        // It has nothing to clean and says so at once. The reader needs longer than the cleaner may.
        let slow = RussianReader {
            try? await Task.sleep(for: limit + .milliseconds(300))
            return .init(fit: 0.5, words: ["мама", "мыла", "раму"], gain: 12)
        }
        let done = await dictateRussian("Дама мыла раму.", reader: slow, cleaner: SlowCleaner(after: .zero, text: nil))
        XCTAssertEqual(done.pasted, ["Мама мыла раму."])
        XCTAssertEqual(done.report, .hadASay)
        // The cleaner takes all of its time. It is stopped as ever, its answer doesn't count, and then the reader is asked.
        let cleaner = SlowCleaner(after: .seconds(15), text: "Чужие слова.")
        let after = await dictateRussian(
            "Дама мыла раму.", reader: RussianReader { .init(fit: 0.5, words: ["мама", "мыла", "раму"], gain: 12) }, cleaner: cleaner
        )
        XCTAssertEqual(after.pasted, ["Мама мыла раму."])
        XCTAssertEqual(after.report, .hadASay)
        XCTAssertNotNil(cleaner.stopped, "the cleaner keeps its own end")
        XCTAssertLessThan(cleaner.stopped ?? .seconds(99), .seconds(5))
    }

    /// Its own end is an end: what comes later costs no word.
    func testRussianReaderBesideTheCleanerIsLateAfterItsOwnTime() async {
        let reader = RussianReader {
            try? await Task.sleep(for: .seconds(20))
            return .init(fit: 0.5, words: ["мама"], gain: 90)
        }
        let done = await dictateRussian("Дама мыла раму.", reader: reader, patience: .seconds(2), cleaner: SlowCleaner(after: .zero, text: nil))
        XCTAssertEqual(done.pasted, ["Дама мыла раму."])
        XCTAssertEqual(reader.takes.count, 1)
    }

    /// Whoever speaks another language, or has no such reader, waits for nobody's own time.
    func testNobodyElseWaitsLongerBecauseARussianReaderIsThere() async {
        let reader = RussianReader { .init(fit: 0.5, words: ["мама"], gain: 90) }
        for (heard, reader) in [("Open the door now.", reader), ("Открой GitHub сейчас.", reader), ("Дама мыла раму.", nil)] as [(String, RussianReader?)] {
            let began = ContinuousClock.now
            let done = await dictateRussian(heard, reader: reader, cleaner: SlowCleaner(after: .seconds(15), text: "Чужие слова."))
            XCTAssertEqual(done.pasted, [heard])
            XCTAssertLessThan(began.duration(to: .now), .seconds(10), "its patience is twenty seconds here")
        }
        XCTAssertTrue(reader.takes.isEmpty)
    }

    /// The reader's wait outlasts the shared end, and the next key or Escape ends it all the same.
    func testAWaitInItsOwnTimeEndsWithTheNextKeyAndWithEscape() async {
        for stop in [{ (take: TakeScope) in take.endOptionalWaits() }, { $0.cancel() }] {
            let take = TakeScope(end: .now)
            take.endSharedWaits()
            let shared: Int? = await take.inTime(upTo: .seconds(20)) { 1 }
            XCTAssertNil(shared, "what they share is over")
            let own: Int? = await take.inItsOwnTime(until: .now + .seconds(20)) { 2 }
            XCTAssertEqual(own, 2)
            let isAsked = expectation(description: "asked"), began = ContinuousClock.now
            let waiting = Task { () -> Int? in
                await take.inItsOwnTime(until: .now + .seconds(20)) {
                    isAsked.fulfill()
                    try? await Task.sleep(for: .seconds(20))
                    return 3
                }
            }
            await fulfillment(of: [isAsked], timeout: 10)
            stop(take)
            let late = await waiting.value
            XCTAssertNil(late)
            XCTAssertLessThan(began.duration(to: .now), .seconds(10))
            let after: Int? = await take.inItsOwnTime(until: .now + .seconds(20)) { 4 }
            XCTAssertNil(after, "nobody starts anew")
        }
    }

    private func makeController(
        capture: ScriptedAudioCapture,
        inserter: FakeInserter,
        asrText: String,
        asrWords: [ASRResult.Word],
        duration: TimeInterval,
        engineRun: UInt64? = 1,
        usedVoiceLock: Bool = false,
        pipeline: any TextProcessing = TextPipeline(),
        scoreSpan: AcousticSpanScorer? = nil,
        lipSource: (@MainActor () -> LipReadingSource?)?
    ) -> DictationController {
        let recognized = ASRResult(
            text: asrText, words: asrWords, audioDuration: duration, processingDuration: 0.01,
            usedSpeakerConditioning: usedVoiceLock, engineRun: engineRun
        )
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in recognized },
            transcribeSamples: { _ in recognized },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in pipeline },
            scoreSpan: scoreSpan
        )
        controller.lipReading = lipSource
        return controller
    }

    private func runDictation(
        _ controller: DictationController,
        clock: ManualClock,
        advanceBy seconds: Double,
        whileHeld: @MainActor () async -> Void = {}
    ) async {
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        await whileHeld()
        clock.advance(by: seconds)
        controller.stop()
        await waitUntil { controller.state == .idle }
    }

    // MARK: - Happy path & same TextPipeline steps

    func testLoudRoomJoinsLipsAndRunsExactSameTextPipelinePastedOnce() async {
        let duration = 2.0
        let samples = makeAudio(seconds: duration, loudRoom: true)
        let capture = ScriptedAudioCapture(duration: duration, samples: samples)
        let inserter = FakeInserter()
        let clock = ManualClock()
        let camera = ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: duration))
        let joiner = ScriptedLipJoiner(behavior: .rewrite(from: "bat", to: "cat"))

        // Dictionary + Clean Verbatim ("um" removed) + polisher (capitalization) + trailing command.
        let pipeline = TextPipeline(
            replacements: [DictionaryReplacement(spoken: "cat", written: "CAT-9", inflects: false)]
        )
        let words = [
            ASRResult.Word(text: "um", start: 0.1, end: 0.3),
            ASRResult.Word(text: "the", start: 0.4, end: 0.6),
            ASRResult.Word(text: "bat", start: 0.7, end: 1.1),
            ASRResult.Word(text: "sat", start: 1.2, end: 1.6),
        ]
        let controller = makeController(
            capture: capture,
            inserter: inserter,
            asrText: "um the bat sat",
            asrWords: words,
            duration: duration,
            pipeline: pipeline
        ) { [readyConfig] in
            LipReadingSource(
                config: readyConfig,
                camera: camera,
                joiner: joiner,
                nowSeconds: { clock.now }
            )
        }

        var signs: [TakeSigns] = []
        controller.onTakeSigns = { signs.append($0) }
        await runDictation(controller, clock: clock, advanceBy: duration)

        let pasted = await inserter.insertedTexts
        XCTAssertEqual(pasted, ["The CAT-9 sat"], "joined text must pass through the exact same TextPipeline and paste once")
        XCTAssertEqual(camera.startCount, 1)
        XCTAssertEqual(camera.finishCount, 1)
        XCTAssertFalse(camera.isActive, "camera light must be off after key-up")
        XCTAssertEqual(joiner.requests.count, 1)
        XCTAssertEqual(signs.map(\.text), ["The CAT-9 sat"])
        XCTAssertEqual(signs.map(\.withoutLips), ["The bat sat"], "what the lips changed can be counted")
        XCTAssertEqual(signs.first?.counted(at: .now).lipWords, 1)
    }

    // MARK: - Every failure returns today's text byte-for-byte, pasted once

    func testNoPermissionReturnsTodayTextByteForBytePastedOnce() async {
        let duration = 2.0
        let samples = makeAudio(seconds: duration, loudRoom: true)
        let capture = ScriptedAudioCapture(duration: duration, samples: samples)
        let inserter = FakeInserter()
        let clock = ManualClock()
        let camera = ScriptedLipCamera(mode: .noPermission)
        let joiner = ScriptedLipJoiner()

        let words = [
            ASRResult.Word(text: "the", start: 0.1, end: 0.4),
            ASRResult.Word(text: "bat", start: 0.5, end: 0.9),
            ASRResult.Word(text: "sat", start: 1.0, end: 1.4),
        ]
        let controller = makeController(
            capture: capture,
            inserter: inserter,
            asrText: "the bat sat",
            asrWords: words,
            duration: duration
        ) { [readyConfig] in
            LipReadingSource(config: readyConfig, camera: camera, joiner: joiner, nowSeconds: { clock.now })
        }

        var signs: [TakeSigns] = []
        controller.onTakeSigns = { signs.append($0) }
        await runDictation(controller, clock: clock, advanceBy: duration)
        let pasted = await inserter.insertedTexts
        XCTAssertEqual(pasted, ["The bat sat"])
        XCTAssertEqual(joiner.requests.count, 0)
        XCTAssertEqual(signs.count, 1, "a take without the camera may still be a whisper")
        XCTAssertEqual(signs.first?.sawLips, false)
        XCTAssertNil(signs.first?.withoutLips)
    }

    func testNoFaceReturnsTodayTextByteForBytePastedOnce() async {
        let duration = 2.0
        let samples = makeAudio(seconds: duration, loudRoom: true)
        let capture = ScriptedAudioCapture(duration: duration, samples: samples)
        let inserter = FakeInserter()
        let clock = ManualClock()
        let camera = ScriptedLipCamera(mode: .noFace)
        let joiner = ScriptedLipJoiner()

        let words = [
            ASRResult.Word(text: "the", start: 0.1, end: 0.4),
            ASRResult.Word(text: "bat", start: 0.5, end: 0.9),
            ASRResult.Word(text: "sat", start: 1.0, end: 1.4),
        ]
        let controller = makeController(
            capture: capture,
            inserter: inserter,
            asrText: "the bat sat",
            asrWords: words,
            duration: duration
        ) { [readyConfig] in
            LipReadingSource(config: readyConfig, camera: camera, joiner: joiner, nowSeconds: { clock.now })
        }

        await runDictation(controller, clock: clock, advanceBy: duration)
        let pasted = await inserter.insertedTexts
        XCTAssertEqual(pasted, ["The bat sat"])
        XCTAssertEqual(joiner.requests.count, 0)
    }

    func testCameraLateByHalfAndOneSecondScoresOpeningByEarAloneAndJoinsRest() async {
        for delay in [0.5, 1.0] {
            let duration = 3.5
            let samples = makeAudio(seconds: duration, loudRoom: true)
            let capture = ScriptedAudioCapture(duration: duration, samples: samples)
            let inserter = FakeInserter()
            let clock = ManualClock()
            let camera = ScriptedLipCamera(mode: .normal(delaySeconds: delay, durationSeconds: duration))
            let joiner = ScriptedLipJoiner(behavior: .rewrite(from: "bat", to: "cat"))

            // Opening word "bat" occurs during missing camera warm-up; second "bat" occurs after camera starts.
            let words: [ASRResult.Word]
            if delay == 0.5 {
                words = [
                    ASRResult.Word(text: "bat", start: 0.05, end: 0.40),
                    ASRResult.Word(text: "and", start: 0.65, end: 0.90),
                    ASRResult.Word(text: "bat", start: 1.00, end: 1.45),
                ]
            } else {
                words = [
                    ASRResult.Word(text: "bat", start: 0.05, end: 0.40),
                    ASRResult.Word(text: "one", start: 0.45, end: 0.88),
                    ASRResult.Word(text: "and", start: 1.15, end: 1.40),
                    ASRResult.Word(text: "bat", start: 1.50, end: 1.95),
                ]
            }
            let rawText = words.map(\.text).joined(separator: " ")

            let controller = makeController(
                capture: capture,
                inserter: inserter,
                asrText: rawText,
                asrWords: words,
                duration: duration
            ) { [readyConfig] in
                LipReadingSource(config: readyConfig, camera: camera, joiner: joiner, nowSeconds: { clock.now })
            }

            await runDictation(controller, clock: clock, advanceBy: duration)

            let pasted = await inserter.insertedTexts
            if delay == 0.5 {
                // Opening "bat" had no picture -> scored by ear alone ("Bat"); later "bat" joined -> "cat".
                XCTAssertEqual(pasted, ["Bat and cat"], "delay=\(delay)")
                XCTAssertEqual(joiner.requests.first?.todayText, "and bat")
            } else {
                XCTAssertEqual(pasted, ["Bat one and cat"], "delay=\(delay)")
                XCTAssertEqual(joiner.requests.first?.todayText, "and bat")
            }
            XCTAssertEqual(joiner.requests.first?.crops.faceSeen.first, true)
        }
    }

    func testSlowCancellationDeafReaderTimesOutWithinOneSecondAndReturnsTodayText() async throws {
        let duration = 2.0
        let samples = makeAudio(seconds: duration, loudRoom: true)
        let capture = ScriptedAudioCapture(duration: duration, samples: samples)
        let inserter = FakeInserter()
        let clock = ManualClock()
        let camera = ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: duration))
        // Cancellation-deaf 5 s stall must be cut off at the 150 ms deadline (and well under 1 s).
        let budget = ManualLipClock()
        let entered = LipSignal()
        let joiner = ScriptedLipJoiner(behavior: .cancellationDeaf(.seconds(5), clock: budget, entered: entered))
        defer { budget.advance(by: .seconds(5)) }
        let tightConfig = LipReadingPolicy.Configuration(
            isSwitchOn: true,
            developerModelPath: "/tmp/local-flare-q8.gguf",
            isModelFilePresent: true,
            isPlatformSupported: true,
            deadline: .milliseconds(150)
        )
        let words = [
            ASRResult.Word(text: "the", start: 0.1, end: 0.4),
            ASRResult.Word(text: "bat", start: 0.5, end: 0.9),
            ASRResult.Word(text: "sat", start: 1.0, end: 1.4),
        ]
        let controller = makeController(
            capture: capture,
            inserter: inserter,
            asrText: "the bat sat",
            asrWords: words,
            duration: duration
        ) {
            LipReadingSource(config: tightConfig, camera: camera, joiner: joiner, nowSeconds: { clock.now })
                .withClock(budget)
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitForState(.listening, of: controller)
        clock.advance(by: duration)
        let released = budget.now
        controller.stop()
        await expectSignal(entered)
        let request = try XCTUnwrap(joiner.requests.first)
        XCTAssertEqual(request.deadline, .milliseconds(150))
        budget.advance(by: .milliseconds(150))
        await waitForState(.idle, of: controller)
        let elapsed = released.duration(to: budget.now)

        let pasted = await inserter.insertedTexts
        XCTAssertEqual(pasted, ["The bat sat"])
        XCTAssertEqual(joiner.requests.count, 1)
        await expectSignal(joiner.cancelledWhileStalled)
        XCTAssertEqual(joiner.stalledSession, request.sessionID)
        XCTAssertTrue(joiner.cancelledSessions.contains(request.sessionID))
        XCTAssertEqual(budget.expiredDeadlines, [released.advanced(by: .milliseconds(150))])
        XCTAssertEqual(elapsed, .milliseconds(150))
        XCTAssertLessThan(elapsed, .seconds(1), "must return today's text within 1 s even when reader hangs")
    }

    func testReaderThrowsReturnsTodayTextByteForBytePastedOnce() async {
        let duration = 2.0
        let samples = makeAudio(seconds: duration, loudRoom: true)
        let capture = ScriptedAudioCapture(duration: duration, samples: samples)
        let inserter = FakeInserter()
        let clock = ManualClock()
        let camera = ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: duration))
        let joiner = ScriptedLipJoiner(behavior: .throwError)

        let words = [
            ASRResult.Word(text: "the", start: 0.1, end: 0.4),
            ASRResult.Word(text: "bat", start: 0.5, end: 0.9),
            ASRResult.Word(text: "sat", start: 1.0, end: 1.4),
        ]
        let controller = makeController(
            capture: capture,
            inserter: inserter,
            asrText: "the bat sat",
            asrWords: words,
            duration: duration
        ) { [readyConfig] in
            LipReadingSource(config: readyConfig, camera: camera, joiner: joiner, nowSeconds: { clock.now })
        }

        await runDictation(controller, clock: clock, advanceBy: duration)
        let pasted = await inserter.insertedTexts
        XCTAssertEqual(pasted, ["The bat sat"])
    }

    func testReaderGivesNonsenseReturnsTodayTextByteForBytePastedOnce() async {
        let nonsenseOutputs = [
            "",
            "   ",
            "<unk> ▁cat </s>",
            "привет мир",
            "!!! @@@ ###",
            "the the the the the the",
            "xkqjz vbnmp qwrtp",
        ]
        for bad in nonsenseOutputs {
            let duration = 2.0
            let samples = makeAudio(seconds: duration, loudRoom: true)
            let capture = ScriptedAudioCapture(duration: duration, samples: samples)
            let inserter = FakeInserter()
            let clock = ManualClock()
            let camera = ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: duration))
            let joiner = ScriptedLipJoiner(behavior: .fixed(bad))
            let words = [
                ASRResult.Word(text: "the", start: 0.1, end: 0.4),
                ASRResult.Word(text: "bat", start: 0.5, end: 0.9),
                ASRResult.Word(text: "sat", start: 1.0, end: 1.4),
            ]
            let controller = makeController(
                capture: capture,
                inserter: inserter,
                asrText: "the bat sat",
                asrWords: words,
                duration: duration
            ) { [readyConfig] in
                LipReadingSource(config: readyConfig, camera: camera, joiner: joiner, nowSeconds: { clock.now })
            }

            await runDictation(controller, clock: clock, advanceBy: duration)
            let pasted = await inserter.insertedTexts
            XCTAssertEqual(pasted, ["The bat sat"], "nonsense '\(bad)' must keep today's text")
        }
    }

    func testCancelledInTheMiddleStopsCameraAndPastesNothing() async {
        let duration = 2.0
        let samples = makeAudio(seconds: duration, loudRoom: true)
        let capture = ScriptedAudioCapture(duration: duration, samples: samples)
        let inserter = FakeInserter()
        let clock = ManualClock()
        let camera = ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: duration))
        let gate = Gate()
        let joiner = ScriptedLipJoiner(behavior: .gated(gate, replacement: "the cat sat"))
        let words = [
            ASRResult.Word(text: "the", start: 0.1, end: 0.4),
            ASRResult.Word(text: "bat", start: 0.5, end: 0.9),
            ASRResult.Word(text: "sat", start: 1.0, end: 1.4),
        ]
        let controller = makeController(
            capture: capture,
            inserter: inserter,
            asrText: "the bat sat",
            asrWords: words,
            duration: duration
        ) { [readyConfig] in
            LipReadingSource(config: readyConfig, camera: camera, joiner: joiner, nowSeconds: { clock.now })
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        clock.advance(by: duration)
        controller.stop()
        // Wait until lip joiner is in flight, then cancel mid-take.
        await waitUntil { joiner.requests.count == 1 }
        controller.cancel()
        await gate.open()
        await waitUntil { controller.state == .idle }

        let pasted = await inserter.insertedTexts
        XCTAssertEqual(pasted, [], "cancelled take must never paste")
        XCTAssertFalse(camera.isActive)
    }

    func testNextDictationAtOnceNeverWaitsBehindFirstTakeAndPastesBothOnce() async {
        let duration = 2.0
        let samples = makeAudio(seconds: duration, loudRoom: true)
        let capture = ScriptedAudioCapture(duration: duration, samples: samples)
        let inserter = FakeInserter()
        let clock = ManualClock()
        let camera = ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: duration))
        let take1Gate = Gate()
        // Take 1 blocks on `take1Gate` (simulating a slow/wedged reader);
        // we deliberately keep `take1Gate` CLOSED until after Take 2 pastes!
        let joiner = ScriptedLipJoiner(behavior: .gated(take1Gate, replacement: "the cat sat"))
        let words = [
            ASRResult.Word(text: "the", start: 0.1, end: 0.4),
            ASRResult.Word(text: "bat", start: 0.5, end: 0.9),
            ASRResult.Word(text: "sat", start: 1.0, end: 1.4),
        ]
        let controller = makeController(
            capture: capture,
            inserter: inserter,
            asrText: "the bat sat",
            asrWords: words,
            duration: duration
        ) { [readyConfig] in
            LipReadingSource(config: readyConfig, camera: camera, joiner: joiner, nowSeconds: { clock.now })
        }

        // Take 1 starts and stops; lip joiner blocks on take1Gate.
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        clock.advance(by: duration)
        controller.stop()
        await waitUntil { joiner.requests.count == 1 }
        guard let asked = joiner.requests.first else { return XCTFail("the reader was never asked") }
        let take1Session = asked.sessionID
        XCTAssertLessThanOrEqual(asked.deadline, readyConfig.deadline, "the reader gets what is left")

        // User starts Take 2 immediately while Take 1 is still blocked in lip reading!
        // Take 2 must immediately cancel Take 1 (falling back to Take 1's today's text)
        // and NEVER wait behind Take 1's wedged reader.
        joiner.setBehavior(.rewrite(from: "bat", to: "hat"))
        let take2Began = ContinuousClock.now
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil {
            let opened = await capture.startCount
            return camera.startCount == 2 && opened == 2
        }
        XCTAssertTrue(camera.isActive, "Take 2's camera must stay active while Take 1 finishes")

        // Finish Take 2 WITHOUT opening take1Gate: proves Take 2 never waited behind Take 1.
        clock.advance(by: duration)
        controller.stop()
        await waitUntil {
            let count = await inserter.insertedTexts.count
            return controller.state == .idle && count == 2
        }
        let take2Elapsed = take2Began.duration(to: .now)
        XCTAssertLessThan(take2Elapsed, .seconds(20), "Take 2 must not wait for Take 1's deadline or wedged reader")

        let pasted = await inserter.insertedTexts
        // Take 1 kept today's text byte-for-byte ("The bat sat"), Take 2 joined cleanly ("The hat sat").
        XCTAssertEqual(pasted, ["The bat sat", "The hat sat"])
        XCTAssertFalse(camera.isActive)
        XCTAssertEqual(joiner.requests.count, 2)
        XCTAssertLessThan(take1Session, joiner.requests.last?.sessionID ?? take1Session)
        await waitUntil { joiner.cancelledSessions.contains(take1Session) }

        // Release take1Gate only after both takes have pasted so the detached task cleans up.
        await take1Gate.open()
    }

    func testDirectResolveTakeSecondTakeSupersedesCancellationDeafFirstTakeImmediately() async throws {
        let duration = 2.0
        let samples = makeAudio(seconds: duration, loudRoom: true)
        let words = [
            ASRResult.Word(text: "the", start: 0.1, end: 0.4),
            ASRResult.Word(text: "bat", start: 0.5, end: 0.9),
            ASRResult.Word(text: "sat", start: 1.0, end: 1.4),
        ]
        let cuts: [LipCutFrame] = (0..<50).map { i in
            LipCutFrame(
                timestampSeconds: Double(i) / 25.0,
                lip: [UInt8](repeating: 42, count: LipCutFrame.pixelsPerCrop),
                face: [UInt8](repeating: 42, count: LipCutFrame.pixelsPerCrop),
                faceSeen: true
            )
        }
        let snapshot = LipCutTakeSnapshot(
            cameraUID: "cam",
            audioStartTimestamp: 0.0,
            audioEndTimestamp: duration,
            cuts: cuts
        )
        let coordinator = LipTakeCoordinator()
        let camera = ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: duration))
        // Cancellation-deaf 5 s hang on Take 1; Take 2 should finish fast and supersede Take 1 immediately.
        let budget = ManualLipClock()
        let entered = LipSignal()
        let joiner = ScriptedLipJoiner(behavior: .cancellationDeaf(.seconds(5), clock: budget, entered: entered))
        defer { budget.advance(by: .seconds(5)) }
        let longDeadlineConfig = LipReadingPolicy.Configuration(
            isSwitchOn: true,
            developerModelPath: "/tmp/local-flare-q8.gguf",
            isModelFilePresent: true,
            isPlatformSupported: true,
            deadline: .seconds(5)
        )
        let source = LipReadingSource(
            config: longDeadlineConfig,
            camera: camera,
            joiner: joiner,
            coordinator: coordinator
        ).withClock(budget)

        let session1 = DictationSessionID()
        let take1Number = coordinator.beginTake(sessionID: session1)
        XCTAssertEqual(take1Number, 1)

        let take1Task = Task {
            await LipReadingCoordinator.resolveTake(
                todayText: "the bat sat",
                todayWords: words,
                samples: samples,
                engineRun: 1,
                usedVoiceLock: false,
                needsVoiceLock: false,
                pictures: { snapshot },
                source: source,
                sessionID: session1,
                takeNumber: take1Number,
                coordinator: coordinator
            )
        }
        await expectSignal(entered)
        XCTAssertEqual(joiner.requests.count, 1)
        let request = try XCTUnwrap(joiner.requests.first)
        XCTAssertLessThanOrEqual(request.deadline, .seconds(5))

        // Take 2 starts while Take 1 is wedged in its 5 s cancellation-deaf call.
        joiner.setBehavior(.rewrite(from: "bat", to: "cat"))
        let startedTake2 = budget.now
        let session2 = DictationSessionID()
        let take2Number = coordinator.beginTake(sessionID: session2)
        XCTAssertEqual(take2Number, 2)

        await expectSignal(joiner.cancelledWhileStalled)
        guard joiner.cancelledSessions.contains(session1) else {
            return XCTFail("Take 1 was not cancelled while its reader was stalled")
        }
        let res1 = await take1Task.value
        let res2 = await LipReadingCoordinator.resolveTake(
            todayText: "the bat sat",
            todayWords: words,
            samples: samples,
            engineRun: 1,
            usedVoiceLock: false,
            needsVoiceLock: false,
            pictures: { snapshot },
            source: source,
            sessionID: session2,
            takeNumber: take2Number,
            coordinator: coordinator
        )
        let elapsed = startedTake2.duration(to: budget.now)

        XCTAssertEqual(elapsed, .zero, "both answers arrived while the first reader was still stalled")
        XCTAssertTrue(budget.expiredDeadlines.isEmpty)
        XCTAssertLessThan(elapsed, .milliseconds(500), "Take 2 must immediately supersede Take 1 without waiting 5 s")
        XCTAssertEqual(res1, .init(text: "the bat sat", source: .today, skipReason: .cancelled))
        XCTAssertEqual(res2, .init(text: "the cat sat", source: .joined, skipReason: nil))
        XCTAssertEqual(joiner.requests.map(\.sessionID), [session1, session2])
        XCTAssertEqual(joiner.stalledSession, session1)
        XCTAssertTrue(joiner.cancelledSessions.contains(session1))
    }

    func testShortTakeOf03SecondsIsHandledSafelyWithoutCrashOrLeak() async {
        // 1. Through DictationController: 0.30 s < DictationDurationPolicy.minimum (0.35 s)
        //    stops the camera, never calls the reader, pastes nothing.
        let duration = 0.3
        let samples = makeAudio(seconds: duration, loudRoom: true)
        let capture = ScriptedAudioCapture(duration: duration, samples: samples)
        let inserter = FakeInserter()
        let clock = ManualClock()
        let camera = ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: duration))
        let joiner = ScriptedLipJoiner()

        let controller = makeController(
            capture: capture,
            inserter: inserter,
            asrText: "bat",
            asrWords: [ASRResult.Word(text: "bat", start: 0.05, end: 0.25)],
            duration: duration
        ) { [readyConfig] in
            LipReadingSource(config: readyConfig, camera: camera, joiner: joiner, nowSeconds: { clock.now })
        }
        await runDictation(controller, clock: clock, advanceBy: duration)
        let controllerPasted = await inserter.insertedTexts
        XCTAssertEqual(controllerPasted, [])
        XCTAssertFalse(camera.isActive)
        XCTAssertEqual(joiner.requests.count, 0)

        // 2. Directly through LipReadingCoordinator: 0.3 s (4,800 samples, 7 frames)
        //    succeeds cleanly in 1 piece (<= 12 s) or safely keeps today's text.
        let cuts: [LipCutFrame] = (0..<7).map { i in
            LipCutFrame(
                timestampSeconds: 10.0 + Double(i) / 25.0,
                lip: [UInt8](repeating: 77, count: LipCutFrame.pixelsPerCrop),
                face: [UInt8](repeating: 77, count: LipCutFrame.pixelsPerCrop),
                faceSeen: true
            )
        }
        let snapshot = LipCutTakeSnapshot(
            cameraUID: "cam",
            audioStartTimestamp: 10.0,
            audioEndTimestamp: 10.3,
            cuts: cuts
        )
        let source = LipReadingSource(config: readyConfig, camera: camera, joiner: joiner)
        let res = await LipReadingCoordinator.resolveTake(
            todayText: "bat",
            todayWords: [ASRResult.Word(text: "bat", start: 0.04, end: 0.24)],
            samples: samples,
            engineRun: 1,
            usedVoiceLock: false,
            needsVoiceLock: false,
            pictures: { snapshot },
            source: source,
            sessionID: DictationSessionID()
        )
        XCTAssertEqual(res.text, "cat")
        XCTAssertEqual(res.source, .joined)
        XCTAssertEqual(joiner.requests.count, 1)
        // The seven pictures, and the last one again where the sound ends.
        XCTAssertEqual(joiner.requests.first?.crops.faceSeen, [Bool](repeating: true, count: 8))
        XCTAssertNil(joiner.requests.first?.seconds, "all of the sound")
    }

    func testCyrillicTextSkipsLipReaderAndReturnsTodayTextByteForByte() async {
        let duration = 2.0
        let samples = makeAudio(seconds: duration, loudRoom: true)
        let capture = ScriptedAudioCapture(duration: duration, samples: samples)
        let inserter = FakeInserter()
        let clock = ManualClock()
        let camera = ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: duration))
        let joiner = ScriptedLipJoiner(behavior: .fixed("english override"))
        let words = [
            ASRResult.Word(text: "привет", start: 0.1, end: 0.6),
            ASRResult.Word(text: "мир", start: 0.7, end: 1.2),
        ]
        let controller = makeController(
            capture: capture,
            inserter: inserter,
            asrText: "привет мир",
            asrWords: words,
            duration: duration
        ) { [readyConfig] in
            LipReadingSource(config: readyConfig, camera: camera, joiner: joiner, nowSeconds: { clock.now })
        }

        await runDictation(controller, clock: clock, advanceBy: duration)
        let pasted = await inserter.insertedTexts
        XCTAssertEqual(pasted, ["Привет мир"])
        XCTAssertEqual(joiner.requests.count, 0, "Cyrillic text must never invoke the lip reader")
    }

    // MARK: - Russian words with a reader that hears as well

    private final class RussianReader: RussianLipsReading, @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [RussianLips.Take] = []
        private let answer: @Sendable () async -> RussianLips.Answer?
        private var looked: [LipCropSequence] = []
        var takes: [RussianLips.Take] { lock.withLock { asked } }
        /// The films it saw before anybody knew the words.
        var films: [LipCropSequence] { lock.withLock { looked } }

        init(_ answer: @escaping @Sendable () async -> RussianLips.Answer?) { self.answer = answer }

        func lookAhead(at film: LipCropSequence, until _: ContinuousClock.Instant) async {
            lock.withLock { looked.append(film) }
        }

        func read(_ take: RussianLips.Take) async -> RussianLips.Answer? {
            lock.withLock { asked.append(take) }
            return await answer()
        }
    }

    /// One dictation of two seconds. The recognizer hands over what it made of the sound, as with "Only me".
    private func dictateRussian(
        _ heard: String, reader: RussianReader?, handsOverRows: Bool = true, patience: Duration = .seconds(20),
        pipeline: any TextProcessing = TextPipeline(), cleaner: SlowCleaner? = nil
    ) async -> (pasted: [String], report: LipsReport.Outcome?, english: Int) {
        let duration = 2.0, steps = 25
        let samples = makeAudio(seconds: duration, loudRoom: true)
        let capture = ScriptedAudioCapture(duration: duration, samples: samples), inserter = FakeInserter(), clock = ManualClock()
        let camera = ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: duration))
        let joiner = ScriptedLipJoiner(behavior: .fixed("english override"))
        let words = heard.split(separator: " ").enumerated().map {
            ASRResult.Word(text: String($1), start: Double($0) * 0.4 + 0.1, end: Double($0) * 0.4 + 0.4)
        }
        let recognized = ASRResult(
            text: heard, words: words, audioDuration: duration, processingDuration: 0.01, usedSpeakerConditioning: true, engineRun: 1
        )
        let controller = DictationController(
            capture: capture, transcribe: { _ in recognized },
            transcribeSamples: { _ in
                if handsOverRows {
                    FirstListen.current?.lockedFrames?(.init(frames: Array(repeating: 5, count: steps * 1024), frameCount: steps, dim: 1024))
                }
                return recognized
            },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), pipeline: { _ in pipeline }
        )
        var report: LipsReport.Outcome?
        controller.onLipsReport = { report = $0.outcome }
        controller.expectsEnglish = false
        controller.readsLipsWithoutASound = { true }
        if let cleaner { controller.voiceCleaner = { VoiceCleanerSource { cleaner } } }
        controller.lipReading = { [readyConfig] in
            var source = LipReadingSource(config: readyConfig, camera: camera, joiner: joiner, nowSeconds: { clock.now }, isVoiceLockOn: { true })
            source.russian = reader.map {
                var russian = RussianLipsSource(reader: $0)
                russian.patience = patience
                return russian
            }
            return source
        }
        await runDictation(controller, clock: clock, advanceBy: duration)
        return (await inserter.insertedTexts, report, joiner.requests.count)
    }

    func testRussianSentenceOfTheLipsIsPastedOnceWithRamblesMarks() async {
        let reader = RussianReader { .init(fit: 0.5, words: ["мама", "мыла", "раму"], gain: 12) }
        let done = await dictateRussian("Дама мыла раму.", reader: reader)
        XCTAssertEqual(done.pasted, ["Мама мыла раму."])
        XCTAssertEqual(done.report, .hadASay)
        XCTAssertEqual(done.english, 0, "the English reader has nothing to do with it")
        XCTAssertEqual(reader.takes.count, 1)
        XCTAssertEqual(reader.takes.first?.hearing.frameCount, 25)
        XCTAssertEqual(reader.takes.first?.film.frameCount, 50)
        XCTAssertEqual(reader.takes.first?.words, ["дама", "мыла", "раму"])
        XCTAssertEqual(reader.films, reader.takes.map(\.film), "it looked at the same pictures once, before the question")
    }

    func testRussianStaysAsHeardWithAnotherFaceADoubtOrNoAnswer() async {
        let words = ["мама", "мыла", "раму"]
        for answer in [RussianLips.Answer(fit: -0.2), .init(fit: 0.5, words: words, gain: 5), nil] {
            let done = await dictateRussian("Дама мыла раму.", reader: RussianReader { answer })
            XCTAssertEqual(done.pasted, ["Дама мыла раму."])
            XCTAssertEqual(done.report, answer == nil ? .noAnswer : .noSay)
        }
    }

    /// A colleague was louder, and "Only me" left no word of the take.
    func testWhereRambleHeardNobodyTheRussianReaderWritesOnlyWhatFitsTheFace() async {
        let words = ["мама", "мыла", "раму"]
        let reader = RussianReader { .init(fit: 1.5, words: words) }
        let done = await dictateRussian("", reader: reader)
        XCTAssertEqual(done.pasted, ["Мама мыла раму."])
        XCTAssertEqual(done.report, .onlyLips)
        XCTAssertEqual(reader.takes.map(\.words), [[]])
        XCTAssertEqual(reader.films, reader.takes.map(\.film), "it looked at the same pictures once, before the question")
        // The person said nothing, and a colleague did.
        for answer in [RussianLips.Answer(fit: -0.5), .init(fit: RussianLips.alone, words: words, gain: 90), nil] {
            let silent = await dictateRussian("", reader: RussianReader { answer })
            XCTAssertEqual(silent.pasted, [])
            XCTAssertNotEqual(silent.report, .onlyLips)
        }
        let without = await dictateRussian("", reader: nil)
        XCTAssertEqual(without.pasted, [])
    }

    func testRussianReaderThatIsLateCostsNoWord() async {
        let reader = RussianReader {
            try? await Task.sleep(for: .seconds(20))
            return .init(fit: 0.5, words: ["мама"], gain: 90)
        }
        let done = await dictateRussian("Дама мыла раму.", reader: reader, patience: .milliseconds(300))
        XCTAssertEqual(done.pasted, ["Дама мыла раму."])
        XCTAssertEqual(done.report, .tooLate)
    }

    func testRussianReaderIsNotAskedWithoutItsFileTheSoundOrAPlainRussianText() async {
        let without = await dictateRussian("Дама мыла раму.", reader: nil)
        XCTAssertEqual(without.pasted, ["Дама мыла раму."])
        XCTAssertEqual(without.english, 0)
        let reader = RussianReader { .init(fit: 0.5, words: ["мама"], gain: 90) }
        let deaf = await dictateRussian("Дама мыла раму.", reader: reader, handsOverRows: false)
        XCTAssertEqual(deaf.pasted, ["Дама мыла раму."])
        let mixed = await dictateRussian("Открой GitHub сейчас.", reader: reader)
        XCTAssertEqual(mixed.pasted, ["Открой GitHub сейчас."])
        XCTAssertTrue(reader.takes.isEmpty)
    }

    func testSwitchOffAndReleaseBuildNeverStartCameraOrReader() async {
        let configs: [LipReadingPolicy.Configuration] = [
            // Switch off
            LipReadingPolicy.Configuration(
                isSwitchOn: false,
                developerModelPath: "/tmp/local-flare-q8.gguf",
                isModelFilePresent: true,
                isPlatformSupported: true
            ),
            // Release build (platform/build flag false even when switch is true)
            LipReadingPolicy.Configuration(
                isSwitchOn: true,
                developerModelPath: "/tmp/local-flare-q8.gguf",
                isModelFilePresent: true,
                isPlatformSupported: false
            ),
        ]

        for config in configs {
            let duration = 2.0
            let samples = makeAudio(seconds: duration, loudRoom: true)
            let capture = ScriptedAudioCapture(duration: duration, samples: samples)
            let inserter = FakeInserter()
            let clock = ManualClock()
            let camera = ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: duration))
            let joiner = ScriptedLipJoiner()
            let words = [
                ASRResult.Word(text: "the", start: 0.1, end: 0.4),
                ASRResult.Word(text: "bat", start: 0.5, end: 0.9),
                ASRResult.Word(text: "sat", start: 1.0, end: 1.4),
            ]
            let controller = makeController(
                capture: capture,
                inserter: inserter,
                asrText: "the bat sat",
                asrWords: words,
                duration: duration
            ) {
                LipReadingSource(config: config, camera: camera, joiner: joiner, nowSeconds: { clock.now })
            }

            await runDictation(controller, clock: clock, advanceBy: duration)
            let pasted = await inserter.insertedTexts
            XCTAssertEqual(pasted, ["The bat sat"])
            XCTAssertEqual(camera.startCount, 0)
            XCTAssertEqual(joiner.requests.count, 0)
        }
    }

    func testQuietRoomNeverLoadsOrCallsReaderAndWhisperCallsReader() async {
        for (isQuiet, expected) in [(true, "The bat sat"), (false, "The cat sat")] {
            let duration = 2.0
            let samples = makeAudio(seconds: duration, loudRoom: false, whisper: !isQuiet)
            let capture = ScriptedAudioCapture(duration: duration, samples: samples)
            let inserter = FakeInserter()
            let clock = ManualClock()
            let camera = ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: duration))
            let joiner = ScriptedLipJoiner(behavior: .rewrite(from: "bat", to: "cat"))
            let words = [
                ASRResult.Word(text: "the", start: 0.1, end: 0.4),
                ASRResult.Word(text: "bat", start: 0.5, end: 0.9),
                ASRResult.Word(text: "sat", start: 1.0, end: 1.4),
            ]
            let controller = makeController(
                capture: capture,
                inserter: inserter,
                asrText: "the bat sat",
                asrWords: words,
                duration: duration
            ) { [readyConfig] in
                LipReadingSource(config: readyConfig, camera: camera, joiner: joiner, nowSeconds: { clock.now })
            }

            await runDictation(controller, clock: clock, advanceBy: duration) {
                await capture.hear(samples)
            }
            let pasted = await inserter.insertedTexts
            XCTAssertEqual(pasted, [expected])
            if isQuiet {
                // REVIEW-2 Doubts: quiet takes must NEVER call isReady, beginTake, feedCut,
                // joinPiece, or cancelTake (zero GGUF/Metal load on quiet takes).
                XCTAssertEqual(joiner.isReadyCalls, 0, "isReady must never be called on a quiet take")
                XCTAssertEqual(joiner.beginTakeCalls, 0, "beginTake must never be called on a quiet take")
                XCTAssertEqual(joiner.feedCutCalls, 0, "feedCut must never be called on a quiet take")
                XCTAssertEqual(joiner.requests.count, 0)
                XCTAssertTrue(joiner.cancelledSessions.isEmpty)
            } else {
                XCTAssertEqual(joiner.isReadyCalls, 1)
                XCTAssertEqual(joiner.requests.count, 1)
            }
        }
    }

    func testCyrillicNoFaceSilentAndZeroDeadlineNeverCallIsReadyOrTouchReader() async {
        let duration = 2.0
        let loudSamples = makeAudio(seconds: duration, loudRoom: true)
        let silentSamples = [Float](repeating: 0, count: Int(duration * Double(sampleRate)))
        let cuts: [LipCutFrame] = (0..<50).map { i in
            LipCutFrame(
                timestampSeconds: Double(i) / 25.0,
                lip: [UInt8](repeating: 50, count: LipCutFrame.pixelsPerCrop),
                face: [UInt8](repeating: 50, count: LipCutFrame.pixelsPerCrop),
                faceSeen: true
            )
        }
        let seenSnapshot = LipCutTakeSnapshot(
            cameraUID: "cam",
            audioStartTimestamp: 0.0,
            audioEndTimestamp: duration,
            cuts: cuts
        )
        let unseenSnapshot = LipCutTakeSnapshot(
            cameraUID: "cam",
            audioStartTimestamp: 0.0,
            audioEndTimestamp: duration,
            cuts: [LipCutFrame.unseen(at: 0.1)]
        )
        let camera = ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: duration))

        struct Case {
            let label: String
            let text: String
            let samples: [Float]
            let snapshot: LipCutTakeSnapshot
            let deadline: Duration
            let expectedReason: LipReadingPolicy.SkipReason
        }
        let cases: [Case] = [
            Case(label: "cyrillic", text: "привет мир", samples: loudSamples, snapshot: seenSnapshot, deadline: .seconds(1), expectedReason: .languageUnsupported),
            Case(label: "noFace", text: "the bat sat", samples: loudSamples, snapshot: unseenSnapshot, deadline: .seconds(1), expectedReason: .noValidCrops),
            Case(label: "silentUnknown", text: "the bat sat", samples: silentSamples, snapshot: seenSnapshot, deadline: .seconds(1), expectedReason: .acousticsUnknown),
            Case(label: "zeroDeadline", text: "the bat sat", samples: loudSamples, snapshot: seenSnapshot, deadline: .zero, expectedReason: .timedOut),
        ]

        for c in cases {
            let joiner = ScriptedLipJoiner(behavior: .fixed("should never run"))
            let cfg = LipReadingPolicy.Configuration(
                isSwitchOn: true,
                developerModelPath: "/tmp/local-flare-q8.gguf",
                isModelFilePresent: true,
                isPlatformSupported: true,
                deadline: c.deadline
            )
            let source = LipReadingSource(config: cfg, camera: camera, joiner: joiner)
            let res = await LipReadingCoordinator.resolveTake(
                todayText: c.text,
                todayWords: timed(c.text),
                samples: c.samples,
                engineRun: 1,
                usedVoiceLock: false,
                needsVoiceLock: false,
                pictures: { c.snapshot },
                source: source,
                sessionID: DictationSessionID()
            )
            XCTAssertEqual(res, .init(text: c.text, source: .today, skipReason: c.expectedReason), c.label)
            XCTAssertEqual(joiner.isReadyCalls, 0, "\(c.label): isReady must not be called")
            XCTAssertEqual(joiner.beginTakeCalls, 0, "\(c.label): beginTake must not be called")
            XCTAssertEqual(joiner.feedCutCalls, 0, "\(c.label): feedCut must not be called")
            XCTAssertEqual(joiner.requests.count, 0, "\(c.label): joinPiece must not be called")
        }
    }

    func testSequentialTakesReceiveMonotonicTakeNumbers() async {
        let duration = 2.0
        let samples = makeAudio(seconds: duration, loudRoom: true)
        let capture = ScriptedAudioCapture(duration: duration, samples: samples)
        let inserter = FakeInserter()
        let clock = ManualClock()
        let camera = ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: duration))
        let joiner = ScriptedLipJoiner(behavior: .rewrite(from: "bat", to: "cat"))
        let words = [
            ASRResult.Word(text: "the", start: 0.1, end: 0.4),
            ASRResult.Word(text: "bat", start: 0.5, end: 0.9),
            ASRResult.Word(text: "sat", start: 1.0, end: 1.4),
        ]
        let controller = makeController(
            capture: capture,
            inserter: inserter,
            asrText: "the bat sat",
            asrWords: words,
            duration: duration
        ) { [readyConfig] in
            LipReadingSource(config: readyConfig, camera: camera, joiner: joiner, nowSeconds: { clock.now })
        }

        await runDictation(controller, clock: clock, advanceBy: duration)
        await runDictation(controller, clock: clock, advanceBy: duration)

        let pasted = await inserter.insertedTexts
        XCTAssertEqual(pasted, ["The cat sat", "The cat sat"])
        XCTAssertEqual(joiner.requests.count, 2)
        guard joiner.requests.count == 2 else { return }
        XCTAssertLessThan(joiner.requests[0].sessionID, joiner.requests[1].sessionID)
    }

    // MARK: - The clock, the owner and the ear's run

    private func timed(_ text: String) -> [ASRResult.Word] {
        text.split(separator: " ").enumerated().map {
            ASRResult.Word(text: String($1), start: 0.1 + 0.45 * Double($0), end: 0.45 + 0.45 * Double($0))
        }
    }

    /// Two seconds of "the bat sat", which the reader would make "the cat sat".
    private func makeBatTake(
        samples: [Float]? = nil,
        text: String = "the bat sat",
        words: [ASRResult.Word]? = nil,
        engineRun: UInt64? = 1,
        usedVoiceLock: Bool = false,
        camera: ScriptedLipCamera = ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: 2)),
        joiner: ScriptedLipJoiner = ScriptedLipJoiner(),
        pipeline: any TextProcessing = TextPipeline(),
        scoreSpan: AcousticSpanScorer? = nil,
        deadline: Duration = .seconds(30),
        deadlineClock: any LipDeadlineClock = ContinuousClock(),
        isVoiceLockOn: @escaping @MainActor @Sendable () -> Bool = { false }
    ) -> (
        controller: DictationController, capture: ScriptedAudioCapture, joiner: ScriptedLipJoiner,
        inserter: FakeInserter, clock: ManualClock
    ) {
        let samples = samples ?? makeAudio(seconds: 2, loudRoom: true)
        let duration = Double(samples.count) / Double(sampleRate)
        let capture = ScriptedAudioCapture(duration: duration, samples: samples)
        let inserter = FakeInserter()
        let clock = ManualClock()
        let config = LipReadingPolicy.Configuration(
            isSwitchOn: true, developerModelPath: readyConfig.developerModelPath, isModelFilePresent: true,
            isPlatformSupported: true, deadline: deadline
        )
        let controller = makeController(
            capture: capture, inserter: inserter, asrText: text, asrWords: words ?? timed(text), duration: duration,
            engineRun: engineRun, usedVoiceLock: usedVoiceLock, pipeline: pipeline, scoreSpan: scoreSpan
        ) {
            LipReadingSource(
                config: config, camera: camera, joiner: joiner, nowSeconds: { clock.now }, isVoiceLockOn: isVoiceLockOn
            ).withClock(deadlineClock)
        }
        return (controller, capture, joiner, inserter, clock)
    }

    /// The Mac returns a take before the camera starts. If startup fails, its snapshot
    /// is empty. Looking at the camera will not help until it opens.
    func testAFailedCameraIsNotReportedAsAMissingFace() async {
        for failed in [true, false] {
            let camera = ScriptedLipCamera(mode: failed ? .failedStart : .noFace)
            let source = LipReadingSource(config: readyConfig, camera: camera, joiner: ScriptedLipJoiner())
            let handle = LipTakeCaptureHandle(
                sessionID: DictationSessionID(), source: source, sound: LipLiveSound(acoustics: source.acoustics)
            )
            _ = await handle.finish(audioEndTimestamp: source.nowSeconds() + 1)
            let report = LipsReport(handle.sight, .spokenAloud)
            XCTAssertEqual(report.isCameraOpen, !failed)
            XCTAssertEqual(report.obstacle, failed ? .noCamera : .noFace)
        }
    }

    func testAbandoningATakeCancelsAPendingCameraStart() async {
        actor DelayedStart: LipCameraCapturing {
            let gate = Gate()
            var entered = false
            var cancelled: Bool?
            func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
                entered = true
                await gate.pass()
                cancelled = Task.isCancelled
                return nil
            }
            nonisolated func cancelAll() {}
        }
        let camera = DelayedStart()
        let source = LipReadingSource(config: readyConfig, camera: camera, joiner: ScriptedLipJoiner())
        let handle = LipTakeCaptureHandle(
            sessionID: DictationSessionID(), source: source, sound: LipLiveSound(acoustics: source.acoustics)
        )
        await waitUntil { await camera.entered }
        handle.cancel()
        await camera.gate.open()
        await waitUntil { await camera.cancelled != nil }
        let cancelled = await camera.cancelled
        XCTAssertEqual(cancelled, true)
    }

    /// Whoever wants to read the film after the camera was switched off comes too late: nobody
    /// would take the pictures out of the reader any more.
    func testAFilmIsNotReadAfterItsTakeIsOver() async {
        for isReadBefore in [false, true] {
            let joiner = ScriptedLipJoiner()
            let source = LipReadingSource(config: readyConfig, camera: ScriptedLipCamera(mode: .noFace), joiner: joiner)
            let take = DictationSessionID()
            let handle = LipTakeCaptureHandle(sessionID: take, source: source, sound: LipLiveSound(acoustics: source.acoustics))
            _ = await handle.finish(audioEndTimestamp: source.nowSeconds())
            if isReadBefore { XCTAssertTrue(handle.filmMayBeRead()) }
            handle.cancel()
            XCTAssertFalse(handle.filmMayBeRead())
            if isReadBefore { await waitUntil { joiner.cancelledSessions == [take] } }
        }
    }

    func testCameraThatNeverAnswersCostsNoMoreThanTheDeadline() async {
        let camera = ScriptedLipCamera(mode: .stuck)
        let take = makeBatTake(camera: camera, deadline: .milliseconds(150))
        take.controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { take.controller.state == .listening }
        take.clock.advance(by: 2)
        let released = ContinuousClock.now
        take.controller.stop()
        await waitUntil { take.controller.state == .idle }

        XCTAssertLessThan(released.duration(to: .now), .seconds(20))
        let pasted = await take.inserter.insertedTexts
        XCTAssertEqual(pasted, ["The bat sat"])
        // And it is told to let go, although it was already told to finish.
        await waitUntil { camera.cancelCount == 1 && camera.finishCount == 1 }
        XCTAssertFalse(camera.isActive)
    }

    func testClockStartsBeforeThePicturesAreWaitedFor() async {
        let joiner = ScriptedLipJoiner()
        let snapshot = LipCutTakeSnapshot(
            cameraUID: "cam", audioStartTimestamp: 0, audioEndTimestamp: 2,
            cuts: (0..<50).map { LipCutFrame(
                timestampSeconds: Double($0) / 25,
                lip: [UInt8](repeating: 9, count: LipCutFrame.pixelsPerCrop),
                face: [UInt8](repeating: 9, count: LipCutFrame.pixelsPerCrop), faceSeen: true
            ) }
        )
        let resolution = await LipReadingCoordinator.resolveTake(
            todayText: "the bat sat",
            todayWords: timed("the bat sat"),
            samples: makeAudio(seconds: 2, loudRoom: true),
            engineRun: 1,
            usedVoiceLock: false,
            needsVoiceLock: false,
            pictures: {
                try? await Task.sleep(for: .milliseconds(200))
                return snapshot
            },
            source: LipReadingSource(
                config: readyConfig, camera: ScriptedLipCamera(mode: .noPermission), joiner: joiner
            ),
            sessionID: DictationSessionID()
        )
        XCTAssertEqual(resolution, .init(text: "the cat sat", source: .joined, skipReason: nil))
        let left = joiner.requests.first?.deadline ?? .seconds(60)
        XCTAssertLessThanOrEqual(left, readyConfig.deadline - .milliseconds(200), "what the pictures took is gone")
    }

    func testPicturesGoToTheReaderWhileTheKeyIsHeldOnceTheRoomIsLoud() async {
        let take = makeBatTake()
        let start = take.clock.now
        await runDictation(take.controller, clock: take.clock, advanceBy: 2) {
            XCTAssertEqual(take.joiner.beginTakeCalls, 0, "nobody knows yet whether the room is loud")
            await take.capture.hear(self.makeAudio(seconds: 2, loudRoom: true))
            await self.waitUntil { take.joiner.feedCutCalls == 1 }
            XCTAssertEqual(take.joiner.requests.count, 0, "the join waits for today's text")
        }
        XCTAssertEqual(take.joiner.gridStarts, [start], "the clock of the key-down")
        let pasted = await take.inserter.insertedTexts
        XCTAssertEqual(pasted, ["The cat sat"])
    }

    func testReaderIsGivenBackWhenALoudTakeKeepsTodaysText() async {
        let take = makeBatTake(text: "привет мир")
        await runDictation(take.controller, clock: take.clock, advanceBy: 2) {
            await take.capture.hear(self.makeAudio(seconds: 2, loudRoom: true))
            await self.waitUntil { take.joiner.feedCutCalls == 1 }
        }
        await waitUntil { take.joiner.cancelCount == 1 }
        let pasted = await take.inserter.insertedTexts
        XCTAssertEqual(pasted, ["Привет мир"])
        XCTAssertEqual(take.joiner.requests.count, 0)
    }

    @MainActor private final class Lock {
        var isOn = false
        var wasAsked = false
    }

    func testVoiceLockTurnedOnWhileSpeakingKeepsWhatWasHeardWithoutIt() async {
        let lock = Lock()
        let take = makeBatTake(isVoiceLockOn: { lock.isOn })
        await runDictation(take.controller, clock: take.clock, advanceBy: 2) { lock.isOn = true }
        let pasted = await take.inserter.insertedTexts
        XCTAssertEqual(pasted, ["The bat sat"])
        XCTAssertEqual(take.joiner.requests.count, 0)
    }

    func testJoinUsesTheRunAndTheVoiceThatTodaysTextCameFrom() async {
        let take = makeBatTake(engineRun: 7, usedVoiceLock: true, isVoiceLockOn: { true })
        await runDictation(take.controller, clock: take.clock, advanceBy: 2)
        let pasted = await take.inserter.insertedTexts
        XCTAssertEqual(pasted, ["The cat sat"])
        XCTAssertEqual(take.joiner.requests.map(\.engineRun), [7])
        XCTAssertEqual(take.joiner.requests.map(\.useVoiceLock), [true])
    }

    /// The sound leaves a pause out and the pictures don't, so the mouth in the
    /// pause would be read for words from before it.
    func testAPausedTakeIsTheEarsAloneAndTheCameraGoesOff() async {
        let camera = ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: 2))
        let take = makeBatTake(camera: camera)
        await runDictation(take.controller, clock: take.clock, advanceBy: 2) {
            await self.waitUntil { camera.isActive }
            XCTAssertTrue(take.controller.setPaused(true))
            await self.waitUntil { !camera.isActive }
            XCTAssertTrue(take.controller.setPaused(false))
        }
        let pasted = await take.inserter.insertedTexts
        XCTAssertEqual(pasted, ["The bat sat"])
        XCTAssertEqual(take.joiner.requests.count, 0)
        XCTAssertEqual(camera.startCount, 1)
    }

    func testTextFromSeveralRunsAndLongTakesStayTodaysText() async {
        let loud = makeAudio(seconds: 12.5, loudRoom: true)
        for take in [makeBatTake(engineRun: nil), makeBatTake(samples: loud)] {
            await runDictation(take.controller, clock: take.clock, advanceBy: 2)
            let pasted = await take.inserter.insertedTexts
            XCTAssertEqual(pasted, ["The bat sat"])
            XCTAssertEqual(take.joiner.requests.count, 0)
            XCTAssertEqual(take.joiner.isReadyCalls, 0)
        }
    }

    /// The reader gives back what it was asked, and still nothing may go missing:
    /// "not" has no time, so it belongs to no stretch of the take.
    func testAWordWithoutATimeIsNeverLost() async {
        let words = timed("please do not send").filter { $0.text != "not" }
        for camera in [
            ScriptedLipCamera(mode: .normal(delaySeconds: 1.2, durationSeconds: 2)),
            ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: 2)),
        ] {
            let take = makeBatTake(text: "please do not send", words: words, camera: camera)
            await runDictation(take.controller, clock: take.clock, advanceBy: 2)
            let pasted = await take.inserter.insertedTexts
            XCTAssertEqual(pasted, ["Please do not send"])
            XCTAssertEqual(take.joiner.requests.count, 0, "without a time for every word the lips change nothing")
            XCTAssertEqual(take.joiner.isReadyCalls, 0)
        }
    }

    func testOneTimeForSeveralWordsCannotAuthorizeARewrite() async {
        let words = [ASRResult.Word(text: "the bat sat", start: 0.1, end: 1.5)]
        let take = makeBatTake(words: words)
        await runDictation(take.controller, clock: take.clock, advanceBy: 2)
        let pasted = await take.inserter.insertedTexts
        XCTAssertEqual(pasted, ["The bat sat"])
        XCTAssertEqual(take.joiner.isReadyCalls, 0)
        XCTAssertTrue(take.joiner.requests.isEmpty)
    }

    func testOnlyATakeWithTheCameraIsListenedToWhileItRuns() async {
        let take = makeBatTake()
        await runDictation(take.controller, clock: take.clock, advanceBy: 2)
        take.controller.lipReading = nil
        await runDictation(take.controller, clock: take.clock, advanceBy: 2)
        let looks = await take.capture.looks
        XCTAssertEqual(looks, [.betweenPauses, nil])
    }

    // MARK: - One decision, right before the paste

    /// Voice Lock comes on while the lips are read. The ear listened without it,
    /// so nobody checked whose words the lips bring.
    func testVoiceLockTurnedOnWhileTheLipsAreReadKeepsTodaysText() async {
        for turnsOn in [true, false] {
            let lock = Lock()
            let gate = Gate()
            let joiner = ScriptedLipJoiner(behavior: .gated(gate, replacement: "the cat sat"))
            let take = makeBatTake(joiner: joiner, deadline: .seconds(5), isVoiceLockOn: { lock.isOn })
            take.controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await waitUntil { take.controller.state == .listening }
            take.clock.advance(by: 2)
            take.controller.stop()
            await waitUntil { joiner.requests.count == 1 }
            lock.isOn = turnsOn
            await gate.open()
            await waitUntil { take.controller.state == .idle }
            let pasted = await take.inserter.insertedTexts
            XCTAssertEqual(pasted, [turnsOn ? "The bat sat" : "The cat sat"])
        }
    }

    func testVoiceLockEnabledByTheInsertionObserverStillVetoesTheJoin() async {
        let lock = Lock()
        let take = makeBatTake(isVoiceLockOn: { lock.isOn })
        take.controller.onStateChange = { state in
            if state == .inserting { lock.isOn = true }
        }
        await runDictation(take.controller, clock: take.clock, advanceBy: 2)
        XCTAssertTrue(lock.isOn)
        XCTAssertEqual(take.joiner.requests.count, 1)
        let pasted = await take.inserter.insertedTexts
        XCTAssertEqual(pasted, ["The bat sat"])
    }

    /// The join is ready before the final voice check suspends. At paste
    /// time it must still be allowed, current and in time.
    func testReadyJoinCanBeWithdrawnBeforePaste() async {
        enum Change { case none, lockOn, atDeadline, expired, cancelled }
        for change in [Change.none, .lockOn, .atDeadline, .expired, .cancelled] {
            let lock = Lock()
            let budget = ManualLipClock()
            let checkingVoice = LipSignal()
            let gate = Gate()
            let take = makeBatTake(
                deadline: .milliseconds(500), deadlineClock: budget, isVoiceLockOn: { lock.isOn }
            )
            take.controller.evaluateVoiceLock = { _ in
                lock.wasAsked = true
                checkingVoice.send()
                await gate.pass()
                return .keep(.speakerMatched)
            }
            take.controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await waitForState(.listening, of: take.controller)
            take.clock.advance(by: 2)
            take.controller.stop()
            await expectSignal(checkingVoice)
            XCTAssertTrue(lock.wasAsked)
            XCTAssertEqual(take.joiner.requests.count, 1)
            XCTAssertEqual(take.joiner.requests.first?.deadline, .milliseconds(500))
            switch change {
            case .none: break
            case .lockOn: lock.isOn = true
            case .atDeadline: budget.advance(by: .milliseconds(500))
            case .expired: budget.advance(by: .milliseconds(510))
            case .cancelled: take.controller.cancelLipReadingCamera()
            }
            await gate.open()
            await waitForState(.idle, of: take.controller)
            let pasted = await take.inserter.insertedTexts
            XCTAssertEqual(pasted, [change == .none ? "The cat sat" : "The bat sat"], "\(change)")
        }
    }

    func testMicrophoneLossStopsQueuedCameraBeforeFirstTakeFinishes() async throws {
        for preserve in [true, false] {
            let camera = ScriptedLipCamera(mode: .normal(delaySeconds: 0, durationSeconds: 2))
            let take = makeBatTake(camera: camera)
            let checking = LipSignal(), gate = Gate()
            take.controller.evaluateVoiceLock = { _ in
                checking.send()
                await gate.pass()
                return .keep(.speakerMatched)
            }
            take.controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await waitForState(.listening, of: take.controller)
            take.clock.advance(by: 2)
            take.controller.stop()
            await expectSignal(checking)
            take.controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await waitUntil { camera.isActive && camera.startCount == 2 }
            let second = try XCTUnwrap(camera.activeSessionID)
            if preserve {
                take.controller.preserveActiveRecording(session: second, reason: "microphone lost")
            } else {
                take.controller.interrupt(session: second, reason: "microphone lost")
            }
            await waitUntil { !camera.isActive }
            XCTAssertFalse(camera.isActive, "no microphone left, first take still held")
            await gate.open()
            await waitUntil { take.controller.state == .idle }
            let pasted = await take.inserter.insertedTexts
            XCTAssertEqual(pasted, ["The bat sat"])
        }
    }

    func testNewTakeSupersedesAReadyJoinWhileThePasteWaits() async {
        let lock = Lock()
        let gate = Gate()
        let take = makeBatTake(deadline: .seconds(5))
        take.controller.evaluateVoiceLock = { _ in
            lock.wasAsked = true
            await gate.pass()
            return .keep(.speakerMatched)
        }
        take.controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { take.controller.state == .listening }
        take.clock.advance(by: 2)
        take.controller.stop()
        await waitUntil { lock.wasAsked }
        XCTAssertEqual(take.joiner.requests.count, 1)
        take.controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { await take.capture.startCount == 2 }
        await gate.open()
        let early = await take.inserter.insertedTexts
        XCTAssertTrue(early.isEmpty)
        take.clock.advance(by: 2)
        take.controller.stop()
        await waitUntil { take.controller.state == .idle }
        let pasted = await take.inserter.insertedTexts
        XCTAssertEqual(pasted, ["The bat sat", "The cat sat"])
    }

    /// The reader answers in time. Only the recipient is delayed.
    func testAnswerThatIsPickedUpAfterTheDeadlineIsLate() async {
        for delay in [Duration.milliseconds(399), .milliseconds(400), .milliseconds(800)] {
            let budget = ManualLipClock()
            let joiner = ScriptedLipJoiner(behavior: .delayedPickup(delay, clock: budget))
            let take = makeBatTake(joiner: joiner, deadline: .milliseconds(400), deadlineClock: budget)
            take.controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await waitForState(.listening, of: take.controller)
            take.clock.advance(by: 2)
            take.controller.stop()
            await waitForState(.idle, of: take.controller)
            let pasted = await take.inserter.insertedTexts
            XCTAssertEqual(pasted, [delay < .milliseconds(400) ? "The cat sat" : "The bat sat"], "\(delay)")
            XCTAssertEqual(joiner.requests.count, 1)
            XCTAssertEqual(joiner.requests.first?.deadline, .milliseconds(400))
            XCTAssertTrue(budget.expiredDeadlines.isEmpty, "the reader won the race before pickup")
        }
    }

    func testSlowFormattingCannotHoldTodaysTextPastTheDeadline() async {
        struct Stalled: TextProcessing {
            let entered = LipSignal()
            let release = DispatchSemaphore(value: 0)
            nonisolated func run(_ recognized: String) -> TextPipeline.Run {
                if recognized.contains("cat") {
                    // Only the synchronous formatter blocks. Keep it blocked
                    // through the paste, even if its task is cancelled.
                    entered.send()
                    release.wait()
                }
                return TextPipeline().run(recognized)
            }
        }
        let pipeline = Stalled()
        defer { pipeline.release.signal() }
        let budget = ManualLipClock()
        // Spend part of the same budget before the formatter starts.
        let joiner = ScriptedLipJoiner(behavior: .delayedPickup(.milliseconds(100), clock: budget))
        let take = makeBatTake(
            joiner: joiner, pipeline: pipeline, deadline: .milliseconds(300), deadlineClock: budget
        )
        let started = budget.now
        take.controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitForState(.listening, of: take.controller)
        take.clock.advance(by: 2)
        take.controller.stop()
        await expectSignal(pipeline.entered)
        XCTAssertEqual(take.joiner.requests.first?.deadline, .milliseconds(300))
        XCTAssertEqual(started.duration(to: budget.now), .milliseconds(100))
        let before = await take.inserter.insertedTexts
        XCTAssertTrue(before.isEmpty)
        budget.advance(by: .milliseconds(200))
        await waitForState(.idle, of: take.controller)
        XCTAssertEqual(budget.expiredDeadlines, [started.advanced(by: .milliseconds(300))])
        XCTAssertEqual(started.duration(to: budget.now), .milliseconds(300))
        XCTAssertLessThan(started.duration(to: budget.now), .seconds(1))
        let pasted = await take.inserter.insertedTexts
        XCTAssertEqual(pasted, ["The bat sat"])
    }

    func testInvalidTimeFallsBackEvenWithASpellingScorer() async {
        var words = timed("the bat sat")
        words[1] = ASRResult.Word(text: "bat", start: .nan, end: .infinity)
        let take = makeBatTake(words: words, scoreSpan: { _, _, _ in nil })
        await runDictation(take.controller, clock: take.clock, advanceBy: 2)
        let pasted = await take.inserter.insertedTexts
        XCTAssertEqual(pasted, ["The bat sat"])
        XCTAssertTrue(take.joiner.requests.isEmpty)
    }

    func testReaderThatIsSlowToStopTakesNothingFromAnAnswerInTime() async {
        let take = makeBatTake(joiner: ScriptedLipJoiner(cancelTakes: .seconds(2)))
        await runDictation(take.controller, clock: take.clock, advanceBy: 2)
        let pasted = await take.inserter.insertedTexts
        XCTAssertEqual(pasted, ["The cat sat"])
    }

    /// The field on the screen says "MoonPetal" and the person said "moon petal". Whether
    /// the lips agree with the ear or change another word, the sound decides.
    func testAReaderThatAgreesCountsAsOneReadingWithZeroChanges() async {
        let joiner = ScriptedLipJoiner(behavior: .rewrite(from: "bat", to: "bat"))
        let take = makeBatTake(joiner: joiner)
        var signs: [TakeSigns] = []
        take.controller.onTakeSigns = { signs.append($0) }
        await runDictation(take.controller, clock: take.clock, advanceBy: 2)
        XCTAssertEqual(joiner.requests.count, 1)
        XCTAssertEqual(signs.count, 1)
        XCTAssertEqual(signs.first?.counted(at: .now).lipWords, 0)
        let pasted = await take.inserter.insertedTexts
        XCTAssertEqual(pasted, ["The bat sat"])
    }

    func testTheSoundStillDecidesTheSpellingAfterTheLips() async {
        let pipeline = TextPipeline(context: DictationContext(fieldTerms: ["MoonPetal"]))
        let scorer: AcousticSpanScorer = { text, _, _ in text == "MoonPetal" ? -5.2 : -0.8 }
        let cases: [(seen: String, scoreSpan: AcousticSpanScorer?, expected: String)] = [
            ("bat", scorer, "Try moon petal bat."),
            ("cat", scorer, "Try moon petal cat."),
            ("cat", nil, "Try MoonPetal cat."),
        ]
        for (seen, scoreSpan, expected) in cases {
            let joiner = ScriptedLipJoiner(behavior: .rewrite(from: "bat", to: seen))
            let take = makeBatTake(text: "Try moon petal bat.", joiner: joiner, pipeline: pipeline, scoreSpan: scoreSpan)
            await runDictation(take.controller, clock: take.clock, advanceBy: 2)
            let pasted = await take.inserter.insertedTexts
            XCTAssertEqual(pasted, [expected])
            XCTAssertEqual(joiner.requests.count, 1)
        }
    }

    func testTheSecondEarIsStillAskedAndItsSpellingStays() async {
        let heard = "we meet at the harber tomorrow"
        let unsure = timed(heard).map {
            ASRResult.Word(text: $0.text, start: $0.start, end: $0.end, confidence: 0.5)
        }
        for seen in ["meet", "beat"] {
            let joiner = ScriptedLipJoiner(behavior: .rewrite(from: "meet", to: seen))
            let take = makeBatTake(
                samples: makeAudio(seconds: 3, loudRoom: true), text: heard, words: unsure, joiner: joiner,
                deadlineClock: ManualLipClock()
            )
            take.controller.secondEar = {
                SecondEarSource(
                    taught: [], readers: [.english: { _, _ in "We meet at the harbor tomorrow." }], isEnglish: { _ in true }
                )
            }
            await runDictation(take.controller, clock: take.clock, advanceBy: 3)
            let pasted = await take.inserter.insertedTexts
            XCTAssertEqual(pasted, ["We \(seen) at the harbor tomorrow"])
            XCTAssertEqual(joiner.requests.count, 1)
            XCTAssertEqual(joiner.requests.first?.todayText, "we meet at the harbor tomorrow")
        }
    }

    /// Return sends a message, and that can't be taken back.
    func testTheLipsNeverPressReturn() async {
        let take = makeBatTake(
            joiner: ScriptedLipJoiner(behavior: .fixed("the bat sat. Send it.")),
            pipeline: TextPipeline(allowPressReturnCommand: true)
        )
        await runDictation(take.controller, clock: take.clock, advanceBy: 2)
        let pasted = await take.inserter.insertedTexts
        let presses = await take.inserter.returnPresses
        XCTAssertEqual(pasted, ["The bat sat"])
        XCTAssertEqual(presses, 0)
    }

    func testSpeechWithoutAPauseInALoudRoomOpensTheLipsWhileTheKeyIsHeld() async {
        let sound = LipLiveSound(acoustics: WhenToLook())
        sound.submit(.unbroken(samples: makeAudio(seconds: 2, loudRoom: true), baseOffset: 0))
        await waitUntil { sound.isOpen }
        XCTAssertTrue(sound.isOpen)
    }

    func testASpokenInstructionForASelectionIsTheEarsAlone() async {
        let take = makeBatTake()
        take.controller.transformBeforeInsert = { text, _ in "Edited: " + text }
        await runDictation(take.controller, clock: take.clock, advanceBy: 2)
        let pasted = await take.inserter.insertedTexts
        XCTAssertEqual(pasted, ["Edited: The bat sat"])
        XCTAssertEqual(take.joiner.requests.count, 0)
    }

    func testWordsThatTheLipsLeftAloneKeepTheirTimes() {
        let heard = timed("we will meet bat noon")
        let more = LipReadingCoordinator.realignWords(heard, to: "we will meet them at noon")
        XCTAssertEqual(more.map(\.text), ["we", "will", "meet", "them", "at", "noon"])
        XCTAssertEqual(Array(more.prefix(3)), Array(heard.prefix(3)))
        XCTAssertEqual(more.last, heard.last)
        XCTAssertEqual(more[3].start, heard[3].start, accuracy: 1e-9)
        XCTAssertEqual(more[4].end, heard[3].end, accuracy: 1e-9)

        let fewer = LipReadingCoordinator.realignWords(heard, to: "we will noon")
        XCTAssertEqual(fewer, [heard[0], heard[1], heard[4]])

        let inserted = LipReadingCoordinator.realignWords(heard, to: "we will not meet bat noon")
        XCTAssertEqual(inserted[2].text, "not")
        XCTAssertEqual(inserted[2].start, heard[1].end, accuracy: 1e-9)
        XCTAssertEqual(inserted[2].end, heard[2].start, accuracy: 1e-9)
        XCTAssertEqual(Array(inserted.suffix(3)), Array(heard.suffix(3)))
    }
}
