import XCTest
@testable import DictationCore

final class CaptureStreamHealthTests: XCTestCase {
    func testQuietRoomWithThermalNoiseStaysHealthyIndefinitely() {
        var health = CaptureStreamHealth(kind: .bluetooth, startedAt: 0)
        // Even a barely-audible analog/codec noise floor is non-zero.
        let quietRoom = [Float](repeating: 0.000_05, count: 160)
        for step in 1...600 {
            let now = Double(step) * 0.5
            health.observe(samples: quietRoom, at: now)
            XCTAssertEqual(health.evaluate(at: now), .healthy, "at \(now)s")
        }
    }

    func testShortDigitalZerosDuringHeadsetBringupStayHealthy() {
        var health = CaptureStreamHealth(kind: .bluetooth, startedAt: 0)
        let zeros = [Float](repeating: 0, count: 160)
        for ms in stride(from: 200, through: 4_000, by: 200) {
            let now = Double(ms) / 1000
            health.observe(samples: zeros, at: now)
            XCTAssertEqual(health.evaluate(at: now), .healthy, "Bluetooth HFP gets startup grace at \(now)s")
        }
        health.observe(samples: [0, 0, 0.01, 0], at: 4.1)
        XCTAssertEqual(health.evaluate(at: 4.5), .healthy)
    }

    func testMidTakeBluetoothScoDropToDigitalZerosTriggersRecoveryThenFailure() {
        var health = CaptureStreamHealth(kind: .bluetooth, startedAt: 0)
        let speech = [Float](repeating: 0.1, count: 160)
        let zeros = [Float](repeating: 0, count: 160)

        // Healthy speech for 3 seconds, then SCO drops to exact zeros.
        for ms in stride(from: 100, through: 3_000, by: 100) {
            health.observe(samples: speech, at: Double(ms) / 1000)
        }
        XCTAssertEqual(health.evaluate(at: 3.0), .healthy)

        // Exact zeros from 3.1s onward.
        for ms in stride(from: 3_100, through: 5_900, by: 100) {
            health.observe(samples: zeros, at: Double(ms) / 1000)
        }
        XCTAssertEqual(health.evaluate(at: 5.9), .healthy)

        health.observe(samples: zeros, at: 6.1)
        XCTAssertEqual(health.evaluate(at: 6.1), .recover(.silentDigitalStream))

        // Input restarts, still delivers only exact zeros -> fail after grace.
        health.noteInputRestarted(kind: .bluetooth, at: 6.2)
        for ms in stride(from: 6_300, through: 10_600, by: 100) {
            health.observe(samples: zeros, at: Double(ms) / 1000)
        }
        XCTAssertEqual(health.evaluate(at: 10.6), .healthy)

        health.observe(samples: zeros, at: 10.8)
        XCTAssertEqual(health.evaluate(at: 10.8), .failed(.silentDigitalStream))
    }

    func testRecoveryThatRestoresRealAudioResetsAttemptBudgetUpToTotalCap() {
        var health = CaptureStreamHealth(kind: .bluetooth, startedAt: 0)
        let speech = [Float](repeating: 0.1, count: 160)
        let zeros = [Float](repeating: 0, count: 160)

        // First drop at t=1s -> recover at t=4.1s.
        health.observe(samples: speech, at: 1.0)
        health.observe(samples: zeros, at: 1.1)
        health.observe(samples: zeros, at: 4.1)
        XCTAssertEqual(health.evaluate(at: 4.1), .recover(.silentDigitalStream))

        // Restart succeeds and real audio returns.
        health.noteInputRestarted(kind: .bluetooth, at: 4.2)
        health.observe(samples: speech, at: 4.5)
        XCTAssertEqual(health.evaluate(at: 4.6), .healthy)

        // A later drop 30s into the same take gets a fresh recovery attempt.
        health.observe(samples: zeros, at: 35.0)
        health.observe(samples: zeros, at: 38.0)
        XCTAssertEqual(health.evaluate(at: 38.0), .recover(.silentDigitalStream))
    }

    func testNoCallbacksAtStartupOrMidTakeTriggersRecoveryThenFailure() {
        var health = CaptureStreamHealth(kind: .builtIn, startedAt: 0)
        XCTAssertEqual(health.evaluate(at: 2.9), .healthy)
        XCTAssertEqual(health.evaluate(at: 3.0), .recover(.noAudioArriving))

        health.noteInputRestarted(kind: .builtIn, at: 3.1)
        XCTAssertEqual(health.evaluate(at: 6.0), .healthy)
        XCTAssertEqual(health.evaluate(at: 6.1), .failed(.noAudioArriving))

        // Mid-take stall: callbacks were arriving, then stop completely.
        var mid = CaptureStreamHealth(kind: .builtIn, startedAt: 0)
        mid.observe(samples: [0.05], at: 0.2)
        XCTAssertEqual(mid.evaluate(at: 2.6), .healthy)
        XCTAssertEqual(mid.evaluate(at: 2.7), .recover(.noAudioArriving))
    }

    func testSwitchingFromBuiltInToBluetoothGrantsBluetoothInitialBringupGrace() {
        var health = CaptureStreamHealth(kind: .builtIn, startedAt: 0)
        health.observe(samples: [Float](repeating: 0.2, count: 160), at: 1.0)
        XCTAssertEqual(health.evaluate(at: 1.0), .healthy)

        // Mid-take switch to Bluetooth AirPods: HFP bring-up may deliver exact zeros
        // for up to bluetoothInitialDigitalSilence (4.5 s), longer than midTakeDigitalSilence (3.0 s).
        health.noteInputReconfigured(kind: .bluetooth, at: 1.5, mayBeginSilent: true)
        let zeros = [Float](repeating: 0, count: 160)
        for ms in stride(from: 1_700, through: 5_500, by: 200) {
            let t = Double(ms) / 1000
            health.observe(samples: zeros, at: t)
            XCTAssertEqual(health.evaluate(at: t), .healthy, "Bluetooth bring-up at t=\(t)")
        }
        health.observe(samples: zeros, at: 6.2)
        XCTAssertEqual(health.evaluate(at: 6.2), .recover(.silentDigitalStream))
    }
}
