import XCTest
@testable import DictationCore

/// A take recognized in pieces while it is still being spoken.
///
/// The unit tests around `SpeechSegmenter` and `StreamedSegmentRecognizer` pin
/// the parts. These pin the thing that actually ships: the controller taking
/// what the stream produced, adding the tail nobody has recognized yet, and
/// inserting one sentence rather than a pile of fragments.
@MainActor
final class StreamedDictationTests: XCTestCase {
    /// A capture that hands over segments the way the microphone does, and then
    /// reports how much of the take left in them.
    private actor StreamingCapture: AudioCapturing {
        private let file = URL(fileURLWithPath: "/tmp/streamed-take.wav")
        private let samples: [Float]
        private let fileBacked: Bool
        private let lostAudio: Duration?
        /// Sample counts to ship as segments before the key comes up.
        private let segments: [Int]
        private var sink: (@Sendable ([Float]) -> Void)?
        private(set) var consumed = 0

        init(samples: [Float], segments: [Int], fileBacked: Bool = false, lostAudio: Duration? = nil) {
            self.samples = samples
            self.segments = segments
            self.fileBacked = fileBacked
            self.lostAudio = lostAudio
        }

        func setSegmentSink(_ sink: (@Sendable ([Float]) -> Void)?) { self.sink = sink }

        func startRecording() async throws -> URL {
            // Everything the segmenter would have found, handed over the way the
            // capture's queue hands it over: in order, while recording runs.
            var offset = 0
            for count in segments {
                guard offset + count <= samples.count else { break }
                sink?(Array(samples[offset..<(offset + count)]))
                offset += count
            }
            consumed = offset
            return file
        }

        func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
            (file, Double(samples.count) / 16_000)
        }

        func takeBufferedSamples() async -> [Float]? { samples }

        func freezeRecording() async throws -> CapturedRecording {
            CapturedRecording(
                url: file,
                duration: Double(samples.count) / 16_000,
                samples: fileBacked ? nil : samples,
                lostAudio: lostAudio,
                consumedSampleCount: consumed
            )
        }

        func abortRecording() async {}

        func readSamples() -> [Float] { samples }
    }

    private func makeController(
        capture: StreamingCapture,
        inserter: FakeInserter,
        onSamples: @escaping @Sendable ([Float]) -> String
    ) -> DictationController {
        DictationController(
            capture: capture,
            transcribe: { _ in
                XCTFail("a streamed take must not fall back to reopening the WAV")
                return ASRResult(text: "", audioDuration: 0, processingDuration: 0)
            },
            transcribeSamples: { samples in
                ASRResult(
                    text: onSamples(samples),
                    audioDuration: Double(samples.count) / 16_000,
                    processingDuration: 0.01
                )
            },
            readSamples: { _ in await capture.readSamples() },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
    }

    private func run(_ controller: DictationController) async {
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await settle()
        controller.stop()
        await settle(40)
    }

    private func settle(_ iterations: Int = 12) async {
        for _ in 0..<iterations {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Word timings survive the stream: each piece's words move onto the
    /// take's clock, so a long pause at the end of the first piece still
    /// becomes a paragraph in a prose app.
    func testWordTimingsAcrossPiecesMarkAParagraph() async {
        let samples = [Float](repeating: 0.5, count: 30 * 16_000)
        let capture = StreamingCapture(samples: samples, segments: [8 * 16_000, 8 * 16_000, 8 * 16_000])
        let inserter = FakeInserter()
        let pieces: [ASRResult] = [
            ASRResult(text: "First piece.", words: [
                .init(text: "First", start: 0.0, end: 0.4), .init(text: "piece.", start: 0.4, end: 0.9),
            ], audioDuration: 8, processingDuration: 0.01),
            ASRResult(text: "Second piece.", words: [
                .init(text: "Second", start: 0.0, end: 7.0), .init(text: "piece.", start: 7.0, end: 7.9),
            ], audioDuration: 8, processingDuration: 0.01),
            ASRResult(text: "Third piece.", words: [
                .init(text: "Third", start: 0.0, end: 7.0), .init(text: "piece.", start: 7.0, end: 7.9),
            ], audioDuration: 8, processingDuration: 0.01),
            ASRResult(text: "And the tail.", words: [
                .init(text: "And", start: 0.0, end: 0.2), .init(text: "the", start: 0.2, end: 0.4),
                .init(text: "tail.", start: 0.4, end: 0.8),
            ], audioDuration: 6, processingDuration: 0.01),
        ]
        let calls = UncheckedBox(0)
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { _ in
                // One decode runs at a time, so the count needs no lock.
                let index = calls.value
                calls.value += 1
                return pieces[min(index, pieces.count - 1)]
            },
            readSamples: { _ in await capture.readSamples() },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(mode: .prose) }
        )

        await run(controller)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["First piece.\n\nSecond piece. Third piece. And the tail."])
    }

    func testTheStreamedPiecesAndTheTailBecomeOneSentence() async {
        // Thirty seconds, cut into three pieces of eight, leaving six for the
        // tail — the shape of an ordinary long dictation.
        let samples = [Float](repeating: 0.5, count: 30 * 16_000)
        let capture = StreamingCapture(
            samples: samples,
            segments: [8 * 16_000, 8 * 16_000, 8 * 16_000]
        )
        let inserter = FakeInserter()
        let controller = makeController(capture: capture, inserter: inserter) { chunk in
            chunk.count == 6 * 16_000 ? "and the tail." : "A piece"
        }

        await run(controller)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(
            inserted.first,
            "A piece A piece A piece and the tail.",
            "the pieces recognized during the take must lead, in order, with the tail last"
        )
    }

    func testATailTooShortToTrustIsRecognizedWithTheSegmentBeforeIt() async {
        // The key comes up half a second after a cut. On its own that tail is
        // in the range where this decoder is non-monotonic, so the segment
        // before it must come back and the two go through together.
        let samples = [Float](repeating: 0.5, count: 20 * 16_000)
        let capture = StreamingCapture(
            samples: samples,
            segments: [8 * 16_000, 11 * 16_000 + 8_000]
        )
        let inserter = FakeInserter()
        let controller = makeController(capture: capture, inserter: inserter) { chunk in
            // The re-decode covers the last segment plus the stub tail.
            chunk.count >= 11 * 16_000 ? "second and tail together." : "first"
        }

        await run(controller)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(
            inserted.first,
            "First second and tail together.",   // the polisher capitalizes, as it always has
            "a stub tail must never be handed to the engine on its own"
        )
    }

    /// `engine` stays the tail — what the person waited for once the key was
    /// up — and `engineTotal` adds the pieces recognized while they spoke. A
    /// piece that paged the model back in from swap used to vanish from the
    /// log, leaving a 3.7-second take beside a quarter-second engine.
    func testTheEngineTotalCountsThePiecesRecognizedWhileSpeaking() async throws {
        let samples = [Float](repeating: 0.5, count: 30 * 16_000)
        let capture = StreamingCapture(samples: samples, segments: [8 * 16_000, 8 * 16_000, 8 * 16_000])
        let calls = UncheckedBox(0)
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { samples in
                let index = calls.value
                calls.value += 1
                // The first piece paid for the page-in; the tail did not.
                let seconds = [3.0, 0.2, 0.2, 0.25][min(index, 3)]
                return ASRResult(text: "piece", audioDuration: Double(samples.count) / 16_000,
                                 processingDuration: seconds)
            },
            readSamples: { _ in await capture.readSamples() },
            inserter: FakeInserter(),
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        var report: DictationSpeedReport?
        controller.onSpeed = { report = $0 }

        await run(controller)

        let phases = try XCTUnwrap(report?.phases)
        XCTAssertEqual(phases.streamedSegments, 3)
        XCTAssertEqual(try XCTUnwrap(phases.engineProcessing) / .seconds(1), 0.25, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(phases.engineProcessingTotal) / .seconds(1), 3.65, accuracy: 0.0001)
    }

    /// The capture can report missing audio, but never what was in that
    /// gap. Keep the ending editable even if the surviving words look clear.
    func testMeasuredAudioLossPreventsReturnAndKeepsTheDraft() async {
        let cases: [(file: Bool, stream: Bool, gap: Duration?, body: String, ending: String, draft: String, presses: Int)] = [
            (false, false, .milliseconds(21), "Draft.", "Send it.", "Draft. Send it.", 0),
            (true, false, .milliseconds(250), "План.", "Отправь.", "План. Отправь.", 0),
            (false, true, .milliseconds(250), "Draft.", "Press enter.", "Draft. Press enter.", 0),
            (true, true, .milliseconds(21), "План.", "Отправить.", "План. Отправить.", 0),
            (false, false, .milliseconds(250), "Draft.", "New line.", "Draft.\n", 0),
            (true, true, .zero, "План.", "Отправь.", "План.", 1),
            (false, false, nil, "Ready?", "Send it.", "Ready?", 1),
        ]
        for (file, stream, gap, body, ending, draft, presses) in cases {
            let samples = [Float](repeating: 0.5, count: 8 * 16_000)
            let capture = StreamingCapture(samples: samples, segments: stream ? [5 * 16_000] : [],
                                           fileBacked: file, lostAudio: gap)
            let inserter = FakeInserter()
            let whole = body + " " + ending
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in ASRResult(text: whole, audioDuration: 8, processingDuration: 0) },
                transcribeSamples: { portion in
                    let seconds = portion.count / 16_000
                    let text = seconds == 5 ? body : (seconds == 3 ? ending : whole)
                    return ASRResult(text: text, audioDuration: Double(seconds), processingDuration: 0)
                },
                readSamples: { _ in samples },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
                pipeline: { _ in TextPipeline(allowPressReturnCommand: true) }
            )
            var archived: [String] = []
            controller.onTakeFinished = { text, _, _, _, _ in
                archived.append(text)
                return true
            }
            await run(controller)
            let actual = await inserter.insertedTexts
            let returns = await inserter.returnPresses
            XCTAssertEqual(returns, presses, whole)
            XCTAssertEqual(actual, [draft], whole)
            XCTAssertEqual(archived, [draft], whole)
        }
    }

    /// Audio the device skipped reaches the speed report with the take.
    func testTheReportSaysHowMuchAudioTheDeviceSkipped() async throws {
        let samples = [Float](repeating: 0.5, count: 5 * 16_000)
        let capture = StreamingCapture(samples: samples, segments: [], lostAudio: .milliseconds(21))
        let controller = makeController(capture: capture, inserter: FakeInserter()) { _ in "one whole take." }
        var report: DictationSpeedReport?
        controller.onSpeed = { report = $0 }

        await run(controller)

        XCTAssertEqual(report?.phases?.lostAudio, .milliseconds(21))
    }

    func testATakeWithNoCutsReportsTheSameEngineTimeTwice() async throws {
        let samples = [Float](repeating: 0.5, count: 5 * 16_000)
        let controller = makeController(capture: StreamingCapture(samples: samples, segments: []),
                                        inserter: FakeInserter()) { _ in "one whole take." }
        var report: DictationSpeedReport?
        controller.onSpeed = { report = $0 }

        await run(controller)

        let phases = try XCTUnwrap(report?.phases)
        XCTAssertEqual(phases.engineProcessingTotal, phases.engineProcessing)
    }

    func testATakeWithNoCutsBehavesExactlyAsItAlwaysDid() async {
        let samples = [Float](repeating: 0.5, count: 5 * 16_000)
        let capture = StreamingCapture(samples: samples, segments: [])
        let inserter = FakeInserter()
        let controller = makeController(capture: capture, inserter: inserter) { chunk in
            XCTAssertEqual(chunk.count, samples.count, "the whole take goes in one decode")
            return "one whole take."
        }

        await run(controller)
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted.first, "One whole take.")
    }

    /// A take short enough to need no cut is the ordinary path, not a
    /// fallback. It used to be journaled as `noSegments` on 234 of 273 takes in
    /// a week, which buried the one fallback worth reading: a failed segment.
    func testAWholeTakeWithNoSegmentsReportsNoFallback() async {
        let samples = [Float](repeating: 0.5, count: 5 * 16_000)
        let capture = StreamingCapture(samples: samples, segments: [])
        let inserter = FakeInserter()
        let controller = makeController(capture: capture, inserter: inserter) { _ in "one whole take." }
        var fallbackReasons: [DictationFallbackReason] = []
        controller.onRecognitionFallback = { reason, _ in fallbackReasons.append(reason) }

        await run(controller)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted.first, "One whole take.")
        XCTAssertEqual(fallbackReasons, [])
    }

    func testEightMinuteFileBackedTakeReusesEveryStreamedPiece() async {
        let samples = [Float](repeating: 0.5, count: 480 * 16_000)
        let capture = StreamingCapture(samples: samples,
            segments: Array(repeating: 20 * 16_000, count: 23), fileBacked: true)
        let inserter = FakeInserter()
        let controller = makeController(capture: capture, inserter: inserter) { chunk in
            XCTAssertEqual(chunk.count, 20 * 16_000, "only the last 20 seconds need recognition at stop")
            return "piece"
        }

        await run(controller)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted.first?.lowercased().split(separator: " ").count, 24,
                       "all 23 precomputed pieces and the tail must survive the five-minute memory boundary")
    }

    func testBlankShortTailRetryKeepsTheLastRecognizedPiece() async {
        for fileBacked in [false, true] {
            let capture = StreamingCapture(samples: [Float](repeating: 0.5, count: 20 * 16_000),
                                           segments: [11 * 16_000, 8 * 16_000], fileBacked: fileBacked)
            let inserter = FakeInserter()
            let controller = makeController(capture: capture, inserter: inserter) { chunk in
                if chunk.count == 11 * 16_000 { return "keep" }
                if chunk.count == 8 * 16_000 { return "the last sentence." }
                return " "
            }
            await run(controller)
            let inserted = await inserter.insertedTexts
            XCTAssertEqual(inserted, ["Keep the last sentence."])
        }
    }

    func testFilteredBlankShortTailDoesNotRestoreAnotherVoice() async {
        let capture = StreamingCapture(samples: [Float](repeating: 0.5, count: 20 * 16_000),
                                       segments: [11 * 16_000, 8 * 16_000])
        let inserter = FakeInserter()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw ASREngineError.cancelled },
            transcribeSamples: { chunk in
                let seconds = chunk.count / 16_000
                return ASRResult(text: seconds == 11 ? "keep" : seconds == 8 ? "someone nearby" : "",
                                 audioDuration: Double(seconds), processingDuration: 0.01,
                                 usedSpeakerConditioning: seconds == 9)
            },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        await run(controller)
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Keep"])
    }

    func testFileBackedShortTailIsJoinedToThePreviousSegment() async {
        let samples = [Float](repeating: 0.5, count: 360 * 16_000)
        let capture = StreamingCapture(samples: samples,
            segments: [340 * 16_000, 19 * 16_000], fileBacked: true)
        let inserter = FakeInserter()
        let controller = makeController(capture: capture, inserter: inserter) { chunk in
            switch chunk.count {
            case 340 * 16_000: return "first"
            case 19 * 16_000: return "discard this version"
            case 20 * 16_000: return "second and tail together."
            default: XCTFail("unexpected decode length: \(chunk.count)"); return "wrong"
            }
        }

        await run(controller)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted.first, "First second and tail together.")
    }

    func testFailedStreamStillRecognizesTheCompleteFile() async {
        let capture = StreamingCapture(samples: [Float](repeating: 0.5, count: 360 * 16_000),
                                       segments: [20 * 16_000], fileBacked: true)
        let inserter = FakeInserter()
        let controller = DictationController(capture: capture,
            transcribe: { _ in ASRResult(text: "complete recording.", audioDuration: 360, processingDuration: 1) },
            transcribeSamples: { _ in throw ASREngineError.inferenceFailed("failed segment", code: -7) },
            readSamples: { _ in XCTFail("failed prefix cannot be reused"); return [] },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds())
        var fallbackReasons: [DictationFallbackReason] = []
        controller.onRecognitionFallback = { reason, error in
            fallbackReasons.append(reason)
            guard case let .inferenceFailed(_, code) = error as? ASREngineError else {
                return XCTFail("the original stream error must survive the successful fallback")
            }
            XCTAssertEqual(code, -7)
        }

        await run(controller)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted.first, "Complete recording.")
        XCTAssertEqual(fallbackReasons, [.segmentFailed])
    }

    func testTruncatedFileDoesNotPublishAPartialTranscript() async {
        let samples = [Float](repeating: 0.5, count: 360 * 16_000)
        let capture = StreamingCapture(samples: samples, segments: [20 * 16_000], fileBacked: true)
        let inserter = FakeInserter()
        let controller = DictationController(capture: capture,
            transcribe: { _ in XCTFail("must not hide an incomplete file"); throw ASREngineError.cancelled },
            transcribeSamples: { _ in ASRResult(text: "prefix", audioDuration: 20, processingDuration: 0.01) },
            readSamples: { _ in Array(samples.prefix(25 * 16_000)) },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds())
        var failure: ASREngineError?
        controller.onRecognitionFailure = { failure = $0 as? ASREngineError }

        await run(controller)

        let inserted = await inserter.insertedTexts
        XCTAssertTrue(inserted.isEmpty)
        guard case .unsupportedAudioFormat = failure else { return XCTFail("missing technical failure") }
        XCTAssertEqual(controller.state, .idle)
    }

    // MARK: - Speculative end-of-speech finish

    /// A capture that emits live segment events (speculative start/cancel and
    /// committed cuts) on demand while recording is active.
    private actor LiveEventCapture: AudioCapturing {
        private let file = URL(fileURLWithPath: "/tmp/speculative-take.wav")
        private var samples: [Float]
        private var liveSink: (@Sendable (LiveSegmentEvent) -> Void)?
        private let onStart: (@Sendable (@Sendable (LiveSegmentEvent) -> Void) async -> Void)?

        init(
            samples: [Float],
            onStart: (@Sendable (@Sendable (LiveSegmentEvent) -> Void) async -> Void)? = nil
        ) {
            self.samples = samples
            self.onStart = onStart
        }

        func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) {
            liveSink = sink
        }

        func emit(_ event: LiveSegmentEvent) {
            liveSink?(event)
        }

        func replaceSamples(_ newSamples: [Float]) {
            samples = newSamples
        }

        func startRecording() async throws -> URL {
            if let onStart, let liveSink {
                await onStart(liveSink)
            }
            return file
        }

        func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
            (file, Double(samples.count) / 16_000)
        }

        func takeBufferedSamples() async -> [Float]? { samples }

        func freezeRecording() async throws -> CapturedRecording {
            CapturedRecording(
                url: file,
                duration: Double(samples.count) / 16_000,
                samples: samples,
                consumedSampleCount: 0
            )
        }

        func abortRecording() async {}
    }

    /// The words shown while a take runs come from the take's own work and from
    /// looks, and the text that is inserted is the one that comes without them.
    func testShowingWordsChangesNothingAboutTheText() async {
        let specEnd = 4 * 16_000
        let samples = [Float](repeating: 0.35, count: 6 * 16_000)
        @Sendable func words(_ text: String) -> [ASRResult.Word] {
            text.split(separator: " ").enumerated().map {
                .init(text: String($0.element), start: Double($0.offset) / 2, end: Double($0.offset) / 2 + 0.5)
            }
        }
        func dictate(showing: Bool) async -> (inserted: [String], decoded: [Int], shown: [String?]) {
            let capture = LiveEventCapture(samples: samples)
            let inserter = FakeInserter(), decoded = UncheckedBox<[Int]>([]), shown = UncheckedBox<[String?]>([])
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
                transcribeSamples: { chunk in
                    decoded.value.append(chunk.count)
                    let text = chunk.count == specEnd ? "ship this take" : "ship this take today."
                    return ASRResult(text: text, words: words(text), audioDuration: 0, processingDuration: 0)
                },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), pipeline: { _ in TextPipeline() }
            )
            if showing {
                controller.liveWordsSource = {
                    .init(looks: .init(), look: { _ in
                        ASRResult(text: "chip this", words: words("chip this"), audioDuration: 0, processingDuration: 0)
                    })
                }
            }
            controller.onLiveWordsChange = { shown.value.append($0) }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await settle()
            if showing { await capture.emit(.look(samples: Array(samples.prefix(3 * 16_000)), baseOffset: 0)) }
            await settle()
            await capture.emit(.startSpeculative(samples: Array(samples.prefix(specEnd)), baseOffset: 0))
            await settle()
            await capture.emit(.cancelSpeculative)
            controller.stop()
            await settle(40)
            return (await inserter.insertedTexts, decoded.value, shown.value)
        }
        let plain = await dictate(showing: false)
        let read = await dictate(showing: true)
        XCTAssertEqual(plain.inserted, ["Ship this take today."])
        XCTAssertEqual(read.inserted, plain.inserted)
        XCTAssertEqual(read.decoded, plain.decoded, "the take asks the engine for the same audio")
        XCTAssertEqual(plain.shown.compactMap { $0 }, [])
        XCTAssertEqual(read.shown.compactMap { $0 }, ["chip this", "chip this take"], "a shown word stays")
        XCTAssertEqual(read.shown.last, .some(nil), "the words leave with the take")
    }

    /// 1. Speculative finish on a 5 s take followed by key-up -> instant hit,
    /// zero re-decode, exact text match.
    func testSpeculativeFinishOnFiveSecondTakeHitsInstantlyWithZeroRedecode() async {
        // 4.4 s of speech followed by 0.6 s of silence before key-up.
        var samples = [Float](repeating: 0.35, count: Int(4.4 * 16_000))
        samples.append(contentsOf: [Float](repeating: 0.0, count: Int(0.6 * 16_000)))
        let specEnd = Int(4.75 * 16_000) // 4.4 s + 350 ms generous pad
        let specSlice = Array(samples[0..<specEnd])

        let capture = LiveEventCapture(samples: samples) { sink in
            sink(.startSpeculative(samples: specSlice, baseOffset: 0))
        }
        let inserter = FakeInserter()
        let decodeLengths = UncheckedBox<[Int]>([])
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in
                XCTFail("must not reopen WAV")
                return ASRResult(text: "", audioDuration: 0, processingDuration: 0)
            },
            transcribeSamples: { chunk in
                decodeLengths.value.append(chunk.count)
                return ASRResult(
                    text: "ship this five second take immediately.",
                    audioDuration: Double(chunk.count) / 16_000,
                    processingDuration: 0.045
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )

        var report: DictationSpeedReport?
        controller.onSpeed = { report = $0 }

        await run(controller)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ship this five second take immediately."])
        XCTAssertEqual(
            decodeLengths.value,
            [specEnd],
            "speculative hit must perform zero re-decode at key-up"
        )
        // At key-up, tail engine wait was 0, while engineTotal still records the speculative work.
        XCTAssertNil(report?.phases?.engineProcessing)
        XCTAssertEqual((report?.phases?.engineProcessingTotal ?? .zero) / .seconds(1), 0.045, accuracy: 0.001)
    }

    /// 2. Resumed speech mid-speculative-decode -> clean abort + full sentence
    /// preserved, zero duplicates or clipped words.
    func testResumedSpeechMidSpeculativeDecodeAbortsAndPreservesFullSentence() async {
        // First half: 3.0 s speech + 0.4 s pause; then user resumes with 2.0 s speech.
        let firstHalfEnd = Int(3.35 * 16_000)
        var fullTake = [Float](repeating: 0.35, count: Int(3.0 * 16_000))
        fullTake.append(contentsOf: [Float](repeating: 0.0, count: Int(0.4 * 16_000)))
        fullTake.append(contentsOf: [Float](repeating: 0.4, count: Int(2.0 * 16_000)))
        let firstSlice = Array(fullTake[0..<firstHalfEnd])

        let capture = LiveEventCapture(samples: fullTake)
        let inserter = FakeInserter()
        let cancelled = UncheckedBox(false)
        let specStarted = UncheckedBox(false)
        let decodeLengths = UncheckedBox<[Int]>([])

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { chunk in
                decodeLengths.value.append(chunk.count)
                if chunk.count == firstHalfEnd {
                    specStarted.value = true
                    return try await withTaskCancellationHandler {
                        try await Task.sleep(for: .seconds(5))
                        return ASRResult(text: "first half only", audioDuration: 3.35, processingDuration: 0.05)
                    } onCancel: {
                        cancelled.value = true
                    }
                }
                return ASRResult(
                    text: "first half and second half together.",
                    audioDuration: Double(chunk.count) / 16_000,
                    processingDuration: 0.06
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await settle()
        await capture.emit(.startSpeculative(samples: firstSlice, baseOffset: 0))
        for _ in 0..<40 where !specStarted.value {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(specStarted.value, "speculative decode should have started")

        // User resumes speaking mid-decode -> immediate cancel.
        await capture.emit(.cancelSpeculative)
        for _ in 0..<40 where !cancelled.value {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(cancelled.value, "resuming speech must abort in-flight speculative decode")

        // Key-up finishes cleanly with the entire sentence, no duplicates or clips.
        controller.stop()
        await settle(40)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["First half and second half together."])
        XCTAssertEqual(decodeLengths.value, [firstHalfEnd, fullTake.count])
    }

    /// 3. Quiet trailing word (-24 dBFS peak, and sub-peak -36 dBFS via neural VAD)
    /// -> never clipped!
    func testQuietTrailingWordAtMinus24dBFSIsNeverClippedBySpeculativeFinish() async {
        // Case A: -24 dBFS trailing word (peak 0.063) arrives after speculative cut
        // right before key-up -> peak guard rejects speculative and re-decodes full tail.
        let specEnd = Int(3.35 * 16_000)
        let takeMinus24: [Float] = [Float](repeating: 0.35, count: Int(3.0 * 16_000))
            + [Float](repeating: 0.0, count: Int(0.45 * 16_000))
            + [Float](repeating: 0.063, count: Int(0.55 * 16_000)) // -24 dBFS word
        let specSlice = Array(takeMinus24[0..<specEnd])

        let captureA = LiveEventCapture(samples: takeMinus24) { sink in
            sink(.startSpeculative(samples: specSlice, baseOffset: 0))
        }
        let inserterA = FakeInserter()
        let controllerA = DictationController(
            capture: captureA,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { chunk in
                let text = chunk.count == takeMinus24.count
                    ? "hello world please."
                    : "hello world."
                return ASRResult(text: text, audioDuration: Double(chunk.count) / 16_000, processingDuration: 0.03)
            },
            inserter: inserterA,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        await run(controllerA)
        let insertedA = await inserterA.insertedTexts
        XCTAssertEqual(insertedA, ["Hello world please."], "-24 dBFS trailing word must never be clipped")

        // Case B: whispered trailing word (-36 dBFS, peak 0.015 < 0.02 speechPeak,
        // above 0.002 VAD floor) -> neural VAD check detects speech and re-decodes full tail.
        let takeWhisper: [Float] = [Float](repeating: 0.35, count: Int(3.0 * 16_000))
            + [Float](repeating: 0.0, count: Int(0.45 * 16_000))
            + [Float](repeating: 0.015, count: Int(0.55 * 16_000)) // -36 dBFS whisper
        let vadCalled = UncheckedBox(false)
        let whisperSpecSlice = Array(takeWhisper[0..<specEnd])
        let captureB = LiveEventCapture(samples: takeWhisper) { sink in
            sink(.startSpeculative(samples: whisperSpecSlice, baseOffset: 0))
        }
        let inserterB = FakeInserter()
        let controllerB = DictationController(
            capture: captureB,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { chunk in
                let text = chunk.count == takeWhisper.count
                    ? "hello world softly."
                    : "hello world."
                return ASRResult(text: text, audioDuration: Double(chunk.count) / 16_000, processingDuration: 0.03)
            },
            inserter: inserterB,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() },
            hasSpeechAfter: { _, _ in
                vadCalled.value = true
                return true
            }
        )
        await run(controllerB)
        let insertedB = await inserterB.insertedTexts
        XCTAssertTrue(vadCalled.value, "neural VAD hook must verify low-energy post-cut audio")
        XCTAssertEqual(insertedB, ["Hello world softly."], "sub-threshold quiet trailing word must never be clipped")
    }

    // A final 2.76 s of speech can return no tokens in isolation even with
    // a strong VAD signal. A little context recovers the ending.
    func testEmptySpeechPieceGetsContextWithoutDuplicatingAdjacentWords() async {
        for middle in [false, true] {
            let text = await runBlankPiece(inMiddle: middle, speech: true)
            XCTAssertEqual(text, [middle ? "Ship it tomorrow afternoon." : "Ship it tomorrow."])
        }
    }

    func testBlankPieceDoesNotReviveSilenceOrAnotherVoice() async {
        for speech in [false, nil] as [Bool?] {
            let text = await runBlankPiece(inMiddle: false, speech: speech)
            XCTAssertEqual(text, ["Ship it"])
        }
        let text = await runBlankPiece(inMiddle: true, speech: true, conditioned: true)
        XCTAssertEqual(text, ["Ship it afternoon."])
    }

    func testBlankSpeechRetryCannotAuthorizeReturn() async {
        // The retry includes two seconds already transcribed. A word crossing
        // that boundary disappears from the recovered text. It may be a veto.
        let cases: [(file: Bool, conditioned: Bool, first: String, speech: Bool?, retry: [ASRResult.Word], draft: String, presses: Int)] = [
            (false, false, "Draft ready.", true, [
                .init(text: "don't", start: 1.9, end: 2.1),
                .init(text: "send", start: 2.1, end: 2.4),
                .init(text: "it.", start: 2.4, end: 2.7),
            ], "Draft ready. send it.", 0),
            (true, false, "План готов.", true, [
                .init(text: "не", start: 1.9, end: 2.1),
                .init(text: "отправь.", start: 2.1, end: 2.7),
            ], "План готов. отправь.", 0),
            // Speech was detected after the apparent command, but no words survived.
            (false, false, "Draft. Send it.", true, [], "Draft. Send it.", 0),
            (true, false, "План. Отправь.", true, [
                .init(text: "Отправь.", start: 0.9, end: 1.8),
            ], "План. Отправь.", 0),
            // An inconclusive detector cannot certify silence after the command.
            (true, false, "Draft. Send it.", nil, [], "Draft. Send it.", 0),
            (false, false, "Ready? Send it.", false, [], "Ready?", 1),
            // A blank Voice Lock piece must stay blank, even when it could
            // conceal a change of mind. Only confirmed silence permits Return.
            (true, true, "Draft. Send it.", true, [], "Draft. Send it.", 0),
            (false, true, "План. Отправь.", nil, [], "План. Отправь.", 0),
            (true, true, "Ready? Send it.", false, [], "Ready?", 1),
        ]
        let prefix = 15 * 16_000, tail = 44_160
        for (file, conditioned, first, speech, retry, draft, presses) in cases {
            let capture = StreamingCapture(
                samples: [Float](repeating: 0.03, count: prefix + tail),
                segments: [prefix], fileBacked: file
            )
            let inserter = FakeInserter()
            let retried = UncheckedBox(false)
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in throw ASREngineError.cancelled },
                transcribeSamples: { chunk in
                    let text: String
                    var words: [ASRResult.Word] = []
                    switch chunk.count {
                    case prefix: text = first
                    case tail: text = ""
                    case tail + 32_000:
                        retried.value = true
                        text = retry.map(\.text).joined(separator: " ")
                        words = retry
                    default: XCTFail("unexpected decode size"); text = ""
                    }
                    return ASRResult(text: text, words: words, audioDuration: Double(chunk.count) / 16_000,
                                     processingDuration: 0.01, usedSpeakerConditioning: conditioned)
                },
                readSamples: { _ in await capture.readSamples() },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
                pipeline: { _ in TextPipeline(allowPressReturnCommand: true) },
                hasSpeechAfter: { cut, window in
                    XCTAssertEqual(cut, 32_000)
                    XCTAssertEqual(window.count - cut, tail)
                    return speech
                }
            )
            await run(controller)
            let actual = await inserter.insertedTexts
            let returns = await inserter.returnPresses
            XCTAssertEqual(retried.value, speech == true && !conditioned, first)
            XCTAssertEqual(returns, presses, first)
            XCTAssertEqual(actual, [TextPipeline(allowPressReturnCommand: false).process(draft).text], first)
        }
    }

    private func runBlankPiece(inMiddle: Bool, speech: Bool?, conditioned: Bool = false) async -> [String] {
        let prefix = 15 * 16_000
        let gap = inMiddle ? 16 * 16_000 : 44_160
        let end = inMiddle ? 3 * 16_000 : 0
        let capture = StreamingCapture(
            samples: [Float](repeating: 0.03, count: prefix + gap + end),
            segments: inMiddle ? [prefix, gap] : [prefix], fileBacked: inMiddle
        )
        let inserter = FakeInserter()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw ASREngineError.cancelled },
            transcribeSamples: { chunk in
                let text: String
                var words: [ASRResult.Word] = []
                switch chunk.count {
                case prefix: text = "ship it"
                case gap: text = ""
                case end: text = "afternoon."
                case gap + 32_000:
                    XCTAssertEqual(speech, true)
                    XCTAssertFalse(conditioned)
                    let last = inMiddle ? "tomorrow" : "tomorrow."
                    text = "it " + last
                    words = [.init(text: "it", start: 0.5, end: 1.1),
                             .init(text: last, start: 2.3, end: 2.7)]
                default: XCTFail("unexpected decode size"); text = ""
                }
                return ASRResult(text: text, words: words, audioDuration: Double(chunk.count) / 16_000,
                                 processingDuration: 0.01, usedSpeakerConditioning: conditioned)
            },
            readSamples: { _ in await capture.readSamples() },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }, hasSpeechAfter: { _, _ in speech }
        )
        await run(controller)
        return await inserter.insertedTexts
    }

    func testUnverifiedQuietWordAfterSpeculationIsDecodedAtKeyUp() async {
        let prefix = [Float](repeating: 0.35, count: 48_000) + [Float](repeating: 0, count: 7_200)
        let take = prefix + [Float](repeating: 0.015, count: 8_800)
        let capture = LiveEventCapture(samples: take) { sink in
            sink(.startSpeculative(samples: prefix, baseOffset: 0))
        }
        let inserter = FakeInserter()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw ASREngineError.cancelled },
            transcribeSamples: { chunk in
                let text = chunk.count == take.count ? "send it tomorrow." : "send it."
                return ASRResult(text: text, audioDuration: Double(chunk.count) / 16_000, processingDuration: 0)
            },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() },
            hasSpeechAfter: { _, _ in nil }
        )
        await run(controller)
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Send it tomorrow."])
    }

    func testQuietWordAfterCommittedPauseWithoutDetectorIsNotDiscarded() async {
        let prefix = [Float](repeating: 0.35, count: 256_000) + [Float](repeating: 0, count: 5_600)
        let take = prefix + [Float](repeating: 0.009, count: 8_000)
        for fileBacked in [false, true] {
            let capture = StreamingCapture(samples: take, segments: [prefix.count], fileBacked: fileBacked)
            let inserter = FakeInserter()
            let controller = makeController(capture: capture, inserter: inserter) { chunk in
                chunk.count == take.count ? "отправь письмо завтра." : "отправь письмо."
            }
            await run(controller)
            let inserted = await inserter.insertedTexts
            XCTAssertEqual(inserted, ["Отправь письмо завтра."])
        }
    }

    /// A long take whose final committed cut landed inside trailing silence
    /// before key-up leaves a silent stub tail (< 2 s). It must NOT throw away
    /// the already-decoded final segment and re-decode 20+ seconds at key-up.
    func testSilentStubTailAfterCommittedCutSkipsRedecode() async {
        // 16 s speech + 0.35 s silence committed as seg 0, followed by 0.5 s pure silence tail.
        let committedLen = Int(16.35 * 16_000)
        let samples: [Float] = [Float](repeating: 0.35, count: Int(16.0 * 16_000))
            + [Float](repeating: 0.0, count: Int(0.85 * 16_000))
        let capture = StreamingCapture(samples: samples, segments: [committedLen])
        let inserter = FakeInserter()
        let decodeLengths = UncheckedBox<[Int]>([])
        let controller = makeController(capture: capture, inserter: inserter) { chunk in
            decodeLengths.value.append(chunk.count)
            return "entire long sentence already decoded."
        }

        await run(controller)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Entire long sentence already decoded."])
        XCTAssertEqual(
            decodeLengths.value,
            [committedLen],
            "silent stub tail after committed cut must not trigger a full re-decode at key-up"
        )
    }
}
