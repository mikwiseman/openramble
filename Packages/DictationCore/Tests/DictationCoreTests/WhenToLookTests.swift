import XCTest
@testable import DictationCore

/// Verifies `WhenToLook` thresholds (including 0.45 voicing), signal classification,
/// and mapping into `LipReadingPolicy.AcousticCondition`.
final class WhenToLookTests: XCTestCase {
    private let sampleRate = 16_000

    /// Deterministic LCG pseudo-random generator in [-1, 1] for repeatable audio fixtures.
    private struct DeterministicNoise {
        private var state: UInt64 = 0x9E37_79B9_7F4A_7C15

        mutating func nextSample() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let bits = Double(state >> 11) / Double(1 << 53)
            return Float(bits * 2.0 - 1.0)
        }
    }

    /// Generates syllabic voiced speech-like bursts (glottal harmonics + pauses so
    /// the local floor captures the room rather than the speech).
    private func makeVoicedSpeech(
        seconds: Double,
        noiseAmplitude: Float,
        f0Hz: Double = 140.0
    ) -> [Float] {
        let count = Int(seconds * Double(sampleRate))
        var out = [Float](repeating: 0, count: count)
        var rng = DeterministicNoise()
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            // Alternating 250 ms voiced syllable + 150 ms pause (37.5% room valleys).
            let phaseInCycle = t.truncatingRemainder(dividingBy: 0.40)
            var s: Float = 0
            if phaseInCycle < 0.25 {
                let env = Float(sin(Double.pi * phaseInCycle / 0.25))
                let harm =
                    0.50 * sin(2.0 * Double.pi * f0Hz * t)
                    + 0.30 * sin(2.0 * Double.pi * (2.0 * f0Hz) * t)
                    + 0.20 * sin(2.0 * Double.pi * (3.0 * f0Hz) * t)
                    + 0.12 * sin(2.0 * Double.pi * (4.0 * f0Hz) * t)
                s = 0.45 * env * Float(harm)
            }
            if noiseAmplitude > 0 {
                s += noiseAmplitude * rng.nextSample()
            }
            out[i] = s
        }
        return out
    }

    /// Generates whisper-like unvoiced bursts (noise-driven speech syllables, quiet room).
    private func makeWhisper(seconds: Double) -> [Float] {
        let count = Int(seconds * Double(sampleRate))
        var out = [Float](repeating: 0, count: count)
        var rng = DeterministicNoise()
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            let phaseInCycle = t.truncatingRemainder(dividingBy: 0.40)
            if phaseInCycle < 0.25 {
                let env = Float(sin(Double.pi * phaseInCycle / 0.25))
                out[i] = 0.35 * env * rng.nextSample()
            } else {
                out[i] = 0.0005 * rng.nextSample()
            }
        }
        return out
    }

    func testDecisionMapsAllConditions() {
        let quiet = WhenToLook.decide(voiceOverRoomDB: 25.0, voicing: 0.83, hasSignal: true)
        XCTAssertEqual(quiet.acousticCondition, .quiet)
        XCTAssertFalse(quiet.acousticCondition.warrantsLips)

        let loud = WhenToLook.decide(voiceOverRoomDB: 6.0, voicing: 0.80, hasSignal: true)
        XCTAssertEqual(loud.acousticCondition, .loudRoom)
        XCTAssertTrue(loud.acousticCondition.warrantsLips)

        let loudAndWhisper = WhenToLook.decide(voiceOverRoomDB: 5.0, voicing: 0.25, hasSignal: true)
        XCTAssertEqual(loudAndWhisper.reason, "noisy+whisper")
        XCTAssertEqual(loudAndWhisper.acousticCondition, .loudRoom)
        XCTAssertTrue(loudAndWhisper.acousticCondition.warrantsLips)

        let whisper = WhenToLook.decide(voiceOverRoomDB: 24.0, voicing: 0.28, hasSignal: true)
        XCTAssertEqual(whisper.acousticCondition, .whisper)
        XCTAssertTrue(whisper.acousticCondition.warrantsLips)

        let noSignal = WhenToLook.decide(voiceOverRoomDB: 0.0, voicing: 0.0, hasSignal: false)
        XCTAssertEqual(noSignal.acousticCondition, .unknown)
        XCTAssertFalse(noSignal.acousticCondition.warrantsLips)
    }

    func testNoSignalTooShortOrInvalidSampleRateIsUnknown() {
        let classifier = WhenToLook()

        // Empty
        XCTAssertEqual(classifier.classify(samples: [], sampleRate: sampleRate), .unknown)
        // Digital silence
        XCTAssertEqual(
            classifier.classify(samples: [Float](repeating: 0, count: 16_000), sampleRate: sampleRate),
            .unknown
        )
        // Too short (< 0.1 s)
        let tooShort = makeVoicedSpeech(seconds: 0.05, noiseAmplitude: 0)
        XCTAssertEqual(classifier.classify(samples: tooShort, sampleRate: sampleRate), .unknown)
        // Trimmed blip shorter than one 50 ms voicing window inside a longer silent buffer
        var tinyBlip = [Float](repeating: 0, count: 16_000)
        for i in 4000..<4640 { tinyBlip[i] = 0.5 * Float(sin(Double(i) * 0.1)) }
        XCTAssertEqual(classifier.classify(samples: tinyBlip, sampleRate: sampleRate), .unknown)
        // Non-finite samples
        var nanAudio = makeVoicedSpeech(seconds: 1.0, noiseAmplitude: 0)
        nanAudio[100] = .nan
        XCTAssertEqual(classifier.classify(samples: nanAudio, sampleRate: sampleRate), .unknown)
        // Unsupported sample rate never traps
        let normal = makeVoicedSpeech(seconds: 1.0, noiseAmplitude: 0)
        XCTAssertEqual(classifier.classify(samples: normal, sampleRate: 4_000), .unknown)
    }

    func testClassifiesQuietLoudRoomAndWhisperAudio() {
        let classifier = WhenToLook()

        let quiet = makeVoicedSpeech(seconds: 2.0, noiseAmplitude: 0.001)
        let quietDecision = classifier.evaluate(samples: quiet, sampleRate: sampleRate)
        XCTAssertTrue(quietDecision.hasSignal)
        XCTAssertGreaterThan(quietDecision.voiceOverRoomDB, 15.0)
        XCTAssertGreaterThan(quietDecision.voicing, 0.70)
        XCTAssertEqual(quietDecision.acousticCondition, .quiet)

        let loudRoom = makeVoicedSpeech(seconds: 2.0, noiseAmplitude: 0.25)
        let loudDecision = classifier.evaluate(samples: loudRoom, sampleRate: sampleRate)
        XCTAssertTrue(loudDecision.hasSignal)
        XCTAssertLessThan(loudDecision.voiceOverRoomDB, 11.0)
        XCTAssertEqual(loudDecision.acousticCondition, .loudRoom)

        let whisper = makeWhisper(seconds: 2.0)
        let whisperDecision = classifier.evaluate(samples: whisper, sampleRate: sampleRate)
        XCTAssertTrue(whisperDecision.hasSignal)
        XCTAssertGreaterThan(whisperDecision.voiceOverRoomDB, 11.0)
        XCTAssertLessThan(whisperDecision.voicing, 0.45)
        XCTAssertEqual(whisperDecision.acousticCondition, .whisper)
    }

    func testVoicingWithoutHighPassMatchesMeasureAndCutBelow300RemovesHum() throws {
        let speech = makeVoicedSpeech(seconds: 2.0, noiseAmplitude: 0.001)
        let measuredSpeech = WhenToLook.measure(samples: speech, sampleRate: sampleRate)
        let directSpeech = try XCTUnwrap(WhenToLook.voicing(samples: speech, sampleRate: sampleRate))
        XCTAssertEqual(directSpeech, measuredSpeech.voicing, accuracy: 1e-12)

        let whisper = makeWhisper(seconds: 2.0)
        let measuredWhisper = WhenToLook.measure(samples: whisper, sampleRate: sampleRate)
        let directWhisper = try XCTUnwrap(WhenToLook.voicing(samples: whisper, sampleRate: sampleRate))
        XCTAssertEqual(directWhisper, measuredWhisper.voicing, accuracy: 1e-12)

        // Adding strong 60 + 120 Hz room hum makes plain WhenToLook hear pitch;
        // a 4th-order 300 Hz high-pass strips the hum while preserving spoken harmonics.
        let humWhisper = whisper.enumerated().map { i, sample -> Float in
            let t = 2.0 * Double.pi * Double(i) / Double(sampleRate)
            return sample * 0.05 + Float(0.015 * (0.55 * sin(60.0 * t) + 0.83 * sin(120.0 * t + 0.7)))
        }
        let plainVoicing = try XCTUnwrap(WhenToLook.voicing(samples: humWhisper, sampleRate: sampleRate))
        let cutVoicing = try XCTUnwrap(WhenToLook.voicing(samples: humWhisper, sampleRate: sampleRate, cutBelowHz: 300.0))
        XCTAssertGreaterThan(plainVoicing, 0.45)
        XCTAssertLessThan(cutVoicing, 0.45)

        let cutSpeech = try XCTUnwrap(WhenToLook.voicing(samples: speech, sampleRate: sampleRate, cutBelowHz: 300.0))
        XCTAssertGreaterThan(cutSpeech, 0.70)
    }
}
