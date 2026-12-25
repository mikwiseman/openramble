import AVFoundation
import DictationCore
import XCTest
@testable import LocalASR

/// `transcribeTimed`: the take with the time of each word, for the iPhone's
/// page, which shows words while the person speaks and plays any word back.
final class TimedTranscriptionTests: XCTestCase {
    func testAShortBufferComesBackWithItsWordTimes() async throws {
        let engine = TimedEngine()
        let transcriber = try await prepared(engine)

        let heard = try await transcriber.transcribeTimed(samples: Self.tone(seconds: 3))

        XCTAssertEqual(heard.text, "hello there")
        XCTAssertEqual(heard.words.map(\.text), ["hello", "there"])
        let calls = await engine.calls
        XCTAssertEqual(calls, [.batch(timestamps: true)], "one timed decode, and no second one")
    }

    func testTheDecodeGivesWayWhenAsked() async throws {
        let engine = TimedEngine()
        let transcriber = try await prepared(engine)

        do {
            _ = try await transcriber.transcribeTimed(samples: Self.tone(seconds: 3), shouldYield: { true })
            XCTFail("a decode that was told to stop returned words")
        } catch ASREngineError.cancelled {}

        // The model is not poisoned: the next decode runs.
        let next = try await transcriber.transcribeTimed(samples: Self.tone(seconds: 3))
        XCTAssertEqual(next.text, "hello there")
    }

    func testAnEngineWithoutNativeBatchesTakesTheOrdinaryPath() async throws {
        let engine = StubEngine()
        await engine.setResult(ASRResult(text: "plain", audioDuration: 3, processingDuration: 0.1))
        let transcriber = try await prepared(engine)

        let heard = try await transcriber.transcribeTimed(samples: Self.tone(seconds: 3))

        XCTAssertEqual(heard.text, "plain")
        XCTAssertTrue(heard.words.isEmpty)
    }

    func testABufferOverThirtySecondsIsCutIntoPiecesAsAlways() async throws {
        let engine = TimedEngine()
        let transcriber = try await prepared(engine)

        _ = try await transcriber.transcribeTimed(samples: Self.speech(seconds: 45))

        let calls = await engine.calls
        XCTAssertGreaterThan(calls.count, 1, "the planner's pieces, not one long decode")
    }

    func testAShortFileComesBackWithItsWordTimes() async throws {
        let engine = TimedEngine()
        let transcriber = try await prepared(engine)
        let url = FileManager.default.temporaryDirectory.appending(path: "timed-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.write(Self.tone(seconds: 3), to: url)

        let timed = try await transcriber.transcribeTimed(fileURL: url)
        let plain = try await transcriber.transcribe(fileURL: url)

        XCTAssertEqual(timed.words.map(\.text), ["hello", "there"])
        XCTAssertEqual(timed.text, plain.text)
        XCTAssertTrue(plain.words.isEmpty, "ordinary dictation does not ask for word times")
    }

    func testNothingIsRecognizedBeforeTheModelIsOpen() async throws {
        let transcriber = LocalTranscriber(engine: TimedEngine())
        do {
            _ = try await transcriber.transcribeTimed(samples: Self.tone(seconds: 3))
            XCTFail("recognized without a model")
        } catch ASREngineError.modelsNotLoaded {}
    }

    func testALongFileReportsMonotonicProgressAndPartialText() async throws {
        let engine = TimedEngine()
        let transcriber = try await prepared(engine)
        let url = FileManager.default.temporaryDirectory.appending(path: "progress-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.write(Self.speech(seconds: 45), to: url)

        let lock = NSLock()
        let updates = ProgressCollector()
        let result = try await transcriber.transcribeTimed(fileURL: url) { progress in
            lock.withLock { updates.append(progress) }
        }

        let collected = lock.withLock { updates.items }
        XCTAssertGreaterThanOrEqual(collected.count, 3, "initial duration update plus per-chunk updates")
        XCTAssertEqual(collected.first?.fraction, 0)
        XCTAssertEqual(collected.first?.audioDuration ?? 0, 45, accuracy: 0.1)
        XCTAssertEqual(collected.last?.fraction ?? 0, 1, accuracy: 0.05)
        XCTAssertEqual(collected.last?.text, result.text)
        for pair in zip(collected, collected.dropFirst()) {
            XCTAssertGreaterThanOrEqual(pair.1.fraction, pair.0.fraction)
        }
    }

    /// How sure the engine was of a word is for a second look at a finished
    /// short dictation (`SecondEar`). A file's JSON names it as soon as it is
    /// there, so a file must never ask for it.
    func testOnlyAFinishedShortTakeSaysHowSureTheEngineWas() async throws {
        let engine = CertainEngine()
        let transcriber = try await prepared(engine)
        let short = FileManager.default.temporaryDirectory.appending(path: "certain-short-\(UUID()).wav")
        let long = FileManager.default.temporaryDirectory.appending(path: "certain-long-\(UUID()).wav")
        defer { for url in [short, long] { try? FileManager.default.removeItem(at: url) } }
        try Self.write(Self.tone(seconds: 3), to: short)
        try Self.write(Self.speech(seconds: 45), to: long)
        func certainties(_ result: ASRResult) -> Set<Double?> { Set(result.words.map(\.confidence)) }

        let before = try await transcriber.transcribeTimed(samples: Self.tone(seconds: 3))
        XCTAssertEqual(certainties(before), [nil])

        await transcriber.setReportsCertainty(true)
        let take = try await transcriber.transcribeTimed(samples: Self.tone(seconds: 3))
        XCTAssertEqual(certainties(take), [0.5])
        let look = try await transcriber.transcribeTimed(samples: Self.tone(seconds: 3), speakerConditioning: nil, marks: false)
        XCTAssertEqual(certainties(look), [nil], "words on their way are compared with the ones before")
        let longTake = try await transcriber.transcribeTimed(samples: Self.speech(seconds: 45))
        XCTAssertEqual(certainties(longTake), [nil])
        for url in [short, long] {
            let file = try await transcriber.transcribeTimed(fileURL: url)
            XCTAssertEqual(certainties(file), [nil])
        }
        let rendered = expectation(description: "both files as JSON")
        rendered.expectedFulfillmentCount = 2
        try await FileTranscriber(transcriber: transcriber).transcribe(files: [short, long]) { _, result in
            let json = try? TranscriptFormat.json.render(result.get())
            XCTAssertEqual(json.map { String(decoding: $0, as: UTF8.self).contains("confidence") }, false)
            rendered.fulfill()
        }
        await fulfillment(of: [rendered], timeout: 1)

        await transcriber.setReportsCertainty(false)
        let after = try await transcriber.transcribeTimed(samples: Self.tone(seconds: 3))
        XCTAssertEqual(after, before)
    }

    private func prepared(_ engine: any ASREngineAdapting) async throws -> LocalTranscriber {
        let transcriber = LocalTranscriber(engine: engine)
        try await transcriber.prepare(modelDirectory: URL(fileURLWithPath: "/unused"))
        return transcriber
    }

    private static func tone(seconds: Int) -> [Float] {
        (0..<seconds * 16_000).map { 0.2 * sin(Float($0) * 0.05) }
    }

    /// Noise whose loudness changes every 20 ms, as syllables do: a constant
    /// tone is no speech to the file planner's gate.
    private static func speech(seconds: Int) -> [Float] {
        (0..<seconds * 16_000).map { (index: Int) -> Float in
            var state = UInt32(truncatingIfNeeded: index / 320) &* 2_654_435_761 &+ 1
            state = state &* 1_664_525 &+ 1_013_904_223
            var noise = UInt32(truncatingIfNeeded: index) &* 747_796_405 &+ 2_891_336_453
            noise ^= noise >> 13
            noise = noise &* 1_274_126_177
            let loudness: Float = 0.4 + 1.2 * Float(state >> 8) / Float(1 << 24)
            let sample: Float = Float(noise >> 8) / Float(1 << 23) - 1
            return 0.1 * loudness * sample
        }
    }

    private static func write(_ samples: [Float], to url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                                channels: 1, interleaved: false))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: $0.count) }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    private final class ProgressCollector: @unchecked Sendable {
        var items: [FileTranscriptionProgress] = []
        func append(_ item: FileTranscriptionProgress) { items.append(item) }
    }

    /// Says how sure it was whenever a run asks for that.
    private actor CertainEngine: DirectedASREngineAdapting {
        func loadModels(from directory: URL) async throws {}
        func unload() async {}

        func transcribe(samples: [Float]) async throws -> ASRResult {
            ASRResult(text: "hello", audioDuration: Double(samples.count) / 16_000, processingDuration: 0.1)
        }

        func transcribe(
            batch: [[Float]], timestamps: Bool, shouldYield: @escaping @Sendable () -> Bool
        ) async throws -> [Result<ASRResult, ASREngineError>] {
            try await transcribe(batch: batch, timestamps: timestamps, speakerConditioning: nil, marks: true,
                                 certainty: false, isDictation: true, shouldYield: shouldYield)
        }

        func transcribe(
            batch: [[Float]], timestamps: Bool, speakerConditioning: SpeakerConditioning?, marks: Bool,
            certainty: Bool, isDictation: Bool, shouldYield: @escaping @Sendable () -> Bool
        ) async throws -> [Result<ASRResult, ASREngineError>] {
            batch.map { samples in
                let word = ASRResult.Word(text: "hello", start: 0.2, end: 0.6, confidence: certainty ? 0.5 : nil)
                return .success(ASRResult(text: "hello", words: timestamps ? [word] : [],
                                          audioDuration: Double(samples.count) / 16_000, processingDuration: 0.1))
            }
        }
    }

    private actor TimedEngine: BatchASREngineAdapting {
        enum Call: Equatable {
            case plain
            case batch(timestamps: Bool)
        }

        private(set) var calls: [Call] = []

        func loadModels(from directory: URL) async throws {}
        func unload() async {}

        func transcribe(samples: [Float]) async throws -> ASRResult {
            calls.append(.plain)
            return ASRResult(text: "hello there", audioDuration: Double(samples.count) / 16_000, processingDuration: 0.1)
        }

        func transcribe(
            batch: [[Float]], timestamps: Bool, shouldYield: @escaping @Sendable () -> Bool
        ) async throws -> [Result<ASRResult, ASREngineError>] {
            calls.append(.batch(timestamps: timestamps))
            return batch.map { samples in
                if shouldYield() { return .failure(.cancelled) }
                let words = timestamps
                    ? [ASRResult.Word(text: "hello", start: 0.2, end: 0.6), ASRResult.Word(text: "there", start: 0.7, end: 1.1)]
                    : []
                return .success(ASRResult(text: "hello there", words: words,
                                          audioDuration: Double(samples.count) / 16_000, processingDuration: 0.1))
            }
        }
    }
}
