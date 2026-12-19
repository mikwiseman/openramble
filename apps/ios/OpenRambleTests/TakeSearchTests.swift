import XCTest
@testable import OpenRamble

final class TakeSearchTests: XCTestCase {
    private func take(_ text: String, at seconds: TimeInterval = 0, state: Take.State = .written) -> Take {
        Take(recordedAt: Date(timeIntervalSince1970: 1_700_000_000 + seconds), duration: 5, text: text, state: state)
    }

    private func found(_ hit: TakeSearch.Hit) -> [String] {
        hit.matches.map { String(hit.snippet[$0]) }
    }

    func testHistorySearchDoesNotRevealWordsFromASuppressedSpeaker() {
        var excluded = take("a private sentence")
        excluded.voiceLockSuppressed = true
        XCTAssertTrue(TakeSearch.hits(for: "private", in: [excluded]).isEmpty)
    }

    func testEveryTypedWordMustBeInTheTakeInAnyOrder() {
        let takes = [
            take("On Monday we met at the café by the river.", at: 1),
            take("The river was high on Tuesday.", at: 2),
        ]
        XCTAssertEqual(TakeSearch.hits(for: "river monday", in: takes).map(\.take.id), [takes[0].id])
        XCTAssertEqual(TakeSearch.hits(for: "river", in: takes).map(\.take.id), [takes[1].id, takes[0].id], "newest first")
        XCTAssertTrue(TakeSearch.hits(for: "river friday", in: takes).isEmpty)
    }

    func testCapitalsAndAccentsDoNotMatter() {
        let takes = [take("On Monday we met at the Café.")]
        let hits = TakeSearch.hits(for: "cafe MONDAY", in: takes)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(found(hits[0]), ["Monday", "Café"])
    }

    func testAnEmptySearchFindsNothing() {
        XCTAssertTrue(TakeSearch.hits(for: "   ", in: [take("Anything at all.")]).isEmpty)
    }

    func testOnlyTakesWithWordsAreSearched() {
        let takes = [take("", state: .silent), take("river", state: .failed("x")), take("", state: .writing)]
        XCTAssertTrue(TakeSearch.hits(for: "river", in: takes).isEmpty)
    }

    func testALongTakeIsShownAroundTheFirstMatch() {
        let before = Array(repeating: "word", count: 40).joined(separator: " ")
        let after = Array(repeating: "more", count: 80).joined(separator: " ")
        let hit = TakeSearch.hits(for: "needle", in: [take("\(before) the needle is here \(after)")])[0]
        XCTAssertTrue(hit.snippet.hasPrefix("…"), hit.snippet)
        XCTAssertTrue(hit.snippet.hasSuffix("…"), hit.snippet)
        XCTAssertEqual(found(hit), ["needle"])
        XCTAssertLessThan(hit.snippet.count, 220)
        // It begins with a whole word.
        XCTAssertTrue(hit.snippet.dropFirst().hasPrefix("word "), hit.snippet)
    }

    func testAShortTakeIsShownWhole() {
        let hit = TakeSearch.hits(for: "ship", in: [take("We ship on Friday.\n\nThen we rest.")])[0]
        XCTAssertEqual(hit.snippet, "We ship on Friday. Then we rest.", "one line, no dots")
    }

    func testEveryPlaceAWordIsFoundIsMarkedOnce() {
        let hit = TakeSearch.hits(for: "to tomorrow", in: [take("Go to town tomorrow, to the market.")])[0]
        XCTAssertEqual(found(hit), ["to", "to", "tomorrow", "to"])
    }

    func testAMatchIsShownFromTheStartOfItsSentence() {
        let text = "Everything in the universe is made of matter. All matter is made of tiny particles called atoms."
        let hit = TakeSearch.hits(for: "atoms", in: [take(text)])[0]
        XCTAssertEqual(hit.snippet, "All matter is made of tiny particles called atoms.", "not from the middle of a word or a sentence")

        let first = TakeSearch.hits(for: "matter", in: [take(text)])[0]
        XCTAssertEqual(first.snippet, text, "a match in the first sentence shows the take from its start")
    }

    func testAVeryLongSentenceIsShownFromNearTheMatch() {
        let long = "We " + Array(repeating: "kept walking", count: 30).joined(separator: " ") + " and found the needle at last."
        let hit = TakeSearch.hits(for: "needle", in: [take(long)])[0]
        XCTAssertTrue(hit.snippet.hasPrefix("…"), hit.snippet)
        XCTAssertLessThan(hit.snippet.distance(from: hit.snippet.startIndex, to: hit.matches[0].lowerBound), 50)
    }
}
