import DictationCore
import Foundation
import Testing

@Suite("CameraOffsetPolicy and offset alignment wiring")
struct CameraOffsetPolicyTests {
    @Test("Sign convention translates camera lag (+ms) to negative cameraClockOffset")
    func signConventionAlignsTimelineAndCrops() {
        // Camera lags sound by +120 ms -> subtract 0.120 s from camera timestamp.
        let offset = CameraOffsetPolicy.cameraClockOffsetSeconds(forShiftMs: 120.0)
        #expect(abs(offset - (-0.120)) < 1e-9)

        // Mic lags camera by 160 ms (shift = -160 ms) -> add 0.160 s to camera timestamp.
        let micLate = CameraOffsetPolicy.cameraClockOffsetSeconds(forShiftMs: -160.0)
        #expect(abs(micLate - 0.160) < 1e-9)

        // Verify EyesTakeTimeline maps a camera frame stamped at t=1.120 s onto slot 25 (1.000 s).
        let timeline = EyesTakeTimeline(audioStartTime: 0.0, cameraClockOffset: offset)
        let mapped = timeline.pictureSlot(forCameraTime: 1.120)
        #expect(mapped?.slot == 25)
        #expect((mapped?.distanceSeconds ?? 99) < 1e-6)

        // Verify LipCropAligner applies the exact same cameraClockOffset for Seeing Lock / legacy reader.
        let lip96 = [UInt8](repeating: 111, count: LipCropSequence.pixelsPerFrame)
        let cut = LipCutFrame(timestampSeconds: 0.520, lip: lip96, face: lip96, faceSeen: true)
        let seq = LipCropAligner.align(
            cuts: [cut],
            windowStart: 0.0,
            windowEnd: 1.0,
            gridStart: 0.0,
            cameraClockOffset: offset  // 0.520 - 0.120 = 0.400 s -> slot 10!
        )
        #expect(seq != nil)
        #expect(seq?.faceSeen[10] == true)
        #expect(seq?.faceSeen[13] == false)
    }

    @Test("Hidden camera switch off or inactive snapshot always yields zero offset")
    func switchOffAndInactiveRefuseOffset() {
        let active = CameraOffsetSnapshot(isActive: true, appliedShiftMs: 160.0, spreadMs: 6.0, count: 5)
        #expect(CameraOffsetPolicy.appliedClockOffsetSeconds(isSwitchOn: false, isPlatformSupported: true, snapshot: active) == 0)
        #expect(CameraOffsetPolicy.appliedClockOffsetSeconds(isSwitchOn: true, isPlatformSupported: false, snapshot: active) == 0)
        #expect(abs(CameraOffsetPolicy.appliedClockOffsetSeconds(isSwitchOn: true, isPlatformSupported: true, snapshot: active) - (-0.160)) < 1e-9)

        let inactive = CameraOffsetSnapshot(isActive: false, appliedShiftMs: 160.0, spreadMs: 80.0, count: 5)
        #expect(inactive.appliedShiftMs == 0)
        #expect(CameraOffsetPolicy.appliedClockOffsetSeconds(isSwitchOn: true, isPlatformSupported: true, snapshot: inactive) == 0)
    }

    @Test("camera_offsets.orso expires after 90 days without use")
    func expiresAfterNinetyUnusedDays() {
        #expect(CameraOffsetPolicy.maxUnusedDays == 90)
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(CameraOffsetPolicy.isExpired(lastUsed: base, now: base) == false)
        #expect(CameraOffsetPolicy.isExpired(lastUsed: base, now: base.addingTimeInterval(89 * 86_400 + 86_399)) == false)
        #expect(CameraOffsetPolicy.isExpired(lastUsed: base, now: base.addingTimeInterval(90 * 86_400)) == true)
        #expect(CameraOffsetPolicy.isExpired(lastUsed: base, now: base.addingTimeInterval(120 * 86_400)) == true)
        // Future timestamps (clock skew) never falsely expire.
        #expect(CameraOffsetPolicy.isExpired(lastUsed: base.addingTimeInterval(3_600), now: base) == false)
    }
}
