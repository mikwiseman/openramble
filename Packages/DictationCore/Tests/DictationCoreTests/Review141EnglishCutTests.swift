import XCTest
@testable import DictationCore

final class Review141EnglishCutTests: XCTestCase {
    func testLastWordBeginsBeforeTheCutButEndsInTheUnfinishedPiece() throws {
        let first: [ASRResult.Word] = [
            .init(text: "We", start: 6, end: 6.2), .init(text: "will", start: 7, end: 7.2),
            .init(text: "discuss", start: 8, end: 8.3), .init(text: "this", start: 9, end: 9.2),
            .init(text: "tomorrow", start: 9.7, end: 10.1),
        ]
        var writer = LeadingEnglish(first: first, length: 21)
        if writer.piece(until: 10) != nil { writer.take("We will discuss this", ending: .cut) }
        while let piece = writer.piece() {
            writer.take(first[piece.words].map(\.text).joined(separator: " "))
        }
        XCTAssertEqual(try XCTUnwrap(writer.outcome()).text, "We will discuss this tomorrow")
    }
}
