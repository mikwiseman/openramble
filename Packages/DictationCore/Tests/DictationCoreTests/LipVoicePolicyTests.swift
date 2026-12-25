import Foundation
import XCTest
@testable import DictationCore

final class LipVoicePolicyTests: XCTestCase {
    func testDevicePairNormalizesBlankUIDsAndSeparatesCameraAndMicrophone() throws {
        let pairDefault = LipVoiceDevicePair(cameraUID: nil, microphoneUID: "   ")
        XCTAssertEqual(pairDefault.cameraUID, VoiceLockProfileStore.defaultDeviceKey)
        XCTAssertEqual(pairDefault.microphoneUID, VoiceLockProfileStore.defaultDeviceKey)

        let a1 = LipVoiceDevicePair(cameraUID: "cam|A", microphoneUID: "mic:1")
        let a2 = LipVoiceDevicePair(cameraUID: "cam|A", microphoneUID: "mic:2")
        let b1 = LipVoiceDevicePair(cameraUID: "cam|B", microphoneUID: "mic:1")
        XCTAssertNotEqual(a1, a2)
        XCTAssertNotEqual(a1, b1)
        XCTAssertNotEqual(a2, b1)

        let encoded = try JSONEncoder().encode(a1)
        let decoded = try JSONDecoder().decode(LipVoiceDevicePair.self, from: encoded)
        XCTAssertEqual(decoded, a1)

        // Unidentified devices (nil, blank, or __default__) must not share a fallback pair.
        XCTAssertNil(LipVoiceDevicePair.identified(cameraUID: nil, microphoneUID: "mic:1"))
        XCTAssertNil(LipVoiceDevicePair.identified(cameraUID: "   ", microphoneUID: "mic:1"))
        XCTAssertNil(LipVoiceDevicePair.identified(cameraUID: "cam|A", microphoneUID: nil))
        XCTAssertNil(LipVoiceDevicePair.identified(cameraUID: "cam|A", microphoneUID: "  "))
        XCTAssertNil(LipVoiceDevicePair.identified(cameraUID: "cam|A", microphoneUID: VoiceLockProfileStore.defaultDeviceKey))
        XCTAssertNil(LipVoiceDevicePair.identified(cameraUID: VoiceLockProfileStore.defaultDeviceKey, microphoneUID: "mic:1"))
        XCTAssertEqual(LipVoiceDevicePair.identified(cameraUID: "cam|A", microphoneUID: "mic:1"), a1)
    }

    func testFeatureGateHidesRowAndBlocksCameraInReleaseAndDuringScreenRecording() {
        // Row visibility: dev build + Voice Lock active only.
        XCTAssertTrue(LipVoiceFeatureGate.isRowShown(isDevelopmentBuild: true, isVoiceLockActive: true))
        XCTAssertFalse(LipVoiceFeatureGate.isRowShown(isDevelopmentBuild: true, isVoiceLockActive: false))
        XCTAssertFalse(LipVoiceFeatureGate.isRowShown(isDevelopmentBuild: false, isVoiceLockActive: true))
        XCTAssertFalse(LipVoiceFeatureGate.isRowShown(isDevelopmentBuild: false, isVoiceLockActive: false))

        // Camera start: every condition must hold.
        XCTAssertTrue(LipVoiceFeatureGate.shouldStartCamera(
            isDevelopmentBuild: true,
            isVoiceLockActive: true,
            lipsEnabled: true,
            isScreenRecordingActive: false,
            cameraAuthorized: true
        ))
        // Release build NEVER starts this camera, even if the setting is somehow on.
        XCTAssertFalse(LipVoiceFeatureGate.shouldStartCamera(
            isDevelopmentBuild: false,
            isVoiceLockActive: true,
            lipsEnabled: true,
            isScreenRecordingActive: false,
            cameraAuthorized: true
        ))
        // Switch off NEVER starts the camera.
        XCTAssertFalse(LipVoiceFeatureGate.shouldStartCamera(
            isDevelopmentBuild: true,
            isVoiceLockActive: true,
            lipsEnabled: false,
            isScreenRecordingActive: false,
            cameraAuthorized: true
        ))
        // Screen recording owns the camera first -> no lips.
        XCTAssertFalse(LipVoiceFeatureGate.shouldStartCamera(
            isDevelopmentBuild: true,
            isVoiceLockActive: true,
            lipsEnabled: true,
            isScreenRecordingActive: true,
            cameraAuthorized: true
        ))
        // Unauthorized camera is not started during dictation.
        XCTAssertFalse(LipVoiceFeatureGate.shouldStartCamera(
            isDevelopmentBuild: true,
            isVoiceLockActive: true,
            lipsEnabled: true,
            isScreenRecordingActive: false,
            cameraAuthorized: false
        ))

        XCTAssertTrue(LipVoiceFeatureGate.canChangeSetting(isDictationIdle: true))
        XCTAssertFalse(LipVoiceFeatureGate.canChangeSetting(isDictationIdle: false))
    }

    func testTakeEvaluatorJudgesWithPriorCalibrationFirstAndTeachesOnlyAfter() throws {
        let weightsURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Sources/DictationCore/Resources/lips-voice-final.bin")
        let weights = try XCTUnwrap(LipVoiceWeights.bundled ?? LipVoiceWeights(data: try LocalFile.read(weightsURL)))
        let evaluator = LipVoiceTakeEvaluator(weights: weights)

        // Prepare a 6.0 s take (150 pictures = 75 steps): first 2.0 s owner
        // (teaches 50 pictures), last 4.0 s stranger with closed still mouth.
        let nPictures = 150
        let nSamples = nPictures * LipVoiceMatcher.samplesPerPicture
        var samples = [Float](repeating: 0, count: nSamples)
        for i in 0..<nSamples {
            let t = Double(i) / 16_000.0
            let env = 0.5 + 0.5 * sin(2.0 * .pi * 3.5 * t)
            samples[i] = Float(0.35 * env * sin(2.0 * .pi * 160.0 * t))
        }
        let start = ContinuousClock.now
        let timedPictures: [TimedLipPicture] = (0..<nPictures).map { i in
            let isOwner = i < 50
            let open: Float = isOwner
                ? Float(0.05 + 0.1 * (0.5 + 0.5 * sin(2.0 * .pi * 3.5 * Double(i) / 25.0)))
                : 0.0
            let pixelVal: UInt8 = isOwner ? UInt8(100 + (i % 40)) : 120
            let pixels = [UInt8](repeating: pixelVal, count: LipVoiceWeights.mouthPixelCount)
            return TimedLipPicture(
                capturedAt: start + .milliseconds(i * 40 + 20),
                picture: LipPicture(seen: true, opening: open, width: 0.35, mouthPixels: pixels)
            )
        }
        let ownerStep = VoiceConditioningStep(shortSimilarity: 0.85, longSimilarity: 0.85, loudness: 0.0, voiced: 1.0)
        let strangerStep = VoiceConditioningStep(shortSimilarity: -0.35, longSimilarity: -0.35, loudness: 0.0, voiced: 1.0)
        let fddt: [VoiceConditioningStep?] =
            Array(repeating: ownerStep, count: 25) + Array(repeating: strangerStep, count: 50)
        let words = [
            ASRResult.Word(text: "hello", start: 0.16, end: 0.80),
            ASRResult.Word(text: "stranger", start: 4.40, end: 5.20),
        ]

        // Seed calibration to 720 frames (just under 750) -> NOT proven before this take!
        var almostProven = LipDelayCalibration()
        var seedRows: [[Float]] = []
        for t in 0..<180 {
            seedRows.append((0..<8).map { (c: Int) -> Float in
                let speed: Double = 0.25 + 0.05 * Double(c)
                let turn: Double = Double(t) * speed + Double(c)
                return Float(sin(turn))
            })
        }
        let seedEmb = LipAudioEmbedding(rows: seedRows)
        for _ in 0..<4 {
            almostProven.add(lips: seedEmb, ear: seedEmb, seen: [Bool](repeating: true, count: 180))
        }
        XCTAssertEqual(almostProven.totalFrames, 720)
        XCTAssertFalse(almostProven.isProven(), "720 < 750 before this take")

        // Even though adding this take's 50 pictures crosses 750 frames (770 >= 750),
        // the take itself MUST be judged with the prior (unproven) calibration first!
        let outcome = evaluator.evaluate(
            words: words,
            fddt: fddt,
            samples: samples,
            audioStart: start,
            timedPictures: timedPictures,
            calibration: almostProven,
            enabled: true
        )
        XCTAssertNil(outcome.keptIndices, "unproven prior calibration must leave this take's text alone")
        let updated = try XCTUnwrap(outcome.updatedCalibration, "qualifying owner take must teach calibration afterward")
        XCTAssertGreaterThanOrEqual(updated.totalFrames, LipDelayCalibration.defaultMinProvenFrames)
        XCTAssertTrue(updated.isProven(), "calibration crosses 750 frames only AFTER this take is judged")

        // Judging the same take once calibration is proven drops the stranger word.
        let provenOutcome = evaluator.evaluate(
            words: words,
            fddt: fddt,
            samples: samples,
            audioStart: start,
            timedPictures: timedPictures,
            calibration: updated,
            enabled: true
        )
        XCTAssertEqual(provenOutcome.keptIndices, [0], "proven calibration must drop the stranger word")

        // Missing audioStart returns (nil, nil) without teaching.
        let noClock = evaluator.evaluate(
            words: words,
            fddt: fddt,
            samples: samples,
            audioStart: nil,
            timedPictures: timedPictures,
            calibration: updated,
            enabled: true
        )
        XCTAssertNil(noClock.keptIndices)
        XCTAssertNil(noClock.updatedCalibration)

        // Disabled switch returns (nil, nil) without teaching.
        let disabled = evaluator.evaluate(
            words: words,
            fddt: fddt,
            samples: samples,
            audioStart: start,
            timedPictures: timedPictures,
            calibration: updated,
            enabled: false
        )
        XCTAssertNil(disabled.keptIndices)
        XCTAssertNil(disabled.updatedCalibration)
    }
}
