import XCTest
@testable import DictationCore

final class WhisperFromTakeTests: XCTestCase {
    private func voice(_ place: Int) -> [Float] { (0..<256).map { $0 == place ? 2 : 0 } }
    private func stats(_ seconds: Double, loudness: Double = -46) -> VoiceLockAudioStats {
        VoiceLockAudioStats(rmsDBFS: loudness, voicingRatio: 0.2, spectralFlatness: 0.3, voicedSeconds: seconds)
    }

    private var taught: VoiceLockProfile {
        VoiceLockProfile(embedding: voice(0), enrolledSeconds: 20, sampleCount: 5, enrolledDeviceUID: "built-in")
    }

    func testOneWhisperTakesThePlaceOfTheLesson() throws {
        let now = Date(timeIntervalSince1970: 5_000)
        let learned = try XCTUnwrap(WhisperFromTake.learned(voice(3), stats: stats(2.4), by: taught, now: now))
        let mark = try XCTUnwrap(learned.mark(in: .whispered))
        XCTAssertEqual(mark.embedding, (0..<256).map { $0 == 3 ? 1 : 0 })
        XCTAssertEqual(mark.handicap, VoiceLockGate.defaultWhisperedHandicap)
        XCTAssertEqual(mark.kind, .whispered)
        XCTAssertEqual(mark.voicedSeconds, 2.4, "shorter than any lesson, so the two can be told apart")
        XCTAssertLessThan(mark.voicedSeconds, VoiceLockExtraMark.whispered.requiredSeconds)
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
        XCTAssertNil(WhisperFromTake.learned(voice(3), stats: stats(5), by: lesson), "a lesson is never replaced by a take")
        XCTAssertNil(WhisperFromTake.learned(voice(5), stats: stats(5), by: learned), "nor is what was learned")
    }

    func testATakeThatSaysTooLittleTeachesNothing() {
        XCTAssertNotNil(WhisperFromTake.learned(voice(3), stats: stats(1.5), by: taught))
        XCTAssertNil(WhisperFromTake.learned(voice(3), stats: stats(1.4), by: taught))
        XCTAssertNil(WhisperFromTake.learned(voice(3), stats: stats(.nan), by: taught))
        XCTAssertNil(WhisperFromTake.learned(voice(3), stats: stats(3, loudness: .nan), by: taught))
        XCTAssertNil(WhisperFromTake.learned([], stats: stats(3), by: taught))
        XCTAssertNil(WhisperFromTake.learned(Array(repeating: 0, count: 256), stats: stats(3), by: taught))
        XCTAssertNil(WhisperFromTake.learned(Array(repeating: .nan, count: 256), stats: stats(3), by: taught))
        // Their voice itself isn't taught to the end yet.
        let halfTaught = VoiceLockProfile(embedding: voice(0), enrolledSeconds: 4, sampleCount: 1, enrolledDeviceUID: nil)
        XCTAssertNil(WhisperFromTake.learned(voice(3), stats: stats(3), by: halfTaught))
    }
}
