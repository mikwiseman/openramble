import XCTest
@testable import DictationCore

final class EnglishLockBoundaryTests: XCTestCase {
    private let first = "we should call the printer tomorrow"
    private let limit = 12 * 16_000

    private func reader(_ score: Float, calls: MeasurementBox<[Bool]>) -> LeadingEnglishSource {
        let rows = Array(repeating: [score, score, 1, 1] as [Float], count: 150).flatMap { $0 }
        return LeadingEnglishSource(voice: { _ in .init(mark: [], lock: rows) }, hearAhead: { _, _ in }) {
            _, text, person in
            guard !text.isEmpty else { return nil } // Ignore unrelated speculative pieces.
            calls.set((calls.get() ?? []) + [person != nil])
            return person == nil ? "different words" : text
        }
    }

    func testLikenessBordersAndLastSampleForASecondReading() async {
        let cases: [(Float, Int, [Bool])] = [
            (0.2, limit + 1, [true]),
            (Float(0.2).nextUp, limit, [false, true]),
            (0.45, limit, [false, true]),
            (Float(0.45).nextUp, limit, [false]),
            (0.45, limit + 1, [false]),
        ]
        for (score, count, locked) in cases {
            let calls = MeasurementBox<[Bool]>()
            let samples = [Float](repeating: 0.3, count: count)
            _ = await reader(score, calls: calls).reading(of: samples, recorded: samples, knowing: first)
            XCTAssertEqual(calls.get(), locked, "\(score) at \(count)")
        }
    }

    func testPauseCannotShortenTheTakeForTheSecondReading() async {
        let speech = [Float](repeating: 0.3, count: 121_600)
        let words = first.split(separator: " ").enumerated().map {
            ASRResult.Word(text: String($1), start: Double($0) * 1.4, end: Double($0) * 1.4 + 0.5)
        }
        for count in [limit, limit + 1] {
            for beganInPause in [false, true] {
                let calls = MeasurementBox<[Bool]>()
                var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
                let leading = reader(0.4, calls: calls)
                source.leadingEnglish = leading
                let early = EarlyEnglish(leading, expectsEnglish: true) { _ in true }
                let take = speech + [Float](repeating: 0, count: count - speech.count)
                let result = ASRResult(text: first, words: words, audioDuration: Double(count) / 16_000, processingDuration: 0)
                early.hear(speech)
                early.hear(Array(take[speech.count..<speech.count + EarlyEnglish.pause]))
                if beganInPause { early.heard(result, in: Array(take.prefix(126_400)), baseOffset: 0) }
                early.hear(Array(take.dropFirst(speech.count + EarlyEnglish.pause)))
                early.takeIsOver()
                let writing = EnglishWriting(source, samples: take, early: early)
                writing.begin(result)
                _ = await writing.finish(by: .now + .seconds(5))
                XCTAssertEqual(calls.get(), count == limit ? [false, true] : [false], "pause \(beganInPause), \(count)")
            }
        }
    }
}
