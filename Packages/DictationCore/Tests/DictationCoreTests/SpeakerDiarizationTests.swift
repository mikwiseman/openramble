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

    /// Two people who talk for long, and what is heard beside them.
    func testABitOfAVoiceIsNoPersonAndAGuestIsOne() {
        func voice(like other: Float, of person: Int, own: Int) -> [Float] {
            var v = [Float](repeating: 0, count: 8)
            v[person] = other
            v[own] = (1 - other * other).squareRoot()
            return v
        }
        let turns = [
            DiarizationTurnInput(start: 0, end: 200, embedding: basis(0)),
            DiarizationTurnInput(start: 200, end: 260, embedding: basis(1)),
            // Eight seconds in which the first one laughed, and one that was hardly heard.
            DiarizationTurnInput(start: 260, end: 268, embedding: voice(like: 0.45, of: 0, own: 2)),
            DiarizationTurnInput(start: 268, end: 269, embedding: voice(like: 0.1, of: 1, own: 3)),
            // Somebody looks in and says eight seconds.
            DiarizationTurnInput(start: 270, end: 278, embedding: voice(like: 0.2, of: 0, own: 4)),
            // Sounds much like the first one, and talks for a minute.
            DiarizationTurnInput(start: 280, end: 340, embedding: voice(like: 0.5, of: 0, own: 5)),
        ]
        let result = SpeakerClustering.cluster(turns: turns)
        XCTAssertEqual(
            result.segments.map(\.speakerID),
            ["Speaker 1", "Speaker 2", "Speaker 1", "Speaker 2", "Speaker 3", "Speaker 4"]
        )
        XCTAssertEqual(result.centroids.count, 4)
        XCTAssertEqual(result.centroids["Speaker 2"], basis(1), "the bit leaves the voice as it was")

        // Who has a name may say a single word, but whoever is there already is nobody new.
        XCTAssertEqual(
            SpeakerClustering.cluster(turns: turns, known: [voice(like: 0.1, of: 1, own: 3)]).segments.map(\.speakerID),
            ["Speaker 1", "Speaker 2", "Speaker 1", "Speaker 3", "Speaker 4", "Speaker 5"]
        )
        XCTAssertEqual(SpeakerClustering.cluster(turns: turns, known: [voice(like: 0.7, of: 1, own: 3)]), result)
    }

    func testAssignSpeakersKeepsMicrophonePinnedInDualChannelMeeting() {
        let utterances = [
            // Older versions gave a number to the person, too.
            MeetingUtterance(channel: .microphone, start: 0, end: 5, text: "Welcome everyone.", speakerID: "Speaker 3"),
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

    /// Nobody leaves a pause in a conversation, so two people share a paragraph.
    func testAParagraphIsPartedWhereSomebodyElseTakesOver() {
        let said = MeetingUtterance(
            channel: .system, start: 10, end: 20, text: "Is it ready?  Yes, since Monday. Good."
        )
        let segments = [
            DiarizationSegment(start: 9, end: 16, speakerID: "Speaker 1"),
            // Too short to be believed in the middle of a sentence.
            DiarizationSegment(start: 11, end: 11.4, speakerID: "Speaker 2"),
            DiarizationSegment(start: 16, end: 18.9, speakerID: "Speaker 2"),
            DiarizationSegment(start: 19, end: 21, speakerID: "Speaker 1"),
        ]
        // The first question was asked slowly, which the length of its words doesn't tell.
        let heard = [("is", 0.0, 1.0), ("it", 1.0, 1.4), ("ready", 1.5, 6), ("yes", 6.1, 7), ("since", 7, 8),
                     ("monday", 8, 8.9), ("good", 9.2, 10)].map { WordTimestamp(text: $0.0, start: $0.1, end: $0.2) }

        let parts = SpeakerClustering.assignSpeakers(to: [said], segments: segments, heard: [said.id: heard])
        XCTAssertEqual(parts.map(\.text), ["Is it ready?", "Yes, since Monday.", "Good."])
        XCTAssertEqual(parts.map(\.speakerID), ["Speaker 1", "Speaker 2", "Speaker 1"])
        XCTAssertEqual(parts.map(\.start), [10, 16.1, 19.2])
        XCTAssertEqual(parts.map(\.end), [16, 18.9, 20])
        XCTAssertEqual(parts[0].id, said.id)
        XCTAssertEqual(Set(parts.map(\.id)).count, 3)

        // Parted once, it stays so: the voices can be told apart again.
        XCTAssertEqual(SpeakerClustering.assignSpeakers(to: parts, segments: segments), parts)
        // Also the one word at the end, whose part goes on while the other talks.
        let again = SpeakerClustering.assignSpeakers(to: [parts[2]], segments: [
            DiarizationSegment(start: 19, end: 19.4, speakerID: "Speaker 1"),
            DiarizationSegment(start: 19.4, end: 21, speakerID: "Speaker 2"),
        ], heard: [parts[2].id: [WordTimestamp(text: "good", start: 0, end: 0.2)]])
        XCTAssertEqual(again.map(\.speakerID), ["Speaker 1"])

        // One word between two questions is an answer.
        let quick = MeetingUtterance(channel: .system, start: 0, end: 3, text: "Ready? Yes. Great.")
        XCTAssertEqual(SpeakerClustering.assignSpeakers(to: [quick], segments: [
            DiarizationSegment(start: 0, end: 1, speakerID: "Speaker 1"),
            DiarizationSegment(start: 1, end: 2, speakerID: "Speaker 2"),
            DiarizationSegment(start: 2, end: 3, speakerID: "Speaker 1"),
        ], heard: [quick.id: ["ready", "yes", "great"].enumerated().map {
            WordTimestamp(text: $1, start: Double($0), end: Double($0 + 1))
        }]).map(\.text), ["Ready?", "Yes.", "Great."])

        // Without the times the words share the paragraph by their length.
        let unheard = MeetingUtterance(channel: .system, start: 0, end: 8, text: "Who is it? It is me.")
        XCTAssertEqual(SpeakerClustering.assignSpeakers(to: [unheard], segments: [
            DiarizationSegment(start: 0, end: 4, speakerID: "Speaker 1"),
            DiarizationSegment(start: 4, end: 8, speakerID: "Speaker 2"),
        ]).map(\.text), ["Who is it?", "It is me."])
    }

    /// One voice alone needs no reading, and nothing is cut in the middle of a word.
    func testOnlyParagraphsWithTwoVoicesAreReadAgain() async {
        let said = [
            MeetingUtterance(channel: .system, start: 0, end: 10, text: "One voice."),
            MeetingUtterance(channel: .system, start: 10, end: 45, text: "Two of them."),
            MeetingUtterance(channel: .microphone, start: 10, end: 45, text: "The person."),
        ]
        var sound = [Float](repeating: 0.1, count: 44 * 16_000)
        for frame in 21 * 16_000..<23 * 16_000 { sound[frame] = 0 }
        var lengths: [Int] = []
        let heard = await SpeakerClustering.wordTimes(in: said, segments: [
            DiarizationSegment(start: 0, end: 20, speakerID: "Speaker 1"),
            DiarizationSegment(start: 20, end: 45, speakerID: "Speaker 2"),
        ], channelsToDiarize: [.system], sound: sound) { samples in
            lengths.append(samples.count / 16_000)
            return [WordTimestamp(text: "word", start: 1, end: 2)]
        }
        XCTAssertEqual(lengths, [11, 20, 2], "in the pause, after 20 s at the latest, and no more than there is")
        XCTAssertEqual(heard[said[1].id]?.map { Int($0.start) }, [1, 13, 33])
        XCTAssertEqual(heard.count, 1)
    }

    /// A call has the person on one side of the sound and the others on the next.
    func testOnlyInACallTheOthersHaveASideOfTheirOwn() {
        func recording(of others: Bool, from file: RecordingImportLanguage? = nil) -> MeetingRecordingMetadata {
            var recording = MeetingRecordingMetadata(
                startedAt: Date(), duration: 5, systemAudio: SystemAudioSummary(wasRequested: others)
            )
            recording.importLanguage = file
            return recording
        }
        let you = MeetingUtterance(channel: .microphone, start: 0, end: 1, text: "Hello.")
        let others = MeetingUtterance(channel: .system, start: 1, end: 2, text: "Hello.")
        XCTAssertEqual(recording(of: true).channelOfOthers(in: [you, others]), 1)
        XCTAssertNil(recording(of: false).channelOfOthers(in: [you, others]))
        XCTAssertNil(recording(of: true, from: .automatic).channelOfOthers(in: [you, others]))
        XCTAssertNil(recording(of: true).channelOfOthers(in: [you]), "all sit in one room, around the microphone")
    }

    func testVoiceprintMatchingIsOneToOneAndStorePersists() throws {
        let dir = URL.temporaryDirectory.appending(path: "vp-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VoiceprintStore(fileURL: dir.appending(path: "voiceprints.json"))

        try store.upsert(name: "Ana", embedding: basis(0))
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
