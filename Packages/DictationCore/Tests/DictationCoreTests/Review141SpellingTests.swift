import XCTest
@testable import DictationCore

@MainActor
final class Review141SpellingTests: XCTestCase {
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
