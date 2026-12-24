import Foundation

/// Stable identity of one `(camera, microphone)` pair for delay calibration.
///
/// The lip-to-sound delay belongs to the pair (e.g., built-in camera +
/// Bluetooth headset has a very different delay from built-in camera +
/// built-in microphone).
public struct LipVoiceDevicePair: Hashable, Codable, Sendable, Equatable {
    public let cameraUID: String
    public let microphoneUID: String

    public init(cameraUID: String?, microphoneUID: String?) {
        self.cameraUID = VoiceLockProfileStore.deviceKey(for: cameraUID)
        self.microphoneUID = VoiceLockProfileStore.deviceKey(for: microphoneUID)
    }

    /// Returns a device pair only when both camera and microphone have real,
    /// non-blank UIDs rather than the shared fallback `__default__` bucket.
    public static func identified(
        cameraUID: String?,
        microphoneUID: String?
    ) -> LipVoiceDevicePair? {
        let pair = LipVoiceDevicePair(cameraUID: cameraUID, microphoneUID: microphoneUID)
        guard pair.cameraUID != VoiceLockProfileStore.defaultDeviceKey,
              pair.microphoneUID != VoiceLockProfileStore.defaultDeviceKey else {
            return nil
        }
        return pair
    }
}

/// Pure policy governing when the "My lips" row is shown and when the dictation
/// camera may start (`ANSWERS.md` points 4 & 5).
public enum LipVoiceFeatureGate {
    /// Shown only in development builds while Voice Lock hears "Only me"
    /// (until the lips have passed their test).
    public static func isRowShown(
        isDevelopmentBuild: Bool,
        isVoiceLockActive: Bool
    ) -> Bool {
        isDevelopmentBuild && isVoiceLockActive
    }

    /// A release build NEVER starts this camera, even if the setting is somehow
    /// on. Screen recording owns the camera first.
    public static func shouldStartCamera(
        isDevelopmentBuild: Bool,
        isVoiceLockActive: Bool,
        lipsEnabled: Bool,
        isScreenRecordingActive: Bool,
        cameraAuthorized: Bool
    ) -> Bool {
        isDevelopmentBuild
            && isVoiceLockActive
            && lipsEnabled
            && !isScreenRecordingActive
            && cameraAuthorized
    }

    /// Setting cannot be toggled during an active dictation.
    public static func canChangeSetting(isDictationIdle: Bool) -> Bool {
        isDictationIdle
    }
}

/// Result of judging and then teaching on one take.
public struct LipVoiceTakeOutcome: Sendable, Equatable {
    /// Kept word indices for `DictationController.filterLipsVoiceWords`, or
    /// `nil` to leave the recognized text untouched.
    public let keptIndices: [Int]?
    /// Updated calibration after teaching on this take's qualifying moments, or
    /// `nil` if nothing changed.
    public let updatedCalibration: LipDelayCalibration?

    public init(keptIndices: [Int]?, updatedCalibration: LipDelayCalibration?) {
        self.keptIndices = keptIndices
        self.updatedCalibration = updatedCalibration
    }
}

/// Pure judge-first, teach-after evaluator for one speaker-conditioned take.
///
/// - Places timestamped pictures onto the 25 fps grid starting at `audioStart`.
/// - Computes lip and ear embeddings once.
/// - Judges the take's words using ONLY the prior `calibration` (a take never
///   proves itself).
/// - Teaches `calibration` afterward on moments where the face was seen AND
///   `voice` evidence >= 0 (with valid FDDT), capped to 1,500 pictures.
public struct LipVoiceTakeEvaluator: Sendable {
    public let matcher: LipVoiceMatcher
    public let evidenceScorer: LipVoiceEvidence
    public let config: LipVoiceWordDecisionConfig

    public init(
        weights: LipVoiceWeights,
        config: LipVoiceWordDecisionConfig = .default
    ) {
        self.matcher = LipVoiceMatcher(weights: weights)
        self.evidenceScorer = LipVoiceEvidence(weights: weights)
        self.config = config
    }

    public func evaluate(
        words: [ASRResult.Word],
        fddt: [VoiceConditioningStep?],
        samples: [Float],
        audioStart: ContinuousClock.Instant?,
        timedPictures: [TimedLipPicture],
        calibration: LipDelayCalibration,
        enabled: Bool
    ) -> LipVoiceTakeOutcome {
        guard enabled,
              !words.isEmpty,
              !fddt.isEmpty,
              let rawGrid = LipPictureGrid.place(
                  timedPictures,
                  audioStart: audioStart,
                  sampleCount: samples.count
              ),
              let filledGrid = LipPicture.interpolatingUnseen(rawGrid),
              let lipResult = matcher.lipEmbedding(pictures: filledGrid) else {
            return LipVoiceTakeOutcome(keptIndices: nil, updatedCalibration: nil)
        }

        let earEmbedding = matcher.earEmbedding(samples: samples)
        guard earEmbedding.frameCount > 0 else {
            return LipVoiceTakeOutcome(keptIndices: nil, updatedCalibration: nil)
        }

        // 1. Judge FIRST with prior calibration.
        let priorProven = calibration.isProven(
            minBestFit: config.calibrationFitThreshold,
            minFrames: config.minProvenFrames
        )
        let delay = priorProven ? calibration.bestDelayPictures : 0
        let lipFeatures = matcher.lipFeatures(
            lipEmbedding: lipResult.embedding,
            openings: lipResult.openings,
            seen: lipResult.seen,
            earEmbedding: earEmbedding,
            stepCount: fddt.count,
            delayPictures: delay
        )
        let evidence = evidenceScorer.score(fddt: fddt, lipFeatures: lipFeatures)
        let choice = LipVoiceWordChoice.choose(
            words: words,
            evidence: evidence,
            calibration: calibration,
            enabled: enabled,
            config: config
        )

        // 2. Teach AFTER using only moments where face is seen AND voice >= 0.
        let validFDDT = fddt.map { $0 != nil }
        var nextCalibration = calibration
        nextCalibration.add(
            lips: lipResult.embedding,
            ear: earEmbedding,
            seen: rawGrid.map(\.seen),
            voiceEvidence: evidence.voice,
            validFDDT: validFDDT,
            minVoiceEvidence: config.voiceGuardThreshold
        )
        let changedCalibration = nextCalibration != calibration ? nextCalibration : nil

        return LipVoiceTakeOutcome(
            keptIndices: choice.keptIndicesForHook,
            updatedCalibration: changedCalibration
        )
    }
}
