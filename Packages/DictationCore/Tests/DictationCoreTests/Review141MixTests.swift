import XCTest
@testable import DictationCore

final class Review141MixTests: XCTestCase {
    func testNoLiveChannelWordsInTheJoinedRecording() async throws {
        let live = [Float](repeating: 0.3, count: 24 * 16_000)
        let final = [Float](repeating: 0.7, count: live.count)
        let prefix = "We can ship Friday after lunch"
        let phrase = prefix + " please let them know"
        let first = phrase.split(separator: " ").enumerated().map { index, text -> ASRResult.Word in
            let start = Double(index < 6 ? index + 1 : index + 11)
            return .init(text: String(text), start: start, end: start + 0.25)
        }
        let source = LeadingEnglishSource { samples, text in
            if samples.first == 0.7 { return text }
            return samples.count < 11 * 16_000 ? "We can ship Monday after lunch" : nil
        }
        let early = EarlyEnglish(source) { _ in true }
        early.hear(live)
        let pieces = await early.finish()
        XCTAssertTrue(pieces.first?.text?.contains("Monday") == true)
        var helper = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        helper.leadingEnglish = source
        let writing = EnglishWriting(helper, samples: final, early: early)
        writing.begin(.init(text: phrase, words: first, audioDuration: 24, processingDuration: 0))
        let answer = await writing.finish(by: .now + .seconds(5))
        XCTAssertEqual(try XCTUnwrap(answer?.writer?.outcome()).words.map(\.text), first.map(\.text))
    }
}
