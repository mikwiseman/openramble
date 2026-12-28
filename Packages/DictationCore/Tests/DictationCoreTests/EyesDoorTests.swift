@testable import DictationCore
import XCTest

final class EyesDoorTests: XCTestCase {
    /// Rows of the Lock from pairs of wide likeness and loudness.
    private func rows(_ steps: [(Float, Float)], voice: Float = 1) -> [Float] {
        steps.flatMap { [0.9, $0.0, $0.1, voice] }
    }

    func testItOpensBelowTheLimitOnly() {
        func isOpen(_ likeness: Float) -> Bool {
            EyesDoor.isOpen(EyesDoor.score(rows: rows((0..<10).map { (likeness, Float($0) / 10) })))
        }
        XCTAssertTrue(isOpen(0.3299))
        XCTAssertTrue(isOpen(-0.1))
        XCTAssertFalse(isOpen(0.33))
        XCTAssertFalse(isOpen(0.75))
        XCTAssertFalse(EyesDoor.isOpen(nil), "a take the Lock knows nothing of")
        XCTAssertNil(EyesDoor.score(rows: []))
        XCTAssertNil(EyesDoor.score(rows: [1, 2, 3]))
        XCTAssertNil(EyesDoor.score(rows: rows([(.nan, 0)])))
    }

    /// Only the loudest fifth counts, whether there is a voice in it or not.
    func testTheLoudestFifthCounts() throws {
        let steps: [(Float, Float)] = [(0.9, 0), (0.9, 1), (0.9, 2), (0.9, 3), (0, 4), (0.6, 5)]
        XCTAssertEqual(try XCTUnwrap(EyesDoor.score(rows: rows(steps))), 0.3, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(EyesDoor.score(rows: rows(steps, voice: 0))), 0.3, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(EyesDoor.score(rows: rows([(0.2, 1), (0.4, 1), (0.6, 1)]))), 0.4, accuracy: 1e-6, "all alike")
    }

    /// With several marks the spoken one is compared, not the one that won.
    func testTheSpokenMarkCounts() throws {
        let rows = rows([(0.8, -1), (0.7, -0.5), (0.6, 0), (0.5, 0.5), (0.4, 1)])
        XCTAssertEqual(try XCTUnwrap(EyesDoor.score(rows: rows)), 0.4, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(EyesDoor.score(rows: rows, spoken: [0.7, 0.6, 0, 0.4, 0.22])), 0.22, accuracy: 1e-6)
        XCTAssertNil(EyesDoor.score(rows: rows, spoken: [0.7]))
    }

    /// The same border as in the count the limit comes from.
    func testTheQuantileLiesBetweenTwoValues() throws {
        for (values, expected) in [([0.42], 0.42), ([4, 0, 2, 1, 3], 3.2), ([0, 1, 2, 3, 4, 5], 4), ([0.5, 0.5, 0.5], 0.5),
                                   ((0..<10).map(Double.init), 7.2)] as [([Double], Double)] {
            XCTAssertEqual(try XCTUnwrap(EyesDoor.quantile(0.8, of: values)), expected, accuracy: 1e-12)
        }
        XCTAssertNil(EyesDoor.quantile(0.8, of: []))
    }

    func testEnglish() {
        XCTAssertEqual(EyesDoor.common.count, 122)
        for text in ["Yes.", "The cat", "Don\u{2019}t do it!", "The cat is", "The big red dog", "I'm going to ship Friday.", "the a is ok я"] {
            XCTAssertTrue(EyesDoor.isEnglish(text), text)
        }
        for text in ["Hello", "The big cat", "The big red fast dog", "Привет, как дела сегодня?", "the a is привет", "", "   ...   "] {
            XCTAssertFalse(EyesDoor.isEnglish(text), text)
        }
    }

    /// With the corners of the mouth the number says more, and more is asked of it.
    func testTheMouthMadeTheSoundWhereItGoesWithIt() {
        func pictures(width: Float) -> EyesLearningCapture {
            EyesLearningCapture(
                cameraUID: nil, halfInputs: [], halfInputDimension: 0, totalSteps: 0, baseStep: 0, audioStepShift: 0,
                stepSeenMask: [], audioStartTime: 0,
                syncFrames: [
                    .init(timestampSeconds: 0, seen: false, mouth18x14: [], opening: 0, width: 0),
                    .init(timestampSeconds: 0.04, seen: true, mouth18x14: [UInt8](repeating: 9, count: 252), opening: 0, width: width)
                ]
            )
        }
        for (match, width, spoke) in [
            (9.2, 0.3, true), (6, 0.3, true), (5.9, 0.3, false), (-0.3, 0.3, false), (nil, 0.3, false),
            (4.5, 0, true), (4.4, 0, false), (nil, 0, false)
        ] as [(Double?, Float, Bool)] {
            XCTAssertEqual(EyesDoor.mouthSpoke(match, in: pictures(width: width)), spoke, "\(match ?? .nan), \(width)")
        }
    }
}
