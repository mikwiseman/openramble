import XCTest
@testable import DictationCore

final class Review141PartialTests: XCTestCase {
    private typealias Word = ASRResult.Word
    private let seam = 20 * 16_000
    private func word(_ text: String, _ middle: Double) -> Word {
        .init(text: text, start: middle - 0.08, end: middle + 0.08, confidence: 0.96)
    }
    private func finish(_ first: [Word], left: [Word]? = nil, right: [Word]? = nil) -> [String] {
        let lock = (0..<250).flatMap { _ in [0.7, 0.7, -0.5, 1] as [Float] }
        let run: [LeadingParts.Part] = [
            .init(range: 0..<seam, heard: left.map { .init(pieces: [$0], lock: lock) }),
            .init(range: seam..<(2 * seam), heard: right.map { .init(pieces: [$0.shifted(by: -seam)], lock: lock) }),
        ]
        return (LeadingParts.write([run], first: first, keeping: [])?.words ?? first).map(\.text)
    }

    func testLateLastPieceCannotDoubleTheFirstWordOfThePrimaryTail() {
        let first = [word("мы", 18), word("дома", 20.02), word("сегодня", 21)]
        let left = [first[0], word("дома", 19.92)]
        XCTAssertEqual(finish(first, left: left), first.map(\.text))
    }

    func testMissingFirstPieceCannotDoubleTheLastWordOfThePrimaryPrefix() {
        let first = [word("мы", 18), word("дома", 19.96), word("сегодня", 21)]
        let right = [word("дома", 20.02), first[2]]
        XCTAssertEqual(finish(first, right: right), first.map(\.text))
    }

    func testRealRepetitionAcrossTheFallbackIsKept() {
        let first = [word("мы", 18), word("да", 19.92), word("да", 20.04), word("сегодня", 21)]
        XCTAssertEqual(finish(first, left: Array(first.prefix(2))), first.map(\.text))
        XCTAssertEqual(finish(first, right: Array(first.suffix(2))), first.map(\.text))
    }
}
