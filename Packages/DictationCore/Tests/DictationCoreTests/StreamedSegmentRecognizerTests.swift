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

    func testSegmentsComeBackInTheOrderTheyWereCut() async {
        // Each segment takes longer than the one after it. Without ordering,
        // the fast ones would overtake and the sentence would come out
        // scrambled — which is the whole reason the chain exists.
        let recognizer = StreamedSegmentRecognizer { samples in
            let index = Int(samples.first ?? 0)
            try? await Task.sleep(for: .milliseconds(40 - index * 10))
            return ASRResult(
                text: "segment\(index)",
                audioDuration: 1,
                processingDuration: 0.01
            )
        }

        for index in 0..<4 { recognizer.submit([Float(index)]) }

        guard case let .recognized(texts) = await recognizer.finish() else {
            return XCTFail("expected the stream to have recognized everything")
        }
        XCTAssertEqual(texts, ["segment0", "segment1", "segment2", "segment3"])
    }

    /// A piece recognized while the person spoke still cost engine time, and
    /// one that is still running at key-up is waited for. Dropping it is how a
    /// 3.7-second take came to be logged with a quarter-second engine.
    func testTheEngineTimeOfEveryRecognizedSegmentIsKept() async {
        let recognizer = StreamedSegmentRecognizer { samples in
            ASRResult(text: "piece", audioDuration: 1, processingDuration: Double(samples.first ?? 0))
        }
        for seconds in [0.3, 3.0, 0.2] { recognizer.submit([Float(seconds)]) }
        _ = await recognizer.finish()
        XCTAssertEqual(recognizer.recognizedProcessingDuration, 3.5, accuracy: 0.0001)
    }

    func testOneDecodeRunsAtATime() async {
        // The runtime allows only one recognition in flight across every
        // session of a model, so overlapping here would corrupt decodes rather
        // than merely be untidy.
        let counter = ConcurrencyCounter()
        let recognizer = StreamedSegmentRecognizer { [counter] _ in
            counter.enter()
            defer { counter.leave() }
            try? await Task.sleep(for: .milliseconds(20))
            return ASRResult(text: "x", audioDuration: 1, processingDuration: 0)
        }
        for _ in 0..<5 { recognizer.submit([1]) }
        _ = await recognizer.finish()
        XCTAssertEqual(counter.peak, 1, "two decodes must never overlap")
    }

    func testAFailedSegmentPoisonsTheWholeStream() async {
        // Better a slower whole-take decode than a transcript quietly missing
        // its middle.
        let recognizer = StreamedSegmentRecognizer { samples in
            if samples.first == 2 { throw ASREngineError.modelsNotLoaded }
            return ASRResult(text: "ok", audioDuration: 1, processingDuration: 0)
        }
        for index in 0..<4 { recognizer.submit([Float(index)]) }

        guard case .failed = await recognizer.finish() else {
            return XCTFail("a failed segment must fail the stream, not be skipped")
        }
    }

    func testTranscriptsStayAlignedWithTheSegmentsEvenWhenOneIsSilent() async {
        // Alignment is load-bearing: the owner drops the last transcript and
        // re-recognizes it with the tail, and it finds that transcript by
        // index. A silent segment that vanished here would take the wrong one.
        let recognizer = StreamedSegmentRecognizer { samples in
            made(samples.first == 1 ? "" : "words")
        }
        recognizer.submit([0, 0])
        recognizer.submit([1])        // recognizes as nothing: all breath
        recognizer.submit([0, 0, 0])

        guard case let .recognized(texts) = await recognizer.finish() else {
            return XCTFail("expected success")
        }
        XCTAssertEqual(texts, ["words", "", "words"])
        XCTAssertEqual(recognizer.submittedSampleCounts, [2, 1, 3])
    }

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

    func testNothingSubmittedIsAnEmptyStreamNotAFailure() async {
        let recognizer = StreamedSegmentRecognizer { _ in made("never") }
        guard case let .recognized(texts) = await recognizer.finish() else {
            return XCTFail("a take with no cuts is normal, not broken")
        }
        XCTAssertEqual(texts, [])
    }

    func testPartialTextPublishesIncrementallyAsSegmentsRecognize() async {
        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            var values: [String] = []
            func append(_ value: String) { lock.withLock { values.append(value) } }
        }
        let collector = Collector()
        let recognizer = StreamedSegmentRecognizer(
            transcribe: { samples in
                samples.count == 1 ? made("Hello") : (samples.count == 2 ? made("") : made("world"))
            },
            onPartialText: { collector.append($0) }
        )
        recognizer.submit([0])
        recognizer.submit([0, 0])
        recognizer.submit([0, 0, 0])
        _ = await recognizer.finish()
        XCTAssertEqual(collector.values, ["Hello", "Hello world"])
    }

    func testSpeculativeDecodeHitReturnsPrecomputedResult() async {
        let calls = ConcurrencyCounter()
        let recognizer = StreamedSegmentRecognizer { samples in
            calls.recordCall()
            return ASRResult(text: "five second take", audioDuration: Double(samples.count) / 16_000, processingDuration: 0.04)
        }
        let fiveSec = [Float](repeating: 0.3, count: 5 * 16_000)
        recognizer.submit(.startSpeculative(samples: fiveSec, baseOffset: 0))

        guard case let .recognized(texts) = await recognizer.finish() else {
            return XCTFail("expected success")
        }
        XCTAssertEqual(texts, [])
        let spec = recognizer.finishedSpeculativeResult
        XCTAssertEqual(spec?.baseOffset, 0)
        XCTAssertEqual(spec?.sampleCount, fiveSec.count)
        XCTAssertEqual(spec?.result.text, "five second take")
        XCTAssertEqual(calls.totalCalls, 1)
    }

    func testCancellingSpeculativeAbortsInFlightDecodeWithoutPoisoningStream() async {
        let aborted = AsyncFlag()
        let started = AsyncFlag()
        let recognizer = StreamedSegmentRecognizer { _ in
            started.signal()
            return try await withTaskCancellationHandler {
                try await Task.sleep(for: .seconds(5))
                return made("stale speculative")
            } onCancel: {
                aborted.signal()
            }
        }
        recognizer.submit(.startSpeculative(samples: [Float](repeating: 0.3, count: 40_000), baseOffset: 0))
        await started.wait()
        recognizer.submit(.cancelSpeculative)
        await aborted.wait()

        // Stream remains completely healthy after speculative cancellation.
        guard case let .recognized(texts) = await recognizer.finish() else {
            return XCTFail("cancelling a speculative decode must never poison the stream")
        }
        XCTAssertEqual(texts, [])
        XCTAssertNil(recognizer.finishedSpeculativeResult)
    }

    /// Read from three joined microphones, and the take ends as the first one's
    /// sound, or the other way round: then the text of the pause isn't the take's.
    func testAPauseReadFromOtherMicrophonesIsReadAgain() async {
        func tone(_ pitch: Float) -> [Float] { (0..<70_400).map { 0.2 * sinf(2 * .pi * pitch * Float($0) / 16_000) } }
        let read = tone(200), quiet = [Float](repeating: 0.0001, count: 9_600)
        for (take, isKept, name) in [
            (read, true, "only more silence"),
            (zip(read, tone(330)).map { $0 + 0.1 * $1 }, true, "joined once more over a longer stretch"),
            (tone(330), false, "another sound"),
            (read.map { 0.6 * $0 }, false, "the first microphone, softer or louder"),
        ] {
            let recognizer = StreamedSegmentRecognizer { _ in made("read at the pause") }
            recognizer.submit(.startSpeculative(samples: read, baseOffset: 0))
            recognizer.cancelSpeculativeIfInvalid(for: take + quiet, consumedSamples: 0, minimumSubmissionSamples: 32_000)
            _ = await recognizer.finish()
            XCTAssertEqual(recognizer.finishedSpeculativeResult != nil, isKept, name)
        }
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

private final class AsyncFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            guard !signaled else { return [] }
            signaled = true
            let w = waiters
            waiters.removeAll()
            return w
        }
        toResume.forEach { $0.resume() }
    }

    func wait() async {
        await withCheckedContinuation { cont in
            let done: Bool = lock.withLock {
                if signaled { return true }
                waiters.append(cont)
                return false
            }
            if done { cont.resume() }
        }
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
