import XCTest
@testable import DictationCore

/// Proves that the second ear and the lips compose in order:
/// second ear first, then lips on its text and words in the time that is left,
/// falling back to lips on Voice 5.1's text if the second ear is late, and to
/// today's text at once if both are late, under every existing limit.
@MainActor
final class SecondEarAndLipsTests: XCTestCase {
    private let sampleRate = 16_000

    private struct Signal: Sendable {
        private let pair = AsyncStream.makeStream(of: Void.self)
        func send() { pair.continuation.finish() }
        func wait() async { for await _ in pair.stream {} }
    }

    private final class ManualClock: LipDeadlineClock, @unchecked Sendable {
        typealias Instant = ContinuousClock.Instant
        let minimumResolution: Duration = .nanoseconds(1)
        private let lock = NSLock()
        private var current = ContinuousClock.now
        private var sleepers: [UUID: (deadline: Instant, signal: Signal)] = [:]

        var now: Instant { lock.withLock { current } }

        func advance(by duration: Duration) {
            let due = lock.withLock {
                current = current.advanced(by: duration)
                return sleepers.values.filter { $0.deadline <= current }.map(\.signal)
            }
            for signal in due { signal.send() }
        }

        func sleep(until deadline: Instant, tolerance: Duration?) async throws {
            let id = UUID()
            let signal = Signal()
            let waiting = lock.withLock {
                guard current < deadline else { return false }
                sleepers[id] = (deadline, signal)
                return true
            }
            if waiting {
                await signal.wait()
                _ = lock.withLock { sleepers.removeValue(forKey: id) }
            }
            try Task.checkCancellation()
        }
    }

    private final class WallClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Double = 100.0
        var now: Double { lock.withLock { current } }
        func advance(by seconds: Double) { lock.withLock { current += seconds } }
    }

    private struct FixedAcoustics: LipAcousticClassifying {
        let condition: LipReadingPolicy.AcousticCondition
        func classify(samples: [Float], sampleRate: Int) -> LipReadingPolicy.AcousticCondition { condition }
    }

    private final class EventLog: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        var entries: [String] { lock.withLock { items } }
        func record(_ item: String) { lock.withLock { items.append(item) } }
    }

    private actor FakeCapture: AudioCapturing {
        private let duration: TimeInterval
        private let samples: [Float]
        private(set) var startCount = 0
        private let file = URL(fileURLWithPath: "/tmp/second-ear-and-lips-test.wav")

        init(seconds: Double) {
            duration = seconds
            samples = [Float](repeating: 0.25, count: Int(seconds * 16_000))
        }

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

    private final class FakeCamera: LipCameraCapturing, @unchecked Sendable {
        private final class Take: LipCameraTake, @unchecked Sendable {
            let sessionID: DictationSessionID
            let cuts: AsyncStream<LipCutFrame>
            private let continuation: AsyncStream<LipCutFrame>.Continuation
            private weak var owner: FakeCamera?

            init(sessionID: DictationSessionID, owner: FakeCamera) {
                self.sessionID = sessionID
                self.owner = owner
                let (stream, cont) = AsyncStream.makeStream(of: LipCutFrame.self)
                self.cuts = stream
                self.continuation = cont
            }

            func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
                continuation.finish()
                return owner?.finish(session: sessionID, end: audioEndTimestamp) ?? .empty
            }

            func cancel() async {
                continuation.finish()
                owner?.cancel(session: sessionID)
            }
        }

        private let delaySeconds: Double
        private let durationSeconds: Double
        private let lock = NSLock()
        private var activeSession: DictationSessionID?
        private var activeStart: Double = 0
        private var _startCount = 0

        init(delaySeconds: Double = 0, durationSeconds: Double = 2.0) {
            self.delaySeconds = delaySeconds
            self.durationSeconds = durationSeconds
        }

        var startCount: Int { lock.withLock { _startCount } }
        var isActive: Bool { lock.withLock { activeSession != nil } }

        func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
            lock.withLock {
                _startCount += 1
                activeSession = session
                activeStart = audioStartTimestamp
            }
            return Take(sessionID: session, owner: self)
        }

        private func finish(session: DictationSessionID, end: Double) -> LipCutTakeSnapshot {
            let (ok, start): (Bool, Double) = lock.withLock {
                guard activeSession == session else { return (false, 0) }
                let s = activeStart
                activeSession = nil
                return (true, s)
            }
            guard ok else { return .empty }
            let span = max(durationSeconds, max(0, end - start))
            var cuts: [LipCutFrame] = []
            var idx = 0
            while true {
                let t = start + delaySeconds + Double(idx) / 25.0
                if t >= start + span - 1e-9 { break }
                cuts.append(LipCutFrame(
                    timestampSeconds: t,
                    lip: [UInt8](repeating: 42, count: LipCutFrame.pixelsPerCrop),
                    face: [UInt8](repeating: 42, count: LipCutFrame.pixelsPerCrop),
                    faceSeen: true
                ))
                idx += 1
            }
            return LipCutTakeSnapshot(
                cameraUID: "fake-cam",
                audioStartTimestamp: start,
                audioEndTimestamp: end,
                cuts: cuts
            )
        }

        private func cancel(session: DictationSessionID) {
            lock.withLock {
                if activeSession == session { activeSession = nil }
            }
        }

        func cancelAll() {
            lock.withLock { activeSession = nil }
        }
    }

    private final class ScriptedJoiner: LipPieceJoining, @unchecked Sendable {
        private let lock = NSLock()
        private var handler: @Sendable (LipPieceJoinRequest) async throws -> LipPieceJoinResult?
        private var _requests: [LipPieceJoinRequest] = []
        private var _cancelled: [DictationSessionID] = []

        init(handler: @escaping @Sendable (LipPieceJoinRequest) async throws -> LipPieceJoinResult?) {
            self.handler = handler
        }

        var isReady: Bool { true }
        var requests: [LipPieceJoinRequest] { lock.withLock { _requests } }
        var cancelled: [DictationSessionID] { lock.withLock { _cancelled } }

        func setHandler(_ handler: @escaping @Sendable (LipPieceJoinRequest) async throws -> LipPieceJoinResult?) {
            lock.withLock { self.handler = handler }
        }

        func cancelTake(session: DictationSessionID) async {
            lock.withLock { _cancelled.append(session) }
        }

        func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? {
            let fn = lock.withLock { () -> @Sendable (LipPieceJoinRequest) async throws -> LipPieceJoinResult? in
                _requests.append(request)
                return handler
            }
            return try await fn(request)
        }
    }

    // MARK: - Helpers

    private func timed(_ text: String, confidence: Double? = 0.5, step: Double = 0.3) -> [ASRResult.Word] {
        text.split(separator: " ").enumerated().map { idx, tok in
            ASRResult.Word(
                text: String(tok),
                start: 0.05 + Double(idx) * step,
                end: 0.05 + Double(idx) * step + step * 0.85,
                confidence: confidence
            )
        }
    }

    private func waitUntil(_ condition: @MainActor () async -> Bool) async {
        for _ in 0..<30_000 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("timed out waiting for condition")
    }

    private func makeHarness(
        asrText: String,
        asrWords: [ASRResult.Word]? = nil,
        seconds: Double = 2.0,
        usedVoiceLock: Bool = false,
        strangerAlone: Bool = false,
        isVoiceLockOn: @escaping @MainActor @Sendable () -> Bool = { false },
        pipeline: any TextProcessing = TextPipeline(),
        taught: [DictionaryReplacement] = [],
        cameraDelay: Double = 0,
        lipDeadline: Duration = .milliseconds(1_000),
        lipClock: any LipDeadlineClock = ContinuousClock(),
        secondEarReader: @escaping SecondEarSource.Reader,
        joiner: ScriptedJoiner
    ) -> (
        controller: DictationController,
        capture: FakeCapture,
        inserter: FakeInserter,
        camera: FakeCamera,
        wall: WallClock
    ) {
        let capture = FakeCapture(seconds: seconds)
        let inserter = FakeInserter()
        let camera = FakeCamera(delaySeconds: cameraDelay, durationSeconds: seconds)
        let wall = WallClock()
        let words = asrWords ?? timed(asrText)
        let recognized = ASRResult(
            text: asrText,
            words: words,
            audioDuration: seconds,
            processingDuration: 0.01,
            usedSpeakerConditioning: usedVoiceLock, strangerAlone: strangerAlone,
            engineRun: 1
        )
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in recognized },
            transcribeSamples: { _ in recognized },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in pipeline }
        )
        controller.secondEar = {
            SecondEarSource(
                taught: taught,
                readers: [.english: secondEarReader],
                isEnglish: { _ in true }
            )
        }
        let config = LipReadingPolicy.Configuration(
            isSwitchOn: true,
            developerModelPath: "/tmp/local-flare-q8.gguf",
            isModelFilePresent: true,
            isPlatformSupported: true,
            deadline: lipDeadline
        )
        controller.lipReading = {
            var source = LipReadingSource(
                config: config,
                camera: camera,
                joiner: joiner,
                acoustics: FixedAcoustics(condition: .loudRoom),
                nowSeconds: { wall.now },
                isVoiceLockOn: isVoiceLockOn
            )
            source.deadlineClock = lipClock
            return source
        }
        return (controller, capture, inserter, camera, wall)
    }

    private func dictate(_ controller: DictationController, wall: WallClock, seconds: Double) async -> [String] {
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        wall.advance(by: seconds)
        controller.stop()
        await waitUntil { controller.state == .idle }
        return []
    }

    // MARK: - 1. Composition & order (these fail before the repair)

    func testALowVoiceMatchDoesNotOverruleTheLipsOrASecondReading() async {
        for lips in [true, false] {
            let joiner = ScriptedJoiner { req in
                LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "meet", with: "beat"))
            }
            let h = makeHarness(
                asrText: "we meet at the harber tomorrow", seconds: 2.5,
                usedVoiceLock: true, strangerAlone: true, isVoiceLockOn: { true },
                secondEarReader: { _, _ in "We meet at the harbor tomorrow." }, joiner: joiner
            )
            if lips { h.controller.secondEar = nil } else { h.controller.lipReading = nil }
            _ = await dictate(h.controller, wall: h.wall, seconds: 2.5)
            let pasted = await h.inserter.insertedTexts
            XCTAssertEqual(pasted, [lips ? "We beat at the harber tomorrow" : "We meet at the harbor tomorrow"])
        }
    }

    func testSecondEarAndLipsAddUpOnDifferentWords() async {
        let joiner = ScriptedJoiner { req in
            LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "meet", with: "beat"))
        }
        let h = makeHarness(
            asrText: "we meet at the harber tomorrow",
            seconds: 2.5,
            secondEarReader: { _, _ in "We meet at the harbor tomorrow." },
            joiner: joiner
        )
        _ = await dictate(h.controller, wall: h.wall, seconds: 2.5)

        let pasted = await h.inserter.insertedTexts
        XCTAssertEqual(pasted, ["We beat at the harbor tomorrow"], "second ear and lips must add up instead of throwing away lips")
        XCTAssertEqual(joiner.requests.count, 1)
        XCTAssertEqual(joiner.requests.first?.todayText, "we meet at the harbor tomorrow")
    }

    func testSecondEarRunsBeforeLipsAndLipsSeeSecondEarWords() async {
        let log = EventLog()
        let joiner = ScriptedJoiner { req in
            log.record("lips:\(req.todayText)")
            return LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "bat", with: "cat"))
        }
        // Second ear splits "thebat" -> "the bat" (changing word count & timestamps) and fixes "harber" -> "harbor".
        let h = makeHarness(
            asrText: "we saw thebat at the harber",
            seconds: 2.5,
            secondEarReader: { _, _ in
                log.record("secondEar.start")
                try? await Task.sleep(for: .milliseconds(20))
                log.record("secondEar.end")
                return "We saw the bat at the harbor."
            },
            joiner: joiner
        )
        _ = await dictate(h.controller, wall: h.wall, seconds: 2.5)

        let pasted = await h.inserter.insertedTexts
        XCTAssertEqual(pasted, ["We saw the cat at the harbor"])
        XCTAssertEqual(log.entries, ["secondEar.start", "secondEar.end", "lips:we saw the bat at the harbor"])
    }

    func testLipsReceiveOnlyRemainingBudgetAfterSecondEar() async {
        let budget = ManualClock()
        let joiner = ScriptedJoiner { req in
            LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "meet", with: "beat"))
        }
        let h = makeHarness(
            asrText: "we meet at the harber tomorrow",
            seconds: 2.5,
            lipDeadline: .milliseconds(1_000),
            lipClock: budget,
            secondEarReader: { _, _ in
                budget.advance(by: .milliseconds(350))
                return "We meet at the harbor tomorrow."
            },
            joiner: joiner
        )
        _ = await dictate(h.controller, wall: h.wall, seconds: 2.5)

        let pasted = await h.inserter.insertedTexts
        XCTAssertEqual(pasted, ["We beat at the harbor tomorrow"])
        XCTAssertEqual(joiner.requests.count, 1)
        XCTAssertEqual(joiner.requests.first?.deadline, .milliseconds(650))
    }

    func testSecondEarUsingFullBudgetSkipsLipsWithoutExtraWait() async {
        let budget = ManualClock()
        let joiner = ScriptedJoiner { req in
            LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "meet", with: "beat"))
        }
        let h = makeHarness(
            asrText: "we meet at the harber tomorrow",
            seconds: 2.5,
            lipDeadline: .milliseconds(1_000),
            lipClock: budget,
            secondEarReader: { _, _ in
                budget.advance(by: .milliseconds(1_000))
                return "We meet at the harbor tomorrow."
            },
            joiner: joiner
        )
        _ = await dictate(h.controller, wall: h.wall, seconds: 2.5)

        let pasted = await h.inserter.insertedTexts
        XCTAssertEqual(pasted, ["We meet at the harbor tomorrow"])
        XCTAssertTrue(joiner.requests.isEmpty, "when no lip budget remains, lips must not run")
    }

    func testLateSecondEarFallsBackToLipsOnVoice51TextInRemainingTime() async {
        let stuckSecondEar = Gate()
        let log = EventLog()
        let joiner = ScriptedJoiner { req in
            log.record("lips:\(req.todayText)")
            return LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "bat", with: "cat"))
        }
        // 2.0 s take -> SecondEarSource.limit = 780 ms; lip deadline = 1,000 ms -> ~220 ms left for lips.
        let h = makeHarness(
            asrText: "we saw the bat today",
            seconds: 2.0,
            lipDeadline: .milliseconds(1_000),
            secondEarReader: { _, _ in
                log.record("secondEar.start")
                await stuckSecondEar.pass()
                return "We saw the bat tomorrow."
            },
            joiner: joiner
        )
        let started = ContinuousClock.now
        _ = await dictate(h.controller, wall: h.wall, seconds: 2.0)
        let elapsed = started.duration(to: .now)
        await stuckSecondEar.open()

        let pasted = await h.inserter.insertedTexts
        XCTAssertEqual(pasted, ["We saw the cat today"])
        XCTAssertEqual(log.entries, ["secondEar.start", "lips:we saw the bat today"])
        XCTAssertEqual(joiner.requests.count, 1)
        XCTAssertLessThan(joiner.requests[0].deadline, .milliseconds(500), "lips must receive only the time remaining after second ear timed out")
        XCTAssertLessThan(elapsed, .milliseconds(1_300))
    }

    func testBothLateReturnsTodaysTextAtOnceWithoutAddedWait() async {
        let stuckSecondEar = Gate()
        let stuckLips = Gate()
        let joiner = ScriptedJoiner { _ in
            await stuckLips.pass()
            return LipPieceJoinResult(joinedText: "we saw the cat today")
        }
        // 2.0 s take -> SecondEarSource.limit = 780 ms, lip deadline = 1,000 ms.
        // Shared budget means total wait is ~1,000 ms, NOT 1,000 + 780 = 1,780 ms!
        let h = makeHarness(
            asrText: "we saw the bat today",
            seconds: 2.0,
            lipDeadline: .milliseconds(1_000),
            secondEarReader: { _, _ in
                await stuckSecondEar.pass()
                return "We saw the bat tomorrow."
            },
            joiner: joiner
        )
        h.controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { h.controller.state == .listening }
        h.wall.advance(by: 2.0)
        let released = ContinuousClock.now
        h.controller.stop()
        await waitUntil { h.controller.state == .idle }
        let waited = released.duration(to: .now)

        await stuckSecondEar.open()
        await stuckLips.open()

        let pasted = await h.inserter.insertedTexts
        XCTAssertEqual(pasted, ["We saw the bat today"])
        XCTAssertLessThan(waited, .milliseconds(1_450), "both late must not stack second-ear and lip deadlines")
    }

    // MARK: - 2. Existing limits preserved when both helpers run

    func testSecondEarWordsInEarOnlySpanStayWhileLipsFixAudioVisualSpan() async {
        // Camera starts 1.0 s late: "we harber" has no face (ear-only), "and bat today" has face (audio-visual).
        let words = [
            ASRResult.Word(text: "we", start: 0.05, end: 0.30, confidence: 0.5),
            ASRResult.Word(text: "harber", start: 0.35, end: 0.80, confidence: 0.5),
            ASRResult.Word(text: "and", start: 1.15, end: 1.40, confidence: 0.5),
            ASRResult.Word(text: "bat", start: 1.50, end: 1.90, confidence: 0.5),
            ASRResult.Word(text: "today", start: 2.00, end: 2.40, confidence: 0.5),
        ]
        let joiner = ScriptedJoiner { req in
            LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "bat", with: "cat"))
        }
        let h = makeHarness(
            asrText: "we harber and bat today",
            asrWords: words,
            seconds: 3.0,
            cameraDelay: 1.0,
            secondEarReader: { _, _ in "We harbor and bat today." },
            joiner: joiner
        )
        _ = await dictate(h.controller, wall: h.wall, seconds: 3.0)

        let pasted = await h.inserter.insertedTexts
        XCTAssertEqual(pasted, ["We harbor and cat today"])
        XCTAssertEqual(joiner.requests.count, 1)
        XCTAssertEqual(joiner.requests.first?.todayText, "and bat today")
    }

    func testLimitsVoiceLockCommandEmptyTextDictionaryCancelAndTakeNumber() async {
        // (a) Voice Lock turned on without speaker conditioning vetoes lips, keeps second ear's text.
        do {
            let joiner = ScriptedJoiner { req in
                LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "meet", with: "beat"))
            }
            let h = makeHarness(
                asrText: "we meet at the harber tomorrow",
                seconds: 2.5,
                usedVoiceLock: false,
                isVoiceLockOn: { true },
                secondEarReader: { _, _ in "We meet at the harbor tomorrow." },
                joiner: joiner
            )
            _ = await dictate(h.controller, wall: h.wall, seconds: 2.5)
            let pasted = await h.inserter.insertedTexts
            XCTAssertEqual(pasted, ["We meet at the harbor tomorrow"])
            XCTAssertTrue(joiner.requests.isEmpty)
        }

        // (b) Voice Lock active WITH speaker conditioning allows both second ear and lips.
        do {
            let joiner = ScriptedJoiner { req in
                LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "meet", with: "beat"))
            }
            let h = makeHarness(
                asrText: "we meet at the harber tomorrow",
                seconds: 2.5,
                usedVoiceLock: true,
                isVoiceLockOn: { true },
                secondEarReader: { _, _ in "We meet at the harbor tomorrow." },
                joiner: joiner
            )
            _ = await dictate(h.controller, wall: h.wall, seconds: 2.5)
            let pasted = await h.inserter.insertedTexts
            XCTAssertEqual(pasted, ["We beat at the harbor tomorrow"])
            XCTAssertEqual(joiner.requests.map(\.useVoiceLock), [true])
        }

        // (c) Lips cannot inject a Send-It command onto second ear's text.
        do {
            let joiner = ScriptedJoiner { req in
                LipPieceJoinResult(joinedText: req.todayText + ". Send it.")
            }
            let h = makeHarness(
                asrText: "we meet at the harber tomorrow",
                seconds: 2.5,
                pipeline: TextPipeline(allowPressReturnCommand: true),
                secondEarReader: { _, _ in "We meet at the harbor tomorrow." },
                joiner: joiner
            )
            _ = await dictate(h.controller, wall: h.wall, seconds: 2.5)
            let pasted = await h.inserter.insertedTexts
            let presses = await h.inserter.returnPresses
            XCTAssertEqual(pasted, ["We meet at the harbor tomorrow"])
            XCTAssertEqual(presses, 0)
        }

        // (d) Lips producing filler-only text that cleans up to empty keeps second ear's text.
        do {
            let joiner = ScriptedJoiner { _ in
                LipPieceJoinResult(joinedText: "um uh um uh")
            }
            let h = makeHarness(
                asrText: "we meet at the harber tomorrow",
                seconds: 2.5,
                secondEarReader: { _, _ in "We meet at the harbor tomorrow." },
                joiner: joiner
            )
            _ = await dictate(h.controller, wall: h.wall, seconds: 2.5)
            let pasted = await h.inserter.insertedTexts
            XCTAssertEqual(pasted, ["We meet at the harbor tomorrow"])
        }

        // (e) Dictionary: second ear enables a dictionary replacement, lips fix another word -> both land;
        //     lips trying to overwrite the dictionary replacement are vetoed.
        do {
            let taught = [DictionaryReplacement(spoken: "harbor", written: "Harbor-9", inflects: false, allowsPhoneticMatching: false)]
            let pipeline = TextPipeline(replacements: taught)
            let joinerKeep = ScriptedJoiner { req in
                LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "meet", with: "beat"))
            }
            let h1 = makeHarness(
                asrText: "we meet at the harber tomorrow",
                seconds: 2.5,
                pipeline: pipeline,
                taught: taught,
                secondEarReader: { _, _ in "We meet at the harbor tomorrow." },
                joiner: joinerKeep
            )
            _ = await dictate(h1.controller, wall: h1.wall, seconds: 2.5)
            let pasted1 = await h1.inserter.insertedTexts
            XCTAssertEqual(pasted1, ["We beat at the Harbor-9 tomorrow"])

            let joinerClobber = ScriptedJoiner { req in
                LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "harbor", with: "barber"))
            }
            let h2 = makeHarness(
                asrText: "we meet at the harber tomorrow",
                seconds: 2.5,
                pipeline: pipeline,
                taught: taught,
                secondEarReader: { _, _ in "We meet at the harbor tomorrow." },
                joiner: joinerClobber
            )
            _ = await dictate(h2.controller, wall: h2.wall, seconds: 2.5)
            let pasted2 = await h2.inserter.insertedTexts
            XCTAssertEqual(pasted2, ["We meet at the Harbor-9 tomorrow"])
        }

        // (f) Cancel during second ear skips lips and pastes nothing.
        do {
            let entered = Signal()
            let gate = Gate()
            let joiner = ScriptedJoiner { req in
                LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "meet", with: "beat"))
            }
            let h = makeHarness(
                asrText: "we meet at the harber tomorrow",
                seconds: 2.5,
                secondEarReader: { _, _ in
                    entered.send()
                    await gate.pass()
                    return "We meet at the harbor tomorrow."
                },
                joiner: joiner
            )
            h.controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await waitUntil { h.controller.state == .listening }
            h.wall.advance(by: 2.5)
            h.controller.stop()
            await entered.wait()
            h.controller.cancel()
            await gate.open()
            await waitUntil { h.controller.state == .idle }
            let pasted = await h.inserter.insertedTexts
            XCTAssertEqual(pasted, [])
            XCTAssertTrue(joiner.requests.isEmpty)
        }

        // (g) Take 2 starting while Take 1 is in second ear cancels Take 1's lips and lets Take 2 finish.
        do {
            let entered = Signal()
            let gate = Gate()
            let calls = EventLog()
            let joiner = ScriptedJoiner { req in
                LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "meet", with: "beat"))
            }
            let h = makeHarness(
                asrText: "we meet at the harber tomorrow",
                seconds: 2.5,
                secondEarReader: { _, _ in
                    calls.record("call")
                    if calls.entries.count == 1 {
                        entered.send()
                        await gate.pass()
                    }
                    return "We meet at the harbor tomorrow."
                },
                joiner: joiner
            )
            h.controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await waitUntil { h.controller.state == .listening }
            h.wall.advance(by: 2.5)
            h.controller.stop()
            await entered.wait()

            // Start Take 2 while Take 1 is still in second ear.
            h.controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await waitUntil { await h.capture.startCount == 2 }
            await gate.open()

            h.wall.advance(by: 2.5)
            h.controller.stop()
            await waitUntil {
                let count = await h.inserter.insertedTexts.count
                return h.controller.state == .idle && count == 2
            }
            let pasted = await h.inserter.insertedTexts
            // Take 1 kept second-ear text without lips (superseded by Take 2); Take 2 got both.
            XCTAssertEqual(pasted, ["We meet at the harbor tomorrow", "We beat at the harbor tomorrow"])
            XCTAssertEqual(joiner.requests.count, 1, "only Take 2 may invoke the lip joiner")
        }
    }

    func testHalfWordCountGuardVetoesPostPipelineFillerCollapseOnSecondEarText() async {
        // Raw lips text has 5 words ("um uh um uh harbor") so it passes pre-pipeline
        // checks against the 6-word second-ear text, then Clean Verbatim strips fillers
        // leaving at most 2 words against 6 words without lips (< half) -> vetoed.
        let joiner = ScriptedJoiner { _ in
            LipPieceJoinResult(joinedText: "um uh um uh harbor")
        }
        let h = makeHarness(
            asrText: "we meet at the harber tomorrow",
            seconds: 2.5,
            secondEarReader: { _, _ in "We meet at the harbor tomorrow." },
            joiner: joiner
        )
        _ = await dictate(h.controller, wall: h.wall, seconds: 2.5)
        let pasted = await h.inserter.insertedTexts
        XCTAssertEqual(pasted, ["We meet at the harbor tomorrow"])
        XCTAssertEqual(joiner.requests.count, 1)
    }

    func testMouthVoiceGateBlocksSomebodyElsesFaceAfterSecondEar() async {
        struct FixedVoiceMatcher: LipVoiceMatching {
            let signal: LipVoiceMatchGate.Signal
            func match(
                samples: [Float], sampleRate: Int, crops: LipCropSequence, snapshot: LipCutTakeSnapshot
            ) async -> LipVoiceMatchGate.Signal? { signal }
        }

        let joiner = ScriptedJoiner { req in
            LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "meet", with: "beat"))
        }
        let h = makeHarness(
            asrText: "we meet at the harber tomorrow",
            seconds: 2.5,
            usedVoiceLock: true,
            isVoiceLockOn: { true },
            secondEarReader: { _, _ in "We meet at the harbor tomorrow." },
            joiner: joiner
        )
        let baseLipSource = h.controller.lipReading
        h.controller.lipReading = {
            guard let base = baseLipSource?() else { return nil }
            return LipReadingSource(
                config: base.config,
                camera: base.camera,
                joiner: base.joiner,
                acoustics: base.acoustics,
                cropFinder: base.cropFinder,
                keyboardLanguage: base.keyboardLanguage,
                isEnglishDetector: base.isEnglishDetector,
                nowSeconds: base.nowSeconds,
                isVoiceLockOn: base.isVoiceLockOn,
                coordinator: base.coordinator,
                voiceMatcher: FixedVoiceMatcher(signal: LipVoiceMatchGate.Signal(
                    mouthMatch: [Float](repeating: -2.0, count: 62),
                    faceSeen: [Bool](repeating: true, count: 62),
                    ownerVoice: .init(stepSimilarities: [Float](repeating: 0.72, count: 31))
                ))
            )
        }

        _ = await dictate(h.controller, wall: h.wall, seconds: 2.5)
        let pasted = await h.inserter.insertedTexts
        XCTAssertEqual(pasted, ["We meet at the harbor tomorrow"], "somebody else's face must keep second ear text without lips")
        XCTAssertTrue(joiner.requests.isEmpty, "blocked face must never invoke the lip joiner")
    }

    func testSecondEarWithParagraphBreakStillComposesWithLips() async {
        // 1.5 s pause after sentence-ending "harber." causes ParagraphBreaks.mark to insert U+2029.
        let words = [
            ASRResult.Word(text: "we", start: 0.05, end: 0.25, confidence: 0.5),
            ASRResult.Word(text: "saw", start: 0.30, end: 0.50, confidence: 0.5),
            ASRResult.Word(text: "the", start: 0.55, end: 0.70, confidence: 0.5),
            ASRResult.Word(text: "harber.", start: 0.75, end: 1.00, confidence: 0.5),
            ASRResult.Word(text: "Then", start: 2.60, end: 2.85, confidence: 0.5),
            ASRResult.Word(text: "bat", start: 2.90, end: 3.15, confidence: 0.5),
            ASRResult.Word(text: "ran.", start: 3.20, end: 3.45, confidence: 0.5),
        ]
        let joiner = ScriptedJoiner { req in
            XCTAssertFalse(req.todayText.contains(ParagraphBreaks.marker), "joiner input must not contain U+2029")
            return LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "bat", with: "cat"))
        }
        let h = makeHarness(
            asrText: "we saw the harber. Then bat ran.",
            asrWords: words,
            seconds: 4.0,
            pipeline: TextPipeline(mode: .prose),
            secondEarReader: { _, _ in "We saw the harbor. Then bat ran." },
            joiner: joiner
        )
        _ = await dictate(h.controller, wall: h.wall, seconds: 4.0)
        let pasted = await h.inserter.insertedTexts
        XCTAssertEqual(pasted, ["We saw the harbor.\n\nThen cat ran."])
        XCTAssertEqual(joiner.requests.count, 1)
    }
}
