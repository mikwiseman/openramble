import XCTest
@testable import DictationCore

final class WhisperCalibrationTests: XCTestCase {
    func testWhisperModeLiftsQuietWhisperSpeechInQuietRoom() {
        let cal = WhisperCalibration.whisper
        let decision = cal.computeGain(speechRMSDBFS: -56, noiseFloorDBFS: -80, voicedFrameCount: 20)

        XCTAssertTrue(decision.hasSpeech)
        XCTAssertFalse(decision.clampedByLoudRoomSafety)
        XCTAssertEqual(decision.gainDB, 26, accuracy: 0.1)
        XCTAssertGreaterThan(decision.linearGain, 19.0)
    }

    func testWhisperModeRefusesBoostInLoudRoomNoiseFloor() {
        let cal = WhisperCalibration.whisper
        let decision = cal.computeGain(speechRMSDBFS: -40, noiseFloorDBFS: -42, voicedFrameCount: 20)

        XCTAssertTrue(decision.hasSpeech)
        XCTAssertTrue(decision.clampedByLoudRoomSafety)
        XCTAssertEqual(decision.gainDB, 0, accuracy: 0.001)
        XCTAssertEqual(decision.linearGain, 1.0, accuracy: 0.001)
    }

    func testWhisperModeLimitsGainSoNoiseFloorNeverExceedsSafetyCeiling() {
        let cal = WhisperCalibration.whisper
        // Noise floor at -54 dBFS, maxBoostedNoiseFloorDBFS = -42 dBFS -> at most +12 dB gain.
        let decision = cal.computeGain(speechRMSDBFS: -52, noiseFloorDBFS: -54, voicedFrameCount: 15)

        XCTAssertTrue(decision.hasSpeech)
        XCTAssertTrue(decision.clampedByLoudRoomSafety)
        XCTAssertEqual(decision.gainDB, 12, accuracy: 0.1)
    }

    func testStandardModeLeavesNormalSpeechUntouched() {
        let cal = WhisperCalibration.standard
        let decision = cal.computeGain(speechRMSDBFS: -32, noiseFloorDBFS: -72, voicedFrameCount: 30)

        XCTAssertTrue(decision.hasSpeech)
        XCTAssertEqual(decision.linearGain, 1.0, accuracy: 0.001)
    }

    func testInsufficientVoicedFramesNeverBoostsNoise() {
        let cal = WhisperCalibration.whisper
        let decision = cal.computeGain(speechRMSDBFS: -60, noiseFloorDBFS: -82, voicedFrameCount: 2, minimumVoicedFrames: 4)

        XCTAssertFalse(decision.hasSpeech)
        XCTAssertEqual(decision.linearGain, 1.0, accuracy: 0.001)
    }

    func testWhisperVADDetectsQuieterFramesThanStandardVAD() {
        XCTAssertTrue(WhisperCalibration.whisper.isFrameVoiced(frameDBFS: -68, noiseFloorDBFS: -78))
        XCTAssertFalse(WhisperCalibration.standard.isFrameVoiced(frameDBFS: -68, noiseFloorDBFS: -78))
    }

    func testSoftLimiterPreservesLinearRegionAndPreventsHardClipping() {
        let cal = WhisperCalibration.whisper
        XCTAssertEqual(cal.softLimit(0.4), 0.4, accuracy: 0.0001)
        XCTAssertEqual(cal.softLimit(-0.4), -0.4, accuracy: 0.0001)

        let hotPositive = cal.softLimit(4.0)
        let hotNegative = cal.softLimit(-4.0)
        XCTAssertGreaterThan(hotPositive, cal.softLimiterThresholdLinear)
        XCTAssertLessThanOrEqual(hotPositive, cal.softLimiterCeilingLinear)
        XCTAssertEqual(hotPositive, -hotNegative, accuracy: 0.0001)
    }
}
