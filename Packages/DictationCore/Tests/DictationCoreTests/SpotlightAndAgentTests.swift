import Foundation
import XCTest
@testable import DictationCore

final class SpotlightAndAgentTests: XCTestCase {
    func testSpotlightIdentifierRoundTrip() {
        let recordingID = UUID()
        let dictationID = UUID()
        let takeID = UUID()

        XCTAssertEqual(
            SpotlightIndexer.parseIdentifier(SpotlightIndexer.recordingIdentifier(for: recordingID)),
            .recording(recordingID)
        )
        XCTAssertEqual(
            SpotlightIndexer.parseIdentifier(SpotlightIndexer.dictationIdentifier(for: dictationID)),
            .dictation(dictationID)
        )
        XCTAssertEqual(
            SpotlightIndexer.parseIdentifier(SpotlightIndexer.takeIdentifier(for: takeID)),
            .take(takeID)
        )
        XCTAssertNil(SpotlightIndexer.parseIdentifier("other.prefix.\(recordingID.uuidString)"))
        XCTAssertNil(SpotlightIndexer.parseIdentifier("openramble.recording.not-a-uuid"))
    }

    func testSpotlightSnippetAndTitleBounds() {
        let longText = String(repeating: "a", count: 20_000)
        XCTAssertEqual(SpotlightIndexer.searchableSnippet(from: longText, maxCharacters: 500).count, 500)
        XCTAssertEqual(SpotlightIndexer.firstLineTitle(from: "   \n  ", fallback: "Fallback"), "Fallback")
        XCTAssertEqual(
            SpotlightIndexer.firstLineTitle(from: "First line title\nSecond line", fallback: "Fallback"),
            "First line title"
        )
    }

    func testAgentMarkdownIncludesMetadataSummaryAndNamedSpeakers() {
        let id = UUID()
        let date = Date(timeIntervalSince1970: 1_760_000_000)
        let summary = MeetingSummary(
            overview: "Aligned on shipping the local speaker model.",
            decisions: ["Keep diarization strictly on-device."],
            actionItems: ["Anna to verify CoreML manifest hashes."],
            openQuestions: ["Should iPhone support Voiceprints later?"],
            generatedAt: date
        )
        let metadata = MeetingRecordingMetadata(
            id: id,
            startedAt: date,
            duration: 125,
            title: "Architecture Sync",
            systemAudio: SystemAudioSummary(wasRequested: true, everDeliveredBuffers: true, everDeliveredAudio: true),
            summary: summary,
            speakerNames: ["Speaker 1": "Anna"]
        )
        let utterances = [
            MeetingUtterance(channel: .microphone, start: 1, end: 4, text: "Let's keep it offline."),
            MeetingUtterance(channel: .system, start: 5, end: 9, text: "Agreed, 14 MB CoreML fits easily.", speakerID: "Speaker 1"),
        ]

        let markdown = MeetingTranscriptFormatter.agentMarkdown(metadata: metadata, utterances: utterances)

        XCTAssertTrue(markdown.contains("# Architecture Sync"))
        XCTAssertTrue(markdown.contains("- **ID:** `\(id.uuidString)`"))
        XCTAssertTrue(markdown.contains("- **Duration:** 00:02:05"))
        XCTAssertTrue(markdown.contains("- **Type:** Meeting"))
        XCTAssertTrue(markdown.contains("- **Speakers:** You, Anna"))
        XCTAssertTrue(markdown.contains("## Overview"))
        XCTAssertTrue(markdown.contains("Aligned on shipping the local speaker model."))
        XCTAssertTrue(markdown.contains("- [ ] Anna to verify CoreML manifest hashes."))
        XCTAssertTrue(markdown.contains("## Transcript"))
        XCTAssertTrue(markdown.contains("**Anna** · 00:00:05"))
        XCTAssertTrue(markdown.contains("Agreed, 14 MB CoreML fits easily."))
    }
}
