import XCTest
@testable import DictationCore

/// Verifies every picture-to-80 ms-step alignment scenario required for Eyes:
/// 1. Separate camera and microphone clocks (offset, mic startup delay, drift).
/// 2. Late camera start (opening steps stay strictly unseen).
/// 3. Dropped pictures, low fps, unseen faces, and contested slots (never frozen).
/// 4. Hands-free omitted pauses and synthetic silence seams.
/// 5. Takes cut into pieces (streamed segments, tails, chunks, retries, live looks).
/// 6. Shortened-pause second listens (spliced buffers gathered cleanly to exact steps).
/// 7. Bit-exact parity between online streaming (`EyesLiveSlotBuffer`) and offline batch.
final class EyesTimelineAlignerTests: XCTestCase {
    private let sampleRate = 16_000

    private func makeCut(at t: Double, value: UInt8) -> LipCutFrame {
        LipCutFrame(
            timestampSeconds: t,
            mouth88: [UInt8](repeating: value, count: LipCutFrame.eyesPixelsPerCrop),
            faceSeen: true
        )
    }

    private func makeLegacy96Cut(at t: Double, innerValue: UInt8, borderValue: UInt8 = 250) -> LipCutFrame {
        var lip = [UInt8](repeating: borderValue, count: LipCutFrame.pixelsPerCrop)
        for row in 4..<92 {
            for col in 4..<92 {
                lip[row * 96 + col] = innerValue
            }
        }
        let face = [UInt8](repeating: 1, count: LipCutFrame.pixelsPerCrop)
        return LipCutFrame(timestampSeconds: t, lip: lip, face: face, faceSeen: true)
    }

    private func slotPixel(_ aligned: EyesAlignedPictures, slot: Int) -> UInt8 {
        aligned.pixels[slot * EyesTakeTimeline.pixelsPerPicture]
    }

    // MARK: - 1. Camera and microphone clocks

    func testSeparateCameraAndMicrophoneClocksWithOffset() {
        // Microphone clock starts at 500.0 s; camera clock is 1200.0 s ahead (t_cam = t_mic + 1200.0).
        let timeline = EyesTakeTimeline(
            audioStartTime: 500.0,
            sampleRate: sampleRate,
            cameraClockOffset: -1200.0
        )
        let cuts = (0..<10).map { i in
            makeCut(at: 1700.0 + Double(i) * 0.040, value: UInt8(10 + i))
        }
        let aligned = EyesAlignedPictures.align(cuts: cuts, timeline: timeline, sampleCount: 6_400)  // 0.4 s = 10 slots = 5 steps
        XCTAssertEqual(aligned.slotCount, 10)
        XCTAssertEqual(aligned.stepCount, 5)
        XCTAssertEqual(aligned.seen, [UInt8](repeating: 1, count: 10))
        XCTAssertEqual(aligned.stepSeen, [Bool](repeating: true, count: 5))
        for i in 0..<10 {
            XCTAssertEqual(slotPixel(aligned, slot: i), UInt8(10 + i))
        }
    }

    func testMicrophoneStartupDelayReanchorsWithoutShiftingPicturesWrongly() {
        // Key down at 10.000 s, microphone opens 160 ms later at 10.160 s (2 steps of 80 ms).
        var timeline = EyesTakeTimeline(audioStartTime: 10.000, sampleRate: sampleRate)
        let shift = timeline.reanchorAudioStart(to: 10.160)
        XCTAssertEqual(shift, 2, "160 ms delay must equal +2 encoder steps")

        // Pictures captured before 10.140 s (before sample 0 minus half a slot) are ignored;
        // picture at 10.160 s lands cleanly on slot 0 (step 0).
        let cuts = [
            makeCut(at: 10.000, value: 1),
            makeCut(at: 10.080, value: 2),
            makeCut(at: 10.160, value: 30),
            makeCut(at: 10.200, value: 31),
        ]
        let aligned = EyesAlignedPictures.align(cuts: cuts, timeline: timeline, sampleCount: 1_280)
        XCTAssertEqual(aligned.slotCount, 2)
        XCTAssertEqual(aligned.seen, [1, 1])
        XCTAssertEqual(slotPixel(aligned, slot: 0), 30)
        XCTAssertEqual(slotPixel(aligned, slot: 1), 31)
    }

    func testClockDriftCalibrationKeepsLongTakeAligned() {
        // 200-second take (3,200,000 samples) where the mic crystal runs 0.1% slower
        // (actual monotonic span is 200.200 s, i.e., +200 ms = 5 picture slots of drift!).
        let totalSamples = 200 * sampleRate
        var timeline = EyesTakeTimeline(audioStartTime: 100.0, sampleRate: sampleRate)
        timeline.seal(totalSamples: totalSamples, endTime: 300.200)

        // A picture right near the end at t = 300.160 s should map to slot 4999 (last slot),
        // not spill past the end of the take!
        let nearEnd = timeline.pictureSlot(forCameraTime: 300.160)
        XCTAssertNotNil(nearEnd)
        XCTAssertEqual(nearEnd?.slot, 4_999)
    }

    // MARK: - 2. Late camera start

    func testLateCameraStartLeavesOpeningStepsStrictlyUnseen() {
        // Audio starts at t = 20.000 s for 1.0 s (25 slots = 13 steps).
        // Camera warms up late and delivers its first picture at t = 20.320 s (slot 8 = step 4).
        let timeline = EyesTakeTimeline(audioStartTime: 20.000, sampleRate: sampleRate)
        let cuts = (8..<25).map { slot in
            makeCut(at: 20.000 + Double(slot) * 0.040, value: UInt8(50 + slot))
        }
        let aligned = EyesAlignedPictures.align(cuts: cuts, timeline: timeline, sampleCount: sampleRate)

        XCTAssertEqual(aligned.slotCount, 25)
        XCTAssertEqual(aligned.stepCount, 13)
        // Slots 0..<8 (steps 0..<4) MUST remain strictly unseen and zeroed — never shifted!
        for slot in 0..<8 {
            XCTAssertEqual(aligned.seen[slot], 0, "slot \(slot) must stay unseen")
            XCTAssertEqual(slotPixel(aligned, slot: slot), 0, "slot \(slot) pixels must be zero")
        }
        for step in 0..<4 {
            XCTAssertFalse(aligned.stepSeen[step], "step \(step) must be unseen")
        }
        for slot in 8..<25 {
            XCTAssertEqual(aligned.seen[slot], 1)
            XCTAssertEqual(slotPixel(aligned, slot: slot), UInt8(50 + slot))
        }
        for step in 4..<13 {
            XCTAssertTrue(aligned.stepSeen[step])
        }
    }

    // MARK: - 3. Dropped pictures, low fps, unseen faces, contested slots

    func testDroppedPicturesAndHalfSeenStepsMatchSpecRule5() {
        // 0.48 s take = 12 picture slots = 6 encoder steps.
        // Step 0 (slots 0,1): both seen -> step seen
        // Step 1 (slots 2,3): both dropped -> step unseen
        // Step 2 (slots 4,5): slot 4 seen, slot 5 dropped -> step seen (SPEC rule 5)
        // Step 3 (slots 6,7): slot 6 unseen, slot 7 seen -> step seen
        // Step 4 (slots 8,9): both faceSeen=false -> step unseen
        // Step 5 (slots 10,11): slot 10 has closer unseen beating farther seen -> step unseen!
        let timeline = EyesTakeTimeline(audioStartTime: 0.0, sampleRate: sampleRate)
        let cuts: [LipCutFrame] = [
            makeCut(at: 0.000, value: 10),
            makeCut(at: 0.040, value: 11),
            // slots 2, 3 dropped
            makeCut(at: 0.160, value: 14),
            // slot 5 dropped
            .unseen(at: 0.240),
            makeCut(at: 0.280, value: 17),
            .unseen(at: 0.320),
            .unseen(at: 0.360),
            // slot 10: farther seen (dist 15 ms) vs closer unseen (dist 2 ms) -> must clear!
            makeCut(at: 0.385, value: 99),
            .unseen(at: 0.402),
        ]
        let aligned = EyesAlignedPictures.align(cuts: cuts, timeline: timeline, sampleCount: 12 * 640)
        XCTAssertEqual(aligned.seen, [1, 1, 0, 0, 1, 0, 0, 1, 0, 0, 0, 0])
        XCTAssertEqual(aligned.stepSeen, [true, false, true, true, false, false])
        // Verify dropped and cleared slots contain exact zeros (never frozen face).
        for emptySlot in [2, 3, 5, 6, 8, 9, 10, 11] {
            XCTAssertEqual(slotPixel(aligned, slot: emptySlot), 0, "slot \(emptySlot) must be zeroed")
        }
    }

    func testTwentyFiveHzJitterNeverDoubleHitsAdjacentSlot() {
        // 25 Hz stream starting at 0.000 with +-5 ms jitter must fill 100% of slots.
        let timeline = EyesTakeTimeline(audioStartTime: 1000.0, sampleRate: sampleRate)
        let jitters = [-0.004, +0.005, -0.003, +0.002, -0.005, +0.004, -0.001, +0.003]
        let cuts = jitters.enumerated().map { idx, j in
            makeCut(at: 1000.0 + Double(idx) * 0.040 + j, value: UInt8(20 + idx))
        }
        let aligned = EyesAlignedPictures.align(cuts: cuts, timeline: timeline, sampleCount: 8 * 640)
        XCTAssertEqual(aligned.seen, [UInt8](repeating: 1, count: 8))
        for i in 0..<8 {
            XCTAssertEqual(slotPixel(aligned, slot: i), UInt8(20 + i))
        }
    }

    func testLegacy96x96CutCenterCropsToExact88x88() {
        let cut = makeLegacy96Cut(at: 0.0, innerValue: 73, borderValue: 250)
        XCTAssertTrue(cut.isValid)
        XCTAssertTrue(cut.hasReaderCrops)
        XCTAssertTrue(cut.hasEyesPicture)
        let px = cut.eyesPixels()
        XCTAssertEqual(px?.count, 88 * 88)
        XCTAssertTrue(px?.allSatisfy { $0 == 73 } == true, "must strip 4 px border on every side")
    }

    // MARK: - 4. Hands-free pauses left out

    func testHandsFreeOmittedPauseDiscardsPausePicturesAndZeroesSeam() {
        // Speak 0.0..0.40 s (samples 0..<6400, slots 0..<10, steps 0..<5).
        // Pause from t = 0.40 s to t = 5.40 s (5 s omitted); CapturePauseGate inserts
        // 6400 samples (0.40 s = slots 10..<20, steps 5..<10) of synthetic silence seam.
        // Resume at t = 5.40 s for 0.40 s (samples 12800..<19200, slots 20..<30, steps 10..<15).
        var timeline = EyesTakeTimeline(audioStartTime: 10.0, sampleRate: sampleRate)
        timeline.recordOmittedPause(
            atSample: 6_400,
            seamSamples: 6_400,
            pauseStartTime: 10.40,
            resumeTime: 15.40
        )

        var cuts: [LipCutFrame] = []
        // Pre-pause pictures (t = 10.00 ..< 10.40) -> marker 11
        for i in 0..<10 {
            cuts.append(makeCut(at: 10.0 + Double(i) * 0.040, value: 11))
        }
        // Pictures DURING the 5-second omitted pause (t = 10.40 ..< 15.40) -> marker 99 (MUST BE DISCARDED!)
        for i in 0..<125 {
            cuts.append(makeCut(at: 10.40 + Double(i) * 0.040, value: 99))
        }
        // Post-resume pictures (t = 15.40 ..< 15.80) -> marker 22
        for i in 0..<10 {
            cuts.append(makeCut(at: 15.40 + Double(i) * 0.040, value: 22))
        }

        let aligned = EyesAlignedPictures.align(cuts: cuts, timeline: timeline, sampleCount: 19_200)
        XCTAssertEqual(aligned.slotCount, 30)
        XCTAssertEqual(aligned.stepCount, 15)

        // Pre-pause slots 0..<10: marker 11
        for s in 0..<10 {
            XCTAssertEqual(aligned.seen[s], 1)
            XCTAssertEqual(slotPixel(aligned, slot: s), 11)
        }
        // Synthetic pause seam slots 10..<20 (steps 5..<10): strictly unseen & zeroed
        for s in 10..<20 {
            XCTAssertEqual(aligned.seen[s], 0, "seam slot \(s) must be unseen")
            XCTAssertEqual(slotPixel(aligned, slot: s), 0)
        }
        for step in 5..<10 {
            XCTAssertFalse(aligned.stepSeen[step], "seam step \(step) must be unseen")
        }
        // Post-resume slots 20..<30: marker 22 (and NEVER marker 99!)
        for s in 20..<30 {
            XCTAssertEqual(aligned.seen[s], 1)
            XCTAssertEqual(slotPixel(aligned, slot: s), 22)
        }
    }

    func testMultipleHandsFreePausesStayAligned() {
        var timeline = EyesTakeTimeline(audioStartTime: 0.0, sampleRate: sampleRate)
        // Span 0: 0..<3200 (0.0..0.2 s, slots 0..<5)
        // Pause 1: t=0.2..2.2 s, seam 1280 samples (slots 5..<7)
        // Span 1: 4480..<7680 (t=2.2..2.4 s, slots 7..<12)
        // Pause 2: t=2.4..6.4 s, seam 1280 samples (slots 12..<14)
        // Span 2: 8960..<12160 (t=6.4..6.6 s, slots 14..<19)
        timeline.recordOmittedPause(atSample: 3_200, seamSamples: 1_280, pauseStartTime: 0.20, resumeTime: 2.20)
        timeline.recordOmittedPause(atSample: 7_680, seamSamples: 1_280, pauseStartTime: 2.40, resumeTime: 6.40)

        let cuts = [
            makeCut(at: 0.08, value: 1),   // slot 2
            makeCut(at: 1.00, value: 99),  // omitted pause 1
            makeCut(at: 2.28, value: 2),   // slot 9
            makeCut(at: 4.50, value: 99),  // omitted pause 2
            makeCut(at: 6.48, value: 3),   // slot 16
        ]
        let aligned = EyesAlignedPictures.align(cuts: cuts, timeline: timeline, sampleCount: 12_160)
        XCTAssertEqual(slotPixel(aligned, slot: 2), 1)
        XCTAssertEqual(aligned.seen[5], 0)
        XCTAssertEqual(aligned.seen[6], 0)
        XCTAssertEqual(slotPixel(aligned, slot: 9), 2)
        XCTAssertEqual(aligned.seen[12], 0)
        XCTAssertEqual(aligned.seen[13], 0)
        XCTAssertEqual(slotPixel(aligned, slot: 16), 3)
        XCTAssertFalse(aligned.pixels.contains(99))
    }

    // MARK: - 5. Take cut in pieces

    func testContiguousPiecesAndFractionalSampleBoundariesMapToNearest80msStep() {
        let timeline = EyesTakeTimeline(audioStartTime: 0.0, sampleRate: sampleRate)

        // Whole 20 s take: 0..<320_000 -> offset 0, 250 steps
        XCTAssertEqual(
            timeline.stepMapping(for: .contiguous(0..<320_000)),
            .offset(baseStep: 0, stepCount: 250)
        )
        // Committed segment 15 s + tail 5 s:
        XCTAssertEqual(
            timeline.stepMapping(for: .contiguous(240_000..<320_000)),
            .offset(baseStep: 188, stepCount: 63)  // 240_000 / 1280 = 187.5 -> rounds to 188
        )
        // Exact multiple of 1280 (e.g. 16.0 s = 256_000 = step 200):
        XCTAssertEqual(
            timeline.stepMapping(for: .contiguous(256_000..<320_000)),
            .offset(baseStep: 200, stepCount: 50)
        )
        // Context retry window starting 2 s earlier:
        XCTAssertEqual(
            timeline.stepMapping(for: .contiguous(224_000..<320_000)),
            .offset(baseStep: 175, stepCount: 75)
        )
        // Empty range -> 0 steps
        XCTAssertEqual(
            timeline.stepMapping(for: .contiguous(100..<100)),
            .offset(baseStep: 0, stepCount: 0)
        )
    }

    // MARK: - 6. Second listens (shortened pauses)

    func testSecondListenSplicedSegmentsGatherExactOriginalSteps() {
        // Original take: 4.0 s = 64,000 samples = 50 steps of 80 ms.
        // ThinkingPauses shortens a 2.0 s pause [1.0..3.0 s] (samples 16_000..<48_000)
        // down to 0.5 s by keeping [0.0..1.25 s] (0..<20_000) and [2.75..4.0 s] (44_000..<64_000).
        let timeline = EyesTakeTimeline(audioStartTime: 0.0, sampleRate: sampleRate)
        let spliced = EyesStretchMap.spliced([0..<20_000, 44_000..<64_000])
        guard case let .gathered(sourceSteps) = timeline.stepMapping(for: spliced) else {
            return XCTFail("expected .gathered mapping for spliced second listen")
        }

        // Combined listen has 40,000 samples = 32 steps (ceil(40000 / 1280) = 32).
        XCTAssertEqual(sourceSteps.count, 32)
        // Step 0 of listen (mid sample 640 -> orig 640 -> step 1) and step 10 (mid 13440 -> orig 13440 -> step 11).
        XCTAssertEqual(sourceSteps[0], timeline.stepIndex(forSample: 640))
        // Step 20 of listen: listenMid = 20 * 1280 + 640 = 26_240 -> inside second segment
        // at delta = 26_240 - 20_000 = 6_240 -> origSample = 44_000 + 6_240 = 50_240 -> step 39!
        XCTAssertEqual(sourceSteps[20], timeline.stepIndex(forSample: 50_240))
        XCTAssertEqual(sourceSteps[20], 39)

        // Verify EyesHintGather copies the exact original step rows with dim = 4.
        let dim = 4
        let totalSteps = 50
        var fullHints = [Float](repeating: 0, count: totalSteps * dim)
        for s in 0..<totalSteps {
            fullHints[s * dim] = Float(s + 1)
        }
        let gathered = EyesHintGather.gather(
            from: fullHints,
            totalSteps: totalSteps,
            dimension: dim,
            sourceSteps: sourceSteps
        )
        XCTAssertTrue(gathered.hasNonZero)
        XCTAssertEqual(gathered.values.count, 32 * dim)
        XCTAssertEqual(gathered.values[20 * dim], Float(39 + 1))
    }

    func testSecondListenLeavesHandsFreePauseSeamStepsUnseen() {
        var timeline = EyesTakeTimeline(audioStartTime: 0.0, sampleRate: sampleRate)
        // Seam silence occupies samples 6_400..<12_800 (steps 5..<10).
        timeline.recordOmittedPause(atSample: 6_400, seamSamples: 6_400, pauseStartTime: 0.40, resumeTime: 3.40)

        let spliced = EyesStretchMap.spliced([0..<19_200])
        guard case let .gathered(sourceSteps) = timeline.stepMapping(for: spliced) else {
            return XCTFail("expected .gathered")
        }
        // Steps whose midpoint lands in [6_400..<12_800) must be nil (unseen).
        for step in 5..<10 {
            XCTAssertNil(sourceSteps[step], "seam step \(step) must map to nil")
        }
        XCTAssertNotNil(sourceSteps[0])
        XCTAssertNotNil(sourceSteps[12])
    }

    // MARK: - 7. Online streaming vs Offline batch bit-for-bit parity

    func testOnlineLiveSlotBufferMatchesOfflineAlignBitForBit() {
        // Complex scenario combining: clock offset + late camera start + 30 fps jitter
        // + dropped burst + unseen face + hands-free pause with 6400-sample seam.
        var timeline = EyesTakeTimeline(
            audioStartTime: 50.0,
            sampleRate: sampleRate,
            cameraClockOffset: -100.0
        )
        timeline.recordOmittedPause(
            atSample: 16_000,      // 1.0 s (slot 25)
            seamSamples: 6_400,    // 0.4 s (slots 25..<35)
            pauseStartTime: 51.0,
            resumeTime: 54.0
        )
        let totalSamples = 38_400  // 2.4 s = 60 slots = 30 steps

        var cuts: [LipCutFrame] = []
        // Late start: first camera picture at t_mic = 50.24 s (t_cam = 150.24, slot 6)
        // 30 fps frames through pre-pause, with a dropped gap around 50.52..50.64 and unseen at 50.76
        var t = 50.24
        var marker: UInt8 = 10
        while t < 51.0 {
            if t < 50.52 || t > 50.64 {
                if abs(t - 50.76) < 0.02 {
                    cuts.append(.unseen(at: t + 100.0))
                } else {
                    cuts.append(makeCut(at: t + 100.0, value: marker))
                    marker &+= 1
                    if marker == 0 { marker = 1 }
                }
            }
            t += 1.0 / 30.0
        }
        // Pictures during the omitted pause [51.0 ..< 54.0) -> must be ignored by BOTH!
        for i in 0..<20 {
            cuts.append(makeCut(at: 151.05 + Double(i) * 0.10, value: 254))
        }
        // Post-resume pictures [54.0 ..< 55.0)
        t = 54.0
        while t < 55.0 {
            cuts.append(makeCut(at: t + 100.0, value: marker))
            marker &+= 1
            if marker == 0 { marker = 1 }
            t += 1.0 / 30.0
        }

        let offline = EyesAlignedPictures.align(cuts: cuts, timeline: timeline, sampleCount: totalSamples)

        var online = EyesLiveSlotBuffer(timeline: timeline)
        var onlinePixels: [UInt8] = []
        var onlineSeen: [UInt8] = []
        for cut in cuts {
            if let batch = online.ingest(cut) {
                XCTAssertEqual(batch.firstSlot, onlineSeen.count)
                onlinePixels.append(contentsOf: batch.pixels)
                onlineSeen.append(contentsOf: batch.seen)
            }
        }
        if let tail = online.flush(upToSlotCount: offline.slotCount) {
            XCTAssertEqual(tail.firstSlot, onlineSeen.count)
            onlinePixels.append(contentsOf: tail.pixels)
            onlineSeen.append(contentsOf: tail.seen)
        }

        XCTAssertEqual(onlineSeen, offline.seen)
        XCTAssertEqual(onlinePixels, offline.pixels)
    }

    func testOnlineLiveSlotBufferEmitsNothingWhenNoFaceIsEverSeen() {
        let timeline = EyesTakeTimeline(audioStartTime: 0.0, sampleRate: sampleRate)
        var online = EyesLiveSlotBuffer(timeline: timeline)
        for i in 0..<50 {
            XCTAssertNil(online.ingest(.unseen(at: Double(i) * 0.040)))
        }
        XCTAssertFalse(online.hasAnySeenPicture)
        XCTAssertNil(online.flush(upToSlotCount: 50))
        XCTAssertEqual(online.emittedSlotCount, 0)
    }
}
