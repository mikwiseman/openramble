import XCTest
@testable import DictationCore

/// Free rather than a method: these closures are `@Sendable` and an XCTestCase
/// is not, so capturing `self` to build a result would not compile.
private func made(_ text: String) -> ASRResult {
    ASRResult(text: text, audioDuration: 1, processingDuration: 0.01)
}

/// Segments are recognized while the person is still speaking, so the two
/// things that matter are that they come back in the right order and that a
/// failure never yields half a transcript.
final class StreamedSegmentRecognizerTests: XCTestCase {

    func testSubmissionsAfterFinishAreIgnored() async {
        let recognizer = StreamedSegmentRecognizer { _ in made("a") }
        recognizer.submit([0])
        _ = await recognizer.finish()

        recognizer.submit([0])
        guard case let .recognized(texts) = await recognizer.finish() else {
            return XCTFail("expected success")
        }
        XCTAssertEqual(texts, ["a"], "a late segment must not land after the tail")
    }

    func testCommittedSegmentMatchingSpeculativeReusesResultWithoutRedecoding() async {
        let calls = ConcurrencyCounter()
        let recognizer = StreamedSegmentRecognizer { samples in
            calls.recordCall()
            return ASRResult(text: "promoted piece", audioDuration: Double(samples.count) / 16_000, processingDuration: 0.05)
        }
        let seg = [Float](repeating: 0.3, count: 16 * 16_000)
        recognizer.submit(.startSpeculative(samples: seg, baseOffset: 0))
        // Promote same slice to permanent commit.
        recognizer.submit(.commit(seg))

        guard case let .recognized(texts) = await recognizer.finish() else {
            return XCTFail("expected success")
        }
        XCTAssertEqual(texts, ["promoted piece"])
        XCTAssertNil(recognizer.finishedSpeculativeResult)
        XCTAssertEqual(calls.totalCalls, 1, "promoting an identical speculative slice must not re-decode")
    }
}

/// Records the highest number of callers inside the block at once.
private final class ConcurrencyCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private(set) var peak = 0
    private(set) var totalCalls = 0

    func recordCall() {
        lock.withLock { totalCalls += 1 }
    }

    func enter() {
        lock.withLock {
            current += 1
            peak = max(peak, current)
        }
    }

    func leave() {
        lock.withLock { current -= 1 }
    }
}
