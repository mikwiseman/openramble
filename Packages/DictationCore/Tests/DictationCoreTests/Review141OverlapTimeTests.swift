import XCTest
@testable import DictationCore

final class Review141OverlapTimeTests: XCTestCase {
    func testExtraTokenBetweenOverlappingWindowTimesHasANonnegativeDuration() throws {
        let first: [ASRResult.Word] = [
            .init(text: "meet", start: 18.6, end: 19.1),
            .init(text: "home", start: 19.0, end: 19.4),
        ]
        var writer = LeadingEnglish(first: first, length: 22)
        _ = writer.piece()
        writer.take("meet at home")
        let words = try XCTUnwrap(writer.outcome()).words
        XCTAssertEqual(words.map(\.text), ["meet", "at", "home"])
        XCTAssertTrue(words.allSatisfy { $0.start <= $0.end })
        XCTAssertTrue(zip(words, words.dropFirst()).allSatisfy { $0.start <= $1.start })
    }
}
