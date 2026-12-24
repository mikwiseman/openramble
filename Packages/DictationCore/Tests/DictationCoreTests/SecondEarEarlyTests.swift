import XCTest
@testable import DictationCore

/// The second ear while the person still speaks: what it reads before the key
/// goes up, and what a person gets from it. `SecondEarTakeTests` pin the same
/// for one that is only asked at the end.
@MainActor
final class SecondEarEarlyTests: XCTestCase {
    /// A capture with the samples in memory, which offers what the test says.
    private actor Capture: AudioCapturing {
        private let samples: [Float]
        private var sink: (@Sendable (LiveSegmentEvent) -> Void)?
        private var consumed = 0
        private let file = URL(fileURLWithPath: "/tmp/second-ear-early.wav")

        init(seconds: Double, quietAfter: Double?) {
            let count = Int(seconds * 16_000), quiet = quietAfter.map { Int($0 * 16_000) } ?? count
            samples = (0..<count).map { $0 < quiet ? 0.5 : 0 }
        }

        func setSegmentSink(_: (@Sendable ([Float]) -> Void)?) {}
        func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) { self.sink = sink }

        /// The person pauses `seconds` after the last cut, or a piece ends there.
        func pause(after seconds: Double) {
            let slice = samples[consumed..<consumed + Int(seconds * 16_000)]
            sink?(.startSpeculative(samples: Array(slice), baseOffset: consumed))
        }

        func speakOn() { sink?(.cancelSpeculative) }

        func cut(after seconds: Double) {
            let count = Int(seconds * 16_000)
            sink?(.commit(Array(samples[consumed..<consumed + count])))
            consumed += count
        }

        func startRecording() async throws -> URL { file }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
            (file, Double(samples.count) / 16_000)
        }
        func takeBufferedSamples() async -> [Float]? { samples }
        func freezeRecording() async throws -> CapturedRecording {
            CapturedRecording(
                url: file, duration: Double(samples.count) / 16_000, samples: samples, consumedSampleCount: consumed
            )
        }
        func abortRecording() async {}
        func readSamples() -> [Float] { samples }
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var lengths: [Double] = []
        private var stops = 0

        var seconds: [Double] { lock.withLock { lengths } }
        var stopped: Int { lock.withLock { stops } }
        func ask(_ count: Int) { lock.withLock { lengths.append(Double(count) / 16_000) } }
        func stop() { lock.withLock { stops += 1 } }
    }

    private let inserter = FakeInserter()
    private let asked = Asked()
    private var reports: [SecondEarReport] = []

    /// Both recognizers know a stretch by its length in seconds. The first one
    /// is unsure of every word.
    private func makeController(
        _ capture: Capture, pace: SecondEarSource.Pace,
        first: [Double: String], second: [Double: String],
        read: (@Sendable () async -> Void)? = nil
    ) -> DictationController {
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { samples in
                let seconds = Double(samples.count) / 16_000, text = first[seconds] ?? "?"
                let words = text.split(separator: " ").enumerated().map {
                    ASRResult.Word(
                        text: String($1), start: Double($0) * 0.3, end: Double($0) * 0.3 + 0.3, confidence: 0.5
                    )
                }
                return ASRResult(text: text, words: words, audioDuration: seconds, processingDuration: 0.01)
            },
            readSamples: { _ in await capture.readSamples() },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        let asked = asked
        controller.secondEar = {
            SecondEarSource(taught: [], pace: pace) { samples in
                asked.ask(samples.count)
                await read?()
                if Task.isCancelled {
                    asked.stop()
                    return nil
                }
                return second[Double(samples.count) / 16_000]
            }
        }
        controller.onSecondEar = { [weak self] in self?.reports.append($0) }
        return controller
    }

    private func until(_ condition: @MainActor () async -> Bool) async {
        for _ in 0..<1000 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("it never came to that")
    }

    private func dictate(
        _ controller: DictationController, speaking: @MainActor () async -> Void
    ) async -> String? {
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        await speaking()
        controller.stop()
        await until { controller.state == .idle }
        return await inserter.insertedTexts.last
    }

    // MARK: A take in one piece

    /// The key goes up in a pause both have read: nobody waits for anything.
    func testWhatWasReadInThePauseIsUsed() async {
        for pace in [SecondEarSource.Pace.inPauses, .inPieces] {
            let before = asked.seconds.count
            let capture = Capture(seconds: 6, quietAfter: 5)
            let controller = makeController(
                capture, pace: pace, first: [5: "мы идем в магозин"], second: [5: "мы идем в магазин"]
            )
            let text = await dictate(controller) {
                await capture.pause(after: 5)
                await until { asked.seconds.count == before + 1 }
            }
            XCTAssertEqual(text, "Мы идём в магазин")
            XCTAssertEqual(Array(asked.seconds.dropFirst(before)), [5])
            XCTAssertEqual(reports.last?.changes, 1)
        }
    }

    /// The pause was over. The take is read as a whole when the key goes up.
    func testWhatWasReadInAPauseThatIsOverIsNotUsed() async {
        let capture = Capture(seconds: 6, quietAfter: nil)
        let controller = makeController(
            capture, pace: .inPauses,
            first: [3: "мы идем", 6: "мы идем в магозин"], second: [3: "мы едем", 6: "мы идем в магазин"]
        )
        let text = await dictate(controller) {
            await capture.pause(after: 3)
            await until { asked.seconds == [3] }
            await capture.speakOn()
        }
        XCTAssertEqual(text, "Мы идём в магазин")
        XCTAssertEqual(asked.seconds, [3, 6])
    }

    func testAnotherLanguageIsNotReadInAPause() async {
        let capture = Capture(seconds: 6, quietAfter: 5)
        let controller = makeController(
            capture, pace: .inPauses, first: [5: "we go to the shop"], second: [5: "ви гоу"]
        )
        let text = await dictate(controller) {
            await capture.pause(after: 5)
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(text, "We go to the shop")
        XCTAssertEqual(asked.seconds, [])
    }

    // MARK: A take in pieces

    /// The take was cut, and in the pause at its end it is read from its beginning.
    func testATakeOfPiecesIsReadWholeInThePause() async {
        let capture = Capture(seconds: 12, quietAfter: 11)
        let controller = makeController(
            capture, pace: .inPauses, first: [7: "мы идем в магозин", 4: "а потом в библатеку"],
            second: [11: "мы идем в магазин а потом в библиотеку"]
        )
        let text = await dictate(controller) {
            await capture.cut(after: 7)
            await capture.pause(after: 4)
            await until { asked.seconds == [11] }
        }
        XCTAssertEqual(text, "Мы идём в магазин а потом в библиотеку")
        XCTAssertEqual(asked.seconds, [11])
    }

    /// The last pause was long enough for a cut, and nothing more was said.
    func testACutInTheLastPauseAsksNobodyAgain() async {
        let capture = Capture(seconds: 8, quietAfter: 6)
        let controller = makeController(
            capture, pace: .inPauses, first: [6.5: "мы идем в магозин", 7: "мы идем в магозин"],
            second: [6.5: "мы идем в магазин"]
        )
        let text = await dictate(controller) {
            await capture.pause(after: 6.5)
            await until { asked.seconds == [6.5] }
            await capture.cut(after: 7)
        }
        XCTAssertEqual(text, "Мы идём в магазин")
        XCTAssertEqual(asked.seconds, [6.5])
    }

    /// The key goes up while the person speaks: the whole take is read then.
    func testATakeOfPiecesIsReadWholeAtTheEndWithoutAPause() async {
        let capture = Capture(seconds: 12, quietAfter: nil)
        let controller = makeController(
            capture, pace: .inPauses, first: [7: "мы идем в магозин", 5: "а потом в библатеку"],
            second: [7: "мы идем в магазин", 12: "мы идем в магазин а потом в библиотеку"]
        )
        let text = await dictate(controller) { await capture.cut(after: 7) }
        XCTAssertEqual(text, "Мы идём в магазин а потом в библиотеку")
        XCTAssertEqual(asked.seconds.last, 12)
    }

    /// The pieces are read while the person speaks, and the ending after the key.
    func testATakeIsPutTogetherFromItsPieces() async {
        let capture = Capture(seconds: 12, quietAfter: nil)
        let controller = makeController(
            capture, pace: .inPieces, first: [7: "мы идем в магозин", 5: "а потом в библатеку"],
            second: [7: "мы идем в магазин", 5: "а потом в библиотеку"]
        )
        let text = await dictate(controller) {
            await capture.cut(after: 7)
            await until { asked.seconds == [7] }
        }
        XCTAssertEqual(text, "Мы идём в магазин а потом в библиотеку")
        XCTAssertEqual(asked.seconds, [7, 5])
        XCTAssertEqual(reports.map(\.changes), [2])
    }

    func testInPiecesATakeMayBeLong() async {
        let first = [25: "мы идем в магозин", 24: "а потом в библатеку", 3: "и домой"] as [Double: String]
        let second = [25: "мы идем в магазин", 24: "а потом в библиотеку", 3: "и домой"] as [Double: String]
        for (pace, expected) in [
            (SecondEarSource.Pace.inPieces, "Мы идём в магазин а потом в библиотеку и домой"),
            (.inPauses, "Мы идём в магозин а потом в библатеку и домой"),
        ] {
            let capture = Capture(seconds: 53, quietAfter: 52)
            let controller = makeController(capture, pace: pace, first: first, second: second)
            let text = await dictate(controller) {
                await capture.cut(after: 25)
                await capture.cut(after: 24)
                await capture.pause(after: 3)
                try? await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertEqual(text, expected)
        }
    }

    /// The piece in the other language is the first one's alone, and so is one
    /// that is too long.
    func testAPieceThatIsNotForItStays() async {
        let capture = Capture(seconds: 47, quietAfter: nil)
        let controller = makeController(
            capture, pace: .inPieces,
            first: [6: "we go to the shop", 31: "очень длиный кусок", 10: "и в библатеку"],
            second: [6: "ви гоу", 31: "очень длинный кусок", 10: "и в библиотеку"]
        )
        let text = await dictate(controller) {
            await capture.cut(after: 6)
            await capture.cut(after: 31)
        }
        XCTAssertEqual(text, "We go to the shop очень длиный кусок и в библиотеку")
        XCTAssertEqual(asked.seconds, [10])
    }

    func testAPieceItFailsAtStaysAndTheOthersAreRespelled() async {
        let capture = Capture(seconds: 12, quietAfter: nil)
        let controller = makeController(
            capture, pace: .inPieces, first: [7: "мы идем в магозин", 5: "а потом в библатеку"],
            second: [5: "а потом в библиотеку"]
        )
        let text = await dictate(controller) { await capture.cut(after: 7) }
        XCTAssertEqual(text, "Мы идём в магозин а потом в библиотеку")
        XCTAssertEqual(reports.map(\.answered), [true])
    }

    // MARK: When it hangs or is not wanted

    /// It began in the pause and never answers: the person waits for the limit.
    func testAReadingThatHangsIsLeftBehind() async {
        let stuck = Gate()
        let capture = Capture(seconds: 6, quietAfter: 5)
        let controller = makeController(
            capture, pace: .inPauses, first: [5: "мы идем в магозин"], second: [5: "мы идем в магазин"]
        ) { await stuck.pass() }
        let started = ContinuousClock.now
        let text = await dictate(controller) {
            await capture.pause(after: 5)
            await until { asked.seconds == [5] }
        }
        let waited = started.duration(to: .now)
        await stuck.open()
        XCTAssertEqual(text, "Мы идём в магозин")
        XCTAssertEqual(reports.map(\.answered), [false])
        XCTAssertLessThan(waited, .seconds(5))
    }

    func testEscapeStopsWhatIsBeingRead() async {
        let capture = Capture(seconds: 6, quietAfter: 5)
        let controller = makeController(
            capture, pace: .inPauses, first: [5: "мы идем в магозин"], second: [5: "мы идем в магазин"]
        ) { try? await Task.sleep(for: .seconds(30)) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        await capture.pause(after: 5)
        let asked = asked
        await until { asked.seconds == [5] }
        controller.cancel()
        await until { asked.stopped == 1 }
        await until { controller.state == .idle }
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, [])
    }
}
