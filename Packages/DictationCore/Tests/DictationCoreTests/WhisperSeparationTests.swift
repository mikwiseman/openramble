import Foundation
import XCTest
@testable import DictationCore

@MainActor
final class WhisperSeparationTests: XCTestCase {
    private struct Judge: EnglishMouthGuard {
        var border: Float = 0.95
        func score(sound: EncoderTapFrames, mouth: [Float], face: [UInt8]) -> Float? {
            sound.frames.first
        }
    }

    private actor Calls {
        private(set) var count = 0
        func record() { count += 1 }
    }

    func testKnownWrongMouthAndScoreBoundaries() {
        // The synchronized colleague passed the old camera score (1.70).
        for strict in [true, false] {
            XCTAssertFalse(WhisperSeparation.agrees(owner: -2.186, residual: 1.732, strict: strict))
            XCTAssertTrue(WhisperSeparation.agrees(owner: 2.794, residual: -2.660, strict: strict))
            XCTAssertTrue(WhisperSeparation.agrees(owner: 0.95, residual: Float(0.95).nextDown, strict: strict))
            XCTAssertFalse(WhisperSeparation.agrees(owner: 0.95, residual: 0.95, strict: strict))
            XCTAssertFalse(WhisperSeparation.agrees(owner: Float(0.95).nextDown, residual: -1, strict: strict))
            XCTAssertFalse(WhisperSeparation.agrees(owner: 2, residual: 0, strict: strict))
            XCTAssertFalse(WhisperSeparation.agrees(owner: .nan, residual: -2, strict: strict))
            XCTAssertFalse(WhisperSeparation.agrees(owner: 1.1, residual: -.infinity, strict: strict))
            XCTAssertEqual(WhisperSeparation.agrees(owner: 1.1, residual: 0.95, strict: strict), !strict)
        }
    }

    func testTwoAlignedSourcesOrKeepAudio() async throws {
        enum Condition: CaseIterable, Sendable {
            case yes, changedTake, noWeight, revoked, revokedDuringRead, unavailable, missing, badFrame,
                 wrongWidth, wrongBorder, tooFewFaces, noResidual, clipped, invalid, wrongCount, bothFaces
        }
        let id = DictationSessionID()
        let samples: [Float] = (0..<(16 * 1_280)).map { $0.isMultiple(of: 2) ? 0.4 : 0.25 }
        let clean: [Float] = samples.indices.map { $0.isMultiple(of: 2) ? -0.05 : 0 }
        let half = try XCTUnwrap(HalfCleaned.mix(samples, with: clean))
        for test in Condition.allCases {
            let visible = test == .tooFewFaces ? 24 : 32
            let mouth = try XCTUnwrap(EnglishMouth(
                session: id, eyesSHA256: Data(repeating: 1, count: 32),
                pictures: Array(repeating: 0, count: 32 * 256),
                seen: Array(repeating: 1, count: visible) + Array(repeating: 0, count: 32 - visible),
                halfInput: Array(repeating: 0, count: 16 * 512), firstStep: 0
            ))
            let calls = Calls()
            let check = WhisperSeparation(strict: true, isCurrent: { test != .unavailable }) { kept, rejected in
                await calls.record()
                XCTAssertEqual(kept[0], 0.4, accuracy: 1e-5)
                XCTAssertEqual(kept[1], 0, accuracy: 1e-5)
                XCTAssertEqual(rejected[0], 0, accuracy: 1e-5)
                XCTAssertEqual(rejected[1], 0.25, accuracy: 1e-5)
                guard test != .missing else { return nil }
                let n = test == .badFrame ? 17 : 16
                let dim = test == .wrongWidth ? 256 : 1_024
                let other: Float = test == .bothFaces ? 1.1 : (test == .noWeight ? 0 : -0.5)
                return (EncoderTapFrames(frames: Array(repeating: 1.2, count: 16 * dim), frameCount: 16, dim: dim),
                        EncoderTapFrames(frames: Array(repeating: other, count: n * dim), frameCount: n, dim: dim))
            }
            var mixed = test == .noResidual ? samples : half
            if test == .clipped { mixed[0] = 1.1 }
            if test == .invalid { mixed[0] = .nan }
            if test == .wrongCount { mixed.removeLast() }
            let used = await check.permits(
                samples: samples, mixed: mixed, session: test == .changedTake ? DictationSessionID() : id,
                pictures: mouth, judge: Judge(border: test == .wrongBorder ? 0.9 : 0.95), frameCount: 16,
                valid: {
                    if test == .revokedDuringRead { return await calls.count == 0 }
                    return test != .revoked
                }
            )
            let reached = await calls.count
            XCTAssertEqual(used, test == .yes, "\(test)")
            let expectsRead: Set<Condition> = [.yes, .noWeight, .revokedDuringRead, .missing, .badFrame, .wrongWidth, .bothFaces]
            XCTAssertEqual(reached, expectsRead.contains(test) ? 1 : 0, "\(test)")
        }
    }
}
