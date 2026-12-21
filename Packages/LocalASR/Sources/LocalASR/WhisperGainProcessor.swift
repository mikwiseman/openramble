import DictationCore
import Foundation

/// Summary emitted by `WhisperGainProcessor` for diagnostics and UI metering.
/// Contains strictly numeric acoustic measurements — never audio or text.
public struct WhisperProcessingReport: Sendable, Equatable {
    public let calibrationMode: SpeechCaptureMode
    public let decision: WhisperCalibration.GainDecision
    public let peakBefore: Float
    public let peakAfter: Float
    public let softLimitedSampleCount: Int

    public init(
        calibrationMode: SpeechCaptureMode,
        decision: WhisperCalibration.GainDecision,
        peakBefore: Float,
        peakAfter: Float,
        softLimitedSampleCount: Int
    ) {
        self.calibrationMode = calibrationMode
        self.decision = decision
        self.peakBefore = peakBefore
        self.peakAfter = peakAfter
        self.softLimitedSampleCount = softLimitedSampleCount
    }
}

/// Pure DSP pre-processor applying `WhisperCalibration` safely before `OreAdapter`.
///
/// Measures 20 ms frame loudness via `LoudnessEnvelope`, computes the ambient
/// 10th-percentile noise floor, respects loud-room safety ceilings, and soft-limits
/// boosted peaks so whispered speech stays crisp without clipping plosives.
public enum WhisperGainProcessor {
    private static let minimumFloorLinear: Float = 1e-5

    public static func analyze(
        _ samples: [Float],
        calibration: WhisperCalibration
    ) -> WhisperCalibration.GainDecision {
        guard !samples.isEmpty else {
            return WhisperCalibration.GainDecision(
                linearGain: 1,
                gainDB: 0,
                clampedByLoudRoomSafety: false,
                hasSpeech: false,
                estimatedSpeechDBFS: -100,
                estimatedNoiseFloorDBFS: -100
            )
        }

        var meter = LoudnessEnvelope()
        for sample in samples {
            meter.push(sample)
        }
        let envelope = meter.finish()
        guard !envelope.isEmpty else {
            return WhisperCalibration.GainDecision(
                linearGain: 1,
                gainDB: 0,
                clampedByLoudRoomSafety: false,
                hasSpeech: false,
                estimatedSpeechDBFS: -100,
                estimatedNoiseFloorDBFS: -100
            )
        }

        let sorted = envelope.sorted()
        let floorLinear = max(sorted[sorted.count / 10], minimumFloorLinear)
        let noiseFloorDBFS = WhisperCalibration.dbfs(fromLinear: floorLinear)

        var voicedPower: Float = 0
        var voicedCount = 0
        for frameLinear in envelope {
            let frameDBFS = WhisperCalibration.dbfs(fromLinear: max(frameLinear, minimumFloorLinear))
            if calibration.isFrameVoiced(frameDBFS: frameDBFS, noiseFloorDBFS: noiseFloorDBFS) {
                voicedPower += frameLinear * frameLinear
                voicedCount += 1
            }
        }

        let speechRMSLinear = voicedCount > 0 ? (voicedPower / Float(voicedCount)).squareRoot() : 0
        let speechRMSDBFS = WhisperCalibration.dbfs(fromLinear: max(speechRMSLinear, minimumFloorLinear))

        return calibration.computeGain(
            speechRMSDBFS: speechRMSDBFS,
            noiseFloorDBFS: noiseFloorDBFS,
            voicedFrameCount: voicedCount
        )
    }

    public static func process(
        _ samples: [Float],
        calibration: WhisperCalibration
    ) -> (samples: [Float], report: WhisperProcessingReport) {
        let decision = analyze(samples, calibration: calibration)
        var peakBefore: Float = 0
        for sample in samples {
            let mag = abs(sample)
            if mag > peakBefore { peakBefore = mag }
        }

        guard !samples.isEmpty, decision.linearGain > 1.0001 else {
            let report = WhisperProcessingReport(
                calibrationMode: calibration.mode,
                decision: decision,
                peakBefore: peakBefore,
                peakAfter: peakBefore,
                softLimitedSampleCount: 0
            )
            return (samples, report)
        }

        let gain = decision.linearGain
        let threshold = calibration.softLimiterThresholdLinear
        var out = [Float]()
        out.reserveCapacity(samples.count)
        var peakAfter: Float = 0
        var softLimitedCount = 0

        for sample in samples {
            let amplified = sample * gain
            let limited = calibration.softLimit(amplified)
            if abs(amplified) > threshold {
                softLimitedCount += 1
            }
            let mag = abs(limited)
            if mag > peakAfter { peakAfter = mag }
            out.append(limited)
        }

        let report = WhisperProcessingReport(
            calibrationMode: calibration.mode,
            decision: decision,
            peakBefore: peakBefore,
            peakAfter: peakAfter,
            softLimitedSampleCount: softLimitedCount
        )
        return (out, report)
    }
}

/// Priority merger producing the ordered vocabulary list fed to `OreAdapter.setVocabulary(_:)`.
///
/// Order of precedence:
/// 1. Explicit personal WordBook entries (`userDictionary`)
/// 2. Active local repository/project context (`repoContext`)
/// 3. Active text-field cursor context (`fieldContext`)
/// 4. Recent session terms (`recentTerms`)
public enum DynamicVocabularyPriority {
    public static let defaultMaxTerms = 120

    public static func merge(
        userDictionary: [String],
        repoContext: [String] = [],
        fieldContext: [String] = [],
        recentTerms: [String] = [],
        maxTerms: Int = defaultMaxTerms
    ) -> [String] {
        guard maxTerms > 0 else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(min(maxTerms, userDictionary.count + repoContext.count + fieldContext.count + recentTerms.count))

        let tiers = [userDictionary, repoContext, fieldContext, recentTerms]
        for tier in tiers {
            for raw in tier {
                if result.count >= maxTerms { return result }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let key = trimmed.lowercased()
                if seen.insert(key).inserted {
                    result.append(trimmed)
                }
            }
        }
        return result
    }
}
