import XCTest
@testable import DictationCore

/// Where a stretch for the second recognizer ends when nobody pauses.
final class QuietestPlaceTests: XCTestCase {
    /// A tone of 500 Hz, loud enough for the engine to find no pause in it, and
    /// softer in `dips` (seconds).
    private func sound(_ seconds: Double, dips: [(ClosedRange<Double>, Float)] = []) -> [Float] {
        (0..<Int(seconds * 16_000)).map { sample in
            let time = Double(sample) / 16_000
            let level = dips.first { $0.0.contains(time) }?.1 ?? 0.3
            return level * Float(sin(2 * Double.pi * 500 * time))
        }
    }

    private func stretches(_ samples: [Float], pauses: [Int: Int] = [:]) -> [Range<Int>] {
        var place = QuietestPlace(), found: [Range<Int>] = []
        for start in stride(from: 0, to: samples.count, by: 1_440) {
            let end = min(start + 1_440, samples.count)
            place.hear(samples[start..<end])
            if let cut = pauses[end] { place.paused(at: cut) }
            if let stretch = place.ended() { found.append(stretch) }
        }
        return found
    }

    func testNothingEndsBeforeTwentyFiveSeconds() {
        XCTAssertEqual(stretches(sound(24.9)), [])
        XCTAssertEqual(stretches(sound(25.2)).count, 1)
    }

    /// The room is too loud for a pause (`SpeechSegmenter` calls everything from
    /// 0.02 on speech). The softest place of the last eight seconds is taken,
    /// not a softer one before.
    func testItEndsAtTheQuietestPlaceOfTheLastSeconds() throws {
        let samples = sound(25.2, dips: [(10...10.4, 0.03), (19...19.4, 0.1), (22...22.4, 0.15)])
        let end = try XCTUnwrap(stretches(samples).first).upperBound
        XCTAssertEqual(Double(end) / 16_000, 19.2, accuracy: 0.1)
    }

    func testOneBeginsWhereTheOtherEnded() {
        let found = stretches(sound(80))
        XCTAssertEqual(found.first?.lowerBound, 0)
        for (one, next) in zip(found, found.dropFirst()) { XCTAssertEqual(one.upperBound, next.lowerBound) }
        for stretch in found {
            XCTAssertGreaterThanOrEqual(stretch.count, QuietestPlace.longest - QuietestPlace.reach)
            XCTAssertLessThan(stretch.count, QuietestPlace.longest + 1_440)
        }
        XCTAssertEqual(found.count, 3)
    }

    /// A take with pauses is never ended here.
    func testAPauseBeginsANewStretch() {
        let samples = sound(60)
        XCTAssertEqual(stretches(samples, pauses: [1_440 * 200: 280_000, 1_440 * 400: 570_000, 1_440 * 600: 855_000]), [])
        // A cut that lies before the end of the last stretch changes nothing.
        let found = stretches(samples), pause = found[0].upperBound / 1_440 * 1_440 + 5 * 1_440
        XCTAssertEqual(stretches(samples, pauses: [pause: found[0].upperBound - 800]), found)
    }
}
