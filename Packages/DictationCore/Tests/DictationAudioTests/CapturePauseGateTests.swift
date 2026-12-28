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

    func testCaptureStampsHonorPauseStateAtCaptureAcrossBacklog() {
        let gate = CapturePauseGate(seamSamples: 4)
        let beforePause = gate.currentStamp
        gate.setPaused(true)
        let duringPause = gate.currentStamp
        gate.setPaused(false)
        let afterResume = gate.currentStamp

        XCTAssertEqual(gate.admit(voice, at: beforePause), voice)
        XCTAssertEqual(gate.admit([Float](repeating: -0.5, count: 4), at: duringPause), [0, 0, 0, 0])
        XCTAssertEqual(gate.admit([Float](repeating: -0.5, count: 4), at: duringPause), [])
        XCTAssertEqual(gate.admit(voice, at: afterResume), voice)
        XCTAssertEqual(gate.committedSampleCount, 12)
    }

    func testHostClockSplitsCrossingBuffersAndPreservesSeamTimeline() {
        let gate = CapturePauseGate(seamSamples: 400)
        gate.setPaused(true, atHostSeconds: 2.025)
        gate.setPaused(false, atHostSeconds: 2.125)

        let slices0 = gate.planSlices(frameCount: 1_600, sampleRate: 16_000, bufferStartHostSeconds: 2.000)
        XCTAssertEqual(slices0, [.speech(0..<400), .silence(samples16k: 400)])

        var crossingResume = [Float](repeating: 0.4, count: 1_600)
        for i in 0..<400 { crossingResume[i] = -0.8 }
        let admitted = gate.admit(crossingResume, sampleRate: 16_000, bufferStartHostSeconds: 2.100)
        XCTAssertEqual(admitted.count, 1_200)
        XCTAssertTrue(admitted.allSatisfy { $0 == 0.4 })
    }
}
