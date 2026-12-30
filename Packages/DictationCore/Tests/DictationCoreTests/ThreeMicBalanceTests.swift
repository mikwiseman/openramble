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

    func testAKnockOnOneMicrophoneIsNoFault() {
        var knocked = take()
        for index in 4_000..<7_000 { knocked[2][index] *= 100 }
        XCTAssertEqual(ThreeMicBalance.of(knocked), .even)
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

    func testWhatCannotBeComparedStaysMicrophoneOne() {
        XCTAssertEqual(ThreeMicBalance.of([]), .first)
        XCTAssertEqual(ThreeMicBalance.of([[], [], []]), .first)
        XCTAssertEqual(ThreeMicBalance.of([[0.1], [0.1], []]), .first)
        var broken = take()
        broken[0] = broken[0].map { _ in .nan }
        XCTAssertEqual(ThreeMicBalance.of(broken), .instead(2))
    }
}
