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
        private let isJoined: Bool
        /// Sample counts to ship as segments before the key comes up.
        private let segments: [Int]
        private var sink: (@Sendable ([Float]) -> Void)?
        private(set) var consumed = 0

        init(
            samples: [Float], segments: [Int], fileBacked: Bool = false, lostAudio: Duration? = nil, isJoined: Bool = false
        ) {
            self.samples = samples
            self.segments = segments
            self.fileBacked = fileBacked
            self.lostAudio = lostAudio
            self.isJoined = isJoined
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
            var recording = CapturedRecording(
                url: file,
                duration: Double(samples.count) / 16_000,
                samples: fileBacked ? nil : samples,
                lostAudio: lostAudio,
                consumedSampleCount: consumed
            )
            recording.isJoinedAtRelease = isJoined
            return recording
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

    func testAStrangerFlagOnAPieceCannotHoldTheTakeButAWholeSpeculativeReadingCan() async {
        let samples = [Float](repeating: 0.35, count: 8 * 16_000)
        for whole in [false, true] {
            let capture: any AudioCapturing = whole
                ? LiveEventCapture(samples: samples) { $0(.startSpeculative(samples: samples, baseOffset: 0)) }
                : StreamingCapture(samples: samples, segments: [4 * 16_000])
            let inserter = FakeInserter()
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in throw CancellationError() },
                transcribeSamples: { chunk in
                    ASRResult(text: "hello", audioDuration: Double(chunk.count) / 16_000, processingDuration: 0,
                              usedSpeakerConditioning: true, strangerAlone: true)
                },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), pipeline: { _ in TextPipeline() }
            )
            var kept: [FinishedTake] = []
            controller.onFinishedTake = { kept.append($0); return true }
            await run(controller)
            let inserted = await inserter.insertedTexts
            XCTAssertEqual(inserted, whole ? [] : ["Hello hello"])
            XCTAssertEqual(kept.map(\.text), whole ? [""] : ["Hello hello"])
        }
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
            (false, false, .milliseconds(50), "Draft.", "Send it.", "Draft. Send it.", 0),
            (true, false, .milliseconds(250), "План.", "Отправь.", "План. Отправь.", 0),
            (false, true, .milliseconds(250), "Draft.", "Press enter.", "Draft. Press enter.", 0),
            (true, true, .milliseconds(50), "План.", "Отправить.", "План. Отправить.", 0),
            (true, true, .seconds(3), "Draft.", "Send it.", "Draft. Send it.", 0),
            (false, false, .milliseconds(250), "Draft.", "New line.", "Draft.\n", 0),
            (true, true, .zero, "План.", "Отправь.", "План.", 1),
            (false, true, .milliseconds(13), "Ready?", "Send it.", "Ready?", 1),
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

    func testHalfASecondOfLostAudioGetsOneQuietNoticeAfterInsertion() async {
        let samples = [Float](repeating: 0.5, count: 5 * 16_000)
        let cases: [(Duration, String?)] = [
            (.milliseconds(499), nil),
            (.milliseconds(500), "The microphone cut out for 1 s. Check the text."),
            (.milliseconds(2_499), "The microphone cut out for 2 s. Check the text."),
            (.milliseconds(2_500), "The microphone cut out for 3 s. Check the text."),
        ]
        for (gap, message) in cases {
            let capture = StreamingCapture(samples: samples, segments: [], lostAudio: gap)
            let inserter = FakeInserter()
            let controller = makeController(capture: capture, inserter: inserter) { _ in "One whole take." }
            var notices: [DictationNotice] = []
            controller.onNotice = { notices.append($0) }
            controller.amendTakeNotice = { $0 }

            await run(controller)

            let inserted = await inserter.insertedTexts
            XCTAssertEqual(inserted, ["One whole take."])
            XCTAssertNil(controller.pendingRecovery)
            let expected = message.map {
                [DictationNotice(kind: .info, topic: .cutOut, message: $0, wordsDidNotLand: false)]
            } ?? []
            XCTAssertEqual(notices, expected, "\(gap)")
        }
    }

    func testLostAudioGivesWayToPasteAndHistoryNotices() async {
        let samples = [Float](repeating: 0.5, count: 5 * 16_000)
        for pasteFailed in [true, false] {
            let capture = StreamingCapture(samples: samples, segments: [], lostAudio: .seconds(3))
            let inserter = FakeInserter()
            if pasteFailed { await inserter.setError(.pasteNotRead) }
            let controller = makeController(capture: capture, inserter: inserter) { _ in "One whole take." }
            var notices: [DictationNotice] = []
            controller.onNotice = { notices.append($0) }
            if !pasteFailed {
                controller.amendTakeNotice = { notice in
                    XCTAssertNil(notice)
                    return DictationNotice(kind: .warning, topic: .notSaved)
                }
            }

            await run(controller)

            XCTAssertEqual(notices.map(\.topic), [pasteFailed ? .notPasted : .notSaved])
            XCTAssertEqual(controller.pendingRecovery?.text, pasteFailed ? "One whole take." : nil)
        }
    }

    func testLostAudioChangesNothingAboutATakeLeftOut() async {
        let samples = [Float](repeating: 0.5, count: 5 * 16_000)
        let capture = StreamingCapture(samples: samples, segments: [], lostAudio: .seconds(3))
        let inserter = FakeInserter()
        let controller = makeController(capture: capture, inserter: inserter) { _ in "One whole take." }
        controller.draftHoldSource = { _, _ in
            DraftHoldSource(microphoneChanged: true, usualVoiceProvenOnActiveMic: false, analyzeAudio: { _ in nil })
        }
        var notices: [DictationNotice] = []
        controller.onNotice = { notices.append($0) }

        await run(controller)

        let inserted = await inserter.insertedTexts
        XCTAssertTrue(inserted.isEmpty)
        XCTAssertNil(controller.pendingRecovery)
        XCTAssertEqual(notices.map(\.holdReason), [.microphoneChanged])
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

    func testAPauseInAStreamedTakeKeepsTheNamesWrittenFromText() async {
        let loud = [Float](repeating: 0.2, count: 16_000)
        let samples = loud + [Float](repeating: 0, count: 32_000) + [Float](repeating: 0.2, count: 14 * 16_000)
        let capture = StreamingCapture(samples: samples, segments: [samples.count])
        let inserter = FakeInserter()
        let pipeline = TextPipeline(
            replacements: [DictionaryReplacement(spoken: "Smurfit", written: "Smurfit")],
            context: DictationContext(useBuiltInPack: true)
        )
        let decodes = UncheckedBox(0)
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw ASREngineError.cancelled },
            transcribeSamples: { heard in
                decodes.value += 1
                let (text, starts) = heard.count == samples.count
                    ? ("План готов. Мы открыли квен и смерфит вместе.", [0.1, 0.5, 3.1, 3.9, 5, 5.5, 6.1, 6.9])
                    : ("готов. Мы", [0.5, 1.6])
                let words = zip(text.split(separator: " "), starts).map {
                    ASRResult.Word(text: String($0), start: $1, end: $1 + 0.3)
                }
                return ASRResult(text: text, words: words, audioDuration: Double(heard.count) / 16_000, processingDuration: 0.01)
            },
            readSamples: { _ in samples },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            pipeline: { _ in pipeline },
            scoreSpan: { _, _, _ in XCTFail("the sound belongs to a piece"); return nil }
        )
        await run(controller)
        for _ in 0..<6_000 {
            if !(await inserter.insertedTexts).isEmpty { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(decodes.value, 2)
        XCTAssertEqual(inserted, ["План готов. Мы открыли Qwen и Smurfit вместе."])
    }

    /// Three microphones take the room out of the pauses, so the joined take
    /// shows pauses that nobody saw while the person spoke. With one microphone
    /// they are not heard again after the key either.
    func testAPauseOnlyTheJoinedSoundShowsIsNotHeardAgainAfterTheKey() async {
        let loud = [Float](repeating: 0.5, count: 2 * 16_000)
        let samples = loud + [Float](repeating: 0.001, count: 24_000) + loud
        for isJoined in [false, true] {
            let capture = StreamingCapture(samples: samples, segments: [], isJoined: isJoined)
            let inserter = FakeInserter()
            let decodes = UncheckedBox(0)
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in throw ASREngineError.cancelled },
                transcribeSamples: { heard in
                    decodes.value += 1
                    let isWhole = heard.count == samples.count
                    let words = zip(
                        isWhole ? ["План", "готов.", "Мы", "едем", "домой."] : ["готов.", "Мы"],
                        isWhole ? [0.2, 1.5, 3.6, 4.2, 4.8] : [0.5, 1.6]
                    ).map { ASRResult.Word(text: $0, start: $1, end: $1 + 0.3) }
                    return ASRResult(
                        text: words.map(\.text).joined(separator: " "), words: words,
                        audioDuration: Double(heard.count) / 16_000, processingDuration: 0.01
                    )
                },
                readSamples: { _ in samples },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), pipeline: { _ in TextPipeline() }
            )
            await run(controller)
            for _ in 0..<6_000 where await inserter.insertedTexts.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
            let inserted = await inserter.insertedTexts
            XCTAssertEqual(inserted, ["План готов. Мы едем домой."], "joined \(isJoined)")
            XCTAssertEqual(decodes.value, isJoined ? 1 : 2, "joined \(isJoined)")
        }
    }

    /// The engine can only say how a word sounded in the last thing it heard.
    /// After a second listen at a pause that is another stretch of sound, so
    /// nobody may ask it about the words of the take any more.
    func testNobodyAsksHowAWordSoundedAfterASecondListen() async {
        let pipeline = TextPipeline(replacements: [DictionaryReplacement(spoken: "Raycast", written: "Raycast")])
        // The text alone would change the name. A displaced recording must
        // not be treated as a request for text-only processing.
        XCTAssertEqual(pipeline.process("Мы хотели открыть рейкост.").text, "Мы хотели открыть Raycast.")

        func dictate(stop: String, next: String, rejects: Bool = false) async -> (inserted: [String], decodes: Int, questions: Int) {
            let loud = [Float](repeating: 0.5, count: 2 * 16_000)
            let samples = loud + [Float](repeating: 0.001, count: 24_000) + loud
            let capture = StreamingCapture(samples: samples, segments: [])
            let inserter = FakeInserter()
            let decodes = UncheckedBox(0)
            let questions = UncheckedBox(0)
            let whole: [ASRResult.Word] = [
                .init(text: "Мы", start: 0.1, end: 0.4), .init(text: "хотели" + stop, start: 1.0, end: 1.6),
                .init(text: next, start: 3.6, end: 4.0), .init(text: "рейкост.", start: 4.2, end: 4.9),
            ]
            let again: [ASRResult.Word] = [
                .init(text: "хотели", start: 1.0, end: 1.6), .init(text: "открыть", start: 2.6, end: 3.0),
            ]
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
                transcribeSamples: { heard in
                    decodes.value += 1
                    let words = decodes.value == 1 ? whole : again
                    return ASRResult(
                        text: words.map(\.text).joined(separator: " "), words: words,
                        audioDuration: Double(heard.count) / 16_000, processingDuration: 0.01
                    )
                },
                readSamples: { _ in samples },
                inserter: inserter,
                overlay: FakeOverlay(),
                sounds: FakeSounds(),
                pipeline: { _ in pipeline },
                scoreSpan: { text, _, _ in
                    questions.value += 1
                    if rejects { return text == "Raycast" ? -9.0 : -0.4 }
                    return text == "Raycast" ? -0.5 : -0.6
                }
            )
            await run(controller)
            return (await inserter.insertedTexts, decodes.value, questions.value)
        }

        let paused = await dictate(stop: ".", next: "Открыть")
        // Even a scorer that would approve the name can no longer be consulted.
        XCTAssertEqual(paused.inserted, ["Мы хотели открыть рейкост."])
        XCTAssertEqual(paused.decodes, 2)
        XCTAssertEqual(paused.questions, 0)

        let fluent = await dictate(stop: "", next: "открыть")
        XCTAssertEqual(fluent.inserted, ["Мы хотели открыть Raycast."])
        XCTAssertEqual(fluent.decodes, 1)
        XCTAssertGreaterThan(fluent.questions, 0)

        let veto = await dictate(stop: "", next: "открыть", rejects: true)
        XCTAssertGreaterThan(veto.questions, 0)
        XCTAssertEqual(veto.inserted, ["Мы хотели открыть рейкост."])
        let lostSound = await dictate(stop: ".", next: "Открыть", rejects: true)
        XCTAssertEqual(lostSound.decodes, 2)
        XCTAssertEqual(lostSound.questions, 0)
        XCTAssertEqual(lostSound.inserted, veto.inserted)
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
        private let consumed: Int
        private var liveSink: (@Sendable (LiveSegmentEvent) -> Void)?
        private let onStart: (@Sendable (@Sendable (LiveSegmentEvent) -> Void) async -> Void)?
        private final class DynamicLooksLog: @unchecked Sendable {
            private let lock = NSLock()
            private var entries: [(DictationSessionID, LiveLooks.Parameters?)] = []
            func append(_ entry: (DictationSessionID, LiveLooks.Parameters?)) { lock.withLock { entries.append(entry) } }
            var all: [(DictationSessionID, LiveLooks.Parameters?)] { lock.withLock { entries } }
        }

        private(set) var initialLooks: [LiveLooks.Parameters?] = []
        private let dynamicLooksLog = DynamicLooksLog()

        nonisolated var dynamicLooks: [(DictationSessionID, LiveLooks.Parameters?)] {
            dynamicLooksLog.all
        }

        init(
            samples: [Float],
            consumed: Int = 0,
            onStart: (@Sendable (@Sendable (LiveSegmentEvent) -> Void) async -> Void)? = nil
        ) {
            self.samples = samples
            self.consumed = consumed
            self.onStart = onStart
        }

        func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) {
            liveSink = sink
        }

        func setLiveLooks(_ looks: LiveLooks.Parameters?) {
            initialLooks.append(looks)
        }

        nonisolated func setLiveLooks(_ looks: LiveLooks.Parameters?, for session: DictationSessionID) {
            dynamicLooksLog.append((session, looks))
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
                consumedSampleCount: consumed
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

    /// With the setting off, no look runs before the first point, looks stop 3 seconds
    /// after leaving (or at key-up), and the finished text stays identical.
    func testPeekModeMakesNoLookBeforePointingAndKeepsFinishedTextIdentical() async {
        let samples = [Float](repeating: 0.3, count: 6 * 16_000)
        let specEnd = 4 * 16_000
        let words: @Sendable (String) -> [ASRResult.Word] = { text in
            text.split(separator: " ").enumerated().map { index, word in
                ASRResult.Word(text: String(word), start: Double(index) / 2, end: Double(index) / 2 + 0.5)
            }
        }
        let clock = HandClock()
        let capture = LiveEventCapture(samples: samples)
        let inserter = FakeInserter()
        let decoded = UncheckedBox<[Int]>([])
        let lookCalls = UncheckedBox(0)
        let shown = UncheckedBox<[String?]>([])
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
        controller.takeClock = clock
        controller.liveWordsSource = {
            .init(looks: .betweenPauses, alwaysShows: false, look: { _ in
                lookCalls.value += 1
                return ASRResult(text: "chip this", words: words("chip this"), audioDuration: 0, processingDuration: 0)
            })
        }
        controller.onLiveWordsChange = { shown.value.append($0) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await settle()

        let initialLooks = await capture.initialLooks
        XCTAssertEqual(initialLooks, [nil], "setting off requests no looks at start of take")

        // Before first point: any stray look does not call the engine; pause words stay quiet.
        await capture.emit(.look(samples: Array(samples.prefix(3 * 16_000)), baseOffset: 0))
        await settle()
        XCTAssertEqual(lookCalls.value, 0)
        XCTAssertEqual(shown.value.compactMap { $0 }, [])

        // Pointing turns looks on for this session and runs a look.
        controller.setLiveWordsPointed(true)
        XCTAssertEqual(capture.dynamicLooks.map(\.1), [.betweenPauses])
        await capture.emit(.look(samples: Array(samples.prefix(3 * 16_000)), baseOffset: 0))
        await settle()
        XCTAssertEqual(lookCalls.value, 1)
        XCTAssertEqual(shown.value.compactMap { $0 }, ["chip this"])

        // Leaving hides words immediately, keeps looks on for 3 s, then disables them.
        let leftAt = clock.now
        controller.setLiveWordsPointed(false)
        XCTAssertEqual(shown.value.last, .some(nil))
        await clock.hasSleeper(until: leftAt + LiveWordsPeek.linger)
        clock.advance(by: LiveWordsPeek.linger)
        await untilTrue("dynamic looks disabled after 3 s") { @Sendable in
            capture.dynamicLooks.map(\.1) == [.betweenPauses, nil]
        }

        // Speculative pause and key-up produce the exact same finished text.
        await capture.emit(.startSpeculative(samples: Array(samples.prefix(specEnd)), baseOffset: 0))
        await settle()
        await capture.emit(.cancelSpeculative)
        controller.stop()
        await settle(40)
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ship this take today."])
        XCTAssertEqual(decoded.value, [specEnd, samples.count])
    }

    /// Release in silence while the recognizer is checking the full stop.
    /// The speculative words are ready even if the punctuation never comes back.
    func testKeyUpKeepsTheSpeculativeWordsWhileThePauseIsStillBeingChecked() async {
        let speech = [Float](repeating: 0.2, count: 16_000)
        let piece = speech + [Float](repeating: 0, count: 32_000) + speech
        let capture = LiveEventCapture(samples: piece + [Float](repeating: 0, count: 8_000)) { sink in
            sink(.startSpeculative(samples: piece, baseOffset: 0))
        }
        let first = ASRResult(text: "Мы хотели. Поехать туда.", words: [
            .init(text: "Мы", start: 0.1, end: 0.4), .init(text: "хотели.", start: 0.5, end: 0.8),
            .init(text: "Поехать", start: 3.1, end: 3.4), .init(text: "туда.", start: 3.6, end: 3.9),
        ], audioDuration: 4, processingDuration: 0.1)
        let checking = expectation(description: "second listen started")
        let expired = expectation(description: "pause check cancelled at the deadline")
        let landed = expectation(description: "first reading inserted")
        let reply = Gate()
        let inserter = FakeInserter()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in
                XCTFail("reopened the recording")
                throw CancellationError()
            },
            transcribeSamples: { samples in
                if samples.count == piece.count { return first }
                XCTAssertLessThan(samples.count, piece.count, "the silent tail needs no new decode")
                await withTaskCancellationHandler {
                    checking.fulfill()
                    await reply.pass() // Native work may ignore cancellation.
                } onCancel: {
                    expired.fulfill()
                }
                return first
            },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.onTextInserted = { _ in landed.fulfill() }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await fulfillment(of: [checking], timeout: 5)
        controller.stop()
        await fulfillment(of: [expired], timeout: 0.8)
        await fulfillment(of: [landed], timeout: 5)
        let inserted = await inserter.insertedTexts
        await reply.open()
        XCTAssertEqual(inserted, [first.text])
    }

    /// "Only me" clicked in the last pause: what was read ahead there was read for everybody. It is
    /// read again, and the words that showed while one spoke are taken away.
    func testWhatWasReadAheadGoesWhenItIsWrittenForSomebodyElse() async {
        let samples = [Float](repeating: 0.35, count: Int(4.4 * 16_000)) + [Float](repeating: 0, count: Int(0.6 * 16_000))
        let ahead = Array(samples[0..<Int(4.75 * 16_000)])
        for turns in [false, true] {
            let capture = LiveEventCapture(samples: samples)
            let inserter = FakeInserter(), onlyMe = UncheckedBox(false), shown = UncheckedBox<[String?]>([])
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
                transcribeSamples: { _ in
                    ASRResult(text: onlyMe.value ? "ship it." : "ship it lunch anyone.", audioDuration: 0, processingDuration: 0)
                },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), pipeline: { _ in TextPipeline() }
            )
            controller.liveWordsSource = {
                .init(looks: .init(), look: { _ in ASRResult(text: "lunch anyone", audioDuration: 0, processingDuration: 0) })
            }
            controller.onLiveWordsChange = { shown.value.append($0) }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await settle()
            await capture.emit(.look(samples: Array(samples.prefix(3 * 16_000)), baseOffset: 0))
            await settle()
            await capture.emit(.startSpeculative(samples: ahead, baseOffset: 0))
            await settle()
            if turns {
                onlyMe.value = true
                controller.audienceChanged()
                XCTAssertEqual(controller.state, .listening, "the sentence goes on")
                XCTAssertEqual(shown.value.last, .some(nil), "their words don't stay in sight")
            }
            controller.stop()
            await settle(40)
            let inserted = await inserter.insertedTexts
            XCTAssertEqual(inserted, [turns ? "Ship it." : "Ship it lunch anyone."])
        }
    }

    func testCommittedSegmentsAreDiscardedWhenAudienceChanges() async {
        let samples = [Float](repeating: 0.35, count: 96_000)
        // OFF -> ON: segment 1 was decoded without speaker conditioning and included colleague speech.
        let capture = StreamingCapture(samples: samples, segments: [48_000])
        let inserter = FakeInserter(), onlyMe = UncheckedBox(false), calls = UncheckedBox(0)
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { chunk in
                calls.value += 1
                if onlyMe.value {
                    return ASRResult(
                        text: "ship the fix.", audioDuration: Double(chunk.count) / 16_000,
                        processingDuration: 0.01, usedSpeakerConditioning: true
                    )
                }
                return ASRResult(
                    text: "colleague lunch plans", audioDuration: Double(chunk.count) / 16_000,
                    processingDuration: 0.01, usedSpeakerConditioning: false
                )
            },
            readSamples: { _ in await capture.readSamples() },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), pipeline: { _ in TextPipeline() }
        )
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening || calls.value == 0 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(calls.value, 1, "segment 1 must have finished decoding before the switch")
        onlyMe.value = true
        controller.audienceChanged()
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle {
            try? await Task.sleep(for: .milliseconds(5))
        }
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ship the fix."])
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

    func testMissingPieceGetsItsNeighbourOnce() async {
        for overlap in [false, true] {
            for middle in [false, true] {
                for timed in [true, false] {
                    await checkMissingPiece(overlap: overlap, middle: middle, timed: timed)
                }
            }
        }
    }

    func testMissingPieceDoesNotChangeAnOrdinaryTakeOrOverrideTheLock() async {
        await checkMissingPiece(ordinary: true)
        await checkMissingPiece(locked: true)
        await checkMissingPiece(speech: false)
        await checkMissingPiece(speech: nil)
        await checkMissingPiece(neverHeard: true)
        await checkMissingPiece(neverHeard: true, temporary: true)
        await checkMissingPiece(neverHeard: true, fails: true)
        await checkMissingPiece(cancel: true)
    }

    func testMissingPieceUsesAtMostThirtySecondsAndKeepsANewWordAcrossTheCut() async {
        let prefix = 18 * 16_000, gap = 15 * 16_000, end = 4 * 16_000
        for repeated in [true, false] {
            let capture = StreamingCapture(
                samples: [Float](repeating: 0.2, count: prefix + gap + end),
                segments: [prefix, gap], fileBacked: true
            )
            let calls = UncheckedBox<[Int]>([])
            let inserter = FakeInserter()
            let controller = DictationController(
                capture: capture, transcribe: { _ in throw CancellationError() },
                transcribeSamples: { samples in
                    calls.value.append(samples.count)
                    let words: [ASRResult.Word] = switch samples.count {
                    case prefix: [.init(text: "Call", start: 17.5, end: 17.9)]
                    case 30 * 16_000: [
                        .init(text: repeated ? "call" : "me", start: 14.94, end: 15.18),
                        .init(text: "tomorrow", start: 15.2, end: 16),
                    ]
                    case end: [.init(text: "please", start: 0, end: 0.5)]
                    default: []
                    }
                    return ASRResult(text: words.map(\.text).joined(separator: " "), words: words,
                                     audioDuration: Double(samples.count) / 16_000, processingDuration: 0)
                },
                readSamples: { _ in await capture.readSamples() },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
                pipeline: { _ in TextPipeline() }, hasSpeechAfter: { _, _ in true }
            )
            await run(controller)
            let actual = await inserter.insertedTexts
            XCTAssertEqual(calls.value, [prefix, gap, end, gap + 32_000, 30 * 16_000])
            XCTAssertEqual(actual, [repeated ? "Call tomorrow please" : "Call me tomorrow please"])
        }
    }

    private func checkMissingPiece(
        overlap: Bool = false, middle: Bool = false, timed: Bool = true,
        ordinary: Bool = false, locked: Bool = false, speech: Bool? = true,
        neverHeard: Bool = false, temporary: Bool = false, fails: Bool = false,
        cancel: Bool = false, line: UInt = #line
    ) async {
        let prefix = 228_000, missing = 63_591, rest = middle ? 52_000 : 0
        let shared = overlap ? (middle ? 32_000 : OverlappedStreamPolicy.before(last: missing)) : 0
        let take = [Float](repeating: 0.2, count: prefix + missing + rest)
        let capture = LiveEventCapture(samples: take, consumed: prefix + (middle ? missing : 0)) { sink in
            sink(.commitOverlapped(samples: Array(take.prefix(prefix)), baseOffset: 0,
                                   coreCount: prefix, overlap: 0, endedUnbroken: overlap))
            if middle {
                sink(.commitOverlapped(samples: Array(take[(prefix - shared)..<(prefix + missing)]),
                                       baseOffset: prefix, coreCount: missing, overlap: shared, endedUnbroken: false))
            }
        }
        let inserter = FakeInserter(), calls = UncheckedBox<[Int]>([])
        let holder = UncheckedBox<DictationController?>(nil)
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw ASREngineError.cancelled },
            transcribeSamples: { samples in
                calls.value.append(samples.count)
                let text: String
                let start: Double
                switch samples.count {
                case prefix: (text, start) = ("Keep THIS.", 13.5)
                case missing + shared: (text, start) = (ordinary ? "Yeah," : "", 0)
                case missing + 32_000: (text, start) = ("", 0)
                case prefix + missing:
                    if cancel { await holder.value?.cancel() }
                    if fails { throw ASREngineError.inferenceFailed("retry failed") }
                    (text, start) = (neverHeard ? "" : "keep this tomorrow morning.", 13.5)
                case rest: (text, start) = ("After.", 0)
                default: XCTFail("unexpected read of \(samples.count) samples"); (text, start) = ("", 0)
                }
                let words = text.split(separator: " ").enumerated().map { i, token in
                    let time = start + 0.38 * Double(i)
                    return ASRResult.Word(text: String(token), start: time, end: time + 0.3)
                }
                return ASRResult(text: text, words: timed ? words : [], audioDuration: Double(samples.count) / 16_000,
                                 processingDuration: 0.01, usedSpeakerConditioning: locked)
            },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() },
            hasSpeechAfter: { cut, samples in
                XCTAssertFalse(ordinary)
                XCTAssertEqual(samples.count - cut, missing)
                return speech
            }
        )
        holder.value = controller
        var archived: [FinishedTake] = []
        controller.historyEndsWithApp = { temporary }
        controller.onFinishedTake = { archived.append($0); return true }
        var notices: [DictationNotice] = []
        controller.onNotice = { notices.append($0) }
        await run(controller)
        holder.value = nil
        let actual = await inserter.insertedTexts
        let tries = !locked && !ordinary && speech == true
        let recovered = tries && !neverHeard
        var expectedCalls = [prefix, missing + shared]
        if middle { expectedCalls.append(rest) }
        if tries && !overlap { expectedCalls.append(missing + 32_000) }
        if tries { expectedCalls.append(prefix + missing) }
        XCTAssertEqual(calls.value, expectedCalls, line: line)
        var expected = "Keep THIS."
        if ordinary { expected += " Yeah," }
        if recovered { expected += " tomorrow morning." }
        if middle { expected += " After." }
        XCTAssertEqual(actual, cancel ? [] : [TextPipeline().process(expected).text], line: line)
        XCTAssertEqual(notices.contains { $0.topic == .nothingRecognized }, neverHeard, line: line)
        if neverHeard {
            XCTAssertEqual(archived.map(\.text), temporary ? [""] : actual, line: line)
            XCTAssertEqual(archived.first?.voiceWasRefused, false, line: line)
        } else if recovered && !cancel {
            let words = archived.first?.words ?? []
            if timed {
                XCTAssertEqual(words.first?.start ?? -1, 13.5, accuracy: 0.001, line: line)
                XCTAssertEqual(words.first { $0.text == "tomorrow" }?.start ?? -1, 14.26, accuracy: 0.001, line: line)
            } else {
                XCTAssertTrue(words.isEmpty, line: line)
            }
        }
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
                    case prefix + tail:
                        XCTAssertEqual(speech, true)
                        XCTAssertFalse(conditioned)
                        text = first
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
            if speech != false {
                controller.isForRamble = { _, _ in XCTFail("uncertain speech cannot issue a command"); return nil }
            }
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

/// Voice Lock let nothing through of the last piece when it was read once more.
/// The second recognizer keeps out of that piece, and of nothing else.
extension StreamedDictationTests {
    private final class SurePerson: VoiceCleanerTakeRunning {
        func hear(_: [Float]) {}
        func cancel() {}
        func finish(plainSamples _: [Float], plainResult _: ASRResult) async -> CleanedTakeReading? { nil }
        func halfCleaned(_ samples: [Float]) async -> HalfCleanedTake? {
            .init(sound: .init(samples: samples, voice: StreamedDictationTests.person(samples)), likeness: 0.6)
        }
    }

    private nonisolated static func person(_ samples: [Float]) -> LeadingEarSource.Voice {
        .init(mark: [], lock: (0..<samples.count / 1280).flatMap { _ in [0.6, 0.6, -0.5, 1] as [Float] })
    }

    private nonisolated static func say(_ text: String, at start: Double) -> [ASRResult.Word] {
        text.split(separator: " ").enumerated().map {
            .init(text: String($1), start: start + 0.5 * Double($0), end: start + 0.5 * Double($0) + 0.3, confidence: 0.9)
        }
    }

    /// - Parameters:
    ///   - pieces: how long each is, in seconds, and what the first one hears there.
    ///   - second: what the second one hears in the whole take, with its times.
    private func write(
        _ pieces: [(seconds: Int, text: String)], second: [ASRResult.Word], cleaner: Bool,
        decision: VoiceLockWordFilterResult?
    ) async -> [String] {
        let rate = 16_000, ends = pieces.reduce(into: [0]) { $0.append($0.last! + $1.seconds * rate) }
        // Each place has its own number, so a reader knows which part it is given.
        let samples = (0..<ends.last! + rate).map { 0.3 + Float($0 / 1_600) / 10_000 }
        let place: @Sendable ([Float]) -> Double = { Double((($0.first! - 0.3) * 10_000).rounded()) / 10 }
        let texts = pieces.map(\.text)
        let paste = FakeInserter()
        let controller = DictationController(
            capture: StreamingCapture(samples: samples, segments: pieces.map { $0.seconds * rate }),
            transcribe: { _ in throw ASREngineError.cancelled },
            transcribeSamples: { audio in
                let from = place(audio), index = ends.firstIndex { Double($0) / 16_000 == from }
                let isWhole = index.map { $0 + 1 < ends.count && ends[$0] + audio.count == ends[$0 + 1] } ?? false
                let words = isWhole ? Self.say(texts[index!], at: 0.5) : []
                return ASRResult(
                    text: words.map(\.text).joined(separator: " "), words: words,
                    audioDuration: Double(audio.count) / 16_000, processingDuration: 0, usedSpeakerConditioning: true
                )
            }, inserter: paste, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        if let decision { controller.filterVoiceLockWords = { _, _ in decision } }
        if cleaner { controller.voiceCleaner = { VoiceCleanerSource { SurePerson() } } }
        controller.secondEar = {
            var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }])
            source.limit = { _ in .seconds(20) }
            var leading = LeadingEarSource(voice: { Self.person($0) }) { audio, asked, _ in
                let from = Int((place(audio) * 16_000).rounded())
                return asked.map { piece in
                    second.within(from + piece.lowerBound..<from + piece.upperBound).shifted(by: piece.lowerBound)
                }
            }
            leading.patience = .seconds(20)
            source.leading = leading
            return source
        }
        await run(controller)
        return await paste.insertedTexts
    }

    func testTheSecondOneWritesWhatComesAfterARefusedPiece() async {
        let refused = Self.say("лиловый маяк", at: 1), after = Self.say("завтра", at: 15.3)
        for (decision, expected) in [
            (.suppressAll(score: 0), "Завтра"), (.unavailable, "Завтра"), (nil, "Завтра"),
            (.passThrough(.speakerMatched), "Лиловый маяк завтра"),
        ] as [(VoiceLockWordFilterResult?, String)] {
            let text = await write([(15, "лиловый маяк")], second: refused + after, cleaner: true, decision: decision)
            XCTAssertEqual(text, [expected], "\(String(describing: decision))")
        }
        let nothing = await write([(15, "лиловый маяк")], second: refused, cleaner: true, decision: .suppressAll(score: 0))
        XCTAssertEqual(nothing, [])
    }

    func testARefusedLastPieceLeavesTheRestToTheSecondOne() async {
        for (one, two) in [(8, 15), (20, 18)] {
            let end = Double(one + two)
            let second = Self.say("Мы идём на выставку картин", at: 0.5) + Self.say("лиловый маяк", at: Double(one) + 0.5)
                + Self.say("в субботу", at: end + 0.05)
            let text = await write(
                [(one, "Мы идем на высадку картин"), (two, "лиловый маяк")], second: second, cleaner: false,
                decision: .suppressAll(score: 0)
            )
            XCTAssertEqual(text.count, 1)
            XCTAssertEqual(text.first?.hasPrefix("Мы идём на выставку картин"), true, "\(one) s: \(text)")
            XCTAssertEqual(text.first?.localizedCaseInsensitiveContains("маяк"), false, "\(one) s")
        }
    }
}
