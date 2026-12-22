import DictationCore
import Foundation
import XCTest
@testable import LocalASR

final class WhisperGainProcessorTests: XCTestCase {
    private static func amplitude(_ dbfs: Float) -> Float { pow(10, dbfs / 20) }
    private static func dbfs(_ amplitude: Float) -> Float { 20 * log10(max(amplitude, 1e-10)) }

    private func syntheticSpeech(_ seconds: Double, at dbfs: Float, seed: UInt32 = 7, swing: Float = 0.35) -> [Float] {
        let level = Self.amplitude(dbfs) * Float(3).squareRoot()
        var frameState = seed &* 2_654_435_761 &+ 1
        var noise = seed &* 747_796_405 &+ 2_891_336_453
        var loudness: Float = 1
        return (0..<Int(seconds * 16_000)).map { index in
            if index % 320 == 0 {
                frameState = frameState &* 1_664_525 &+ 1_013_904_223
                loudness = 1 - swing + 2 * swing * Float(frameState >> 8) / Float(1 << 24)
            }
            noise = noise &* 1_664_525 &+ 1_013_904_223
            return level * loudness * (Float(noise >> 8) / Float(1 << 23) - 1)
        }
    }

    private func silence(_ seconds: Double, floorDBFS: Float? = nil) -> [Float] {
        guard let floorDBFS else { return [Float](repeating: 0, count: Int(seconds * 16_000)) }
        return syntheticSpeech(seconds, at: floorDBFS, seed: 99, swing: 0.05)
    }

    func testWhisperProcessorLiftsQuietWhisperAndSoftLimitsPlosiveSpikes() {
        var clip = silence(0.6, floorDBFS: -82) + syntheticSpeech(2.0, at: -56) + silence(0.6, floorDBFS: -82)
        // Inject a sudden plosive spike that would exceed 1.0 under linear gain
        clip[Int(1.2 * 16_000)] = 0.15

        let (processed, report) = WhisperGainProcessor.process(clip, calibration: .whisper)

        XCTAssertEqual(report.calibrationMode, .whisper)
        XCTAssertTrue(report.decision.hasSpeech)
        XCTAssertGreaterThan(report.decision.gainDB, 15)
        XCTAssertLessThanOrEqual(report.peakAfter, WhisperCalibration.whisper.softLimiterCeilingLinear + 0.001)
        XCTAssertGreaterThan(report.softLimitedSampleCount, 0)
        XCTAssertEqual(processed.count, clip.count)
    }

    func testWhisperProcessorDoesNotAmplifyLoudCafeNoise() {
        let loudClip = silence(0.8, floorDBFS: -40) + syntheticSpeech(2.0, at: -38) + silence(0.8, floorDBFS: -40)
        let (processed, report) = WhisperGainProcessor.process(loudClip, calibration: .whisper)

        XCTAssertEqual(report.decision.linearGain, 1.0, accuracy: 0.001)
        XCTAssertEqual(processed, loudClip)
    }

    /// `core/ramble-audio/src/quiet.rs` pins the same gains for the same audio, so
    /// the Mac and iPhone cannot drift from Windows, Linux and Android.
    func testTheGainsAreTheOnesTheOtherPlatformsUse() {
        for (voice, room, gain) in [
            (-37, -82, 1), (-40, -82, 3.194_080_8), (-56, -82, 20.153_284),
            (-68, -90, 31.622_776), (-50, -58, 6.490_845_7), (-44, -45, 1.693_812_1),
        ] as [(Float, Float, Float)] {
            let clip = silence(0.6, floorDBFS: room) + syntheticSpeech(2, at: voice) + silence(0.6, floorDBFS: room)
            let decision = WhisperGainProcessor.analyze(clip, calibration: .whisper)
            XCTAssertEqual(decision.linearGain, gain, accuracy: 1e-3 * gain, "\(voice) in \(room)")
        }
    }

    func testDynamicVocabularyPriorityPreservesOrderAndDeduplicatesCaseInsensitively() {
        let merged = DynamicVocabularyPriority.merge(
            userDictionary: ["OpenRamble", "WaiWai", "  "],
            repoContext: ["openramble", "OreAdapter", "WhisperGainProcessor"],
            fieldContext: ["oreadapter", "Bauspiel"],
            recentTerms: ["bauspiel", "SwiftUI"],
            maxTerms: 5
        )
        XCTAssertEqual(merged, ["OpenRamble", "WaiWai", "OreAdapter", "WhisperGainProcessor", "Bauspiel"])
    }
}
