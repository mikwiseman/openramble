import DictationCore
import Foundation
import XCTest

/// Generated blocks check the lesson timer and buffering. The enrollment gate still judges each piece.
final class VoiceLockTeachingRingTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000)
    private let floor = VoiceLockGate.defaultMinEnrollmentRMSDBFS

    func testQuietSpeechCanFillFourPiecesWithoutAFalsePause() {
        let ring = VoiceLockTeachingRing()
        var last = start
        let block = [Float](repeating: 0.0045, count: 960) // Approximately −47 dBFS.
        let needed = Int(VoiceLockLessonPiece.line * 16_000)
        var pieces: [Int] = []
        for tick in 1...236 {
            ring.append(block)
            _ = ring.poll(at: start.addingTimeInterval(Double(tick) * 0.06), lastActivity: &last, minimumDBFS: floor)
            if let piece = ring.takeIfAtLeast(needed) { pieces.append(piece.count) }
        }
        XCTAssertEqual(pieces, [56_640, 56_640, 56_640, 56_640])
    }

    func testActivityBetweenPollsSurvivesAQuietLastBlock() {
        let ring = VoiceLockTeachingRing()
        var last = start
        ring.append([Float](repeating: 0.008, count: 480))
        ring.append([Float](repeating: 0, count: 480))
        let tick = ring.poll(at: start.addingTimeInterval(6), lastActivity: &last, minimumDBFS: floor)
        XCTAssertEqual(tick.level, 0, "The display still shows the latest block.")
        XCTAssertTrue(tick.active)
        XCTAssertFalse(tick.silent)
        XCTAssertEqual(ring.takeIfAtLeast(960)?.count, 960)
    }

    func testStoppedCallbacksExpireAndOnlyFreshSpeechCanRestart() {
        let ring = VoiceLockTeachingRing()
        var last = start
        ring.append([Float](repeating: 0.04, count: 960))
        XCTAssertTrue(ring.poll(at: start, lastActivity: &last, minimumDBFS: floor).active)
        // No more callbacks. A stale meter reading must not keep the lesson alive.
        XCTAssertTrue(ring.poll(at: start.addingTimeInterval(6), lastActivity: &last, minimumDBFS: floor).silent)
        XCTAssertNil(ring.takeIfAtLeast(1))
        ring.append([Float](repeating: 0.002, count: 960))
        XCTAssertTrue(ring.poll(at: start.addingTimeInterval(7), lastActivity: &last, minimumDBFS: floor).silent)
        XCTAssertNil(ring.takeIfAtLeast(1))
        ring.append([Float](repeating: 0.0045, count: 960))
        let resumed = ring.poll(at: start.addingTimeInterval(8), lastActivity: &last, minimumDBFS: floor)
        XCTAssertTrue(resumed.active)
        XCTAssertFalse(resumed.silent)
        XCTAssertEqual(ring.takeIfAtLeast(1)?.count, 960)
    }

    /// An unplugged microphone sends nothing, a quiet one sends silence. Only
    /// the first ends the lesson.
    func testOnlyAMicrophoneThatSendsNothingIsGone() {
        let ring = VoiceLockTeachingRing()
        var last = start
        func poll(_ seconds: TimeInterval) -> (level: Float, active: Bool, silent: Bool, gone: Bool) {
            ring.poll(at: start.addingTimeInterval(seconds), lastActivity: &last, minimumDBFS: floor)
        }
        XCTAssertFalse(poll(0).gone, "it is still opening")
        for second in 1...10 {
            ring.append([Float](repeating: 0, count: 960))
            XCTAssertFalse(poll(TimeInterval(second)).gone)
        }
        XCTAssertTrue(poll(10).silent)
        XCTAssertFalse(poll(15.9).gone)
        XCTAssertTrue(poll(16).gone)
    }
}
