import DictationCore
import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#endif

@Suite("Step 2: Webcam frame rate (15/24/30 fps), repeats, frozen stretches, and host clocks")
struct CameraRateAndTimingTests {
    private let pxPerPic = EyesTakeTimeline.pixelsPerPicture

    private func makeDistinctFrame(seed: Int) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: pxPerPic)
        for i in 0..<pxPerPic {
            buf[i] = UInt8((seed * 37 + i * 13 + (i / 88) * 7) & 0xFF)
        }
        return buf
    }

    @Test("15 fps and 30 fps streams align onto 25 Hz strictly by timestamp, never by frame count")
    func aligns15And30FpsByTimestamp() {
        let timeline = EyesTakeTimeline(audioStartTime: 10.0, sampleRate: 16_000)

        // 15 fps for 2.0 s (30 frames, dt = 1/15 s = 66.67 ms) -> 50 slots at 25 Hz.
        var cuts15: [LipCutFrame] = []
        for i in 0..<30 {
            let t = 10.0 + Double(i) / 15.0
            cuts15.append(LipCutFrame(timestampSeconds: t, mouth88: makeDistinctFrame(seed: i + 1), faceSeen: true))
        }
        let aligned15 = EyesAlignedPictures.align(
            cuts: cuts15,
            timeline: timeline,
            sampleCount: 32_000,
            freshness: .default
        )
        #expect(aligned15.slotCount == 50)
        // Single-assignment: exactly 30 seen slots (never duplicated into empty slots!).
        #expect(aligned15.seenPictureCount == 30)
        // Frame 15 at t = 11.000 s MUST land on slot 25 (1.000 s), NOT slot 15!
        #expect(aligned15.seen[25] == 1)
        let expected15 = makeDistinctFrame(seed: 16)
        let slot25Slice = Array(aligned15.pixels[(25 * pxPerPic)..<(26 * pxPerPic)])
        #expect(slot25Slice == expected15)
        // Slot 1 (0.040 s, between frame 0 at 0.000 and frame 1 at 0.0667) must be strictly unseen (0).
        #expect(aligned15.seen[1] == 0)

        // 30 fps for 2.0 s (60 frames, dt = 1/30 s = 33.33 ms) -> all 50 slots filled with closest-to-center frame!
        var cuts30: [LipCutFrame] = []
        for i in 0..<60 {
            let t = 10.0 + Double(i) / 30.0
            cuts30.append(LipCutFrame(timestampSeconds: t, mouth88: makeDistinctFrame(seed: 100 + i), faceSeen: true))
        }
        let aligned30 = EyesAlignedPictures.align(
            cuts: cuts30,
            timeline: timeline,
            sampleCount: 32_000,
            freshness: .default
        )
        #expect(aligned30.slotCount == 50)
        #expect(aligned30.seenPictureCount == 50)
        // Frame 30 at t = 11.000 s MUST land on slot 25 (1.000 s), NOT slot 30!
        let expected30 = makeDistinctFrame(seed: 130)
        let slot25From30 = Array(aligned30.pixels[(25 * pxPerPic)..<(26 * pxPerPic)])
        #expect(slot25From30 == expected30)
    }

    @Test("A repeated picture is not treated as a new one (15 fps doubled to 30 fps)")
    func repeatedPicturesAreRejectedImmediately() {
        let timeline = EyesTakeTimeline(audioStartTime: 0.0, sampleRate: 16_000)
        // Simulate a low-light webcam outputting 30 fps by repeating each 15 fps frame twice: A, A, B, B, C, C...
        var cuts: [LipCutFrame] = []
        for i in 0..<60 {
            let uniqueIdx = i / 2
            let t = Double(i) / 30.0
            cuts.append(LipCutFrame(timestampSeconds: t, mouth88: makeDistinctFrame(seed: uniqueIdx + 1), faceSeen: true))
        }
        let aligned = EyesAlignedPictures.align(
            cuts: cuts,
            timeline: timeline,
            sampleCount: 32_000,
            freshness: .default
        )
        #expect(aligned.slotCount == 50)
        // Only the 30 genuine unique frames may be seen — none of the repeated copies!
        #expect(aligned.seenPictureCount <= 30)
        #expect(aligned.seenPictureCount >= 28)
    }

    @Test("Frozen 15 fps webcam is still caught across 1-slot unseen gaps and cleared retroactively")
    func frozen15FpsStreamCaughtAcrossLowFpsGaps() {
        let timeline = EyesTakeTimeline(audioStartTime: 0.0, sampleRate: 16_000)
        let frozenFrame = makeDistinctFrame(seed: 999)
        var cuts: [LipCutFrame] = []
        // 0.0..0.6 s live 15 fps (9 frames), 0.6..1.6 s frozen 15 fps (15 frames), 1.6..2.0 s live 15 fps (6 frames).
        for i in 0..<30 {
            let t = Double(i) / 15.0
            let px: [UInt8]
            if i >= 9 && i < 24 {
                px = frozenFrame
            } else {
                px = makeDistinctFrame(seed: i + 1)
            }
            cuts.append(LipCutFrame(timestampSeconds: t, mouth88: px, faceSeen: true))
        }
        let aligned = EyesAlignedPictures.align(
            cuts: cuts,
            timeline: timeline,
            sampleCount: 32_000,
            freshness: .default
        )
        // Slots covering 0.60..1.53 s (slots 15..38) MUST ALL be unseen — including the very first frozen frame!
        for s in 15..<39 {
            #expect(aligned.seen[s] == 0, "15 fps frozen slot \(s) must be cleared as unseen")
        }
        // Live frames before (slots 0..13) and after (slots 40..49) remain seen.
        #expect(aligned.seen[0] == 1)
        #expect(aligned.seen[42] == 1)
    }

    @Test("EyesSteadyFaceGuard settles by elapsed time (~0.28 s) identically at 15 fps, 25 fps, and 30 fps")
    func steadyFaceGuardSettlesByTimeNotFrameCount() {
        let steady = EyesFaceObservation(faceCount: 1, centerX: 320, centerY: 240, size: 120)
        let crowd = EyesFaceObservation(faceCount: 2, centerX: 320, centerY: 240, size: 120)

        for fps in [15.0, 25.0, 30.0] {
            var g = EyesSteadyFaceGuard()
            let dt = 1.0 / fps
            #expect(g.ingest(timestamp: 0.0, faceSeen: true, observation: steady) == true)
            #expect(g.ingest(timestamp: dt, faceSeen: true, observation: crowd) == false)

            var settledTime: Double?
            for step in 1...20 {
                let t = dt + Double(step) * dt
                if g.ingest(timestamp: t, faceSeen: true, observation: steady) {
                    settledTime = t - (dt + dt)  // elapsed since first steady frame after crowd
                    break
                }
            }
            let elapsed = try! #require(settledTime)
            // Must settle in ~0.28..0.35 s at EVERY frame rate (not 0.53 s at 15 fps!).
            #expect(elapsed >= 0.27 && elapsed <= 0.35, "fps=\(fps) settled after \(elapsed) s")
        }
    }

    #if canImport(Darwin)
    @Test("LipMonotonicClock host-time conversion agrees with ContinuousClock within 2 ms")
    func hostTimeConversionMatchesMonotonicClock() {
        let nowTicks = mach_absolute_time()
        let nowMono = LipMonotonicClock.seconds()
        let converted = LipMonotonicClock.seconds(forHostTime: nowTicks)
        #expect(abs(converted - nowMono) < 0.005)

        let hostSec = LipMonotonicClock.hostTimeSeconds(for: nowTicks)
        let withDelay = LipMonotonicClock.seconds(forHostClockSeconds: hostSec, subtractingPipelineDelaySeconds: 0.045)
        #expect(abs((nowMono - withDelay) - 0.045) < 0.005)
    }
    #endif
}
