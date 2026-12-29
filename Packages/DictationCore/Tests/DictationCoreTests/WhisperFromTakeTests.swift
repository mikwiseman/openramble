import XCTest
@testable import DictationCore

final class WhisperFromTakeTests: XCTestCase {
    private func voice(_ place: Int) -> [Float] { (0..<256).map { $0 == place ? 2 : 0 } }
    /// A whisper is a little like the voice of the same person.
    private func whisper(_ place: Int, like: Float = 0.2) -> [Float] {
        (0..<256).map { $0 == 0 ? like : $0 == place ? (1 - like * like).squareRoot() : 0 }
    }
    private func stats(_ seconds: Double, loudness: Double = -46) -> VoiceLockAudioStats {
        VoiceLockAudioStats(rmsDBFS: loudness, voicingRatio: 0.2, spectralFlatness: 0.3, voicedSeconds: seconds)
    }

    private var taught: VoiceLockProfile {
        VoiceLockProfile(embedding: voice(0), enrolledSeconds: 20, sampleCount: 5, enrolledDeviceUID: "built-in")
    }

    func testOneWhisperTakesThePlaceOfTheLesson() throws {
        let now = Date(timeIntervalSince1970: 5_000)
        let learned = try XCTUnwrap(WhisperFromTake.learned(whisper(3), stats: stats(6.4), by: taught, now: now))
        let mark = try XCTUnwrap(learned.mark(in: .whispered))
        XCTAssertEqual(SpeakerClustering.cosineSimilarity(mark.embedding, whisper(3)), 1, accuracy: 0.000_1)
        XCTAssertEqual(mark.handicap, VoiceLockGate.defaultWhisperedHandicap)
        XCTAssertEqual(mark.kind, .whispered)
        XCTAssertEqual(mark.voicedSeconds, 6.4)
        XCTAssertEqual(mark.updatedAt, now)
        XCTAssertEqual(learned.anchorEmbedding, (0..<256).map { $0 == 0 ? 1 : 0 }, "their voice stays as it was taught")
        XCTAssertEqual(learned.enrolledDeviceUID, "built-in")

        // What takes the lesson away takes it, and the lesson replaces it.
        XCTAssertFalse(learned.removingMark(in: .whispered).hasWhisperedMark)
        let lesson = learned.withMark(VoiceLockPrototype(
            slot: .whispered, embedding: voice(4), voicedSeconds: 12, rmsDBFS: -44, immutable: false
        ))
        XCTAssertEqual(lesson.effectivePrototypes.count { $0.slot == .whispered }, 1)
        XCTAssertEqual(lesson.mark(in: .whispered)?.voicedSeconds, 12)
        XCTAssertNil(WhisperFromTake.learned(whisper(3), stats: stats(6), by: lesson), "a lesson is never replaced by a take")
        XCTAssertNil(WhisperFromTake.learned(whisper(5), stats: stats(6), by: learned), "nor is what was learned")
    }

    /// Short whispers add up, each for its seconds.
    func testTwoShortWhispersAreOneLongOne() throws {
        let one = (embedding: whisper(3), stats: stats(3, loudness: -40)), other = (embedding: whisper(5), stats: stats(1.5, loudness: -46))
        XCTAssertNil(WhisperFromTake.learned(one.embedding, stats: one.stats, by: taught))
        let both = try XCTUnwrap(WhisperFromTake.joined(one, other))
        XCTAssertEqual(both.stats.voicedSeconds, 4.5)
        XCTAssertEqual(both.stats.rmsDBFS, -42, accuracy: 0.001)
        XCTAssertGreaterThan(both.embedding[3], 1.9 * both.embedding[5], "it said twice as much")
        XCTAssertNil(WhisperFromTake.learned(both.embedding, stats: both.stats, by: taught), "still too little")
        let three = try XCTUnwrap(WhisperFromTake.joined(both, one))
        let learned = try XCTUnwrap(WhisperFromTake.learned(three.embedding, stats: three.stats, by: taught))
        XCTAssertEqual(learned.mark(in: .whispered)?.voicedSeconds, 7.5)

        XCTAssertNil(WhisperFromTake.joined(one, (whisper(5), stats(1.4))), "a word is no piece")
        XCTAssertNil(WhisperFromTake.joined(one, (whisper(5), stats(.nan))))
        XCTAssertNil(WhisperFromTake.joined(one, ([], stats(3))))
        XCTAssertNil(WhisperFromTake.joined(one, ([Float](repeating: 0, count: 256), stats(3))))
    }

    /// A colleague's whisper, put in by mistake.
    func testSomebodyElsesWhisperTeachesNothing() {
        for (like, teaches) in [(0.5, true), (0.11, true), (0.09, false), (0, false), (-0.2, false)] as [(Float, Bool)] {
            let learned = WhisperFromTake.learned(whisper(3, like: like), stats: stats(8), by: taught)
            XCTAssertEqual(learned != nil, teaches, "\(like)")
        }
    }

    func testATakeThatSaysTooLittleTeachesNothing() {
        XCTAssertNotNil(WhisperFromTake.learned(whisper(3), stats: stats(5), by: taught))
        XCTAssertNil(WhisperFromTake.learned(whisper(3), stats: stats(4.9), by: taught))
        XCTAssertNil(WhisperFromTake.learned(whisper(3), stats: stats(.nan), by: taught))
        XCTAssertNil(WhisperFromTake.learned(whisper(3), stats: stats(6, loudness: .nan), by: taught))
        XCTAssertNil(WhisperFromTake.learned([], stats: stats(6), by: taught))
        XCTAssertNil(WhisperFromTake.learned(Array(repeating: 0, count: 256), stats: stats(6), by: taught))
        XCTAssertNil(WhisperFromTake.learned(Array(repeating: .nan, count: 256), stats: stats(6), by: taught))
        // Their voice itself isn't taught to the end yet.
        let halfTaught = VoiceLockProfile(embedding: voice(0), enrolledSeconds: 4, sampleCount: 1, enrolledDeviceUID: nil)
        XCTAssertNil(WhisperFromTake.learned(whisper(3), stats: stats(6), by: halfTaught))
    }

    /// A whisper counts as a line of the lesson does: from its beginning to its end, with the
    /// breaths in it, but never for more than twice the voice in it.
    func testAWhisperCountsWithItsBreaths() {
        func whisper(_ seconds: Double, voiced: Double) -> [Float] {
            (0..<Int(seconds * 16_000)).map { Double($0) / 16_000 < voiced ? ($0 % 3 == 0 ? 0.02 : -0.01) : 0 }
        }
        for (seconds, voiced, isEnough) in [(6, 4, true), (5.1, 5.1, true), (4.5, 4.5, false), (20, 2, false)] as [(Double, Double, Bool)] {
            let heard = WhisperFromTake.heard(in: whisper(seconds, voiced: voiced))
            XCTAssertEqual(WhisperFromTake.isEnough(heard), isEnough, "\(voiced) s of \(seconds)")
        }
        XCTAssertFalse(WhisperFromTake.isEnough(WhisperFromTake.heard(in: [])))
    }
}
