import XCTest
@testable import DictationCore

@MainActor
final class LockedTailTests: XCTestCase {
    private actor Capture: AudioCapturing {
        private var sink: (@Sendable ([Float]) -> Void)?
        private let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        private let fileBacked: Bool
        let samples = [Float](repeating: 0.3, count: 15 * 16_000) + [Float](repeating: 0.1, count: 16_000)
        init(fileBacked: Bool) { self.fileBacked = fileBacked }
        func setSegmentSink(_ sink: (@Sendable ([Float]) -> Void)?) { self.sink = sink }
        func startRecording() async throws -> URL {
            sink?(Array(samples.prefix(15 * 16_000)))
            return file
        }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, 16) }
        func takeBufferedSamples() async -> [Float]? { fileBacked ? nil : samples }
        func freezeRecording() async throws -> CapturedRecording {
            .init(url: file, duration: 16, samples: fileBacked ? nil : samples, consumedSampleCount: 15 * 16_000)
        }
        func abortRecording() async {}
    }

    private func delivered(_ decision: VoiceLockWordFilterResult, fileBacked: Bool) async throws -> [String] {
        let capture = Capture(fileBacked: fileBacked), inserter = FakeInserter()
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw ASREngineError.cancelled },
            transcribeSamples: { chunk in
                let committed = chunk.count == 15 * 16_000
                return ASRResult(
                    text: committed ? "ship tomorrow" : "",
                    words: committed ? [
                        .init(text: "ship", start: 1, end: 1.4), .init(text: "tomorrow", start: 2, end: 2.6)
                    ] : [], audioDuration: Double(chunk.count) / 16_000, processingDuration: 0,
                    usedSpeakerConditioning: true
                )
            },
            readSamples: { _ in capture.samples },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.filterVoiceLockWords = { words, sound in
            let segment = await sound()
            XCTAssertEqual(segment?.count, 15 * 16_000)
            XCTAssertEqual(segment?.last, 0.3)
            XCTAssertEqual(words.map(\.text), ["ship", "tomorrow"])
            return decision
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(controller.state, .listening)
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(controller.state, .idle)
        return await inserter.insertedTexts
    }

    func testBlankRetryCanKeepTheOwnersVerifiedWords() async throws {
        for fileBacked in [false, true] {
            let all = try await delivered(.passThrough(.speakerMatched), fileBacked: fileBacked)
            XCTAssertEqual(all, ["Ship tomorrow"])
            let part = try await delivered(.keepSubset(keptIndices: [0]), fileBacked: fileBacked)
            XCTAssertEqual(part, ["Ship"])
        }
    }

    func testBlankRetryStillRejectsStrangersAndMissingProof() async throws {
        for answer: VoiceLockWordFilterResult in [.suppressAll(score: 0), .unavailable, .passThrough(.tooQuiet)] {
            let words = try await delivered(answer, fileBacked: false)
            XCTAssertTrue(words.isEmpty)
        }
    }
}
