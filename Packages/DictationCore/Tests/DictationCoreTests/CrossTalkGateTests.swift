import XCTest
@testable import DictationCore

/// Echo is a delayed copy; the person is not. Decisions are made over a
/// window, held for a while, and never lose the person's first words.
final class CrossTalkGateTests: XCTestCase {
    /// Deterministic "speech": a fixed pseudo-random sequence.
    private func noise(_ count: Int, seed: UInt64, amplitude: Float) -> [Float] {
        var state = seed
        return (0..<count).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Float(state >> 40) / Float(1 << 24) * 2 - 1) * amplitude
        }
    }

    private func delayed(_ samples: [Float], by frames: Int, gain: Float) -> [Float] {
        (0..<samples.count).map { $0 < frames ? 0 : samples[$0 - frames] * gain }
    }

    private func mixed(_ a: [Float], _ b: [Float]) -> [Float] {
        zip(a, b).map(+)
    }

    func testTheSpeakersLeakingIntoTheMicrophoneIsAnEchoAtTheRightLag() {
        var gate = CrossTalkGate()
        let system = noise(5_120, seed: 1, amplitude: 0.2)
        // Half the level, 30 ms later, over a little room noise.
        let microphone = mixed(delayed(system, by: 480, gain: 0.5), noise(5_120, seed: 2, amplitude: 0.01))
        let verdict = gate.classify(microphone: microphone, system: system)
        XCTAssertTrue(verdict.isEcho)
        XCTAssertEqual(verdict.lagFrames ?? -1, 480, accuracy: 32)
        XCTAssertGreaterThan(verdict.correlation, 0.9)
    }

    /// Before there is enough context to decide, an active system side is
    /// taken as echo and a quiet one is not.
    func testBeforeEnoughContextAnActiveSystemSideIsTakenAsEcho() {
        var gate = CrossTalkGate()
        let system = noise(512, seed: 6, amplitude: 0.2)
        XCTAssertTrue(gate.classify(microphone: noise(512, seed: 7, amplitude: 0.1), system: system).isEcho)
        gate.reset()
        XCTAssertFalse(gate.classify(microphone: noise(512, seed: 7, amplitude: 0.1), system: noise(512, seed: 8, amplitude: 0.001)).isEcho)
    }

    /// In one room somebody who sits far from the Mac is quiet. In a call quiet sound
    /// leaks out of the loudspeakers or is a colleague at the next desk.
    func testAQuietVoiceBelongsToAMeetingInOneRoomAndNotToACall() {
        var gate = CrossTalkGate()
        let quiet = [Float](repeating: 0.01, count: 1_600), silence = [Float](repeating: 0.001, count: 1_600)
        func hears(_ system: [Float], blocks: Int = 1, _ peak: Float) -> Bool {
            for _ in 0..<blocks { _ = gate.classify(microphone: quiet, system: system) }
            return gate.mayBelong(peak: peak)
        }
        XCTAssertTrue(hears(silence, 0.01), "nobody has played anything yet")
        XCTAssertFalse(hears([Float](repeating: 0.01, count: 1_600), 0.01), "a call")
        XCTAssertTrue(gate.mayBelong(peak: 0.05), "the person is close to the Mac")
        XCTAssertFalse(hears(silence, blocks: 590, 0.01), "the other side listens")
        XCTAssertTrue(hears(silence, blocks: 10, 0.01), "it was only a sound the Mac made")
    }

    func testMismatchedOrEmptyBlocksAreNotEcho() {
        var gate = CrossTalkGate()
        XCTAssertFalse(gate.classify(microphone: [], system: []).isEcho)
        XCTAssertFalse(gate.classify(microphone: [0.1, 0.2], system: [0.1]).isEcho)
    }

    func testRMS() {
        XCTAssertEqual(CrossTalkGate.rms([Float]()), 0)
        XCTAssertEqual(CrossTalkGate.rms([0.5, -0.5, 0.5, -0.5] as [Float]), 0.5, accuracy: 0.0001)
    }
}
