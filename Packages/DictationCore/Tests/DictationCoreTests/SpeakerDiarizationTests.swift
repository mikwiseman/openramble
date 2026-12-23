import XCTest
@testable import DictationCore

final class SpeakerDiarizationTests: XCTestCase {
    private func basis(_ index: Int, dim: Int = 8, jitter: Float = 0) -> [Float] {
        var v = [Float](repeating: jitter, count: dim)
        v[index] = 1.0
        return SpeakerClustering.l2Normalize(v)!
    }

    func testAgglomerativeClusteringGroupsDistinctSpeakersDeterministically() {
        let turns = [
            DiarizationTurnInput(start: 0, end: 4, embedding: basis(0, jitter: 0.02)),
            DiarizationTurnInput(start: 4.3, end: 8, embedding: basis(0, jitter: 0.04)),
            DiarizationTurnInput(start: 9, end: 14, embedding: basis(1, jitter: 0.03)),
            DiarizationTurnInput(start: 15, end: 19, embedding: basis(0, jitter: 0.01)),
            DiarizationTurnInput(start: 20, end: 25, embedding: basis(2, jitter: 0.02)),
        ]

        let result = SpeakerClustering.cluster(turns: turns)
        XCTAssertEqual(result.centroids.count, 3)
        // Turns 0..4 and 4.3..8 belong to Speaker 1 and are separated by 0.3s <= 0.6s, so they merge.
        XCTAssertEqual(result.segments.count, 4)
        XCTAssertEqual(result.segments[0].speakerID, "Speaker 1")
        XCTAssertEqual(result.segments[0].start, 0)
        XCTAssertEqual(result.segments[0].end, 8)
        XCTAssertEqual(result.segments[1].speakerID, "Speaker 2")
        XCTAssertEqual(result.segments[2].speakerID, "Speaker 1")
        XCTAssertEqual(result.segments[3].speakerID, "Speaker 3")
    }

    func testAssignSpeakersKeepsMicrophonePinnedInDualChannelMeeting() {
        let utterances = [
            MeetingUtterance(channel: .microphone, start: 0, end: 5, text: "Welcome everyone."),
            MeetingUtterance(channel: .system, start: 5, end: 10, text: "Thanks for having me."),
            MeetingUtterance(channel: .system, start: 11, end: 16, text: "Great to be here too."),
        ]
        let segments = [
            DiarizationSegment(start: 4.8, end: 10.2, speakerID: "Speaker 1"),
            DiarizationSegment(start: 10.8, end: 16.5, speakerID: "Speaker 2"),
        ]

        let assigned = SpeakerClustering.assignSpeakers(
            to: utterances,
            segments: segments,
            channelsToDiarize: [.system]
        )
        XCTAssertNil(assigned[0].speakerID, "You (microphone) stays pinned to channel without speaker override")
        XCTAssertEqual(assigned[1].speakerID, "Speaker 1")
        XCTAssertEqual(assigned[2].speakerID, "Speaker 2")

        let formatted = MeetingTranscriptFormatter.plainText(
            assigned,
            speakerNames: ["Speaker 1": "Anna", "Speaker 2": "Grisha"]
        )
        XCTAssertTrue(formatted.contains("You · 00:00:00"))
        XCTAssertTrue(formatted.contains("Anna · 00:00:05"))
        XCTAssertTrue(formatted.contains("Grisha · 00:00:11"))
    }

    /// The voices are heard in the sound, and the words may change while that
    /// goes on. A voice finds its words by their time alone, so they can be
    /// other words, cut at other places.
    func testAssignSpeakersGoesByTimeAndLeavesTheWordsAlone() {
        let segments = [
            DiarizationSegment(start: 0, end: 4, speakerID: "Speaker 1"),
            DiarizationSegment(start: 4, end: 9, speakerID: "Speaker 2"),
        ]
        let now = [
            MeetingUtterance(channel: .microphone, start: 0, end: 1.5, text: "I talked to GitHub."),
            MeetingUtterance(channel: .microphone, start: 1.5, end: 3.8, text: "They were kind.", speakerID: "Speaker 2"),
            MeetingUtterance(channel: .microphone, start: 4.2, end: 9, text: "And what did they say?"),
        ]
        let assigned = SpeakerClustering.assignSpeakers(to: now, segments: segments)
        XCTAssertEqual(assigned.map(\.speakerID), ["Speaker 1", "Speaker 1", "Speaker 2"])
        XCTAssertEqual(assigned.map(\.text), now.map(\.text))
        XCTAssertEqual(assigned.map(\.id), now.map(\.id))
    }

    func testVoiceprintMatchingIsOneToOneAndStorePersists() throws {
        let dir = URL.temporaryDirectory.appending(path: "vp-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VoiceprintStore(fileURL: dir.appending(path: "voiceprints.json"))

        try store.upsert(name: "Anna", embedding: basis(0))
        try store.upsert(name: "Grisha", embedding: basis(1))
        let loaded = store.load()
        XCTAssertEqual(loaded.map(\.name), ["Anna", "Grisha"])

        let centroids: [String: [Float]] = [
            "Speaker 1": basis(1, jitter: 0.05),
            "Speaker 2": basis(0, jitter: 0.05),
            "Speaker 3": basis(2),
        ]
        let matched = SpeakerClustering.matchVoiceprints(centroids: centroids, voiceprints: loaded)
        XCTAssertEqual(matched["Speaker 1"], "Grisha")
        XCTAssertEqual(matched["Speaker 2"], "Anna")
        XCTAssertNil(matched["Speaker 3"])

        try store.delete(id: loaded[0].id)
        XCTAssertEqual(store.load().map(\.name), ["Grisha"])
    }
}
