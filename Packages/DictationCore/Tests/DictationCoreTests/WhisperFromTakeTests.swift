import XCTest
@testable import DictationCore

final class WhisperFromTakeTests: XCTestCase {
    /// A whisper is a little like the voice of the same person.
    private func whisper(_ place: Int, like: Float = 0.2) -> [Float] {
        (0..<256).map { $0 == 0 ? like : $0 == place ? (1 - like * like).squareRoot() : 0 }
    }
    private func stats(_ seconds: Double, loudness: Double = -46) -> VoiceLockAudioStats {
        VoiceLockAudioStats(rmsDBFS: loudness, voicingRatio: 0.2, spectralFlatness: 0.3, voicedSeconds: seconds)
    }

    /// Short whispers add up, each for its seconds.
    func testTwoShortWhispersAreOneLongOne() throws {
        let one = (embedding: whisper(3), stats: stats(3, loudness: -40)), other = (embedding: whisper(5), stats: stats(1.5, loudness: -46))
        XCTAssertFalse(WhisperFromTake.isEnough(one.stats))
        let both = try XCTUnwrap(WhisperFromTake.joined(one, other))
        XCTAssertEqual(both.stats.voicedSeconds, 4.5)
        XCTAssertEqual(both.stats.rmsDBFS, -42, accuracy: 0.001)
        XCTAssertGreaterThan(both.embedding[3], 1.9 * both.embedding[5], "it said twice as much")
        XCTAssertFalse(WhisperFromTake.isEnough(both.stats), "still too little")
        let three = try XCTUnwrap(WhisperFromTake.joined(both, one))
        XCTAssertEqual(three.stats.voicedSeconds, 7.5)
        XCTAssertTrue(WhisperFromTake.isEnough(three.stats))

        XCTAssertNil(WhisperFromTake.joined(one, (whisper(5), stats(1.4))), "a word is no piece")
        XCTAssertNil(WhisperFromTake.joined(one, (whisper(5), stats(.nan))))
        XCTAssertNil(WhisperFromTake.joined(one, ([], stats(3))))
        XCTAssertNil(WhisperFromTake.joined(one, ([Float](repeating: 0, count: 256), stats(3))))
    }

    func testATakeThatSaysTooLittleIsNotEnough() {
        XCTAssertTrue(WhisperFromTake.isEnough(stats(5)))
        XCTAssertFalse(WhisperFromTake.isEnough(stats(4.9)))
        XCTAssertFalse(WhisperFromTake.isEnough(stats(.nan)))
        XCTAssertFalse(WhisperFromTake.isEnough(stats(6, loudness: .nan)))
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
