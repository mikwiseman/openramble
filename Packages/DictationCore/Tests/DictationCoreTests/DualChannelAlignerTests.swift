import XCTest
@testable import DictationCore

/// One stereo timeline from two streams. Every test is about a property of the
/// output — monotonic, contiguous, silence where a channel had nothing — because
/// those are what the file format and the transcript rely on.
final class DualChannelAlignerTests: XCTestCase {
    private func constant(_ value: Float, _ count: Int) -> [Float] {
        [Float](repeating: value, count: count)
    }

    func testAVoiceNoteWritesSilenceOnTheSystemSideWithoutCountingAGap() throws {
        var aligner = DualChannelAligner(activeChannels: [.microphone], jitterFrames: 1_600)
        aligner.ingest(channel: .microphone, startFrame: 0, samples: constant(0.5, 3_200))

        let emission = try XCTUnwrap(aligner.drain())
        XCTAssertEqual(emission.startFrame, 0)
        XCTAssertEqual(emission.frameCount, 1_600, "emission lags the newest frame by the jitter window")
        XCTAssertEqual(emission.microphone, constant(0.5, 1_600))
        XCTAssertEqual(emission.system, constant(0, 1_600))
        XCTAssertEqual(aligner.gapFrames[.system, default: 0], 0, "an inactive channel is not missing")
        XCTAssertEqual(aligner.gapFrames[.microphone, default: 0], 0)
    }

    func testABlockEntirelyInThePastIsDroppedWhole() throws {
        var aligner = DualChannelAligner(jitterFrames: 0)
        aligner.ingest(channel: .microphone, startFrame: 0, samples: constant(0.1, 3_200))
        _ = aligner.flush()
        aligner.ingest(channel: .microphone, startFrame: 500, samples: constant(0.9, 1_000))
        XCTAssertNil(aligner.flush())
        XCTAssertEqual(aligner.droppedLateFrames[.microphone], 1_000)
    }

    func testEmissionsAreContiguousAndCoverEveryFrameExactlyOnce() throws {
        var aligner = DualChannelAligner(jitterFrames: 700)
        var expectedNext = 0
        var covered = 0
        // Irregular block sizes on both sides, the system side slightly ahead.
        let microphoneBlocks = [1_024, 512, 2_048, 300, 1_024, 1_024]
        let systemBlocks = [1_000, 1_000, 1_000, 1_000, 1_000, 1_000]
        var microphoneStart = 0
        var systemStart = 0
        for (m, s) in zip(microphoneBlocks, systemBlocks) {
            aligner.ingest(channel: .microphone, startFrame: microphoneStart, samples: constant(0.2, m))
            microphoneStart += m
            aligner.ingest(channel: .system, startFrame: systemStart, samples: constant(0.3, s))
            systemStart += s
            if let emission = aligner.drain() {
                XCTAssertEqual(emission.startFrame, expectedNext, "no gap and no overlap between emissions")
                expectedNext = emission.startFrame + emission.frameCount
                covered += emission.frameCount
            }
        }
        if let tail = aligner.flush() {
            XCTAssertEqual(tail.startFrame, expectedNext)
            covered += tail.frameCount
        }
        XCTAssertEqual(covered, max(microphoneStart, systemStart))
        XCTAssertEqual(aligner.emittedFrames, covered)
    }
}
