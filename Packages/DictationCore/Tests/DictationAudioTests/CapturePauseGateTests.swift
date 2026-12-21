import XCTest
@testable import DictationAudio

final class CapturePauseGateTests: XCTestCase {
    private let voice = [Float](repeating: 0.5, count: 4)

    func testNothingSaidDuringAPauseReachesTheTake() {
        let gate = CapturePauseGate(seamSamples: 6)
        XCTAssertEqual(gate.admit(voice), voice)

        gate.setPaused(true)
        // A short silence keeps the words before and after apart, then nothing.
        XCTAssertEqual(gate.admit(voice), [0, 0, 0, 0])
        XCTAssertEqual(gate.admit(voice), [0, 0])
        XCTAssertEqual(gate.admit(voice), [])
        // Said twice is one pause, not a second silence.
        gate.setPaused(true)
        XCTAssertEqual(gate.admit(voice), [])

        gate.setPaused(false)
        XCTAssertEqual(gate.admit(voice), voice)
    }

    func testEveryPauseHasItsOwnSeam() {
        let gate = CapturePauseGate(seamSamples: 2)
        for _ in 0..<2 {
            gate.setPaused(true)
            XCTAssertEqual(gate.admit(voice), [0, 0])
            XCTAssertEqual(gate.admit(voice), [])
            gate.setPaused(false)
            XCTAssertEqual(gate.admit(voice), voice)
        }
    }
}
