import XCTest
@testable import DictationCore

@MainActor
final class FinalReadingPriorityTests: XCTestCase {
    private final class Trace: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [String] = []
        var order: [String] { lock.withLock { events } }
        func note(_ event: String) { lock.withLock { events.append(event) } }

        func hold() async {
            await withTaskCancellationHandler {
                note("early")
                try? await Task.sleep(for: .seconds(5))
            } onCancel: { self.note("cancel") }
        }
    }

    private actor Capture: AudioCapturing {
        private let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).wav")
        private let samples = [Float](repeating: 0.3, count: 26 * 16_000)
        private var send: (@Sendable (LiveSegmentEvent) -> Void)?
        private var hear: (@Sendable ([Float]) -> Void)?

        func setLiveAudioSink(_ sink: (@Sendable ([Float]) -> Void)?) { hear = sink }
        func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) { send = sink }
        func startRecording() async throws -> URL {
            hear?(samples)
            send?(.unbroken(samples: Array(samples.prefix(24 * 16_000)), baseOffset: 0))
            return file
        }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, 26) }
        func takeBufferedSamples() async -> [Float]? { samples }
        func abortRecording() async {}
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<15_000 where !condition() { try await Task.sleep(for: .milliseconds(4)) }
        XCTAssertTrue(condition())
    }

    func testReleaseStopsUnusedPartsBeforeAskingForTheWholeTake() async throws {
        for escape in [false, true] {
            let trace = Trace()
            let answer = ASRResult(text: "one final reading", audioDuration: 26, processingDuration: 0)
            let controller = DictationController(
                capture: Capture(), transcribe: { _ in answer },
                transcribeSamples: { _ in trace.note("final"); return answer },
                inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(), pipeline: { _ in TextPipeline() }
            )
            controller.secondEar = {
                var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }])
                source.leading = LeadingEarSource(voice: { _ in .init(mark: [], lock: [1, 1, 1, 1]) }) { _, _, _ in
                    await trace.hold()
                    return nil
                }
                return source
            }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            try await waitFor { controller.state == .listening && trace.order == ["early"] }
            if escape { controller.cancel() } else { controller.stop() }
            try await waitFor { controller.state == .idle }
            XCTAssertEqual(trace.order, escape ? ["early", "cancel"] : ["early", "cancel", "final"])
        }
    }

    func testAnEnglishReaderDisabledDuringTheTakeStopsBeforeFinalRecognition() async throws {
        let trace = Trace()
        let answer = ASRResult(text: "one final reading", audioDuration: 26, processingDuration: 0)
        let controller = DictationController(
            capture: Capture(), transcribe: { _ in answer },
            transcribeSamples: { _ in trace.note("final"); return answer },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(), pipeline: { _ in TextPipeline() }
        )
        controller.secondEar = {
            var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }])
            source.leadingEnglish = LeadingEnglishSource { _, _ in await trace.hold(); return nil }
            return source
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await waitFor { controller.state == .listening && trace.order == ["early"] }
        controller.secondEar = nil
        controller.stop()
        try await waitFor { controller.state == .idle }
        XCTAssertEqual(trace.order, ["early", "cancel", "final"])
    }

    func testDifferentFinalWordsCancelThePauseBeforeReadingAgain() async throws {
        let trace = Trace()
        let samples = [Float](repeating: 0.3, count: 5 * 16_000)
        func result(_ text: String) -> ASRResult {
            let words = text.split(separator: " ").enumerated().map {
                ASRResult.Word(text: String($1), start: Double($0) / 2, end: Double($0 + 1) / 2)
            }
            return ASRResult(text: text, words: words, audioDuration: 5, processingDuration: 0)
        }
        let early = EarlyEnglish(LeadingEnglishSource { _, _ in await trace.hold(); return nil }) { _ in true }
        defer { early.cancel() }
        early.hear(samples)
        early.heard(result("we can leave on Monday"), in: samples, baseOffset: 0)
        try await waitFor { trace.order == ["early"] }
        early.takeIsOver()
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        source.leadingEnglish = LeadingEnglishSource { _, first in trace.note("final"); return first }
        let writing = EnglishWriting(source, samples: samples, early: early)
        writing.begin(result("we can leave on Friday"))
        _ = await writing.finish(by: .now + .seconds(2))
        XCTAssertEqual(trace.order, ["early", "cancel", "final"])
    }

    func testReplacingAPauseDoesNotOrphanTheFirstReadOnEscape() async throws {
        let trace = Trace()
        let samples = [Float](repeating: 0.3, count: 5 * 16_000)
        let early = EarlyEnglish(LeadingEnglishSource { _, text in
            if text == "first" { await trace.hold() } else { trace.note("replacement") }
            return text
        }) { _ in true }
        early.hear(samples)
        for text in ["first", "second"] {
            let result = ASRResult(
                text: text, words: [.init(text: text, start: 0, end: 1)], audioDuration: 5, processingDuration: 0
            )
            early.heard(result, in: samples, baseOffset: 0)
            try await waitFor { trace.order.contains(text == "first" ? "early" : "replacement") }
        }
        early.cancel()
        XCTAssertEqual(trace.order, ["early", "cancel", "replacement"])
    }

    func testEscapeCancelsTheRunningReadEvenAfterAnotherPieceWasQueued() async throws {
        let trace = Trace()
        let stream = StreamedSegmentRecognizer { _ in
            await trace.hold()
            return ASRResult(text: "", audioDuration: 2, processingDuration: 0)
        }
        stream.submit([0.3])
        try await waitFor { trace.order == ["early"] }
        stream.submit([0.4])
        stream.cancel()
        XCTAssertEqual(trace.order, ["early", "cancel"])
    }

    func testEscapeCancelsAnOverlappedReadEvenAfterAnotherPieceWasQueued() async throws {
        let trace = Trace()
        let stream = StreamedSegmentRecognizer { samples in
            if samples.count == 2 { await trace.hold() }
            return ASRResult(text: "one", audioDuration: 2, processingDuration: 0)
        }
        stream.submitOverlapped([0.2], baseOffset: 0, coreCount: 1, overlap: 0, endedUnbroken: true)
        stream.submitOverlapped([0.2, 0.3], baseOffset: 1, coreCount: 1, overlap: 1, endedUnbroken: false)
        try await waitFor { trace.order == ["early"] }
        stream.submit([0.4])
        stream.cancel()
        XCTAssertEqual(trace.order, ["early", "cancel"])
    }

    func testReleaseDoesNotStartANewSpeculativeDecode() async {
        let trace = Trace()
        let stream = StreamedSegmentRecognizer { _ in
            trace.note("early")
            return ASRResult(text: "", audioDuration: 2, processingDuration: 0)
        }
        stream.keyUp()
        stream.submitSpeculative([0.1], baseOffset: 0)
        _ = await stream.finish()
        XCTAssertEqual(trace.order, [])
    }
}
