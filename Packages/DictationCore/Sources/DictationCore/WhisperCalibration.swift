import Foundation

/// Acoustic capture regime for live dictation.
public enum SpeechCaptureMode: String, Codable, Sendable, Equatable, CaseIterable {
    case standard
    case whisper
}

/// Pure adaptive whisper gain, quiet-speech VAD floor, loud-room safety ceiling,
/// and smooth soft-limiter calibration shared by macOS, iOS, and `LocalASR`.
public struct WhisperCalibration: Codable, Sendable, Equatable {
    public struct GainDecision: Sendable, Equatable {
        public let linearGain: Float
        public let gainDB: Float
        public let clampedByLoudRoomSafety: Bool
        public let hasSpeech: Bool
        public let estimatedSpeechDBFS: Float
        public let estimatedNoiseFloorDBFS: Float

        public init(
            linearGain: Float,
            gainDB: Float,
            clampedByLoudRoomSafety: Bool,
            hasSpeech: Bool,
            estimatedSpeechDBFS: Float,
            estimatedNoiseFloorDBFS: Float
        ) {
            self.linearGain = linearGain
            self.gainDB = gainDB
            self.clampedByLoudRoomSafety = clampedByLoudRoomSafety
            self.hasSpeech = hasSpeech
            self.estimatedSpeechDBFS = estimatedSpeechDBFS
            self.estimatedNoiseFloorDBFS = estimatedNoiseFloorDBFS
        }
    }

    public let mode: SpeechCaptureMode
    public let targetSpeechDBFS: Float
    public let activationThresholdDBFS: Float
    public let maxGainDB: Float
    public let vadFloorDBFS: Float
    public let vadMarginDB: Float
    /// Ambient room noise floors at or above this threshold disable whisper lift
    /// completely so loud rooms never amplify background chatter or hiss.
    public let maxAmbientNoiseFloorDBFS: Float
    /// Upper bound on the post-gain ambient noise floor in dBFS.
    public let maxBoostedNoiseFloorDBFS: Float
    /// Linear amplitude where soft limiting begins (below this samples pass linearly).
    public let softLimiterThresholdLinear: Float
    /// Asymptotic peak ceiling of the soft limiter (`< 1.0`).
    public let softLimiterCeilingLinear: Float

    public init(
        mode: SpeechCaptureMode,
        targetSpeechDBFS: Float,
        activationThresholdDBFS: Float,
        maxGainDB: Float,
        vadFloorDBFS: Float,
        vadMarginDB: Float,
        maxAmbientNoiseFloorDBFS: Float,
        maxBoostedNoiseFloorDBFS: Float,
        softLimiterThresholdLinear: Float = 0.85,
        softLimiterCeilingLinear: Float = 0.98
    ) {
        self.mode = mode
        self.targetSpeechDBFS = targetSpeechDBFS
        self.activationThresholdDBFS = activationThresholdDBFS
        self.maxGainDB = max(0, maxGainDB)
        self.vadFloorDBFS = vadFloorDBFS
        self.vadMarginDB = max(0, vadMarginDB)
        self.maxAmbientNoiseFloorDBFS = maxAmbientNoiseFloorDBFS
        self.maxBoostedNoiseFloorDBFS = maxBoostedNoiseFloorDBFS
        self.softLimiterThresholdLinear = min(max(0.1, softLimiterThresholdLinear), 0.98)
        self.softLimiterCeilingLinear = min(max(self.softLimiterThresholdLinear + 0.01, softLimiterCeilingLinear), 0.999)
    }

    /// Standard speech profile: leaves ordinary speech untouched and raises only
    /// ultra-quiet speech below -70 dBFS to -50 dBFS.
    public static let standard = WhisperCalibration(
        mode: .standard,
        targetSpeechDBFS: -50,
        activationThresholdDBFS: -70,
        maxGainDB: 40,
        vadFloorDBFS: -60,
        vadMarginDB: 6,
        maxAmbientNoiseFloorDBFS: -48,
        maxBoostedNoiseFloorDBFS: -44
    )

    /// True Whisper Mode profile: lower VAD floor (-76 dBFS, 3.5 dB margin),
    /// adaptive lift toward -30 dBFS, strict loud-room safety ceiling, and soft limiter.
    public static let whisper = WhisperCalibration(
        mode: .whisper,
        targetSpeechDBFS: -30,
        activationThresholdDBFS: -38,
        maxGainDB: 30,
        vadFloorDBFS: -76,
        vadMarginDB: 3.5,
        maxAmbientNoiseFloorDBFS: -46,
        maxBoostedNoiseFloorDBFS: -42
    )

    public static func dbfs(fromLinear linear: Float) -> Float {
        let clamped = max(abs(linear), 1e-5)
        return 20 * log10(clamped)
    }

    public static func linear(fromDB db: Float) -> Float {
        pow(10, db / 20)
    }

    /// Whether a 20 ms frame qualifies as voiced speech under this calibration.
    public func isFrameVoiced(frameDBFS: Float, noiseFloorDBFS: Float) -> Bool {
        guard frameDBFS.isFinite, noiseFloorDBFS.isFinite else { return false }
        let threshold = max(vadFloorDBFS, noiseFloorDBFS + vadMarginDB)
        return frameDBFS >= threshold
    }

    /// Computes safe linear gain for a clip from its estimated voiced-speech RMS
    /// and 10th-percentile ambient noise floor.
    public func computeGain(
        speechRMSDBFS: Float,
        noiseFloorDBFS: Float,
        voicedFrameCount: Int,
        minimumVoicedFrames: Int = 4
    ) -> GainDecision {
        guard voicedFrameCount >= max(1, minimumVoicedFrames),
              speechRMSDBFS.isFinite,
              noiseFloorDBFS.isFinite else {
            return GainDecision(
                linearGain: 1,
                gainDB: 0,
                clampedByLoudRoomSafety: false,
                hasSpeech: false,
                estimatedSpeechDBFS: speechRMSDBFS,
                estimatedNoiseFloorDBFS: noiseFloorDBFS
            )
        }

        guard speechRMSDBFS < activationThresholdDBFS else {
            return GainDecision(
                linearGain: 1,
                gainDB: 0,
                clampedByLoudRoomSafety: false,
                hasSpeech: true,
                estimatedSpeechDBFS: speechRMSDBFS,
                estimatedNoiseFloorDBFS: noiseFloorDBFS
            )
        }

        let desiredDB = max(0, targetSpeechDBFS - speechRMSDBFS)
        guard desiredDB > 0 else {
            return GainDecision(
                linearGain: 1,
                gainDB: 0,
                clampedByLoudRoomSafety: false,
                hasSpeech: true,
                estimatedSpeechDBFS: speechRMSDBFS,
                estimatedNoiseFloorDBFS: noiseFloorDBFS
            )
        }

        if noiseFloorDBFS >= maxAmbientNoiseFloorDBFS {
            return GainDecision(
                linearGain: 1,
                gainDB: 0,
                clampedByLoudRoomSafety: true,
                hasSpeech: true,
                estimatedSpeechDBFS: speechRMSDBFS,
                estimatedNoiseFloorDBFS: noiseFloorDBFS
            )
        }

        let uncappedTargetDB = min(desiredDB, maxGainDB)
        let noiseHeadroomDB = max(0, maxBoostedNoiseFloorDBFS - noiseFloorDBFS)
        let finalGainDB = min(uncappedTargetDB, noiseHeadroomDB)
        let clampedBySafety = finalGainDB + 0.001 < uncappedTargetDB

        return GainDecision(
            linearGain: Self.linear(fromDB: finalGainDB),
            gainDB: finalGainDB,
            clampedByLoudRoomSafety: clampedBySafety,
            hasSpeech: true,
            estimatedSpeechDBFS: speechRMSDBFS,
            estimatedNoiseFloorDBFS: noiseFloorDBFS
        )
    }

    /// Smoothly soft-limits high-amplitude samples (e.g. close-mic plosives) above
    /// `softLimiterThresholdLinear` without altering the linear region below it.
    public func softLimit(_ sample: Float) -> Float {
        guard sample.isFinite else { return 0 }
        let magnitude = abs(sample)
        guard magnitude > softLimiterThresholdLinear else { return sample }
        let headroom = max(0.001, softLimiterCeilingLinear - softLimiterThresholdLinear)
        let excess = (magnitude - softLimiterThresholdLinear) / headroom
        let shaped = softLimiterThresholdLinear + headroom * tanhf(excess)
        return sample >= 0 ? shaped : -shaped
    }
}
