import XCTest
@testable import DictationCore

/// The segmenter decides where a take may be cut so the engine can start early.
///
/// The tests that matter most here are the ones that prove a cut *does not*
/// happen: the previous attempt at chunking in this project cut phrases in half
/// and lost three times more words than the engine lost on its own.
final class SpeechSegmenterTests: XCTestCase {
    private let rate = 16_000
    /// One frame of the size the microphone tap actually delivers.
    private let frame = 2048

    private var speech: Float { 0.5 }
    private var quiet: Float { 0.0 }

    private func samples(_ seconds: Double) -> Int { Int(seconds * 16_000) }

    /// Parameters for the tests about the *rule*, with a short segment floor so
    /// a ten-second fixture can earn a cut.
    ///
    /// The shipped floor is deliberately far higher, and
    /// `testTheShippedDefaultsRefuseToCutAnOrdinaryTake` is what pins it. Tests
    /// of the mechanism should not have to move every time that number is
    /// tuned, and tuning it should not be able to pass silently either.
    private var mechanism: SpeechSegmenter.Parameters {
        .init(minimumPause: .milliseconds(700), minimumSegment: .seconds(4))
    }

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

    func testUnbrokenSpeechIsNeverCut() {
        var segmenter = SpeechSegmenter()
        // Five minutes without a pause. Latency suffers; the words do not.
        let cuts = feed(&segmenter, speech, seconds: 300)
        XCTAssertEqual(cuts, [], "speech must never be cut, however long it runs")
    }

    func testAPauseShorterThanRequiredDoesNotCut() {
        var segmenter = SpeechSegmenter()
        feed(&segmenter, speech, seconds: 10)
        let cuts = feed(&segmenter, quiet, seconds: 0.4)
        XCTAssertEqual(cuts, [], "400 ms is under the 700 ms default and is not a boundary")
    }

    func testSilenceBeforeTheFirstWordIsNotAPause() {
        var segmenter = SpeechSegmenter()
        // Someone holds the key and thinks for ten seconds before speaking.
        let cuts = feed(&segmenter, quiet, seconds: 10)
        XCTAssertEqual(cuts, [], "a take must not be cut before it has any speech in it")
    }

    func testAPauseBeforeEnoughAudioHasAccumulatedDoesNotCut() {
        var segmenter = SpeechSegmenter()
        feed(&segmenter, speech, seconds: 1)
        let cuts = feed(&segmenter, quiet, seconds: 2)
        XCTAssertEqual(cuts, [], "one second of speech is not worth its own decode")
    }

    // MARK: - Cutting

    func testAQualifyingPauseCutsInTheMiddleOfTheSilence() {
        var segmenter = SpeechSegmenter(parameters: mechanism)
        feed(&segmenter, speech, seconds: 10)
        let cuts = feed(&segmenter, quiet, seconds: 1.0)

        XCTAssertEqual(cuts.count, 1)
        guard let cut = cuts.first else { return }

        // The cut is offered as soon as the pause qualifies, so the silence
        // seen at that moment is the required 700 ms, not the full second. The
        // seam sits half way through it: ~10 s of speech plus ~350 ms.
        let expected = samples(10) + samples(0.35)
        XCTAssertEqual(Double(cut), Double(expected), accuracy: Double(frame),
                       "the seam belongs in the middle of the silence that earned it")
    }

    func testBothSidesOfTheSeamAreSilent() {
        var segmenter = SpeechSegmenter(parameters: mechanism)
        feed(&segmenter, speech, seconds: 10)
        guard let cut = feed(&segmenter, quiet, seconds: 1.0).first else {
            return XCTFail("expected a cut")
        }
        // Everything after 10 s was silence, so a seam past 10 s closes a
        // segment that ends quiet, and half the pause remains on the other side.
        XCTAssertGreaterThan(cut, samples(10) - frame,
                             "the closing segment must end in silence, not mid-word")
    }

    func testOffsetsAreRelativeToTheSegmentSoTheCallerNeverTracksPosition() {
        var segmenter = SpeechSegmenter(parameters: mechanism)
        var cuts: [Int] = []
        // Three sentences, each ten seconds, each followed by a full pause.
        for _ in 0..<3 {
            feed(&segmenter, speech, seconds: 10)
            cuts += feed(&segmenter, quiet, seconds: 1.0)
        }
        XCTAssertEqual(cuts.count, 3, "each sentence should have earned its own cut")
        // Every offset is measured from the start of its own segment, so they
        // are all about the same rather than growing.
        for cut in cuts {
            XCTAssertEqual(Double(cut), Double(samples(10) + samples(0.35)),
                           accuracy: Double(samples(1.2)),
                           "offsets must not accumulate across segments")
        }
    }

    func testTheShippedDefaultsRefuseToCutAnOrdinaryTake() {
        // The whole point of the shipped floor. A sixteen-second take with a
        // clear pause in it is one decode, because cutting it would buy no time
        // anybody can feel and would spend a draw on a language decision this
        // engine sometimes gets wrong.
        var segmenter = SpeechSegmenter()
        feed(&segmenter, speech, seconds: 10)
        var cuts = feed(&segmenter, quiet, seconds: 1.5)
        cuts += feed(&segmenter, speech, seconds: 4.5)
        XCTAssertEqual(cuts, [], "an ordinary take must reach the engine whole")

        // And a long one still streams, or the feature would not exist.
        var long = SpeechSegmenter()
        feed(&long, speech, seconds: 20)
        XCTAssertEqual(feed(&long, quiet, seconds: 1.5).count, 1,
                       "past the floor a real pause should still earn a cut")
    }

    // MARK: - The floor the decoder actually has

    func testATailShorterThanTheSubmissionFloorIsNotCutOffOnItsOwn() {
        var segmenter = SpeechSegmenter(
            parameters: .init(minimumPause: .milliseconds(700),
                              minimumSegment: .milliseconds(500),
                              minimumSubmission: .seconds(2))
        )
        feed(&segmenter, speech, seconds: 0.6)
        let cuts = feed(&segmenter, quiet, seconds: 1.0)
        XCTAssertEqual(cuts, [],
                       "below the submission floor the decoder is non-monotonic; keep it whole")
    }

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

    func testRelaxationStillRefusesToCutThroughSpeech() {
        var segmenter = SpeechSegmenter(
            parameters: .init(relaxAfter: .seconds(5), relaxedPause: .milliseconds(350))
        )
        let cuts = feed(&segmenter, speech, seconds: 120)
        XCTAssertEqual(cuts, [], "relaxation lowers the pause bar, it does not remove it")
    }

    // MARK: - Lifecycle

    func testResetForgetsThePendingSegment() {
        var segmenter = SpeechSegmenter()
        feed(&segmenter, speech, seconds: 10)
        segmenter.reset()
        XCTAssertEqual(segmenter.pendingSampleCount, 0)
        // And the new take is again not cuttable before its first word.
        XCTAssertEqual(feed(&segmenter, quiet, seconds: 5), [])
    }

    func testABriefDipInsideAWordDoesNotAccumulateIntoAPause() {
        var segmenter = SpeechSegmenter()
        feed(&segmenter, speech, seconds: 10)
        // Ten stop closures, each well under the threshold, separated by speech.
        var cuts: [Int] = []
        for _ in 0..<10 {
            cuts += feed(&segmenter, quiet, seconds: 0.12)
            cuts += feed(&segmenter, speech, seconds: 0.3)
        }
        XCTAssertEqual(cuts, [], "consonant closures are not pauses and must not add up")
    }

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

    func testSpeculativeFinishTriggersOnShortFiveSecondTakeWithoutCommitting() {
        var segmenter = SpeechSegmenter()
        let speechEvents = feedEvents(&segmenter, speech, seconds: 4.5)
        XCTAssertEqual(speechEvents, [])
        XCTAssertFalse(segmenter.isSpeculativeActive)

        let pauseEvents = feedEvents(&segmenter, quiet, seconds: 0.6)
        XCTAssertEqual(pauseEvents.count, 1, "speculative finish must fire once per pause")
        guard case let .startSpeculative(endOffset) = pauseEvents.first else {
            return XCTFail("expected .startSpeculative, got \(pauseEvents)")
        }
        // Includes all 4.5 s of speech plus >= 350 ms generous trailing pad.
        XCTAssertGreaterThanOrEqual(endOffset, samples(4.5) + samples(0.35))
        XCTAssertLessThanOrEqual(endOffset, samples(4.5) + samples(0.4) + frame)
        XCTAssertTrue(segmenter.isSpeculativeActive)
        XCTAssertEqual(segmenter.speculativeEndOffset, endOffset)
        // Pending samples are NOT consumed by speculative finish.
        XCTAssertEqual(segmenter.pendingSampleCount, samples(5.1))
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

    func testQuietTrailingWordAtMinus24dBFSIsNeverClipped() {
        var segmenter = SpeechSegmenter()
        let minus24dBFS: Float = 0.063 // 10^(-24/20)
        _ = feedEvents(&segmenter, speech, seconds: 3.0)
        // Brief pause triggers speculative finish.
        let pause = feedEvents(&segmenter, quiet, seconds: 0.45)
        guard case let .startSpeculative(firstEnd) = pause.first else {
            return XCTFail("expected speculative start")
        }
        // Quiet -24 dBFS trailing word arrives before key-up -> must cancel speculative.
        let quietWord = feedEvents(&segmenter, minus24dBFS, seconds: 0.6)
        XCTAssertEqual(quietWord, [.cancelSpeculative], "-24 dBFS word must cancel stale speculative cut")
        // Next pause includes the quiet word + generous trailing pad.
        let finalPause = feedEvents(&segmenter, quiet, seconds: 0.5)
        guard case let .startSpeculative(finalEnd) = finalPause.first else {
            return XCTFail("expected speculative start after quiet trailing word")
        }
        XCTAssertGreaterThan(finalEnd, firstEnd + samples(0.6))
    }

    func testSpeculativeRespectsSubmissionFloorAndPromotesOnLongPause() {
        // Under minimumSubmission (2 s): never speculates.
        var short = SpeechSegmenter()
        _ = feedEvents(&short, speech, seconds: 1.0)
        XCTAssertEqual(feedEvents(&short, quiet, seconds: 0.8), [])

        // Long take (>= 15 s): speculative fires at 350 ms, then permanent commit at 700 ms.
        var long = SpeechSegmenter()
        _ = feedEvents(&long, speech, seconds: 16.0)
        let events = feedEvents(&long, quiet, seconds: 1.0)
        XCTAssertEqual(events.count, 2)
        guard case .startSpeculative = events.first,
              case .commit = events.last else {
            return XCTFail("expected [.startSpeculative, .commit], got \(events)")
        }
        XCTAssertFalse(long.isSpeculativeActive)
    }

    func testSpeculativeCanBeDisabledAndPostCutReuseValidation() {
        var disabled = SpeechSegmenter(parameters: .init(speculativePause: .zero))
        _ = feedEvents(&disabled, speech, seconds: 5.0)
        XCTAssertEqual(feedEvents(&disabled, quiet, seconds: 1.0), [])

        // Post-cut reuse helper: silent tail passes, -24 dBFS post-cut speech fails.
        var silentTail = [Float](repeating: 0.3, count: samples(4.5))
        silentTail.append(contentsOf: [Float](repeating: 0.0, count: samples(0.6)))
        XCTAssertTrue(
            SpeechSegmenter.canReuseSpeculative(
                samples: silentTail,
                consumedSamples: 0,
                speculativeBaseOffset: 0,
                speculativeSampleCount: samples(4.85),
                minimumSubmissionSamples: samples(2.0),
                speechPeak: SpeechSegmenter.Parameters.defaultSpeechPeak
            )
        )
        var speechTail = silentTail
        for i in samples(4.9)..<samples(5.05) { speechTail[i] = 0.063 } // -24 dBFS
        XCTAssertFalse(
            SpeechSegmenter.canReuseSpeculative(
                samples: speechTail,
                consumedSamples: 0,
                speculativeBaseOffset: 0,
                speculativeSampleCount: samples(4.85),
                minimumSubmissionSamples: samples(2.0),
                speechPeak: SpeechSegmenter.Parameters.defaultSpeechPeak
            )
        )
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
