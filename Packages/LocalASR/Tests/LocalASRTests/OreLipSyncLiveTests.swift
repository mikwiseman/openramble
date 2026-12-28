import DictationCore
import Foundation
import LocalASR
import XCTest

/// Pure-CPU tests verifying that live key-hold `ore_sync` (`OreLipSyncScorer.LiveTake`)
/// produces exact bit-identical `mouthMatchScore` and `acousticCondition` to batch
/// `OreLipSyncScorer.score` across normal, delayed-start, duplicate/unseen, >750-frame,
/// sub-second, mid-take mic-switch, non-16kHz, and cancelled takes.
final class OreLipSyncLiveTests: XCTestCase {
    private static func findSyncWeights() -> LipReadingPolicy.LocalModelPath? {
        let env = ProcessInfo.processInfo.environment
        var candidates: [String] = []
        if let p = env["ORE_SYNC_TEST_WEIGHTS"], !p.isEmpty { candidates.append(p) }
        let fileDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // LocalASRTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // LocalASR
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // whole
        candidates.append(fileDir.deletingLastPathComponent().appendingPathComponent("models/bt_sync.bin").path)
        candidates.append(fileDir.appendingPathComponent("models/bt_sync.bin").path)
        for c in candidates where FileManager.default.fileExists(atPath: c) {
            if let path = LipReadingPolicy.LocalModelPath(c) { return path }
        }
        return nil
    }

    private static func synthPCM(seconds: Double, freq: Float = 210, amp: Float = 0.25, sampleRate: Int = 16_000) -> [Float] {
        let n = Int((seconds * Double(sampleRate)).rounded())
        return (0..<n).map { i in
            let t = Float(i) / Float(sampleRate)
            let env: Float = 0.5 + 0.5 * sin(2 * .pi * 3.5 * t)
            return amp * env * (sin(2 * .pi * freq * t) + 0.4 * sin(2 * .pi * freq * 2.1 * t))
        }
    }

    private static func synthMouth(index: Int, base: UInt8 = 60) -> [UInt8] {
        let n = LipMouthPoints.mouthPixels
        var out = [UInt8](repeating: 0, count: n)
        for p in 0..<n {
            out[p] = UInt8((Int(base) + (index * 19 + p * 7)) & 0xFF)
        }
        return out
    }

    private static func makeCapture(
        audioStart: Double,
        clockOffset: Double,
        frames: [EyesLearningCapture.SyncFrame]
    ) -> EyesLearningCapture {
        EyesLearningCapture(
            cameraUID: "test-cam",
            halfInputs: [],
            halfInputDimension: 0,
            totalSteps: 0,
            baseStep: 0,
            audioStepShift: 0,
            stepSeenMask: [],
            audioStartTime: audioStart,
            cameraClockOffset: clockOffset,
            syncFrames: frames
        )
    }

    private func assertBitIdentical(
        scorer: OreLipSyncScorer,
        samples: [Float],
        sampleRate: Int = 16_000,
        audioStart: Double,
        clockOffset: Double,
        frames: [EyesLearningCapture.SyncFrame],
        liveAudioChunks: [[Float]]? = nil,
        anchorAtFrame: Int? = 0,
        expectLiveFastPath: Bool = true,
        expectMaxTailSlots: Int? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let capture = Self.makeCapture(audioStart: audioStart, clockOffset: clockOffset, frames: frames)
        let batch = scorer.score(samples: samples, sampleRate: sampleRate, capture: capture)

        let live = try XCTUnwrap(scorer.makeLiveTake(cameraClockOffset: clockOffset, sampleRate: sampleRate), file: file, line: line)
        let chunks: [[Float]]
        if let liveAudioChunks {
            chunks = liveAudioChunks
        } else {
            let chunkLen = 1_600  // 100 ms chunks, like AVAudioEngine live tap
            var list: [[Float]] = []
            var pos = 0
            while pos < samples.count {
                let end = min(samples.count, pos + chunkLen)
                list.append(Array(samples[pos..<end]))
                pos = end
            }
            chunks = list
        }

        if anchorAtFrame == 0 {
            live.noteAudioStart(at: audioStart)
        }

        // Interleave live audio chunks and camera sync frames chronologically.
        var nextChunk = 0
        for (idx, frame) in frames.enumerated() {
            if let anchorAtFrame, anchorAtFrame > 0, idx == anchorAtFrame {
                live.noteAudioStart(at: audioStart)
            }
            let elapsed = max(0, (frame.timestampSeconds + clockOffset) - audioStart)
            let targetSamples = Int(elapsed * Double(sampleRate))
            while nextChunk < chunks.count {
                let fedSoFar = nextChunk * (chunks[0].count)
                if fedSoFar > targetSamples { break }
                live.hearAudio(chunks[nextChunk])
                nextChunk += 1
            }
            live.hearSyncFrame(frame)
        }
        while nextChunk < chunks.count {
            live.hearAudio(chunks[nextChunk])
            nextChunk += 1
        }

        let details = await live.finishDetailed(samples: samples, capture: capture)
        XCTAssertEqual(details.usedLiveFastPath, expectLiveFastPath, "fast-path expectation", file: file, line: line)
        if let maxTail = expectMaxTailSlots {
            XCTAssertGreaterThan(details.liveSlotsStepped, 0, "must step slots during hold", file: file, line: line)
            XCTAssertLessThanOrEqual(details.tailSlotsStepped, maxTail, "only tiny tail at key-up", file: file, line: line)
        }
        XCTAssertEqual(details.result?.acousticCondition, batch?.acousticCondition, file: file, line: line)
        XCTAssertEqual(
            details.result?.mouthMatchScore.bitPattern,
            batch?.mouthMatchScore.bitPattern,
            "live score \(String(describing: details.result?.mouthMatchScore)) must be bit-identical to batch \(String(describing: batch?.mouthMatchScore))",
            file: file, line: line
        )
    }

    func testLiveSyncMatchesBatchBitIdenticallyAcrossScenarios() async throws {
        guard let weights = Self.findSyncWeights() else {
            throw XCTSkip("bt_sync.bin not found in workspace")
        }
        let scorer = OreLipSyncScorer(weightsPath: weights)
        XCTAssertTrue(scorer.isAvailable)

        // 1. Normal 5 s take (125 frames @ 25 Hz), leaving <= 4 tail slots at key-up.
        do {
            let start = 1_000.0
            let pcm = Self.synthPCM(seconds: 5.0)
            let frames = (0..<125).map { i in
                EyesLearningCapture.SyncFrame(
                    timestampSeconds: start + Double(i) * 0.040 + 0.004,
                    seen: true,
                    mouth18x14: Self.synthMouth(index: i),
                    opening: 0.08 + 0.04 * sin(Float(i) * 0.3),
                    width: 0.42
                )
            }
            try await assertBitIdentical(
                scorer: scorer, samples: pcm, audioStart: start, clockOffset: 0.0,
                frames: frames, expectLiveFastPath: true, expectMaxTailSlots: 4
            )
        }

        // 2. Delayed noteAudioStart (arrives after 3 frames) + non-zero cameraClockOffset (-0.04 s)
        //    + trailing 1,200 audio samples flushed only at freeze (not via liveAudioSink).
        do {
            let start = 2_000.0
            let offset = -0.04
            let pcm = Self.synthPCM(seconds: 4.0)
            let frames = (0..<100).map { i in
                EyesLearningCapture.SyncFrame(
                    timestampSeconds: start - offset + Double(i) * 0.040 + 0.007,
                    seen: true,
                    mouth18x14: Self.synthMouth(index: i + 10),
                    opening: 0.10,
                    width: 0.40
                )
            }
            // Live audio stops 1,200 samples short of final frozen `pcm`.
            let livePrefix = Array(pcm.dropLast(1_200))
            var chunks: [[Float]] = []
            for p in stride(from: 0, to: livePrefix.count, by: 1_600) {
                chunks.append(Array(livePrefix[p..<min(livePrefix.count, p + 1_600)]))
            }
            try await assertBitIdentical(
                scorer: scorer, samples: pcm, audioStart: start, clockOffset: offset,
                frames: frames, liveAudioChunks: chunks, anchorAtFrame: 3,
                expectLiveFastPath: true, expectMaxTailSlots: 6
            )
        }

        // 3. Duplicate/repeated mouth frames (triggers repeatFrameMaxMAE dedup),
        //    unseen gaps, and two frames competing for the same 40 ms slot.
        do {
            let start = 3_000.0
            let pcm = Self.synthPCM(seconds: 4.0)
            var frames: [EyesLearningCapture.SyncFrame] = []
            for i in 0..<100 {
                let ts = start + Double(i) * 0.040
                if i % 10 == 5 {
                    frames.append(.init(timestampSeconds: ts, seen: false, mouth18x14: [], opening: 0, width: 0))
                } else if i % 7 == 0 && i > 0 {
                    // Exact repeat of previous frame -> deduped!
                    let prev = frames.last!.mouth18x14
                    frames.append(.init(timestampSeconds: ts, seen: true, mouth18x14: prev, opening: 0.09, width: 0.41))
                } else if i == 20 {
                    // Two frames landing inside slot 20 (second is closer to center 20*0.040).
                    frames.append(.init(timestampSeconds: ts - 0.015, seen: true, mouth18x14: Self.synthMouth(index: 500), opening: 0.05, width: 0.35))
                    frames.append(.init(timestampSeconds: ts + 0.002, seen: true, mouth18x14: Self.synthMouth(index: 501), opening: 0.12, width: 0.44))
                } else {
                    frames.append(.init(timestampSeconds: ts + 0.003, seen: true, mouth18x14: Self.synthMouth(index: i + 30), opening: 0.09, width: 0.41))
                }
            }
            try await assertBitIdentical(
                scorer: scorer, samples: pcm, audioStart: start, clockOffset: 0,
                frames: frames, expectLiveFastPath: true, expectMaxTailSlots: 4
            )
        }

        // 4. Long take > 30 s (> 750 sync frame cap): all 750 frames + trailing audio stepped live!
        do {
            let start = 4_000.0
            let pcm = Self.synthPCM(seconds: 32.0)
            let frames = (0..<750).map { i in
                EyesLearningCapture.SyncFrame(
                    timestampSeconds: start + Double(i) * 0.040,
                    seen: true,
                    mouth18x14: Self.synthMouth(index: i),
                    opening: 0.08,
                    width: 0.40
                )
            }
            try await assertBitIdentical(
                scorer: scorer, samples: pcm, audioStart: start, clockOffset: 0,
                frames: frames, expectLiveFastPath: true, expectMaxTailSlots: 4
            )
        }

        // 5. Sub-second take (0.37 s = 5,920 samples, partial last 40 ms slot).
        do {
            let start = 5_000.0
            let pcm = Self.synthPCM(seconds: 0.37)
            let frames = (0..<9).map { i in
                EyesLearningCapture.SyncFrame(
                    timestampSeconds: start + Double(i) * 0.040,
                    seen: true,
                    mouth18x14: Self.synthMouth(index: i),
                    opening: 0.09,
                    width: 0.42
                )
            }
            try await assertBitIdentical(
                scorer: scorer, samples: pcm, audioStart: start, clockOffset: 0,
                frames: frames, expectLiveFastPath: true
            )
        }

        // 6. Mid-take mic switch / 3-mic joiner (final PCM differs from live audio -> bit-identical batch fallback).
        do {
            let start = 6_000.0
            let livePCM = Self.synthPCM(seconds: 2.0, freq: 180)
            let finalPCM = Self.synthPCM(seconds: 2.0, freq: 310)
            let frames = (0..<50).map { i in
                EyesLearningCapture.SyncFrame(
                    timestampSeconds: start + Double(i) * 0.040,
                    seen: true,
                    mouth18x14: Self.synthMouth(index: i),
                    opening: 0.09,
                    width: 0.42
                )
            }
            try await assertBitIdentical(
                scorer: scorer, samples: finalPCM, audioStart: start, clockOffset: 0,
                frames: frames, liveAudioChunks: [livePCM], expectLiveFastPath: false
            )
        }

        // 7. Non-16kHz sample rate (48 kHz -> bit-identical batch fallback).
        do {
            let start = 7_000.0
            let pcm48 = Self.synthPCM(seconds: 1.5, sampleRate: 48_000)
            let frames = (0..<37).map { i in
                EyesLearningCapture.SyncFrame(
                    timestampSeconds: start + Double(i) * 0.040,
                    seen: true,
                    mouth18x14: Self.synthMouth(index: i),
                    opening: 0.09,
                    width: 0.42
                )
            }
            try await assertBitIdentical(
                scorer: scorer, samples: pcm48, sampleRate: 48_000, audioStart: start, clockOffset: 0,
                frames: frames, expectLiveFastPath: false
            )
        }

        // 8. Cancelled mid-hold / sleep -> finish returns nil immediately, no hang or leak.
        do {
            let start = 8_000.0
            let pcm = Self.synthPCM(seconds: 2.0)
            let frames = (0..<50).map { i in
                EyesLearningCapture.SyncFrame(
                    timestampSeconds: start + Double(i) * 0.040,
                    seen: true,
                    mouth18x14: Self.synthMouth(index: i),
                    opening: 0.09,
                    width: 0.42
                )
            }
            let live = try XCTUnwrap(scorer.makeLiveTake(cameraClockOffset: 0, sampleRate: 16_000))
            live.noteAudioStart(at: start)
            live.hearAudio(Array(pcm.prefix(16_000)))
            for f in frames.prefix(25) { live.hearSyncFrame(f) }
            live.cancel()
            let res = await live.finish(samples: pcm, capture: Self.makeCapture(audioStart: start, clockOffset: 0, frames: frames))
            XCTAssertNil(res, "cancelled live sync must return nil immediately")
        }
    }
}
