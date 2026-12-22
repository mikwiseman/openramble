import XCTest
@testable import DictationCore

final class RollingRamblePolicyTests: XCTestCase {
    func testAppendingSegmentsKeepsImmutableClipsAndComputesOffsetsAndDuration() {
        let t0 = Date(timeIntervalSince1970: 10_000)
        let seg1ID = UUID()
        let seg2ID = UUID()
        let seg3ID = UUID()

        let chain1 = RollingRambleChain(
            segments: [
                RambleSegment(id: seg1ID, index: 0, createdAt: t0, duration: 12.5, transcript: "First thought.")
            ]
        )
        let chain2 = chain1.appending(
            segmentID: seg2ID,
            createdAt: t0.addingTimeInterval(30),
            duration: 8.0,
            transcript: "Second thought."
        )
        let chain3 = chain2.appending(
            segmentID: seg3ID,
            createdAt: t0.addingTimeInterval(60),
            duration: 15.5,
            transcript: "Third thought."
        )

        // Original chains stayed immutable.
        XCTAssertEqual(chain1.segments.count, 1)
        XCTAssertEqual(chain2.segments.count, 2)
        XCTAssertEqual(chain3.segments.count, 3)
        XCTAssertEqual(chain3.rambleID, chain1.rambleID)
        XCTAssertEqual(chain3.combinedDuration, 36.0, accuracy: 0.001)
        XCTAssertEqual(chain3.combinedTranscript, "First thought. Second thought. Third thought.")

        XCTAssertEqual(chain3.segmentStartOffset(at: 0), 0, accuracy: 0.001)
        XCTAssertEqual(chain3.segmentStartOffset(at: 1), 12.5, accuracy: 0.001)
        XCTAssertEqual(chain3.segmentStartOffset(at: 2), 20.5, accuracy: 0.001)
        XCTAssertEqual(chain3.segmentStartOffset(for: seg3ID) ?? -1, 20.5, accuracy: 0.001)

        let lookup = chain3.segment(atCombinedOffset: 22.0)
        XCTAssertEqual(lookup?.segment.id, seg3ID)
        XCTAssertEqual(lookup?.localOffset ?? -1, 1.5, accuracy: 0.001)
    }

    func test45MinuteContinuationWindowEligibilityAndFallbackToNewChain() {
        let policy = RollingRamblePolicy()
        XCTAssertEqual(policy.continuationWindow, 2_700, accuracy: 0.001)

        let t0 = Date(timeIntervalSince1970: 50_000)
        let first = policy.continueOrStart(
            existing: nil,
            createdAt: t0,
            duration: 10,
            transcript: "Starting a ramble."
        )
        XCTAssertFalse(first.didContinue)
        XCTAssertEqual(first.chain.segments.count, 1)

        // 44 minutes after lastUpdatedAt (t0 + 10) -> eligible!
        let withinWindow = t0.addingTimeInterval(10 + 44 * 60)
        XCTAssertTrue(policy.canContinue(first.chain, at: withinWindow))
        XCTAssertEqual(policy.remainingContinuationWindow(for: first.chain, at: withinWindow), 60, accuracy: 0.001)

        let continued = policy.continueOrStart(
            existing: first.chain,
            createdAt: withinWindow,
            duration: 20,
            transcript: "Adding more thoughts."
        )
        XCTAssertTrue(continued.didContinue)
        XCTAssertEqual(continued.chain.rambleID, first.chain.rambleID)
        XCTAssertEqual(continued.chain.segments.count, 2)
        XCTAssertEqual(continued.chain.combinedTranscript, "Starting a ramble. Adding more thoughts.")

        // 46 minutes after lastUpdatedAt -> window expired -> starts new rambleID unless forced!
        let expired = continued.chain.lastUpdatedAt.addingTimeInterval(46 * 60)
        XCTAssertFalse(policy.canContinue(continued.chain, at: expired))

        let startedNew = policy.continueOrStart(
            existing: continued.chain,
            createdAt: expired,
            duration: 5,
            transcript: "Fresh session."
        )
        XCTAssertFalse(startedNew.didContinue)
        XCTAssertNotEqual(startedNew.chain.rambleID, continued.chain.rambleID)
        XCTAssertEqual(startedNew.chain.segments.count, 1)

        // Explicit forceContinue still appends even past the 45-minute window
        let forced = policy.continueOrStart(
            existing: continued.chain,
            createdAt: expired,
            duration: 5,
            transcript: "Explicitly appended.",
            forceContinue: true
        )
        XCTAssertTrue(forced.didContinue)
        XCTAssertEqual(forced.chain.rambleID, continued.chain.rambleID)
        XCTAssertEqual(forced.chain.segments.count, 3)
    }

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
        XCTAssertEqual(corrected.combinedDuration, chain.combinedDuration)
    }
}
