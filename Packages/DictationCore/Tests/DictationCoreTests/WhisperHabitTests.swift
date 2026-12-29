@testable import DictationCore
import XCTest

final class WhisperHabitTests: XCTestCase {
    private let whisper = AimSigns([0.7, 0.2, 0.1, 0, 0, 0])!, voice = AimSigns([0, 0, 0.1, 0.9, 0, 0])!
    private let nobody = AimSigns([0, 0, 0, 0.003, 0.997, -30])!, faint = AimSigns([0.1, 0.05, 0.85, 0, 0, 0])!

    func testAWhisperBringsTheThreeAndTwoSpokenTakesEndIt() {
        var habit = WhisperHabit()
        XCTAssertFalse(habit.isWhispering, "whoever never whispered has the ordinary microphone")
        habit.heard([voice])
        XCTAssertFalse(habit.isWhispering)
        habit.heard([whisper])
        XCTAssertTrue(habit.isWhispering)
        habit.heard([voice])
        XCTAssertTrue(habit.isWhispering, "a whisper with some voice in it is still one")
        habit.heard([whisper])
        habit.heard([voice])
        XCTAssertTrue(habit.isWhispering)
        habit.heard([voice])
        XCTAssertFalse(habit.isWhispering)
    }

    func testNobodyAndNothingSayNothing() {
        var habit = WhisperHabit(isWhispering: true)
        for _ in 0..<5 {
            habit.heard([nobody])
            habit.heard([])
        }
        XCTAssertTrue(habit.isWhispering)
    }

    func testOneMicrophoneIsAskedMoreGently() {
        var habit = WhisperHabit()
        habit.heard([faint])
        XCTAssertFalse(habit.isWhispering)
        habit.heard([faint], fromOneMicrophone: true)
        XCTAssertTrue(habit.isWhispering)
    }

    func testOneWhisperedPieceOfALongTakeIsEnough() {
        var habit = WhisperHabit()
        habit.heard([voice, whisper, voice])
        XCTAssertTrue(habit.isWhispering)
    }

    func testTheFirstWhisperThatIsAskedForHasTheThree() {
        var habit = WhisperHabit()
        habit.expect()
        XCTAssertTrue(habit.isWhispering)
    }

    /// Beside others the three microphones are worth their price for a voice, too.
    func testOthersBesideTheVoiceBringTheThreeAndTwoQuietTakesEndIt() {
        let beside = AimSigns([0, 0, 0.98, 0.02, 0, 0])!
        var habit = WhisperHabit()
        habit.heard([voice], fromOneMicrophone: true)
        XCTAssertFalse(habit.isWorthAiming, "alone in the room the ordinary microphone does it")
        habit.heard([beside], fromOneMicrophone: true)
        XCTAssertTrue(habit.isWorthAiming)
        XCTAssertFalse(habit.isWhispering)
        habit.heard([voice])
        XCTAssertTrue(habit.isWorthAiming, "a colleague takes a breath")
        habit.heard([voice, beside, voice])
        habit.heard([voice])
        XCTAssertTrue(habit.isWorthAiming)
        habit.heard([nobody])
        habit.heard([])
        XCTAssertTrue(habit.isWorthAiming, "a take without a voice says nothing about the room")
        habit.heard([voice])
        XCTAssertFalse(habit.isWorthAiming)
    }

    func testAWhispererWhoSpeaksAloudBesideOthersKeepsTheThree() {
        let beside = AimSigns([0, 0, 0.98, 0.02, 0, 0])!
        var habit = WhisperHabit(isWhispering: true)
        XCTAssertTrue(habit.isWorthAiming)
        for _ in 0..<3 { habit.heard([beside]) }
        XCTAssertFalse(habit.isWhispering)
        XCTAssertTrue(habit.isWorthAiming)
    }

    /// A breath looks like a whisper, and an hour with others says little about the next take.
    func testOnlyTakesOfAnOrdinaryLengthTeachIt() {
        for (seconds, learns) in [(0.4, false), (0.99, false), (1, true), (12, true), (300, true), (301, false)] {
            XCTAssertEqual(WhisperHabit.learns(from: seconds), learns, "\(seconds) s")
        }
    }
}
