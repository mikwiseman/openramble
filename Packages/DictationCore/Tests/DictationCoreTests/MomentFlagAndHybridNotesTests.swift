import XCTest
@testable import DictationCore

final class MomentFlagAndHybridNotesTests: XCTestCase {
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

    func testHybridMeetingNotesBlenderAnchorsOnManualBulletsAndIncludesFlaggedMoments() {
        let bullets = [
            ManualNoteBullet(text: "Ship annual pricing first", offsetSeconds: 72),
            ManualNoteBullet(text: "Check Whisper calibration bug", offsetSeconds: nil),
        ]
        let flags = [
            MomentFlag(offsetSeconds: 75, label: "Confirmed annual tier"),
            MomentFlag(offsetSeconds: 240, label: "Security audit date"),
        ]
        let utterances = [
            MeetingUtterance(channel: .system, start: 68, end: 80, text: "Annual pricing launches next Tuesday.", speakerID: "Speaker 1"),
            MeetingUtterance(channel: .microphone, start: 150, end: 162, text: "We should verify the Whisper calibration gain ceiling before release."),
            MeetingUtterance(channel: .system, start: 238, end: 248, text: "Security audit starts on March 12.", speakerID: "Speaker 2"),
        ]

        let blended = HybridMeetingNotesBlender.blend(
            manualBullets: bullets,
            flags: flags,
            utterances: utterances,
            speakerNames: ["Speaker 1": "Anna", "Speaker 2": "Max"]
        )

        XCTAssertEqual(blended.anchoredSections.count, 2)
        XCTAssertEqual(blended.anchoredSections[0].anchorNote, "Ship annual pricing first")
        XCTAssertEqual(blended.anchoredSections[0].linkedFlags.map(\.label), ["Confirmed annual tier"])
        XCTAssertEqual(blended.anchoredSections[0].supportingTurns.first?.text, "Annual pricing launches next Tuesday.")

        // Untimestamped bullet pulls supporting turn lexically!
        XCTAssertEqual(blended.anchoredSections[1].anchorNote, "Check Whisper calibration bug")
        XCTAssertEqual(blended.anchoredSections[1].supportingTurns.count, 1)
        XCTAssertTrue(blended.anchoredSections[1].supportingTurns[0].text.contains("Whisper calibration"))

        // Unabsorbed flag appears cleanly in unanchoredFlags and markdown
        XCTAssertEqual(blended.unanchoredFlags.map(\.label), ["Security audit date"])
        XCTAssertTrue(blended.markdown.contains("- **Ship annual pricing first**"))
        XCTAssertTrue(blended.markdown.contains("Anna"))
        XCTAssertTrue(blended.markdown.contains("## Flagged Moments"))
        XCTAssertTrue(blended.markdown.contains("04:00"))
    }
}
