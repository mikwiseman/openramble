import DictationCore
import XCTest

/// A long recording asks "Still recording?" when its reason seems to be over,
/// and stops itself only when nobody answers.
final class LongRecordingWatchTests: XCTestCase {
    /// Feeds one look a second from `from` to `to` (recording time), with the
    /// same sound and call state throughout, and returns every decision that
    /// was not `.none`.
    private func run(
        _ watch: inout LongRecordingWatch,
        from: Int,
        to: Int,
        heard: Bool = false,
        call: Bool = false
    ) -> [(Int, LongRecordingWatch.Decision)] {
        var decisions: [(Int, LongRecordingWatch.Decision)] = []
        for second in from...to {
            let decision = watch.observe(at: TimeInterval(second), heard: heard, otherAppUsesMicrophone: call)
            if decision != .none { decisions.append((second, decision)) }
        }
        return decisions
    }

    func testTwoQuietMinutesAskOnce() {
        var watch = LongRecordingWatch()
        XCTAssertTrue(run(&watch, from: 0, to: 30, heard: true).isEmpty)
        let decisions = run(&watch, from: 31, to: 200)
        XCTAssertEqual(decisions.count, 1)
        XCTAssertEqual(decisions.first?.1, .ask(.silence))
        XCTAssertEqual(decisions.first?.0, 150, "asked two minutes after the last sound")
    }

    func testSpeechNeverLetsItAsk() {
        var watch = LongRecordingWatch()
        XCTAssertTrue(run(&watch, from: 0, to: 3_600, heard: true).isEmpty)
    }

    /// Short pauses between sentences are not silence worth a question.
    func testAPauseShorterThanTwoMinutesSaysNothing() {
        var watch = LongRecordingWatch()
        _ = run(&watch, from: 0, to: 10, heard: true)
        XCTAssertTrue(run(&watch, from: 11, to: 125).isEmpty)
        _ = run(&watch, from: 126, to: 130, heard: true)
        XCTAssertTrue(run(&watch, from: 131, to: 245).isEmpty)
    }

    func testFiveMinutesWithoutAnAnswerStopAndKeepOnlyTheSoundedPart() {
        var watch = LongRecordingWatch()
        _ = run(&watch, from: 0, to: 30, heard: true)
        let decisions = run(&watch, from: 31, to: 600)
        XCTAssertEqual(decisions.map(\.1), [.ask(.silence), .stop(keepingUntil: 32)])
        XCTAssertEqual(decisions.last?.0, 450, "two minutes to ask, five to wait")
        XCTAssertTrue(run(&watch, from: 601, to: 700).isEmpty, "a stopped watch says nothing more")
    }

    func testSoundWithdrawsASilenceQuestion() {
        var watch = LongRecordingWatch()
        _ = run(&watch, from: 0, to: 10, heard: true)
        XCTAssertEqual(run(&watch, from: 11, to: 200).map(\.1), [.ask(.silence)])
        XCTAssertEqual(watch.observe(at: 201, heard: true, otherAppUsesMicrophone: false), .withdraw)
        XCTAssertTrue(run(&watch, from: 202, to: 320).isEmpty)
    }

    func testKeepGoingRestartsTheWait() {
        var watch = LongRecordingWatch()
        _ = run(&watch, from: 0, to: 10, heard: true)
        XCTAssertEqual(run(&watch, from: 11, to: 140).map(\.1), [.ask(.silence)])
        watch.keepGoing(at: 140)
        XCTAssertTrue(run(&watch, from: 141, to: 259).isEmpty)
        XCTAssertEqual(run(&watch, from: 260, to: 260).map(\.1), [.ask(.silence)])
    }

    func testTheEndOfACallAsks() {
        var watch = LongRecordingWatch()
        XCTAssertTrue(run(&watch, from: 0, to: 60, heard: true, call: true).isEmpty)
        let decisions = run(&watch, from: 61, to: 70, heard: true, call: false)
        XCTAssertEqual(decisions.map(\.1), [.ask(.callEnded)])
        XCTAssertEqual(decisions.first?.0, 66, "the call has to stay gone a few seconds")
    }

    /// A blip of another app on the microphone is not a call.
    func testAMomentaryMicrophoneUserIsNotACall() {
        var watch = LongRecordingWatch()
        _ = run(&watch, from: 0, to: 10, heard: true)
        _ = run(&watch, from: 11, to: 11, heard: true, call: true)
        XCTAssertTrue(run(&watch, from: 12, to: 60, heard: true).isEmpty)
    }

    /// Fifteen seconds of a voice memo is not a call, so its end asks nothing.
    func testAShortUseOfTheMicrophoneIsNotACall() {
        var watch = LongRecordingWatch()
        _ = run(&watch, from: 0, to: 10, heard: true)
        XCTAssertTrue(run(&watch, from: 11, to: 25, heard: true, call: true).isEmpty)
        XCTAssertTrue(run(&watch, from: 26, to: 100, heard: true).isEmpty)
    }

    /// A headset switch drops the call for a moment; that is not its end.
    func testACallBackWithinSecondsIsTheSameCall() {
        var watch = LongRecordingWatch()
        _ = run(&watch, from: 0, to: 60, heard: true, call: true)
        _ = run(&watch, from: 61, to: 63, heard: true)
        XCTAssertTrue(run(&watch, from: 64, to: 120, heard: true, call: true).isEmpty)
    }

    /// People still talking after the call keep it going; it stops five
    /// minutes after the last sound with nobody answering.
    func testAfterACallEndsItStopsOnlyFiveMinutesAfterTheLastSound() {
        var watch = LongRecordingWatch()
        _ = run(&watch, from: 0, to: 60, heard: true, call: true)
        XCTAssertEqual(run(&watch, from: 61, to: 400, heard: true).map(\.1), [.ask(.callEnded)])
        let decisions = run(&watch, from: 401, to: 800)
        XCTAssertEqual(decisions.map(\.1), [.stop(keepingUntil: 402)])
        XCTAssertEqual(decisions.first?.0, 700)
    }

    func testACallThatComesBackWithdrawsTheQuestion() {
        var watch = LongRecordingWatch()
        _ = run(&watch, from: 0, to: 60, heard: true, call: true)
        XCTAssertEqual(run(&watch, from: 61, to: 70, heard: true).map(\.1), [.ask(.callEnded)])
        XCTAssertEqual(run(&watch, from: 71, to: 72, heard: true, call: true).map(\.1), [.withdraw])
    }

    /// Once someone said Keep going, the same ended call is not asked about
    /// again, but silence still is.
    func testKeepGoingAfterACallDoesNotAskAboutThatCallAgain() {
        var watch = LongRecordingWatch()
        _ = run(&watch, from: 0, to: 60, heard: true, call: true)
        XCTAssertEqual(run(&watch, from: 61, to: 70, heard: true).map(\.1), [.ask(.callEnded)])
        watch.keepGoing(at: 70)
        XCTAssertTrue(run(&watch, from: 71, to: 150, heard: true).isEmpty)
        XCTAssertEqual(run(&watch, from: 151, to: 300).map(\.1), [.ask(.silence)])
    }

    /// The cut never reaches before the last sound, nor past the recording.
    func testTheCutKeepsAShortTailAfterTheLastSound() {
        var watch = LongRecordingWatch()
        _ = run(&watch, from: 0, to: 0, heard: true)
        let decisions = run(&watch, from: 1, to: 500)
        XCTAssertEqual(decisions.last?.1, .stop(keepingUntil: LongRecordingWatch.tailKept))
    }
}
