import XCTest
import DictationCore

/// Same boundaries and event order as ramble_core::hebrew.
final class HebrewSwitchPolicyTests: XCTestCase {
    typealias Policy = HebrewSwitchPolicy
    typealias Reading = Policy.Reading

    private let weak = Reading(text: "word", tokens: [0.85])
    private let good = Reading(text: "שלום", tokens: [0.99])
    private let empty = Reading(text: "", tokens: [])

    private func started(_ samples: Int = 48_000, without flag: Int = -1) -> Policy {
        var p = Policy()
        p.begin(take: 1, samples: samples, enabled: flag != 0, voiceReady: flag != 1,
                hebrewReady: flag != 2, canRestore: flag != 3)
        return p
    }

    private func route(_ all: Double, _ supported: Double, _ samples: Int = 48_000) -> Policy {
        var p = started(samples)
        p.detected(take: 1, probabilities: (all, supported))
        return p
    }

    private func checked(_ reading: Reading?, duration: Double = 100, elapsed: Double = 110) -> Policy {
        var p = route(0.10, 0.60)
        p.heardVoice(take: 1, reading: reading, duration: duration, elapsed: elapsed)
        return p
    }

    func testReadinessBeforeDetection() {
        for flag in 0..<4 { XCTAssertEqual(started(without: flag).step, .readVoice) }
        XCTAssertEqual(started(15_999).step, .readVoice)
        XCTAssertEqual(started(16_000).step, .detect(samples: 16_000))
        XCTAssertEqual(started(600_000).step, .detect(samples: 48_000))
        var p = started()
        p.detected(take: 1, probabilities: nil)
        XCTAssertEqual(p.step, .readVoice)
    }

    func testProbabilityAndDurationBoundaries() {
        XCTAssertEqual(route(0.85, 1, 31_999).step, .checkVoice(maxSamples: 448_000))
        XCTAssertEqual(route(0.849999, 1, 31_999).step, .readVoice)
        XCTAssertEqual(route(0.85, 0.85, 32_000).step, .readHebrew(deadline: nil))
        XCTAssertEqual(route(0.8499999, 0.9).step, .readHebrew(deadline: nil))
        XCTAssertEqual(route(0.01, 0.20).step, .checkVoice(maxSamples: 448_000))
        XCTAssertEqual(route(0.009999, 0.20).step, .readVoice)
        XCTAssertEqual(route(0.01, 0.199999).step, .readVoice)
        for bad in [Double.nan, .infinity, -1, 1.01] {
            XCTAssertEqual(route(bad, 1).step, .readVoice)
            XCTAssertEqual(route(0.9, bad).step, .readVoice)
        }
        XCTAssertEqual(route(0.92, 0.9).step, .readVoice)
    }

    func testSuccessfulEmptyIsDifferentFromFailure() {
        XCTAssertEqual(checked(nil).step, .retry)
        XCTAssertEqual(checked(empty).step, .readHebrew(deadline: 149))
        XCTAssertEqual(checked(Reading(text: " ", tokens: [])).step, .retry)
        XCTAssertEqual(checked(Reading(text: "word", tokens: [])).step, .useVoice)
        XCTAssertEqual(checked(Reading(text: "word", tokens: [.nan])).step, .useVoice)
        XCTAssertEqual(checked(Reading(text: "word", tokens: [0.95])).step, .useVoice)
        XCTAssertEqual(checked(Reading(text: "word", tokens: [0.94])).step, .useVoice)
        // Mean .95 vetoes a switch even when the log mean is below -.07.
        let tokens = [0.4] + Array(repeating: 1.0, count: 11)
        XCTAssertEqual(checked(Reading(text: "word", tokens: tokens)).step, .useVoice)
        XCTAssertEqual(checked(weak, duration: .nan).step, .useVoice)
        XCTAssertEqual(checked(weak, elapsed: 150).step, .useVoice)
        XCTAssertEqual(checked(empty, duration: 0).step, .retry)
    }

    func testRecoveryLostWhileCheckingAndAfterEmptyVoice() {
        var p = checked(weak)
        p.heardHebrew(take: 1, reading: good, elapsed: 125, canRestore: false)
        XCTAssertEqual(p.step, .useVoice)
        var q = checked(empty)
        q.heardHebrew(take: 1, reading: good, elapsed: 125, canRestore: true)
        q.undo(take: 1)
        XCTAssertEqual(q.step, .readVoice)
        q.heardVoice(take: 1, reading: empty, duration: 100, elapsed: 240)
        XCTAssertEqual(q.step, .retry)
    }

    func testDirectRequiresHebrewLettersAndRecovery() {
        for bad in [nil, empty, Reading(text: "abc א", tokens: [1]),
                    Reading(text: "...", tokens: [1]), Reading(text: "א", tokens: [.nan])] {
            var p = route(0.85, 1)
            p.heardHebrew(take: 1, reading: bad, elapsed: 10, canRestore: true)
            XCTAssertEqual(p.step, .readVoice)
        }
        var p = route(0.85, 1)
        p.heardHebrew(take: 1, reading: good, elapsed: 10, canRestore: false)
        XCTAssertEqual(p.step, .readVoice)
        var q = route(0.85, 1)
        q.heardHebrew(take: 1, reading: Reading(text: "אֶ a!", tokens: [0.5]), elapsed: 10, canRestore: true)
        XCTAssertEqual(q.step, .useHebrew)
        q.undo(take: 1)
        XCTAssertEqual(q.step, .readVoice)
    }

    func testBorderNeedsBothConfidenceAndGain() {
        for bad in [nil, empty, Reading(text: "hello", tokens: [1]), Reading(text: "א", tokens: [0.899999]),
                    Reading(text: "א", tokens: [0] + Array(repeating: 1, count: 10))] {
            var p = checked(weak)
            p.heardHebrew(take: 1, reading: bad, elapsed: 140, canRestore: true)
            XCTAssertEqual(p.step, .useVoice)
        }
        var p = checked(Reading(text: "word", tokens: [0.92]))
        p.heardHebrew(take: 1, reading: Reading(text: "א", tokens: [0.95]), elapsed: 130, canRestore: true)
        XCTAssertEqual(p.step, .useVoice)
        var q = checked(empty)
        q.heardHebrew(take: 1, reading: Reading(text: "א", tokens: [0.90]), elapsed: 149, canRestore: true)
        XCTAssertEqual(q.step, .useHebrew)
    }

    func testDeadlineAndOldRepliesCannotReplaceVoice() {
        for elapsed in [149.001, Double.nan, 109] {
            var p = checked(weak)
            p.heardHebrew(take: 1, reading: good, elapsed: elapsed, canRestore: true)
            XCTAssertEqual(p.step, .useVoice)
        }
        var p = checked(empty)
        p.heardHebrew(take: 1, reading: nil, elapsed: 149, canRestore: true)
        p.heardHebrew(take: 1, reading: good, elapsed: 149, canRestore: true)
        XCTAssertEqual(p.step, .retry)
        p.begin(take: 2, samples: 32_000, enabled: true, voiceReady: true, hebrewReady: true, canRestore: true)
        p.detected(take: 1, probabilities: (1, 1))
        XCTAssertEqual(p.step, .detect(samples: 32_000))
        p.discard(take: 2)
        p.detected(take: 2, probabilities: (1, 1))
        XCTAssertEqual(p.step, .idle)
    }

    func testUndoUsesSameTakeAndPausesUntilNewSession() {
        var p = checked(weak)
        p.heardHebrew(take: 1, reading: good, elapsed: 149, canRestore: true)
        p.undo(take: 2)
        XCTAssertEqual(p.step, .useHebrew)
        p.undo(take: 1)
        XCTAssertEqual(p.step, .useVoice)
        p.discard(take: 1)
        p.begin(take: 2, samples: 48_000, enabled: true, voiceReady: true, hebrewReady: true, canRestore: true)
        XCTAssertEqual(p.step, .readVoice)
        p.heardVoice(take: 2, reading: empty, duration: 100, elapsed: 100)
        XCTAssertEqual(p.step, .retry)
    }
}
