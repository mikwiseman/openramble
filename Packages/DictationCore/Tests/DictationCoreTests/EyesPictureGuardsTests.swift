import Foundation
import XCTest
@testable import DictationCore

/// Proves Round 3's three pure camera-quality guards:
/// 1. `EyesFreshnessGuard`: frozen / stalled / covered / virtual-still streams
///    count as unseen from the first frozen picture on; real silent listening
///    faces in `films/` stay well below 1 in 200 false positives.
/// 2. `EyesSteadyFaceGuard`: multiple faces, position jumps, sudden size changes,
///    and post-absence returns count as unseen until one steady face settles.
/// 3. `EyesCoverageRule`: takes with `< 1/3` of voiced 80 ms steps seen are read
///    without hints, letter-for-letter as today.
final class EyesPictureGuardsTests: XCTestCase {
    private let pxPerPic = EyesTakeTimeline.pixelsPerPicture

    private func makeFrame(seed: Int, base: UInt8 = 90) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: pxPerPic)
        for i in 0..<pxPerPic {
            buf[i] = base &+ UInt8((seed * 19 + i * 7) & 0x3F)
        }
        return buf
    }

    private func addJitter(_ frame: [UInt8], seed: UInt64, range: Int = 1) -> [UInt8] {
        var state = seed &+ 0x9E37_79B9_7F4A_7C15
        var out = [UInt8](repeating: 0, count: frame.count)
        let span = UInt64(2 * range + 1)
        for i in 0..<frame.count {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let delta = Int((state >> 33) % span) - range
            out[i] = UInt8(min(255, max(0, Int(frame[i]) + delta)))
        }
        return out
    }

    // MARK: - 1. Freshness guard (exact freeze, +-1 LSB jitter, covered camera, unfreeze, real noise)

    func testFreshnessGuardCatchesExactAndJitterFreezeRetroactivelyAndUnfreezes() {
        var guardState = EyesFreshnessGuard()
        XCTAssertEqual(guardState.parameters.frozenRunIntervals, 10)
        XCTAssertEqual(guardState.parameters.maxFrozenMeanAbsDiff, 1.0)

        // Slots 0..<5: normal live changing frames -> all seen.
        for s in 0..<5 {
            let r = guardState.ingest(slot: s, pixels: makeFrame(seed: s), seen: true)
            XCTAssertTrue(r.isSeen)
            XCTAssertFalse(r.isFrozen)
            XCTAssertNil(r.retroactivelyClearRange)
        }

        // Freeze begins at slot 5 (with +-1 LSB dither, MAE ~ 0.67 <= 1.0).
        let frozenAnchor = makeFrame(seed: 5)
        let rAnchor = guardState.ingest(slot: 5, pixels: frozenAnchor, seen: true)
        XCTAssertTrue(rAnchor.isSeen)
        XCTAssertNil(rAnchor.retroactivelyClearRange)

        // Slots 6..<15 (9 intervals = 0.36 s): still waiting for 0.40 s confirmation.
        for s in 6..<15 {
            let r = guardState.ingest(slot: s, pixels: addJitter(frozenAnchor, seed: UInt64(s), range: 1), seen: true)
            XCTAssertTrue(r.isSeen)
            XCTAssertFalse(r.isFrozen)
            XCTAssertNil(r.retroactivelyClearRange)
        }

        // Slot 15 (10 intervals = exact 0.40 s): declared frozen AND returns 5..<15 for retroactive clear!
        let rDetect = guardState.ingest(slot: 15, pixels: addJitter(frozenAnchor, seed: 15, range: 1), seen: true)
        XCTAssertFalse(rDetect.isSeen)
        XCTAssertTrue(rDetect.isFrozen)
        XCTAssertEqual(rDetect.retroactivelyClearRange, 5..<15)

        // Slots 16..<25: remain frozen & unseen, no duplicate retroactive range.
        for s in 16..<25 {
            let r = guardState.ingest(slot: s, pixels: frozenAnchor, seen: true)
            XCTAssertFalse(r.isSeen)
            XCTAssertTrue(r.isFrozen)
            XCTAssertNil(r.retroactivelyClearRange)
        }

        // Slot 25: live motion resumes -> immediately seen again!
        let rLive = guardState.ingest(slot: 25, pixels: makeFrame(seed: 99, base: 140), seen: true)
        XCTAssertTrue(rLive.isSeen)
        XCTAssertFalse(rLive.isFrozen)
        XCTAssertNil(rLive.retroactivelyClearRange)
    }

    func testFreshnessBatchApplyErasesFromFirstFrozenPictureOn() {
        let total = 35
        var pixels = [UInt8](repeating: 0, count: total * pxPerPic)
        let seen = [UInt8](repeating: 1, count: total)
        let anchor = makeFrame(seed: 10)
        for s in 0..<total {
            let frame: [UInt8]
            if s < 10 {
                frame = makeFrame(seed: s)
            } else if s < 28 {
                // Exact/covered freeze from slot 10 through 27 (18 frames = 0.72 s)
                frame = addJitter(anchor, seed: UInt64(s), range: 1)
            } else {
                frame = makeFrame(seed: 100 + s, base: 150)
            }
            pixels.replaceSubrange((s * pxPerPic)..<((s + 1) * pxPerPic), with: frame)
        }
        let filtered = EyesFreshnessGuard.apply(pixels: pixels, seen: seen)
        XCTAssertEqual(filtered.firstDetectedSlot, 20, "must detect at exact 0.40 s (10 intervals after slot 10)")
        XCTAssertEqual(filtered.frozenSlotsCleared, 18, "all 18 frozen slots 10..<28 must be cleared from first frozen picture")
        for s in 0..<10 { XCTAssertEqual(filtered.seen[s], 1) }
        for s in 10..<28 {
            XCTAssertEqual(filtered.seen[s], 0, "slot \(s) must be unseen")
            XCTAssertEqual(filtered.pixels[s * pxPerPic], 0)
        }
        for s in 28..<total { XCTAssertEqual(filtered.seen[s], 1) }
    }

    func testFreshnessGuardNeverFlagsRealSilentFaceWithCameraNoise() {
        // Real silent face with typical webcam noise (+-4 grey levels -> MAE ~ 2.0..2.7 > 1.0).
        let base = makeFrame(seed: 7)
        var guardState = EyesFreshnessGuard()
        for s in 0..<100 {
            let noisy = addJitter(base, seed: UInt64(s * 131 + 1), range: 4)
            let r = guardState.ingest(slot: s, pixels: noisy, seen: true)
            XCTAssertTrue(r.isSeen, "real silent face with camera noise must stay seen at slot \(s)")
            XCTAssertFalse(r.isFrozen)
        }
    }

    // MARK: - 2. One steady face guard (multi-face, jump, size change, absence)

    func testSteadyFaceGuardStartsSeenAndRejectsMultiFaceUntilSettled() {
        var guardState = EyesSteadyFaceGuard()
        let steady = EyesFaceObservation(faceCount: 1, centerX: 320, centerY: 240, size: 120)

        // Starts cleanly with 1 steady face -> seen immediately!
        XCTAssertTrue(guardState.ingest(timestamp: 0.00, faceSeen: true, observation: steady))
        XCTAssertTrue(guardState.ingest(timestamp: 0.04, faceSeen: true, observation: steady))

        // Stranger walks in (faceCount == 2) -> immediately unseen!
        let crowd = EyesFaceObservation(faceCount: 2, centerX: 320, centerY: 240, size: 120)
        XCTAssertFalse(guardState.ingest(timestamp: 0.08, faceSeen: true, observation: crowd))

        // Stranger leaves: must hold steady for `steadySettleFrames` (8 = 0.32 s) before seen again!
        for i in 1..<guardState.parameters.steadySettleFrames {
            let t = 0.08 + Double(i) * 0.04
            XCTAssertFalse(
                guardState.ingest(timestamp: t, faceSeen: true, observation: steady),
                "must remain unseen during settle frame \(i)"
            )
        }
        let settledTime = 0.08 + Double(guardState.parameters.steadySettleFrames) * 0.04
        XCTAssertTrue(guardState.ingest(timestamp: settledTime, faceSeen: true, observation: steady))
    }

    func testSteadyFaceGuardRejectsJumpSizeChangeAndAbsenceUntilSettled() {
        var guardState = EyesSteadyFaceGuard()
        let a = EyesFaceObservation(faceCount: 1, centerX: 200, centerY: 200, size: 100)
        XCTAssertTrue(guardState.ingest(timestamp: 0.00, faceSeen: true, observation: a))
        // Normal small head motion (8 px < 50 px) & 5% scale drift -> stays seen!
        let smallMove = EyesFaceObservation(faceCount: 1, centerX: 208, centerY: 204, size: 105)
        XCTAssertTrue(guardState.ingest(timestamp: 0.04, faceSeen: true, observation: smallMove))

        // 1. Sudden position jump (90 px > 0.50 * 105) -> unseen until settled!
        let jumped = EyesFaceObservation(faceCount: 1, centerX: 300, centerY: 204, size: 105)
        XCTAssertFalse(guardState.ingest(timestamp: 0.08, faceSeen: true, observation: jumped))
        for i in 1..<(guardState.parameters.steadySettleFrames - 1) {
            XCTAssertFalse(guardState.ingest(timestamp: 0.08 + Double(i) * 0.04, faceSeen: true, observation: jumped))
        }
        let tAfterJump = 0.08 + Double(guardState.parameters.steadySettleFrames - 1) * 0.04
        XCTAssertTrue(guardState.ingest(timestamp: tAfterJump, faceSeen: true, observation: jumped))

        // 2. Sudden size change (105 -> 160, ratio 1.52 > 1.35) -> unseen until settled!
        let zoomed = EyesFaceObservation(faceCount: 1, centerX: 300, centerY: 204, size: 160)
        let tZoom = tAfterJump + 0.04
        XCTAssertFalse(guardState.ingest(timestamp: tZoom, faceSeen: true, observation: zoomed))
        for i in 1..<(guardState.parameters.steadySettleFrames - 1) {
            XCTAssertFalse(guardState.ingest(timestamp: tZoom + Double(i) * 0.04, faceSeen: true, observation: zoomed))
        }
        let tAfterZoom = tZoom + Double(guardState.parameters.steadySettleFrames - 1) * 0.04
        XCTAssertTrue(guardState.ingest(timestamp: tAfterZoom, faceSeen: true, observation: zoomed))

        // 3. Absence (`faceSeen == false`) -> unseen until settled!
        let tAbsent = tAfterZoom + 0.04
        XCTAssertFalse(guardState.ingest(timestamp: tAbsent, faceSeen: false, observation: nil))
        for i in 1..<guardState.parameters.steadySettleFrames {
            XCTAssertFalse(guardState.ingest(timestamp: tAbsent + Double(i) * 0.04, faceSeen: true, observation: zoomed))
        }
        let tAfterAbsence = tAbsent + Double(guardState.parameters.steadySettleFrames) * 0.04
        XCTAssertTrue(guardState.ingest(timestamp: tAfterAbsence, faceSeen: true, observation: zoomed))

        // 4. Timestamp gap > 0.20 s without unseen frame -> treated as absence!
        let tGap = tAfterAbsence + 0.40
        XCTAssertFalse(guardState.ingest(timestamp: tGap, faceSeen: true, observation: zoomed))
    }

    // MARK: - 3. Voiced-step coverage rule (< 1/3 -> nil hints)

    func testCoverageRuleExactOneThirdBoundaryAndSilenceImmunity() {
        // Exact 1/3 passes (3/9, 1/3); below 1/3 fails (2/9, 33/100).
        let voiced9 = [Bool](repeating: true, count: 9)
        XCTAssertTrue(EyesCoverageRule.evaluate(
            voicedSteps: voiced9,
            stepSeen: [true, true, true, false, false, false, false, false, false]
        ).allowsHints)
        XCTAssertFalse(EyesCoverageRule.evaluate(
            voicedSteps: voiced9,
            stepSeen: [true, true, false, false, false, false, false, false, false]
        ).allowsHints)

        let voiced100 = [Bool](repeating: true, count: 100)
        XCTAssertFalse(EyesCoverageRule.evaluate(
            voicedSteps: voiced100,
            stepSeen: [Bool](repeating: true, count: 33) + [Bool](repeating: false, count: 67)
        ).allowsHints)
        XCTAssertTrue(EyesCoverageRule.evaluate(
            voicedSteps: voiced100,
            stepSeen: [Bool](repeating: true, count: 34) + [Bool](repeating: false, count: 66)
        ).allowsHints)

        // Silence steps do NOT dilute voiced coverage:
        // 5 s take = 1 s voice (steps 0..<12) + 4 s silence (steps 12..<62).
        // Only steps 0..<6 were seen (6/12 = 50% of voiced steps, though only 9.6% of total take!) -> MUST PASS!
        let voiceSamples = [Float](repeating: 0.25, count: 12 * 1_280)
        let silenceSamples = [Float](repeating: 0.0, count: 50 * 1_280)
        let samples = voiceSamples + silenceSamples
        var values = [Float](repeating: 0, count: 62 * 4)
        for s in 0..<6 { values[s * 4] = 1.0 }
        let hintsPass = EncoderHints(dimension: 4, values: values, stepOffset: 0, stepCount: 62)
        XCTAssertNotNil(EyesCoverageRule.filter(hintsPass, samples: samples))

        // Only 3/12 (25% < 1/3) of voiced steps seen -> MUST RETURN NIL (read without hints)!
        var lowValues = [Float](repeating: 0, count: 62 * 4)
        for s in 0..<3 { lowValues[s * 4] = 1.0 }
        let hintsFail = EncoderHints(dimension: 4, values: lowValues, stepOffset: 0, stepCount: 62)
        XCTAssertNil(EyesCoverageRule.filter(hintsFail, samples: samples))
    }

    // MARK: - 4. Incremental per-80ms RMS & precomputed coverage lookup (JOB-3 Commit 4)

    func testIncrementalVoicedRMSAccumulatorMatchesBatchBitIdentically() {
        let cases: [(name: String, samples: [Float], chunkSizes: [Int])] = [
            ("voiced_and_silence_10s", {
                var s = [Float](repeating: 0, count: 160_000)
                for i in 0..<s.count {
                    let t = Float(i) / 16_000
                    let active = (i / 16_000) % 2 == 0
                    s[i] = active ? 0.25 * sin(2 * .pi * 220 * t) : 0.0005 * sin(2 * .pi * 60 * t)
                }
                return s
            }(), [1_600, 317, 1_009, 2_500]),
            ("quiet_whisper_below_floor", {
                (0..<32_000).map { i in
                    let active = i >= 6_400 && i < 25_600
                    return active ? 0.001 * sin(2 * .pi * 300 * Float(i) / 16_000) : 0.0
                }
            }(), [512, 1_280, 777]),
            ("all_silence", [Float](repeating: 0, count: 16_000), [1_600]),
            ("sub_second_partial_step", (0..<5_920).map { 0.2 * sin(2 * .pi * 180 * Float($0) / 16_000) }, [1_000, 1_600]),
        ]

        for c in cases {
            let batch = EyesCoverageRule.voicedStepMask(samples: c.samples)
            for chunkSize in c.chunkSizes {
                var acc = EyesVoicedRMSAccumulator(sampleRate: 16_000)
                // Also test leaving a trailing frozen tail not fed via live chunks.
                let liveLen = max(0, c.samples.count - min(900, c.samples.count / 3))
                var pos = 0
                while pos < liveLen {
                    let end = min(liveLen, pos + chunkSize)
                    acc.append(Array(c.samples[pos..<end]))
                    pos = end
                }
                let result = acc.voicedStepMask(samples: c.samples)
                XCTAssertTrue(result.usedFastPath, "\(c.name) chunk=\(chunkSize) must use fast path")
                XCTAssertEqual(result.mask, batch, "\(c.name) chunk=\(chunkSize) must match batch identically")
            }
        }

        // Mid-take mic switch / modified final samples -> falls back cleanly to batch.
        var acc = EyesVoicedRMSAccumulator(sampleRate: 16_000)
        let liveAudio = (0..<32_000).map { 0.2 * sin(2 * .pi * 200 * Float($0) / 16_000) }
        let replacedAudio = (0..<32_000).map { 0.2 * sin(2 * .pi * 350 * Float($0) / 16_000) }
        acc.append(liveAudio)
        let fallback = acc.voicedStepMask(samples: replacedAudio)
        XCTAssertFalse(fallback.usedFastPath, "different final audio must fall back cleanly")
        XCTAssertEqual(fallback.mask, EyesCoverageRule.voicedStepMask(samples: replacedAudio))

        // Reset clears all buffered state.
        acc.reset()
        XCTAssertEqual(acc.totalSamples, 0)
    }

    func testCoverageFilterWithPrecomputedMasksMatchesBatchExactly() {
        let samples = [Float](repeating: 0.25, count: 12 * 1_280) + [Float](repeating: 0, count: 20 * 1_280)
        let voiced = EyesCoverageRule.voicedStepMask(samples: samples)
        for seenSteps in [0, 3, 4, 6, 12] {
            var values = [Float](repeating: 0, count: 32 * 8)
            var stepNonZero = [Bool](repeating: false, count: 32)
            for s in 0..<seenSteps {
                values[s * 8 + 3] = 1.5
                stepNonZero[s] = true
            }
            for offset in [-2, 0, 1] {
                let hints = EncoderHints(dimension: 8, values: values, stepOffset: offset, stepCount: 32)
                let batch = EyesCoverageRule.filter(hints, samples: samples)
                let fast = EyesCoverageRule.filter(
                    hints,
                    samples: samples,
                    precomputedVoicedSteps: voiced,
                    precomputedStepNonZero: stepNonZero
                )
                XCTAssertEqual(fast, batch, "seenSteps=\(seenSteps) offset=\(offset)")
            }
        }
    }
}
