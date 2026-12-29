import XCTest

/// Stopping on silence, and the several ways that could go wrong.
final class SilencePolicyTests: XCTestCase {
    private let loud: Float = 0.5
    private let quiet: Float = 0.001

    private func at(_ seconds: Double, from start: ContinuousClock.Instant) -> ContinuousClock.Instant {
        start.advanced(by: .milliseconds(Int(seconds * 1000)))
    }

    func testEachDelayWaitsUntilItsOwnBoundaryAfterSpeech() {
        XCTAssertEqual(SilencePolicy.Wait.allCases.map(\.rawValue), [0, 2, 5, 10, 30])
        for wait in SilencePolicy.Wait.allCases {
            var policy = SilencePolicy()
            let t = ContinuousClock.now
            XCTAssertFalse(policy.observe(peak: quiet, at: t, wait: wait))
            XCTAssertFalse(policy.observe(peak: quiet, at: t + .seconds(80), wait: wait))
            XCTAssertFalse(policy.observe(peak: loud, at: t + .seconds(81), wait: wait))
            let start = t + .seconds(82)
            XCTAssertFalse(policy.observe(peak: quiet, at: start, wait: wait))
            let end = start + .seconds(wait == .manual ? 120 : wait.rawValue)
            XCTAssertFalse(policy.observe(peak: quiet, at: end - .milliseconds(1), wait: wait))
            XCTAssertEqual(policy.observe(peak: quiet, at: end, wait: wait), wait != .manual)
        }
    }

    func testExistingSwitchKeepsItsMeaning() {
        for seconds in [0, -1, 1, 2, 3, 40, 999] {
            XCTAssertEqual(SilencePolicy.Wait(enabled: true, seconds: seconds), .two)
        }
        for seconds in [0, 2, 5, 10, 30] {
            XCTAssertEqual(SilencePolicy.Wait(enabled: false, seconds: seconds), .manual)
        }
    }

    func testSteadyHumEndsNothingUntilAfterSpeechAndTheFullWait() {
        for wait in SilencePolicy.Wait.allCases {
            var policy = SilencePolicy()
            let start = ContinuousClock.now
            for frame in 0...40 {
                XCTAssertFalse(policy.observe(peak: 0.032, at: start + .milliseconds(100 * frame), wait: wait))
            }
            XCTAssertFalse(policy.observe(peak: 0.24, at: start + .seconds(5), wait: wait))
            let quiet = start + .seconds(6)
            let frames = wait == .manual ? 40 : wait.rawValue * 10
            for frame in 0..<frames {
                let hum: Float = frame.isMultiple(of: 2) ? 0.032 : 0.029
                XCTAssertFalse(policy.observe(peak: hum, at: quiet + .milliseconds(100 * frame), wait: wait))
            }
            let end = quiet + .milliseconds(100 * frames)
            XCTAssertEqual(policy.observe(peak: 0.031, at: end, wait: wait), wait != .manual)
        }
    }

    func testHumDyingAwayBeforeTheFirstWordCannotEndTheTake() {
        var policy = SilencePolicy()
        let start = ContinuousClock.now
        for frame in 0...30 {
            XCTAssertFalse(policy.observe(peak: 0.032, at: start + .milliseconds(100 * frame)))
        }
        XCTAssertFalse(policy.hasHeardSpeech)
        XCTAssertFalse(policy.observe(peak: quiet, at: start + .seconds(4)))
        XCTAssertFalse(policy.observe(peak: quiet, at: start + .seconds(6)))
    }

    func testASoftFirstWordCanStillEndInAQuietRoom() {
        var policy = SilencePolicy()
        let start = ContinuousClock.now
        XCTAssertFalse(policy.observe(peak: 0.025, at: start))
        XCTAssertFalse(policy.observe(peak: quiet, at: start + .milliseconds(100)))
        XCTAssertTrue(policy.observe(peak: quiet, at: start + .milliseconds(2_100)))
    }

    func testASoftWordAboveTheHumRestartsTheWholePause() {
        var policy = SilencePolicy()
        let start = ContinuousClock.now
        XCTAssertFalse(policy.observe(peak: loud, at: start))
        for frame in 1...20 {
            XCTAssertFalse(policy.observe(peak: 0.03, at: start + .milliseconds(100 * frame)))
        }
        XCTAssertFalse(policy.observe(peak: 0.045, at: start + .milliseconds(2_100)))
        for frame in 22...41 {
            XCTAssertFalse(policy.observe(peak: 0.03, at: start + .milliseconds(100 * frame)))
        }
        XCTAssertTrue(policy.observe(peak: 0.03, at: start + .milliseconds(4_200)))
    }

    func testSoftSpeechIsNotLearnedAsTheRoom() {
        var policy = SilencePolicy()
        let start = ContinuousClock.now
        XCTAssertFalse(policy.observe(peak: loud, at: start))
        for frame in 1...60 {
            let voice: Float = frame.isMultiple(of: 3) ? 0.038 : 0.022
            XCTAssertFalse(policy.observe(peak: voice, at: start + .milliseconds(100 * frame)))
        }
        policy.reset()
        for frame in 1...40 {
            XCTAssertFalse(policy.observe(peak: 0.03, at: start + .seconds(7) + .milliseconds(100 * frame)))
        }
    }

    func testAQuietRoomCannotRiseToMatchASoftVoice() {
        var policy = SilencePolicy()
        let start = ContinuousClock.now
        XCTAssertFalse(policy.observe(peak: loud, at: start))
        for frame in 1...15 {
            XCTAssertFalse(policy.observe(peak: 0.019, at: start + .milliseconds(100 * frame)))
        }
        for frame in 16...50 {
            XCTAssertFalse(policy.observe(peak: 0.021, at: start + .milliseconds(100 * frame)))
        }
        XCTAssertFalse(policy.observe(peak: quiet, at: start + .seconds(6)))
        XCTAssertTrue(policy.observe(peak: quiet, at: start + .seconds(8)))
    }

    /// Speech, then a long enough pause, ends the take.
    func testScenario001() {
        var policy = SilencePolicy()
        let start = ContinuousClock.now
        XCTAssertFalse(policy.observe(peak: loud, at: start))
        XCTAssertFalse(policy.observe(peak: quiet, at: at(0.5, from: start)))
        XCTAssertFalse(policy.observe(peak: quiet, at: at(1.5, from: start)))
        XCTAssertTrue(policy.observe(peak: quiet, at: at(2.6, from: start)))
    }

    /// Silence before a word is said ends nothing.
    ///
    /// Starting hands-free in a quiet room would otherwise stop the recording
    /// before the person began, and the feature would look broken.
    func testScenario002() {
        var policy = SilencePolicy()
        let start = ContinuousClock.now
        for second in 0...10 {
            XCTAssertFalse(
                policy.observe(peak: quiet, at: at(Double(second), from: start)),
                "no speech yet, so there is nothing to end"
            )
        }
    }

    /// A pause between sentences is not an ending.
    ///
    /// The quiet clock restarts on the next word, so someone who thinks for a
    /// second and carries on keeps their recording.
    func testScenario003() {
        var policy = SilencePolicy()
        let start = ContinuousClock.now
        _ = policy.observe(peak: loud, at: start)
        _ = policy.observe(peak: quiet, at: at(1.0, from: start))
        XCTAssertFalse(policy.observe(peak: loud, at: at(1.8, from: start)))
        // The quiet clock restarts at the first quiet frame after the word —
        // here 3.0 — so two seconds run out at 5.0, not measured from the word.
        XCTAssertFalse(policy.observe(peak: quiet, at: at(3.0, from: start)))
        XCTAssertFalse(policy.observe(peak: quiet, at: at(4.0, from: start)))
        XCTAssertTrue(policy.observe(peak: quiet, at: at(5.1, from: start)))
    }

    /// A new take starts from nothing, or the previous one's silence would end
    /// it before a word was said.
    func testScenario004() {
        var policy = SilencePolicy()
        let start = ContinuousClock.now
        _ = policy.observe(peak: loud, at: start)
        _ = policy.observe(peak: quiet, at: at(1.0, from: start))
        policy.reset()
        XCTAssertFalse(policy.hasHeardSpeech)
        XCTAssertNil(policy.quietSince)
        XCTAssertFalse(policy.observe(peak: quiet, at: at(9.0, from: start)))
    }

    /// The threshold separates a room from a voice rather than silence from
    /// sound: a quiet room is never exactly zero.
    func testScenario005() {
        var policy = SilencePolicy()
        let start = ContinuousClock.now
        _ = policy.observe(peak: loud, at: start)
        // A plausible noise floor still counts as quiet.
        XCTAssertFalse(policy.observe(peak: 0.015, at: at(0.5, from: start)))
        XCTAssertTrue(policy.observe(peak: 0.015, at: at(3.0, from: start)))
    }
}
