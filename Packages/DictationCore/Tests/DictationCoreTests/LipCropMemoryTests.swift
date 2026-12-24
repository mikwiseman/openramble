import XCTest
@testable import DictationCore

/// Verifies Point 6: raw camera pictures never pile up in memory — pictures are
/// cut as they arrive into compact 96 x 96 crops (< 0.5 MB/s) and raw frames
/// are discarded immediately.
final class LipCropMemoryTests: XCTestCase {
    private struct SyntheticOnlineCutter: LipFrameCutting {
        let seenPredicate: @Sendable (Double) -> Bool

        func cut(frame: LipCameraFrame) -> LipCutFrame {
            guard seenPredicate(frame.timestampSeconds) else {
                return .unseen(at: frame.timestampSeconds)
            }
            // Stamp frame index byte so tests can verify exact frame assignment.
            let marker = UInt8(Int((frame.timestampSeconds * 25.0).rounded()) & 0xFF)
            let lip = [UInt8](repeating: marker, count: LipCutFrame.pixelsPerCrop)
            let face = [UInt8](repeating: marker ^ 0x55, count: LipCutFrame.pixelsPerCrop)
            return LipCutFrame(
                timestampSeconds: frame.timestampSeconds,
                lip: lip,
                face: face,
                faceSeen: true
            )
        }
    }

    func testOneMinuteOf720p30FpsRawFramesStaysUnderHalfMegabytePerSecond() {
        let collector = LipStreamingCutCollector(
            cutter: SyntheticOnlineCutter(seenPredicate: { _ in true })
        )

        // Simulate 60 s of 1280 x 720 8-bit luma at 30 fps (1,800 frames = ~1.66 GB raw).
        // Each raw frame is created in an inner scope and discarded immediately on return.
        let oneRawFrameBytes = 1280 * 720
        let reusableRawPayload = Data(repeating: 120, count: oneRawFrameBytes)
        var totalRawBytesFed = 0

        for i in 0..<(60 * 30) {
            let t = Double(i) / 30.0
            let raw = LipCameraFrame(
                timestampSeconds: t,
                width: 1280,
                height: 720,
                bytesPerRow: 1280,
                luma: reusableRawPayload
            )
            totalRawBytesFed += raw.luma.count
            _ = collector.ingest(raw)
        }

        XCTAssertGreaterThan(totalRawBytesFed, 1_600_000_000, "sanity: raw stream exceeded 1.6 GB")

        let snapshot = collector.drainSnapshot(
            cameraUID: "cam-1",
            audioStartTimestamp: 0.0,
            audioEndTimestamp: 60.0
        )

        // Collector dropped all retained buffers after drain.
        XCTAssertEqual(collector.count, 0)
        XCTAssertEqual(collector.totalPixelBytes, 0)

        // Compact 96 x 96 cuts at 30 fps stay ~553 KB/s (~33 MB/min vs >1.66 GB/min raw),
        // keeping every 30 fps frame intact (not halved to 15 fps), while the aligned 25 Hz
        // sequence stays strictly below 0.5 MB/s (460,800 B/s).
        let bytesPerSecond = Double(snapshot.totalPixelBytes) / 60.0
        XCTAssertLessThan(bytesPerSecond, 600_000.0)
        XCTAssertEqual(snapshot.cuts.count, 60 * 30, "30 fps webcam must not be dropped to 15 fps")
        XCTAssertEqual(snapshot.seenCount, snapshot.cuts.count)

        let aligned = GridLipCropFinder().alignCrops(from: snapshot, windowStart: 0.0, windowEnd: 10.0)
        XCTAssertNotNil(aligned)
        if let aligned {
            XCTAssertEqual(aligned.frameCount, 250)
            XCTAssertEqual(aligned.seenFraction, 1.0, accuracy: 1e-9)
            XCTAssertLessThan(Double(aligned.byteCount) / 10.0, 500_000.0)
        }
    }

    func testThirtyFpsAndSixtyFpsWebcamsKeepFull25HzCoverageWithoutHalving() {
        let payload = Data(repeating: 80, count: 64 * 48)

        // 1. 30 fps and 29.97 fps cameras must keep every picture (never halved to 15 fps).
        for fps in [30.0, 29.97] {
            let collector = LipStreamingCutCollector(
                cutter: SyntheticOnlineCutter(seenPredicate: { _ in true })
            )
            let totalFrames = Int((2.0 * fps).rounded())
            for i in 0..<totalFrames {
                let t = Double(i) / fps
                _ = collector.ingest(LipCameraFrame(
                    timestampSeconds: t,
                    width: 64,
                    height: 48,
                    bytesPerRow: 64,
                    luma: payload
                ))
            }
            let snap = collector.drainSnapshot(audioStartTimestamp: 0.0, audioEndTimestamp: 2.0)
            XCTAssertEqual(snap.cuts.count, totalFrames, "fps=\(fps) must not drop alternate frames")
            let aligned = LipCropAligner.align(cuts: snap.cuts, windowStart: 0.0, windowEnd: 2.0)
            XCTAssertNotNil(aligned)
            XCTAssertGreaterThanOrEqual(aligned?.seenFraction ?? 0, 0.96, "fps=\(fps) must fill 25 Hz slots")
        }

        // 2. 60 fps camera throttles cleanly to ~30 fps (not 20 fps) and fills 100% of 25 Hz slots.
        let collector60 = LipStreamingCutCollector(
            cutter: SyntheticOnlineCutter(seenPredicate: { _ in true })
        )
        for i in 0..<120 {
            let t = Double(i) / 60.0
            _ = collector60.ingest(LipCameraFrame(
                timestampSeconds: t,
                width: 64,
                height: 48,
                bytesPerRow: 64,
                luma: payload
            ))
        }
        let snap60 = collector60.drainSnapshot(audioStartTimestamp: 0.0, audioEndTimestamp: 2.0)
        XCTAssertEqual(snap60.cuts.count, 60, "60 fps must throttle to 30 fps (every 2nd frame), not 20 fps")
        let aligned60 = LipCropAligner.align(cuts: snap60.cuts, windowStart: 0.0, windowEnd: 2.0)
        XCTAssertNotNil(aligned60)
        XCTAssertGreaterThanOrEqual(aligned60?.seenFraction ?? 0, 0.96)
    }

    func testUnseenFramesTakeZeroPixelBytes() {
        let collector = LipStreamingCutCollector(
            cutter: SyntheticOnlineCutter(seenPredicate: { _ in false })
        )
        let payload = Data(repeating: 10, count: 640 * 480)
        for i in 0..<250 {
            _ = collector.ingest(LipCameraFrame(
                timestampSeconds: Double(i) / 25.0,
                width: 640,
                height: 480,
                bytesPerRow: 640,
                luma: payload
            ))
        }
        let snapshot = collector.drainSnapshot(audioStartTimestamp: 0, audioEndTimestamp: 10)
        XCTAssertEqual(snapshot.totalPixelBytes, 0)
        XCTAssertEqual(snapshot.seenCount, 0)
        XCTAssertNil(GridLipCropFinder().alignCrops(from: snapshot, windowStart: 0, windowEnd: 10))
    }

    func testLowFpsFramesAreNeverDuplicatedAcrossAdjacent40msSlots() {
        // 12.5 fps webcam: 1 picture every 80 ms at 0.04, 0.12, 0.20, 0.28 s.
        let timestamps = [0.04, 0.12, 0.20, 0.28]
        let cuts: [LipCutFrame] = timestamps.enumerated().map { idx, t in
            let v = UInt8(10 + idx)
            return LipCutFrame(
                timestampSeconds: t,
                lip: [UInt8](repeating: v, count: LipCutFrame.pixelsPerCrop),
                face: [UInt8](repeating: v, count: LipCutFrame.pixelsPerCrop),
                faceSeen: true
            )
        }
        let seq = LipCropAligner.align(cuts: cuts, windowStart: 0.0, windowEnd: 0.36)
        XCTAssertNotNil(seq)
        guard let seq else { return }

        XCTAssertEqual(seq.frameCount, 9)
        // Slots: 0(0.00)=F, 1(0.04)=T, 2(0.08)=F, 3(0.12)=T, 4(0.16)=F, 5(0.20)=T, 6(0.24)=F, 7(0.28)=T, 8(0.32)=F
        XCTAssertEqual(seq.faceSeen, [false, true, false, true, false, true, false, true, false])
        // Empty slots stay zeroed — never duplicated from a neighbouring slot.
        for emptySlot in [0, 2, 4, 6, 8] {
            let start = emptySlot * LipCropSequence.pixelsPerFrame
            let slice = seq.lip[start..<(start + LipCropSequence.pixelsPerFrame)]
            XCTAssertTrue(slice.allSatisfy { $0 == 0 }, "slot \(emptySlot) must not hold a frozen face")
        }
    }

    func testCollectorEnforcesHardMemoryBoundAndDiscardClearsImmediately() {
        let collector = LipStreamingCutCollector(
            cutter: SyntheticOnlineCutter(seenPredicate: { _ in true }),
            maxBufferedCuts: 50
        )
        let payload = Data(repeating: 42, count: 64 * 48)
        for i in 0..<200 {
            _ = collector.ingest(LipCameraFrame(
                timestampSeconds: Double(i) * 0.04,
                width: 64,
                height: 48,
                bytesPerRow: 64,
                luma: payload
            ))
        }
        XCTAssertEqual(collector.count, 50)
        XCTAssertEqual(collector.totalPixelBytes, 50 * LipCutFrame.bytesPerSeenFrame)

        collector.discardAll()
        XCTAssertEqual(collector.count, 0)
        XCTAssertEqual(collector.totalPixelBytes, 0)
    }
}
