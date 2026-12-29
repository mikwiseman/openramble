@testable import DictationCore
import XCTest

final class MicrophoneHolesTests: XCTestCase {
    /// 10 ms at 48 kHz, and when it came.
    private struct Cycle {
        var isSilent = false, at: Double?
        static func many(_ count: Int, isSilent: Bool = false) -> [Cycle] {
            (0..<count).map { _ in Cycle(isSilent: isSilent) }
        }
    }

    private func missing(_ cycles: [Cycle], stride: Int = 1) -> Double {
        var holes = MicrophoneHoles()
        for cycle in cycles {
            // The other channels never decide.
            let samples = (0..<480 * stride).map { $0 % stride == 0 ? (cycle.isSilent ? 0 : Float(0.01)) : 0.5 }
            samples.withUnsafeBufferPointer {
                holes.hear($0, stride: stride, sampleRate: 48_000, hostSeconds: cycle.at)
            }
        }
        return holes.missing / .seconds(1)
    }

    func testZerosInTheMiddleAreAHole() {
        for stride in [1, 3] {
            // As on a MacBook on 29 December: 130 ms at the start, 160 ms in the middle.
            let start = Cycle.many(13, isSilent: true), hole = Cycle.many(16, isSilent: true), sound = Cycle.many(60)
            XCTAssertEqual(missing(start + sound, stride: stride), 0, "waking up is no hole")
            XCTAssertEqual(missing(start + sound + hole + sound, stride: stride), 0.16, accuracy: 0.000_1)
            XCTAssertEqual(missing(sound + hole, stride: stride), 0.16, accuracy: 0.000_1, "the take may end in it")
            XCTAssertEqual(missing(sound + Cycle.many(1, isSilent: true) + sound, stride: stride), 0, "10 ms may be a quiet moment")
            XCTAssertEqual(missing(start, stride: stride), 0, "nothing was ever heard")
        }
    }

    func testAClockThatLeapsIsAHole() {
        func cycles(_ leap: Double) -> [Cycle] {
            (0..<40).map { index in
                let at = 7 + Double(index) * 0.01
                return Cycle(at: index < 20 ? at : at + leap)
            }
        }
        XCTAssertEqual(missing(cycles(0)), 0)
        XCTAssertEqual(missing(cycles(0.013)), 0, "a clock may waver")
        XCTAssertEqual(missing(cycles(-0.2)), 0)
        XCTAssertEqual(missing(cycles(0.34)), 0.34, accuracy: 0.000_1)
        // Off for 200 ms, and then 130 ms of zeros.
        var both = cycles(0.2)
        for index in 20..<33 { both[index].isSilent = true }
        XCTAssertEqual(missing(both), 0.33, accuracy: 0.000_1)
    }
}
