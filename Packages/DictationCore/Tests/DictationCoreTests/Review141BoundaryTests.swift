import XCTest
@testable import DictationCore

final class Review141BoundaryTests: XCTestCase {
    private typealias Word = ASRResult.Word
    private let rate = 16_000

    private func word(_ text: String, _ middle: Double) -> Word {
        Word(text: text, start: middle - 0.08, end: middle + 0.08, confidence: 0.96)
    }

    private func joined(_ left: [Word], _ right: [Word], first: [Word]) -> [String] {
        let lock = (0..<250).flatMap { _ in [0.7, 0.7, -0.5, 1] as [Float] }
        let seam = 20 * rate
        let run: [LeadingParts.Part] = [
            .init(range: 0..<seam, heard: .init(pieces: [left], lock: lock)),
            .init(range: seam..<2 * seam, heard: .init(pieces: [right.shifted(by: -seam)], lock: lock)),
        ]
        return (LeadingParts.write([run], first: first, keeping: [])?.words ?? first).map(\.text)
    }

    func testTwoQuickYesesOnBothSidesDoNotBecomeThree() {
        let phrase = [word("да", 18.76), word("да", 19), word("я", 19.45), word("согласен", 20.45)]
        XCTAssertEqual(joined(Array(phrase.prefix(3)), phrase, first: phrase), phrase.map(\.text))
    }

    func testWordOnTheCutIsNotBothTheLastAndTheFirst() {
        let first = [word("мы", 16), word("дома", 20), word("сегодня", 21)]
        let left = [first[0], word("дома", 19.92)]
        let right = [word("дома", 20.02), first[2]]
        XCTAssertEqual(joined(left, right, first: first), first.map(\.text))
    }

    func testAPauseWithAQuietFinalWordReadsThroughThatWord() async {
        let prefix = [Float](repeating: 0.3, count: rate * 5) + [Float](repeating: 0, count: 3_200)
        let sound = prefix + [Float](repeating: 0.012, count: 3_200)
        let phrase = "We will discuss this tomorrow"
        let words = [word("We", 3), word("will", 3.4), word("discuss", 4), word("this", 4.8), word("tomorrow", 5.3)]
        let first = ASRResult(text: phrase, words: words, audioDuration: 5.4, processingDuration: 0)
        let source = LeadingEnglishSource { samples, _ in
            samples.count >= sound.count ? phrase : "We will discuss this"
        }
        let early = EarlyEnglish(source, expectsEnglish: true) { _ in true }
        early.hear(Array(prefix.prefix(rate * 5)))
        early.hear(Array(prefix.suffix(3_200)))
        early.hear(Array(sound.suffix(3_200)))
        early.heard(first, in: sound, baseOffset: 0)
        early.takeIsOver()
        var helper = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        helper.leadingEnglish = source
        let writing = EnglishWriting(helper, samples: sound, early: early)
        writing.begin(first)
        let answer = await writing.finish(by: .now + .seconds(5))
        XCTAssertEqual(answer?.writer?.outcome()?.text, phrase)
    }
}
