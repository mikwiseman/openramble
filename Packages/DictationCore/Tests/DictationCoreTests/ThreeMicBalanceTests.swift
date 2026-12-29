@testable import DictationCore
import XCTest

final class ThreeMicBalanceTests: XCTestCase {
    /// As a healthy MacBook has them: the second 3 dB below, the third a little above.
    private func take(_ decibels: [Double] = [0, -3, 0.3], count: Int = 16_000) -> [[Float]] {
        decibels.map { level in
            let loud: Double = 0.01 * pow(10, level / 20)
            return (0..<count).map { index -> Float in
                let time = Double(index)
                return Float(loud * sin(0.09 * time) * (0.5 + 0.5 * sin(time / 900)))
            }
        }
    }

    func testHealthyMicrophonesAreEven() {
        XCTAssertEqual(ThreeMicBalance.of(take()), .even)
        XCTAssertEqual(ThreeMicBalance.of(take([0, -4.8, 2.1])), .even)
        XCTAssertEqual(ThreeMicBalance.of(take(count: 100)), .even)
    }

    func testAKnockOnOneMicrophoneIsNoFault() {
        var knocked = take()
        for index in 4_000..<7_000 { knocked[2][index] *= 100 }
        XCTAssertEqual(ThreeMicBalance.of(knocked), .even)
    }

    func testMicrophoneOneGivesWayOnlyWhenBothOthersHearFarMore() {
        XCTAssertEqual(ThreeMicBalance.of(take([-8, -3, 0.3])), .instead(2))
        XCTAssertEqual(ThreeMicBalance.of(take([-60, -3, 0.3])), .instead(2))
        XCTAssertEqual(ThreeMicBalance.of(take([-40, 0, -12])), .instead(1))
        XCTAssertEqual(ThreeMicBalance.of(take([0, -13, 0.3])), .first)
        XCTAssertEqual(ThreeMicBalance.of(take([0, -3, -30])), .first)
        XCTAssertEqual(ThreeMicBalance.of(take([0, -3, 30])), .first, "a noisy one is no better ear")
    }

    func testDeadMicrophones() {
        let live = take(), dead = [Float](repeating: 0, count: live[0].count)
        XCTAssertEqual(ThreeMicBalance.of([dead, live[1], live[2]]), .instead(2))
        XCTAssertEqual(ThreeMicBalance.of([dead, dead, live[2]]), .instead(2))
        XCTAssertEqual(ThreeMicBalance.of([dead, live[1], dead]), .instead(1))
        XCTAssertEqual(ThreeMicBalance.of([live[0], dead, live[2]]), .first)
        XCTAssertEqual(ThreeMicBalance.of([live[0], dead, dead]), .first)
        XCTAssertEqual(ThreeMicBalance.of([dead, dead, dead]), .even, "silence is silence in all of them")
    }

    func testTheMomentBeforeTheMicrophonesRunDoesNotCount() {
        let start = [Float](repeating: 0, count: 40_000)
        XCTAssertEqual(ThreeMicBalance.of(take([-20, -3, 0.3]).map { start + $0 }), .instead(2))
    }

    func testWhatCannotBeComparedStaysMicrophoneOne() {
        XCTAssertEqual(ThreeMicBalance.of([]), .first)
        XCTAssertEqual(ThreeMicBalance.of([[], [], []]), .first)
        XCTAssertEqual(ThreeMicBalance.of([[0.1], [0.1], []]), .first)
        var broken = take()
        broken[0] = broken[0].map { _ in .nan }
        XCTAssertEqual(ThreeMicBalance.of(broken), .instead(2))
    }
}
