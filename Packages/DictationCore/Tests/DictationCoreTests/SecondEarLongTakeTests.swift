import XCTest
@testable import DictationCore

/// The second ear in a take of more than 30 seconds: the pieces it hears while
/// the person speaks, and what they get from it. `SecondEarTakeTests` pin the
/// shorter ones, which it hears as a whole.
@MainActor
final class SecondEarLongTakeTests: XCTestCase {
    /// A capture with the samples in memory, which offers what the test says.
    private actor Capture: AudioCapturing {
        private let samples: [Float]
        private var sink: (@Sendable (LiveSegmentEvent) -> Void)?
        private var consumed = 0
        private(set) var takes = 0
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

        /// Nobody paused, and a stretch ended for the second recognizer alone.
        func unbroken(from start: Double, to end: Double) {
            let stretch = Int(start * 16_000)..<Int(end * 16_000)
            sink?(.unbroken(samples: Array(samples[stretch]), baseOffset: stretch.lowerBound))
        }

        func startRecording() async throws -> URL {
            takes += 1
            consumed = 0
            return file
        }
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
        private var words: [String] = []
        private var stops = 0

        var seconds: [Double] { lock.withLock { lengths } }
        /// What the first one wrote for the same pieces.
        var told: [String] { lock.withLock { words } }
        var stopped: Int { lock.withLock { stops } }
        func ask(_ count: Int, _ first: String) {
            lock.withLock { lengths.append(Double(count) / 16_000); words.append(first) }
        }
        func stop() { lock.withLock { stops += 1 } }
    }

    private let inserter = FakeInserter()
    private let asked = Asked()
    private var reports: [SecondEarReport] = []

    /// Both recognizers know a stretch by its length in seconds. The first one
    /// is unsure of every word.
    private func makeController(
        _ capture: Capture, hearsLongTakes: Bool = true,
        first: [Double: String], second: [Double: String],
        limit: Duration? = .seconds(20),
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
            var source = SecondEarSource(taught: [], hearsLongTakes: hearsLongTakes, readers: [.russian: { samples, first in
                asked.ask(samples.count, first)
                await read?()
                if Task.isCancelled {
                    asked.stop()
                    return nil
                }
                return second[Double(samples.count) / 16_000]
            }])
            if let limit { source.limit = { _ in limit } }
            return source
        }
        controller.onSecondEar = { [weak self] in self?.reports.append($0) }
        return controller
    }

    private func until(_ condition: @MainActor () async -> Bool) async {
        for _ in 0..<12_000 {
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

    /// Three pieces, 25 and 24 seconds and the ending after the key.
    private let first = [25: "мы идем в магозин", 24: "а потом в библатеку", 4: "и домой к обеду"] as [Double: String]
    private let second = [25: "мы идем в магазин", 24: "а потом в библиотеку", 4: "и домой к обеду"] as [Double: String]
    private let spelled = "Мы идём в магазин а потом в библиотеку и домой к обеду"

    /// The pieces are read while the person speaks, and the ending after the key.
    func testALongTakeIsPutTogetherFromItsPieces() async {
        let capture = Capture(seconds: 53, quietAfter: nil)
        let controller = makeController(capture, first: first, second: second)
        let text = await dictate(controller) {
            await capture.cut(after: 25)
            await capture.cut(after: 24)
            await until { asked.seconds == [25, 24] }
        }
        XCTAssertEqual(text, spelled)
        XCTAssertEqual(asked.seconds, [25, 24, 4])
        XCTAssertEqual(asked.told, [25, 24, 4].map { first[$0] })
        XCTAssertEqual(reports.map(\.changes), [2])
    }

    /// The key goes up in a pause the first one has read. The second one hears
    /// the same stretch of it.
    func testTheEndingIsWhatTheFirstOneRead() async {
        let capture = Capture(seconds: 55, quietAfter: 53)
        let controller = makeController(capture, first: first, second: second)
        let text = await dictate(controller) {
            await capture.cut(after: 25)
            await capture.cut(after: 24)
            await capture.pause(after: 4)
        }
        XCTAssertEqual(text, spelled)
        XCTAssertEqual(asked.seconds, [25, 24, 4])
    }

    /// In pieces it leaves small words out. A take read whole loses them.
    func testAWordItLeavesOutStaysInALongTake() async {
        let texts = (first: "мы идем и в магозин утром", second: "мы идем магазин утром")
        let capture = Capture(seconds: 49, quietAfter: nil)
        let controller = makeController(
            capture, first: [25: texts.first, 24: "а потом домой"], second: [25: texts.second, 24: "а потом домой"]
        )
        let text = await dictate(controller) { await capture.cut(after: 25) }
        XCTAssertEqual(text, "Мы идём и в магазин утром а потом домой")

        let short = Capture(seconds: 20, quietAfter: nil)
        let whole = makeController(short, first: [20: texts.first], second: [20: texts.second])
        let other = await dictate(whole) {}
        XCTAssertEqual(other, "Мы идём магазин утром")
    }

    func testWithoutBeingToldItHearsNoLongTake() async {
        let capture = Capture(seconds: 53, quietAfter: nil)
        let controller = makeController(capture, hearsLongTakes: false, first: first, second: second)
        let text = await dictate(controller) {
            await capture.cut(after: 25)
            await capture.cut(after: 24)
        }
        XCTAssertEqual(text, "Мы идём в магозин а потом в библатеку и домой к обеду")
        XCTAssertEqual(asked.seconds, [])
    }

    /// Up to 30 seconds it is what it was, whatever was cut: one reading of the
    /// whole take, after the key.
    func testAShorterTakeIsHeardAsAWhole() async {
        let capture = Capture(seconds: 22, quietAfter: nil)
        let controller = makeController(
            capture, first: [17: "мы идем в магозин", 5: "а потом в библатеку"],
            second: [17: "мы едем", 22: "мы идем в магазин а потом в библиотеку"]
        )
        let text = await dictate(controller) {
            await capture.cut(after: 17)
            try? await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(asked.seconds, [])
        }
        XCTAssertEqual(text, "Мы идём в магазин а потом в библиотеку")
        XCTAssertEqual(asked.seconds, [22])
    }

    /// The piece in the other language is the first one's alone, and so is one
    /// that is too long.
    func testAPieceThatIsNotForItStays() async {
        let capture = Capture(seconds: 47, quietAfter: nil)
        let controller = makeController(
            capture,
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
        let capture = Capture(seconds: 53, quietAfter: nil)
        let controller = makeController(capture, first: first, second: second.filter { $0.key != 25 })
        let text = await dictate(controller) {
            await capture.cut(after: 25)
            await capture.cut(after: 24)
        }
        XCTAssertEqual(text, "Мы идём в магозин а потом в библиотеку и домой к обеду")
        XCTAssertEqual(reports.map(\.answered), [true])
    }

    // MARK: Without a pause

    /// A noisy place: the first recognizer reads the take whole, after the key.
    /// The second one has read all but the end by then.
    private let whole = [53: "мы идем в магозин а потом в библатеку и домой к обеду"] as [Double: String]

    func testATakeWithoutAPauseIsHeardAsWell() async {
        let capture = Capture(seconds: 53, quietAfter: nil)
        let controller = makeController(capture, first: whole, second: second)
        let text = await dictate(controller) {
            await capture.unbroken(from: 0, to: 25)
            await capture.unbroken(from: 25, to: 49)
            await until { asked.seconds == [25, 24] }
        }
        XCTAssertEqual(text, spelled)
        XCTAssertEqual(asked.seconds, [25, 24, 4])
        XCTAssertEqual(reports.map(\.changes), [2])
    }

    /// Without the event it is what it was: no piece is short enough.
    func testWithoutStretchesATakeWithoutAPauseIsTheFirstOnesAlone() async {
        let capture = Capture(seconds: 53, quietAfter: nil)
        let controller = makeController(capture, first: whole, second: second)
        let text = await dictate(controller) {}
        XCTAssertEqual(text, "Мы идём в магозин а потом в библатеку и домой к обеду")
        XCTAssertEqual(asked.seconds, [])
    }

    /// What the second one misses at the cuts, or fails to read, stays as the
    /// first one wrote it.
    func testNoWordIsLostWhereAStretchEnds() async {
        let capture = Capture(seconds: 53, quietAfter: nil)
        let controller = makeController(capture, first: whole, second: [25: "мы идем в магазин а", 4: "домой к обеду"])
        let text = await dictate(controller) {
            await capture.unbroken(from: 0, to: 25)
            await capture.unbroken(from: 25, to: 49)
        }
        XCTAssertEqual(text, "Мы идём в магазин а потом в библатеку и домой к обеду")
    }

    /// The pause that cuts the take comes after 40 seconds. The rest of the
    /// piece is read when the first one has written it, and an ending of less
    /// than two seconds behind a stretch isn't read at all.
    func testTheRestBehindAStretch() async {
        let capture = Capture(seconds: 66.5, quietAfter: nil)
        let controller = makeController(
            capture,
            first: [40: "мы идем в магозин а потом в библатеку", 26.5: "и домой к обеду а потом спат"],
            second: [25: "мы идем в магазин", 15: "а потом в библиотеку", 25.5: "и домой к обеду", 1: "спать"]
        )
        let text = await dictate(controller) {
            await capture.unbroken(from: 0, to: 25)
            await capture.cut(after: 40)
            await until { asked.seconds == [25, 15] }
            await capture.unbroken(from: 40, to: 65.5)
        }
        XCTAssertEqual(text, "Мы идём в магазин а потом в библиотеку и домой к обеду а потом спат")
        XCTAssertEqual(asked.seconds, [25, 15, 25.5])
    }

    /// Nobody has written the stretch yet, so what the second one hears must
    /// tell the language. Its words for an English one are not used.
    func testAStretchInAnotherLanguageStays() async {
        let capture = Capture(seconds: 53, quietAfter: nil)
        let controller = makeController(
            capture, first: [53: "we go to the shop а потом в библатеку и домой к обеду"],
            second: [25: "we went to the shops", 24: "а потом в библиотеку", 4: "и домой к обеду"]
        )
        let text = await dictate(controller) {
            await capture.unbroken(from: 0, to: 25)
            await capture.unbroken(from: 25, to: 49)
        }
        XCTAssertEqual(text, "We go to the shop а потом в библиотеку и домой к обеду")
    }

    /// 28 seconds without a pause: one reading of the whole take, as before.
    func testAShorterTakeWithoutAPauseIsHeardAsAWhole() async {
        let capture = Capture(seconds: 28, quietAfter: nil)
        let controller = makeController(
            capture, first: [28: "мы идем в магозин"], second: [20: "мы едем", 28: "мы идем в магазин"]
        )
        let text = await dictate(controller) { await capture.unbroken(from: 0, to: 20) }
        XCTAssertEqual(text, "Мы идём в магазин")
        XCTAssertEqual(asked.seconds.last, 28)
    }

    // MARK: When it hangs or is not wanted

    func testBlankReadingsAreMissingEvenAfterAPause() async {
        let capture = Capture(seconds: 53, quietAfter: nil)
        let controller = makeController(capture, first: first, second: [25: "", 24: " ", 4: "\n"])
        let text = await dictate(controller) {
            await capture.cut(after: 25)
            await capture.cut(after: 24)
        }
        XCTAssertEqual(text, "Мы идём в магозин а потом в библатеку и домой к обеду")
        XCTAssertEqual(reports.map(\.answered), [false])
    }

    func testNoReadStartsAfterTheSharedDeadline() async throws {
        let asked = asked
        var source = SecondEarSource(taught: [], hearsLongTakes: true, readers: [.russian: { samples, first in
            asked.ask(samples.count, first)
            return "не должно прийти"
        }])
        source.limit = { _ in .zero }
        let early = try XCTUnwrap(source.follow())
        let samples = [Float](repeating: 0.2, count: 40 * 16_000)
        let result = await source.heard(
            in: samples, language: .russian,
            stretches: [TakeStretch(range: 0..<320_000, text: "начало"),
                        TakeStretch(range: 320_000..<640_000, text: "конец")], early: early
        )
        XCTAssertNil(result)
        let short = await source.heard(
            in: Array(samples.prefix(16_000)), language: .russian, stretches: [], early: nil
        )
        XCTAssertNil(short)
        XCTAssertEqual(asked.seconds, [])
    }

    /// The ending never comes back. What was heard before counts, and the
    /// person waits no longer than for a shorter take.
    func testAnEndingThatHangsIsLeftBehind() async {
        let stuck = Gate()
        let capture = Capture(seconds: 53, quietAfter: nil)
        let asked = asked
        let controller = makeController(capture, first: first, second: second, limit: nil) {
            if asked.seconds.last == 4 { await stuck.pass() }
        }
        var released = ContinuousClock.now
        let text = await dictate(controller) {
            await capture.cut(after: 25)
            await capture.cut(after: 24)
            await until { asked.seconds == [25, 24] }
            released = .now
        }
        let waited = released.duration(to: .now)
        await stuck.open()
        XCTAssertEqual(text, spelled)
        XCTAssertLessThan(waited, .seconds(20))
    }

    /// The next take begins while the second ear is at the ending of the last
    /// one. Each keeps what was heard in it.
    func testATakeBegunMeanwhileLeavesTheReadingsOfTheLastOne() async {
        let ending = Gate()
        let capture = Capture(seconds: 53, quietAfter: nil)
        let asked = asked
        let controller = makeController(capture, first: first, second: second) {
            if asked.seconds == [25, 24, 4] { await ending.pass() }
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        await capture.cut(after: 25)
        await capture.cut(after: 24)
        await until { asked.seconds == [25, 24] }
        controller.stop()
        await until { asked.seconds == [25, 24, 4] }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { await capture.takes == 2 }
        await capture.cut(after: 25)
        await capture.cut(after: 24)
        await ending.open()
        await until { asked.seconds == [25, 24, 4, 25, 24] }
        controller.stop()
        let inserter = inserter
        await until { await inserter.insertedTexts.count == 2 }
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, [spelled, spelled])
        XCTAssertEqual(asked.seconds, [25, 24, 4, 25, 24, 4])
    }

    func testEscapeStopsWhatIsBeingRead() async {
        let capture = Capture(seconds: 53, quietAfter: nil)
        let controller = makeController(capture, first: first, second: second) {
            try? await Task.sleep(for: .seconds(30))
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        await capture.cut(after: 25)
        await capture.cut(after: 24)
        let asked = asked
        await until { asked.seconds == [25] }
        controller.cancel()
        await until { asked.stopped == 1 }
        await until { controller.state == .idle }
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, [])
        XCTAssertEqual(asked.seconds, [25])
    }
}
