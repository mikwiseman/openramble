import DictationCore
import XCTest
@testable import OpenRamble

final class LiveTakeTests: XCTestCase {
    private static let frame = 1_600  // a tenth of a second

    /// Feeds whole seconds of speech or quiet, a tenth of a second at a time,
    /// and returns every step the rule asked for.
    private func feed(_ rule: inout LiveTake, speech seconds: Double, looks: Bool = true) -> [LiveTake.Step] {
        feed(&rule, peak: 0.3, seconds: seconds, looks: looks)
    }

    private func feed(_ rule: inout LiveTake, quiet seconds: Double, looks: Bool = true) -> [LiveTake.Step] {
        feed(&rule, peak: 0, seconds: seconds, looks: looks)
    }

    private func feed(_ rule: inout LiveTake, peak: Float, seconds: Double, looks: Bool) -> [LiveTake.Step] {
        (0..<Int((seconds * 10).rounded())).compactMap { _ in
            rule.hear(peak: peak, count: Self.frame, looks: looks)
        }
    }

    func testABreathAfterSpeechIsTimeForALook() {
        var rule = LiveTake()
        XCTAssertEqual(feed(&rule, speech: 3), [])
        XCTAssertEqual(feed(&rule, quiet: 0.2), [], "shorter than a breath")
        XCTAssertEqual(feed(&rule, quiet: 0.1), [.look(samples: 52_800)], "everything heard so far")
    }

    func testOneLookForOneBreath() {
        var rule = LiveTake()
        _ = feed(&rule, speech: 3)
        XCTAssertEqual(feed(&rule, quiet: 2).count, 1, "a long silence is not looked at again")
        _ = feed(&rule, speech: 1)
        XCTAssertEqual(feed(&rule, quiet: 0.3), [.look(samples: 100_800)])
    }

    func testTooLittleAudioIsNotLookedAt() {
        var rule = LiveTake()
        _ = feed(&rule, speech: 1)
        XCTAssertEqual(feed(&rule, quiet: 0.5), [], "under two seconds the engine cannot be trusted")
        // Once enough has been heard, the same silence earns the look.
        XCTAssertEqual(feed(&rule, quiet: 0.5), [.look(samples: 32_000)])
    }

    func testALookThatMayNotHappenYetWaitsForItsTurn() {
        var rule = LiveTake()
        _ = feed(&rule, speech: 3)
        XCTAssertEqual(feed(&rule, quiet: 1, looks: false), [], "another look is still being recognized")
        XCTAssertEqual(feed(&rule, quiet: 0.1), [.look(samples: 65_600)], "the breath was not used up")
    }

    func testSilenceBeforeTheFirstWordIsNotABreath() {
        var rule = LiveTake()
        XCTAssertEqual(feed(&rule, quiet: 5), [])
    }

    func testEnoughAudioAndALongPauseMakeAPiece() {
        var rule = LiveTake()
        _ = feed(&rule, speech: 16)
        let steps = feed(&rule, quiet: 1)
        // The steady look at 16 s already showed everything said, so the
        // breath has nothing new to show. The piece comes once the pause is
        // 0.7 s long, and ends in the middle of the pause heard so far.
        XCTAssertEqual(steps, [.keep(samples: 261_600)])
        XCTAssertEqual(rule.waiting, 16_000 * 17 - 261_600, "the rest of the pause waits with what comes next")
    }

    func testAPauseInAShortTakeIsOnlyALook() {
        var rule = LiveTake()
        _ = feed(&rule, speech: 7)
        XCTAssertEqual(feed(&rule, quiet: 3), [.look(samples: 116_800)], "nothing is cut before 15 seconds")
    }

    func testAfterAPieceTheNextLookNeedsNewSpeech() {
        var rule = LiveTake()
        _ = feed(&rule, speech: 16)
        _ = feed(&rule, quiet: 1)
        XCTAssertEqual(feed(&rule, quiet: 3), [], "only silence waits")
        _ = feed(&rule, speech: 3)
        XCTAssertEqual(feed(&rule, quiet: 0.3).count, 1)
    }

    func testSpeechThatNeverPausesIsNeverCutAndGivesUpAfterAMinute() {
        var rule = LiveTake()
        let steps = feed(&rule, speech: 60)
        XCTAssertFalse(steps.contains { if case .keep = $0 { true } else { false } }, "never cut through speech")
        XCTAssertEqual(feed(&rule, speech: 0.1), [.giveUp])
        XCTAssertEqual(feed(&rule, quiet: 5), [], "and stays given up")
    }

    func testMoreThanThirtySecondsWaitingIsNotLookedAt() {
        var rule = LiveTake(parameters: .init(pieces: .init(minimumPause: .seconds(5), relaxedPause: .seconds(5))))
        _ = feed(&rule, speech: 31)
        XCTAssertEqual(feed(&rule, quiet: 1), [], "it waits for the pause that makes it a piece")
    }

    func testAShortTailDoesNotStandAlone() {
        let rule = LiveTake()
        XCTAssertFalse(rule.standsAlone(16_000))
        XCTAssertFalse(rule.standsAlone(32_000))
        XCTAssertFalse(rule.standsAlone(44_160))
        XCTAssertFalse(rule.standsAlone(47_999))
        XCTAssertTrue(rule.standsAlone(48_000))
    }

    func testSpeechWithoutABreathIsLookedAtEveryFourSeconds() {
        var rule = LiveTake()
        let steps = feed(&rule, speech: 12.5)
        XCTAssertEqual(steps, [.look(samples: 64_000), .look(samples: 128_000), .look(samples: 192_000)])
    }

    func testTheFourSecondsCountFromWhenSpeechResumes() {
        var rule = LiveTake()
        _ = feed(&rule, speech: 3)
        _ = feed(&rule, quiet: 5)
        XCTAssertEqual(feed(&rule, speech: 0.1), [], "a long silence does not make the first new word a look")
        XCTAssertEqual(feed(&rule, speech: 3.8), [])
        XCTAssertEqual(feed(&rule, speech: 0.1), [.look(samples: 192_000)])
    }

    func testNoSteadyLookWhileAnotherIsBeingRecognized() {
        var rule = LiveTake()
        XCTAssertEqual(feed(&rule, speech: 5, looks: false), [])
        XCTAssertEqual(feed(&rule, speech: 0.1), [.look(samples: 81_600)], "the first chance after")
    }

    // MARK: - A quiet microphone

    // The app's microphone puts a room near 0.01 and a voice near 0.2. The
    // keyboard hears through a web page, whose sound arrives about 25 dB
    // quieter: the room near 0.0007, the same voice near 0.009, under the
    // 0.02 the pause rule calls speech.

    func testUnraisedTheKeyboardsQuietVoiceIsNeverHeard() {
        var rule = LiveTake()
        _ = feed(&rule, peak: 0.0007, seconds: 0.4, looks: true)
        _ = feed(&rule, peak: 0.009, seconds: 3, looks: true)
        XCTAssertEqual(
            feed(&rule, peak: 0.0007, seconds: 0.3, looks: true), [],
            "no speech is heard, so nothing appears until the take ends"
        )
    }

    func testRaisedTheKeyboardsQuietVoiceIsHeardAsSpeech() {
        var rule = LiveTake(parameters: .keyboard)
        XCTAssertEqual(feed(&rule, peak: 0.0007, seconds: 0.4, looks: true), [], "the room, before the first word")
        XCTAssertEqual(feed(&rule, peak: 0.009, seconds: 3, looks: true), [])
        XCTAssertEqual(
            feed(&rule, peak: 0.0007, seconds: 0.3, looks: true), [.look(samples: 59_200)],
            "a breath, and the words heard so far appear"
        )
    }

    func testRaisedTheKeyboardsQuietRoomIsStillAPause() {
        var rule = LiveTake(parameters: .keyboard)
        _ = feed(&rule, peak: 0.0007, seconds: 0.4, looks: true)
        _ = feed(&rule, peak: 0.009, seconds: 16, looks: true)
        let steps = feed(&rule, peak: 0.0007, seconds: 1, looks: true)
        XCTAssertTrue(steps.contains { if case .keep = $0 { true } else { false } }, "a pause in the quiet room is a pause")
    }

    func testTheAppsMicrophoneIsHeardAsItWasMeasured() {
        XCTAssertEqual(LiveTake.Parameters().lift, 1)
    }
}
