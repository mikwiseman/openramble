import DictationCore
import XCTest

/// What the list offers next to a deleted row, and what can be done about
/// words that did not land.
final class LibraryIndexTests: XCTestCase {
    func testDeletingFromTheFilteredListKeepsTheNearestRow() {
        let ids = (0..<5).map { _ in UUID() }
        XCTAssertEqual(LibraryIndex.neighbour(to: [ids[1]], in: ids), ids[2])
        XCTAssertEqual(LibraryIndex.neighbour(to: [ids[4]], in: ids), ids[3])
        XCTAssertEqual(LibraryIndex.neighbour(to: [ids[1], ids[2]], in: ids), ids[3])
        XCTAssertNil(LibraryIndex.neighbour(to: Set(ids), in: ids))
        XCTAssertNil(LibraryIndex.neighbour(to: [UUID()], in: ids))
    }

    /// The lasting fix is offered only where there is one to make: a
    /// terminal's own menu. A password field has none.
    func testTheLastingFixIsOnlyForTerminals() {
        let words = "Ping test"
        XCTAssertEqual(
            WaitingWords(words: words, cause: .typingProtected(by: "Terminal")).lastingFix,
            "To stop this, turn off Secure Keyboard Entry in Terminal's menu."
        )
        XCTAssertNotNil(WaitingWords(words: words, cause: .typingProtected(by: "iTerm2")).lastingFix)
        XCTAssertNil(WaitingWords(words: words, cause: .typingProtected(by: "1Password")).lastingFix)
        XCTAssertNil(WaitingWords(words: words, cause: .typingProtected(by: nil)).lastingFix)
        XCTAssertNil(WaitingWords(words: words, cause: .noTextField).lastingFix)
    }
}
