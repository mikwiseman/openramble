import Foundation
import XCTest
@testable import DictationCore

/// Joining per-piece 80 ms FDDT steps on long/streamed takes without recounting.
final class FDDTJoinerTests: XCTestCase {
    private func makeStep(_ marker: Float, voiced: Float = 1.0) -> VoiceConditioningStep {
        VoiceConditioningStep(shortSimilarity: marker, longSimilarity: marker, loudness: -0.2, voiced: voiced)
    }

    func testJoinsPiecesByFirstSampleAt1280SamplesPerStepAndLeavesGapsNil() {
        let p0Steps = (0..<10).map { Optional(makeStep(Float($0) * 0.01 + 0.5)) }
        let p2Steps = (0..<10).map { Optional(makeStep(Float($0) * 0.01 + 0.8)) }
        let pieces = [
            FDDTPiece(startSample: 0, sampleCount: 12_800, steps: p0Steps),
            FDDTPiece(startSample: 12_800, sampleCount: 12_800, steps: []), // missing FDDT -> nil gap
            FDDTPiece(startSample: 25_600, sampleCount: 12_800, steps: p2Steps),
        ]

        let joined = FDDTJoiner.join(pieces: pieces, totalSamples: 38_400)
        XCTAssertEqual(joined.count, 30)
        XCTAssertEqual(joined[0]?.shortSimilarity, 0.5)
        XCTAssertEqual(joined[9]?.shortSimilarity, 0.59)
        XCTAssertTrue(joined[10..<20].allSatisfy { $0 == nil }, "steps without fddt must stay nil")
        XCTAssertEqual(joined[20]?.shortSimilarity, 0.8)
        XCTAssertEqual(joined[29]?.shortSimilarity, 0.89)
    }

    func testSliceForRetryDropsLeadingContextSteps() {
        let steps = (0..<35).map { Optional(makeStep(Float($0) * 0.01)) }
        // 2.0 s context at 16 kHz = 32,000 samples = 25 steps of 1,280 samples.
        let sliced = FDDTJoiner.sliceForRetry(steps, contextSamples: 32_000)
        XCTAssertEqual(sliced.count, 10)
        XCTAssertEqual(sliced.first??.shortSimilarity, 0.25)
        XCTAssertEqual(sliced.last??.shortSimilarity, 0.34)
    }

    func testStepsWithoutFDDTCountAsNoFaceSoWordsStay() throws {
        let weightsURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Sources/DictationCore/Resources/lips-voice-final.bin")
        let weights = try XCTUnwrap(LipVoiceWeights.bundled ?? LipVoiceWeights(data: try LocalFile.read(weightsURL)))
        let scorer = LipVoiceEvidence(weights: weights)

        // 20 steps: steps 0..<10 have stranger-like FDDT; steps 10..<20 have nil FDDT.
        let stranger = VoiceConditioningStep(shortSimilarity: -0.2, longSimilarity: -0.2, loudness: -0.1, voiced: 1.0)
        let fddt: [VoiceConditioningStep?] = Array(repeating: stranger, count: 10) + Array(repeating: nil, count: 10)
        // Closed mouth, negative fit, face seen everywhere in video.
        let badLip = LipFeatureStep(faceSeen: true, fit2s: -0.5, fit1s: -0.5, lipMotion1s: 0.01, openingNow: 0.0, openingMotion: 0.0)
        let lips = Array(repeating: badLip, count: 20)

        let score = scorer.score(fddt: fddt, lipFeatures: lips)
        XCTAssertEqual(score.faceSeen.count, 20)
        XCTAssertTrue(score.faceSeen[0..<10].allSatisfy { $0 })
        XCTAssertTrue(score.faceSeen[10..<20].allSatisfy { !$0 }, "nil FDDT steps must force faceSeen = false")

        // Word centered at step 15 (1200 ms) must stay because its step has no FDDT.
        let wordInGap = LipVoiceWordTiming(startMilliseconds: 1040, endMilliseconds: 1360)
        let choice = LipVoiceWordChoice.choose(
            words: [wordInGap],
            evidence: score,
            calibrationBestFit: 0.5,
            enabled: true
        )
        XCTAssertEqual(choice.keptIndices, [0])
        XCTAssertEqual(choice.wordOutcomes, [.keptNoFace])
    }

    @MainActor
    func testStreamedTakeReReadUsesSecondReadingFDDTAndJoinsByFirstSample() async {
        // Streaming capture with 2 committed segments of 2.0 s each (32,000 samples = 25 steps)
        // plus a short 0.1 s tail (1,600 samples < minimumTailSamples) so segment 2 is taken back
        // and re-read together with the tail.
        actor StreamCapture: AudioCapturing {
            let samples = [Float](repeating: 0.25, count: 65_600)
            var sink: (@Sendable ([Float]) -> Void)?
            let file = URL(fileURLWithPath: "/tmp/fddt-join-test.wav")

            func setSegmentSink(_ sink: (@Sendable ([Float]) -> Void)?) { self.sink = sink }

            func startRecording() async throws -> URL {
                sink?(Array(samples[0..<32_000]))
                sink?(Array(samples[32_000..<64_000]))
                return file
            }

            func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
                (file, Double(samples.count) / 16_000)
            }

            func takeBufferedSamples() async -> [Float]? { samples }

            func freezeRecording() async throws -> CapturedRecording {
                CapturedRecording(
                    url: file,
                    duration: Double(samples.count) / 16_000,
                    samples: samples,
                    consumedSampleCount: 64_000
                )
            }

            func abortRecording() async {}
        }

        let capture = StreamCapture()
        let callIndex = MeasurementBox<Int>()
        let stepFirst = makeStep(0.61)
        let stepReplaced = makeStep(0.11) // first read of piece 2 — must be discarded!
        let stepReRead = makeStep(0.88)   // re-read of piece 2 + tail — must win!

        let transcribe: @Sendable ([Float]) async throws -> ASRResult = { slice in
            let idx = callIndex.get() ?? 0
            callIndex.set(idx + 1)
            let stepsCount = slice.count / 1280
            switch idx {
            case 0:
                return ASRResult(
                    text: "One",
                    words: [ASRResult.Word(text: "One", start: 0.16, end: 0.80)],
                    audioDuration: Double(slice.count) / 16_000,
                    processingDuration: 0.01,
                    usedSpeakerConditioning: true,
                    speakerConditioningFDDT: Array(repeating: stepFirst, count: stepsCount)
                )
            case 1:
                return ASRResult(
                    text: "Old",
                    words: [ASRResult.Word(text: "Old", start: 0.16, end: 0.80)],
                    audioDuration: Double(slice.count) / 16_000,
                    processingDuration: 0.01,
                    usedSpeakerConditioning: true,
                    speakerConditioningFDDT: Array(repeating: stepReplaced, count: stepsCount)
                )
            default:
                return ASRResult(
                    text: "Two",
                    words: [ASRResult.Word(text: "Two", start: 0.16, end: 1.20)],
                    audioDuration: Double(slice.count) / 16_000,
                    processingDuration: 0.01,
                    usedSpeakerConditioning: true,
                    speakerConditioningFDDT: Array(repeating: stepReRead, count: stepsCount)
                )
            }
        }

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in try await transcribe(capture.samples) },
            transcribeSamples: transcribe,
            inserter: FakeInserter(),
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )

        let observedFDDT = MeasurementBox<[VoiceConditioningStep?]>()
        controller.filterLipsVoiceWords = { recognized, _, _ in
            observedFDDT.set(recognized.speakerConditioningFDDT)
            return nil
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<400 where controller.state != .listening {
            try? await Task.sleep(for: .milliseconds(5))
        }
        controller.stop()
        for _ in 0..<400 where controller.state != .idle {
            try? await Task.sleep(for: .milliseconds(5))
        }

        let joined = observedFDDT.get() ?? []
        XCTAssertEqual(joined.count, 51, "65,600 / 1,280 = 51 steps")
        XCTAssertEqual(joined[0]?.shortSimilarity, 0.61)
        XCTAssertEqual(joined[24]?.shortSimilarity, 0.61)
        XCTAssertEqual(joined[25]?.shortSimilarity, 0.88, "re-read piece must replace discarded reading's fddt")
        XCTAssertEqual(joined[50]?.shortSimilarity, 0.88)
    }
}
