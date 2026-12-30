import XCTest
@testable import DictationCore

final class EnglishSoundWindowTests: XCTestCase {
    func testTheOpenSentenceIsReadAgainAfterSlidingTheWindow() async throws {
        let starts = MeasurementBox<[Int]>()
        let early = EarlyEnglish(LeadingEnglishSource { samples, text in
            starts.set((starts.get() ?? []) + [Int(samples.first ?? -1)])
            return text.replacingOccurrences(of: "eight", with: "eight.")
        }) { _ in true }
        let text = "one two three four five six seven eight nine ten"
        let words = text.split(separator: " ").enumerated().map {
            ASRResult.Word(text: String($1), start: Double($0), end: Double($0 + 1))
        }
        let result = ASRResult(text: text, words: words, audioDuration: 10, processingDuration: 0)
        for offset in stride(from: 0, to: 40, by: 10) {
            let chunk = (offset..<(offset + 10)).flatMap { [Float](repeating: Float($0), count: 16_000) }
            early.heard(result, in: chunk, baseOffset: offset * 16_000)
            early.hear(chunk)
            for _ in 0..<30_000 where early.pieces.last?.end != (offset + 10) * 16_000 {
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        _ = await early.finish()
        XCTAssertEqual(starts.get(), [0, 8, 18, 28])
        XCTAssertEqual(early.retainedSampleCount, 2 * 16_000)
    }

    func testAReaderWaitingForLanguageCannotKeepTheWholeTake() {
        let early = EarlyEnglish(LeadingEnglishSource { _, _ in nil }, expectsEnglish: false) { _ in false }
        let second = [Float](repeating: 0.2, count: 16_000)
        for _ in 0..<120 { early.hear(second) }
        XCTAssertLessThanOrEqual(early.retainedSampleCount, EarlyEnglish.longest * 2)
        XCTAssertFalse(early.hasBegun)
    }
}
