import XCTest
@testable import DictationCore

@MainActor
final class Review141SpellingTests: XCTestCase {
    private final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private var began = false
        var asked: Bool { lock.withLock { began } }
        func block() {
            lock.withLock { began = true }
            Thread.sleep(forTimeInterval: 1.2)
        }
    }

    private struct VerifyHelper: TextProcessing {
        func run(_ recognized: String) -> TextPipeline.Run { TextPipeline().run(recognized) }
        func run(
            _ recognized: String, timedWords: [TimedWordSpan], scoreSpan: AcousticSpanScorer?
        ) -> TextPipeline.Run {
            if !recognized.hasPrefix("um ") { _ = scoreSpan?("printer", 2_000, 2_300) }
            return run(recognized)
        }
    }

    func testSpellingTheEnglishAnswerRespectsTheRemainingCleaningTime() async {
        let text = "um we we should call the printer tomorrow and ask about the paper"
        let words = text.split(separator: " ").enumerated().map { place, word in
            ASRResult.Word(text: String(word), start: Double(place) * 0.4, end: Double(place) * 0.4 + 0.3)
        }
        let samples = [Float](repeating: 0.2, count: 128_000)
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        source.leadingEnglish = LeadingEnglishSource { _, _ in "We should call the printer tomorrow, and ask about the paper." }
        let pipeline = VerifyHelper()
        let prepared = pipeline.run(text)
        let probe = Probe()
        let start = ContinuousClock.now
        let scope = TakeScope(end: start + .milliseconds(250))
        source.scope = scope
        let result = await DictationController.hearAgain(SecondHearing(
            text: text, words: words, samples: samples,
            stretches: [TakeStretch(range: 0..<samples.count, text: text)], early: nil, source: source,
            isLocked: true, pipeline: pipeline,
            scorer: { _, _, _ in probe.block(); return -1 }, displaced: false,
            cleaning: CleanedHearing(scope: scope, prepared: prepared, isUsed: false)
        ))
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(750))
        XCTAssertTrue(probe.asked)
        XCTAssertNil(result.written)
        XCTAssertEqual(result.run.output, prepared.output)
    }
}

extension Review141SpellingTests {
    private final class SerialScorer: @unchecked Sendable {
        private let queue = NSLock()
        let calls = MeasurementBox<Int>()
        func score() -> Float? {
            queue.withLock {
                let count = (calls.get() ?? 0) + 1
                calls.set(count)
                if count == 2 { Thread.sleep(forTimeInterval: 1.2) }
                return -1
            }
        }
    }

    private struct VerifyBoth: TextProcessing {
        func run(_ recognized: String) -> TextPipeline.Run { TextPipeline().run(recognized) }
        func run(
            _ recognized: String, timedWords: [TimedWordSpan], scoreSpan: AcousticSpanScorer?
        ) -> TextPipeline.Run {
            _ = scoreSpan?("printer", 2_000, 2_300)
            return run(recognized)
        }
    }

    func testTimeoutWithoutCleaningDoesNotQueueTheFirstScoreAgain() async {
        let text = "um we we should call the printer tomorrow and ask about the paper"
        let words = text.split(separator: " ").enumerated().map { i, word in
            ASRResult.Word(text: String(word), start: Double(i) * 0.4, end: Double(i) * 0.4 + 0.2, confidence: 0.6)
        }
        let samples = [Float](repeating: 0.2, count: 96_000)
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        source.leadingEnglish = LeadingEnglishSource { _, _ in "We should call the printer tomorrow, and ask about the paper, please." }
        let scorer = SerialScorer()
        let start = ContinuousClock.now
        let result = await DictationController.hearAgain(SecondHearing(
            text: text, words: words, samples: samples, stretches: [.init(range: samples.indices, text: text)],
            early: nil, source: source, isLocked: true, pipeline: VerifyBoth(),
            scorer: { _, _, _ in scorer.score() }, displaced: false, cleaning: nil
        ))
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(750))
        XCTAssertNil(result.written)
        XCTAssertEqual(result.run.output, TextPipeline().run(text).output)
        XCTAssertEqual(scorer.calls.get(), 2)
    }
}
