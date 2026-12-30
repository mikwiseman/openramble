import XCTest
@testable import DictationCore

final class OnDeviceIntelligenceTests: XCTestCase {
    func testMeetingRecordingMetadataDecodesLegacyJSONWithoutSummary() throws {
        let legacyJSON = """
        {
          "schemaVersion": 2,
          "id": "00000000-0000-0000-0000-000000000001",
          "startedAt": "2026-11-01T10:00:00Z",
          "duration": 120,
          "sampleRate": 16000,
          "channelLayout": ["microphone", "system"],
          "systemAudio": { "wasRequested": true },
          "pauses": [],
          "gaps": [],
          "transcriptionState": "complete"
        }
        """
        let meta = try MeetingRecordingCoding.decoder().decode(
            MeetingRecordingMetadata.self,
            from: Data(legacyJSON.utf8)
        )
        XCTAssertNil(meta.summary)
    }

    func testChunkTranscriptRespectsLineBoundariesAndOversizedLines() {
        let short = "Line one.\nLine two."
        XCTAssertEqual(OnDeviceIntelligence.chunkTranscript(short, maxCharacters: 1000), [short])

        let lines = (1...20).map { "Speaker 1: Sentence number \($0) with enough words to fill space." }
        let joined = lines.joined(separator: "\n")
        let chunks = OnDeviceIntelligence.chunkTranscript(joined, maxCharacters: 500)
        XCTAssertGreaterThan(chunks.count, 1)
        for chunk in chunks {
            XCTAssertLessThanOrEqual(chunk.count, 500)
        }
        XCTAssertEqual(chunks.joined(separator: "\n"), joined)
    }

    func testCleanResponseStripsMarkdownCodeFences() {
        let fenced = "```\nHello world\n```"
        XCTAssertEqual(OnDeviceIntelligence.cleanResponse(fenced), "Hello world")
        XCTAssertEqual(OnDeviceIntelligence.cleanResponse("  Plain text  "), "Plain text")
    }
}
