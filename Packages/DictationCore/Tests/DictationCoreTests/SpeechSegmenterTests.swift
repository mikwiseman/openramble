import XCTest
@testable import DictationCore

/// The segmenter decides where a take may be cut so the engine can start early.
///
/// The tests that matter most here are the ones that prove a cut *does not*
/// happen: the previous attempt at chunking in this project cut phrases in half
/// and lost three times more words than the engine lost on its own.
final class SpeechSegmenterTests: XCTestCase {
    /// One frame of the size the microphone tap actually delivers.
    private let frame = 2048

    private var speech: Float { 0.5 }
    private var quiet: Float { 0.0 }

    private func samples(_ seconds: Double) -> Int { Int(seconds * 16_000) }

    /// Feed `seconds` of one level, returning every cut offered along the way.
    @discardableResult
    private func feed(
        _ segmenter: inout SpeechSegmenter,
        _ level: Float,
        seconds: Double
    ) -> [Int] {
        var cuts: [Int] = []
        var remaining = samples(seconds)
        while remaining > 0 {
            let count = min(frame, remaining)
            if let cut = segmenter.observe(peak: level, count: count) { cuts.append(cut) }
            remaining -= count
        }
        return cuts
    }

    // MARK: - The rule that makes this safe

    // MARK: - Cutting

    // MARK: - The floor the decoder actually has

    func testPendingIsSubmittableTracksTheFloor() {
        var segmenter = SpeechSegmenter()
        feed(&segmenter, speech, seconds: 1)
        XCTAssertFalse(segmenter.pendingIsSubmittable)
        feed(&segmenter, speech, seconds: 2)
        XCTAssertTrue(segmenter.pendingIsSubmittable)
    }

    // MARK: - Relaxation

    func testTheThresholdRelaxesOnceTheSegmentIsLong() {
        var segmenter = SpeechSegmenter(
            parameters: .init(minimumPause: .milliseconds(700),
                              minimumSegment: .seconds(4),
                              minimumSubmission: .seconds(2),
                              relaxAfter: .seconds(20),
                              relaxedPause: .milliseconds(350))
        )
        // Under the relaxation point a 400 ms pause is not enough.
        feed(&segmenter, speech, seconds: 10)
        XCTAssertEqual(feed(&segmenter, quiet, seconds: 0.4), [])

        // Past it, the same pause is.
        feed(&segmenter, speech, seconds: 15)
        let cuts = feed(&segmenter, quiet, seconds: 0.4)
        XCTAssertEqual(cuts.count, 1,
                       "a long segment should take a shorter pause rather than keep growing")
    }

    // MARK: - Lifecycle

    // MARK: - Speculative end-of-speech finish

    private func feedEvents(
        _ segmenter: inout SpeechSegmenter,
        _ level: Float,
        seconds: Double
    ) -> [SpeechSegmenter.Event] {
        var events: [SpeechSegmenter.Event] = []
        var remaining = samples(seconds)
        while remaining > 0 {
            let count = min(frame, remaining)
            let event = segmenter.observeEvent(peak: level, count: count)
            if event != .none { events.append(event) }
            remaining -= count
        }
        return events
    }

    func testResumedSpeechCancelsSpeculativeAndReTriggersWithFullPendingAudio() {
        var segmenter = SpeechSegmenter()
        _ = feedEvents(&segmenter, speech, seconds: 3.0)
        let firstPause = feedEvents(&segmenter, quiet, seconds: 0.5)
        XCTAssertEqual(firstPause.count, 1)
        guard case .startSpeculative = firstPause.first else {
            return XCTFail("expected first speculative start")
        }

        // User resumes speaking: first speech frame cancels speculative immediately.
        let resumed = feedEvents(&segmenter, speech, seconds: 2.0)
        XCTAssertEqual(resumed, [.cancelSpeculative])
        XCTAssertFalse(segmenter.isSpeculativeActive)
        XCTAssertNil(segmenter.speculativeEndOffset)

        // Next pause re-triggers speculative covering the ENTIRE 5.5 s + pad.
        let secondPause = feedEvents(&segmenter, quiet, seconds: 0.5)
        XCTAssertEqual(secondPause.count, 1)
        guard case let .startSpeculative(secondEnd) = secondPause.first else {
            return XCTFail("expected second speculative start")
        }
        XCTAssertGreaterThanOrEqual(secondEnd, samples(5.5) + samples(0.35))
        XCTAssertEqual(segmenter.pendingSampleCount, samples(6.0))
    }

    /// Two seconds of speech and one of a room with a fan, 0.4 s of it before
    /// the cut. `pauses.rs` hears the same in Rust.
    func testASoftWordStandsOutFromTheRoomAndATapDoesNot() {
        func ending(_ level: Float, _ milliseconds: Int, from begin: Int = 40_000) -> Bool {
            var noise: UInt32 = 1
            let samples = (0..<48_000).map { at -> Float in
                noise = noise &* 1_664_525 &+ 1_013_904_223
                let fan = Float(noise >> 16) / 65_536 * 0.006 - 0.003
                let tone = sin(Float(at) * 0.2)
                if at < 32_000 { return fan + 0.3 * tone }
                return (begin..<begin + milliseconds * 16).contains(at) ? fan + level * tone : fan
            }
            return SpeechSegmenter.standsOut(in: samples, after: 38_400)
        }
        XCTAssertFalse(ending(0, 0), "a room with a fan")
        XCTAssertFalse(ending(0.012, 40), "a tap")
        XCTAssertTrue(ending(0.012, 250), "a soft word")
        XCTAssertTrue(ending(0.012, 100, from: 38_400 - 640), "a soft word across the cut")
        XCTAssertFalse(ending(0.012, 100, from: 36_800), "a soft word before the cut")
        XCTAssertFalse(SpeechSegmenter.standsOut(in: [], after: 0))
        XCTAssertFalse(SpeechSegmenter.standsOut(in: [Float](repeating: 0.3, count: 1_600), after: 1_600), "nothing is left")
    }
}
