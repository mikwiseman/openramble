@testable import DictationCore
import XCTest

final class EmptyPieceTests: XCTestCase {
    /// The word at the cut is heard by both readings. It must come once.
    func testTheWordAtTheCutComesOnce() async throws {
        let cases: [(written: String, heard: [String], crossing: Int, added: String)] = [
            // Cut off, the last word became another one. The word before it already stands.
            ("a wide yellow beard.", ["a", "wide", "yellow", "band.", "Since"], 2, "band. Since"),
            // The same word, cut off or with another ending.
            ("ideas about the rainbows.", ["about", "the", "rainbow", "have", "been"], 2, "have been"),
            ("Это новая верс", ["это", "новая", "версия", "готова."], 2, "готова."),
            // A new word, although the same little word stands just before.
            ("I want to go", ["want", "to", "go", "to", "the", "shop."], 3, "to the shop."),
            ("we said", ["we", "said", "tomorrow", "morning."], 2, "tomorrow morning."),
        ]
        for (written, heard, crossing, added) in cases {
            let before = 5 * 16_000, piece = 2 * 16_000
            let words = heard.enumerated().map { index, text in
                let start = 4.9 + 0.3 * Double(index - crossing)
                return ASRResult.Word(text: text, start: start, end: start + 0.3)
            }
            let previous = try XCTUnwrap(EmptyPiece.Previous(
                [Float](repeating: 0.03, count: before), ASRResult(text: written, audioDuration: 5, processingDuration: 0)))
            let result = try await EmptyPiece.checked(
                ASRResult(text: "", audioDuration: 2, processingDuration: 0),
                samples: [Float](repeating: 0.03, count: piece), at: before, after: false,
                previous: previous, hasSpeechAfter: { _, _ in true }
            ) { audio in
                let whole = audio.count == before + piece
                return ASRResult(text: whole ? heard.joined(separator: " ") : "", words: whole ? words : [],
                                 audioDuration: Double(audio.count) / 16_000, processingDuration: 0)
            }
            XCTAssertEqual(result.text, added, written)
            XCTAssertEqual(result.words.map(\.text).joined(separator: " "), added, written)
        }
    }
}
