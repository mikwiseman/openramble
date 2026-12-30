import XCTest
@testable import DictationCore

final class RollingRamblePolicyTests: XCTestCase {
    func testParagraphJoinStylePreservesCleanParagraphBreaks() {
        let policy = RollingRamblePolicy(joinStyle: .paragraph)
        let joined = policy.joinTranscripts(["  First paragraph.  ", "", "   Second paragraph. "])
        XCTAssertEqual(joined, "First paragraph.\n\nSecond paragraph.")
    }

    /// Words corrected after the last part are what the next part joins.
    func testAChainTakesTheSavedTextOverItsOwn() {
        let start = Date(timeIntervalSince1970: 1_000)
        let policy = RollingRamblePolicy()
        var chain = policy.continueOrStart(existing: nil, createdAt: start, duration: 5, transcript: "Call Jon.").chain
        chain = policy.continueOrStart(
            existing: chain, createdAt: start.addingTimeInterval(60), duration: 5, transcript: "Then lunch."
        ).chain
        XCTAssertEqual(chain.holding("Call Jon. Then lunch."), chain, "nothing was changed")

        let corrected = chain.holding("Call John. Then lunch.")
        XCTAssertEqual(corrected.combinedTranscript, "Call John. Then lunch.")
        XCTAssertEqual(corrected.rambleID, chain.rambleID)
        XCTAssertEqual(corrected.lastUpdatedAt, chain.lastUpdatedAt, "it can be continued for as long as before")
        XCTAssertEqual(corrected.segments.map(\.duration), chain.segments.map(\.duration))
    }
}
