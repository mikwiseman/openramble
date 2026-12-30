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
}
