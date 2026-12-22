import XCTest
@testable import DictationCore

final class MomentFlagTests: XCTestCase {
    func testMomentFlagTimelineNormalizesPositionsAndMatchesTranscriptUtterance() {
        var timeline = MomentFlagTimeline()
        let late = timeline.addFlag(at: 75, label: "Pricing decision")
        let early = timeline.addFlag(at: 12, label: "Intro")

        // Timeline stays sorted chronologically
        XCTAssertEqual(timeline.flags.map(\.id), [early.id, late.id])
        XCTAssertEqual(early.formattedTimestamp, "00:12")
        XCTAssertEqual(late.formattedTimestamp, "01:15")
        XCTAssertEqual(late.normalizedPosition(totalDuration: 150), 0.5, accuracy: 0.001)

        let positions = timeline.normalizedPositions(totalDuration: 150)
        XCTAssertEqual(positions.count, 2)
        XCTAssertEqual(positions[0].position, 0.08, accuracy: 0.001)
        XCTAssertEqual(positions[1].position, 0.50, accuracy: 0.001)

        let u1 = MeetingUtterance(channel: .microphone, start: 10, end: 18, text: "Welcome everyone.")
        let u2 = MeetingUtterance(channel: .system, start: 70, end: 82, text: "We agreed on annual billing.")
        XCTAssertEqual(timeline.matchingUtterance(for: late, in: [u1, u2])?.id, u2.id)

        // Nearby utterance within tolerance matches too
        let nearFlag = MomentFlag(offsetSeconds: 85, label: "Right after")
        XCTAssertEqual(timeline.matchingUtterance(for: nearFlag, in: [u1, u2], toleranceSeconds: 5)?.id, u2.id)
        XCTAssertNil(timeline.matchingUtterance(for: MomentFlag(offsetSeconds: 200), in: [u1, u2], toleranceSeconds: 5))
    }
}
