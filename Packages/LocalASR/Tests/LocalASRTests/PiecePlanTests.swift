import XCTest
@testable import LocalASR

/// The tests of `apps/cli/src/plan.rs`, on the same synthetic envelopes and
/// with the same expected pieces, so the Mac and the server cut one way.
final class PiecePlanTests: XCTestCase {
    private let s = PiecePlan.framesPerSecond
    private let speechLevel: Float = 0.1

    /// Speech-like loudness: never quiet, never flat. The server's generator.
    private func speech(_ seconds: Int, seed: UInt32) -> [Float] {
        var state = seed &* 2_654_435_761 &+ 1
        return (0..<seconds * s).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return speechLevel * (0.6 + 0.8 * Float(state >> 8) / Float(1 << 24))
        }
    }

    /// Low steady noise, as a quiet room records.
    private func room(_ seconds: Int) -> [Float] {
        (0..<seconds * s).map { 0.002 * (1 + 0.02 * (Float($0 % 7) - 3)) }
    }

    private func put(_ envelope: inout [Float], at seconds: Float, _ words: [Float]) {
        let at = Int(seconds * Float(s))
        envelope.replaceSubrange(at..<at + words.count, with: words)
    }

    func testSilenceAndDigitalSilenceGiveNoPieces() {
        let quiet = room(60)
        XCTAssertEqual(PiecePlan.plan(quiet, span: 0..<quiet.count, cap: 20, gate: true), [])
        let zeros = [Float](repeating: 0, count: 60 * s)
        XCTAssertEqual(PiecePlan.plan(zeros, span: 0..<zeros.count, cap: 20, gate: true), [])
        XCTAssertEqual(PiecePlan.plan([], span: 0..<0, cap: 20, gate: true), [])
    }

    func testLongRegionsSplitIntoPiecesNearSixteenSeconds() {
        for (seconds, count) in [(12, 1), (20, 1), (30, 2), (60, 4), (240, 15)] {
            let envelope = speech(seconds, seed: UInt32(seconds))
            let pieces = PiecePlan.plan(envelope, span: 0..<envelope.count, cap: 20, gate: false)
            XCTAssertEqual(pieces.count, count, "\(seconds) s")
            XCTAssertTrue(pieces.allSatisfy { $0.count >= 10 * s && $0.count <= 20 * s }, "\(pieces)")
        }
    }

    func testTheGateNeverReachesOutsideTheSpan() {
        var envelope = room(60)
        put(&envelope, at: 20, speech(10, seed: 4))
        XCTAssertEqual(PiecePlan.plan(envelope, span: 20 * s + 10..<25 * s, cap: 20, gate: true),
                       [20 * s + 10..<25 * s])
    }
}
