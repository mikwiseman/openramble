import XCTest
@testable import DictationCore

/// A take that was read in pieces and has a loud stretch nobody heard a word in.
final class UnheardSpeechTests: XCTestCase {
    /// A word a second, but for `silent`, and a sound of `level` in each second.
    private func words(_ seconds: Range<Int>, but silent: Range<Int> = 0..<0) -> [ASRResult.Word] {
        seconds.filter { !silent.contains($0) }.map { .init(text: "w\($0)", start: Double($0) + 0.1, end: Double($0) + 0.8) }
    }

    private func sound(_ seconds: Int, level: (Int) -> Float) -> [Float] {
        (0..<seconds).flatMap { second in (0..<16_000).map { $0 % 2 == 0 ? level(second) : -level(second) } }
    }

    func testALoudStretchWithoutAWordIsFound() {
        let take = sound(40) { _ in 0.1 }
        XCTAssertTrue(UnheardSpeech.stretches(in: take, words: words(0..<40)).isEmpty)
        XCTAssertFalse(UnheardSpeech.stretches(in: take, words: words(0..<33)).isEmpty, "the last piece came back empty")
        XCTAssertFalse(UnheardSpeech.stretches(in: take, words: words(0..<40, but: 12..<17)).isEmpty, "one in the middle did")
        XCTAssertFalse(UnheardSpeech.stretches(in: take, words: words(0..<40, but: 0..<5)).isEmpty, "the first one did")
        XCTAssertFalse(UnheardSpeech.stretches(in: take, words: []).isEmpty)
    }
}
