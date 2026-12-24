import Foundation

/// Word time span in integer milliseconds for 80 ms step indexing (`form2.py:stay`).
public struct LipVoiceWordTiming: Sendable, Equatable {
    public let startMilliseconds: Int
    public let endMilliseconds: Int

    public init(startMilliseconds: Int, endMilliseconds: Int) {
        let start = max(0, startMilliseconds)
        self.startMilliseconds = start
        self.endMilliseconds = max(start, endMilliseconds)
    }

    /// Converts an `ASRResult.Word`'s second-based timestamps into exact
    /// milliseconds before `/ 80` indexing, avoiding floating-point floor drift
    /// (for example `0.24 / 0.08 = 2.9999999999999996`).
    public init(word: ASRResult.Word) {
        let start = word.start.isFinite ? max(0, Int((word.start * 1000.0).rounded())) : 0
        let end = word.end.isFinite ? max(start, Int((word.end * 1000.0).rounded())) : start
        self.startMilliseconds = start
        self.endMilliseconds = end
    }
}

/// Thresholds and window geometry for Form 2 word choice (`form2.py`, `LIPS.md` Job 1).
public struct LipVoiceWordDecisionConfig: Sendable, Equatable {
    public static let `default` = LipVoiceWordDecisionConfig()

    /// Mean voice+lips log-odds threshold (`>= -2.5` keeps the word).
    public let bothEvidenceThreshold: Double
    /// Guard 1: mean voice-alone log-odds threshold (`>= 0.0` keeps the word).
    public let voiceGuardThreshold: Double
    /// Guard 2: minimum proven best delay fit (`>= 0.12`) before lips may drop words.
    public let calibrationFitThreshold: Double
    /// Guard 2: minimum collected qualifying pictures (`>= 750`, 30 s) before lips may drop words.
    public let minProvenFrames: Int
    /// Half-width in 80 ms steps around each word (`±4` steps ≈ `±0.32 s`).
    public let windowRadiusSteps: Int
    /// Duration of one evidence step in milliseconds (`80 ms`).
    public let stepMilliseconds: Int

    public init(
        bothEvidenceThreshold: Double = -2.5,
        voiceGuardThreshold: Double = 0.0,
        calibrationFitThreshold: Double = LipDelayCalibration.defaultMinBestFit,
        minProvenFrames: Int = LipDelayCalibration.defaultMinProvenFrames,
        windowRadiusSteps: Int = 4,
        stepMilliseconds: Int = 80
    ) {
        self.bothEvidenceThreshold = bothEvidenceThreshold
        self.voiceGuardThreshold = voiceGuardThreshold
        self.calibrationFitThreshold = calibrationFitThreshold
        self.minProvenFrames = minProvenFrames
        self.windowRadiusSteps = windowRadiusSteps
        self.stepMilliseconds = stepMilliseconds
    }
}

/// Per-word Form 2 decision reason.
public enum LipVoiceWordOutcome: Sendable, Equatable {
    /// No face was seen at the midpoint of the word; the word stays.
    case keptNoFace
    /// Combined voice+lips evidence met the `-2.5` threshold.
    case keptByEvidence
    /// Combined evidence fell under `-2.5`, but Guard 1 (`voice >= 0`) kept the word.
    case keptByVoiceGuard
    /// Face was seen, combined evidence `< -2.5`, and voice evidence `< 0`.
    case dropped

    public var isKept: Bool {
        self != .dropped
    }
}

/// Pure verdict of Form 2 word choice for one take.
public struct LipVoiceWordChoiceResult: Sendable, Equatable {
    /// `true` only when the switch is on, Guard 2 passed, and evidence was evaluated.
    public let applied: Bool
    /// Indices of words kept from the input list, in original order.
    public let keptIndices: [Int]
    /// Per-word outcomes when `applied == true`; empty when `applied == false`.
    public let wordOutcomes: [LipVoiceWordOutcome]
    /// Total word count evaluated.
    public let totalWords: Int
    /// Whether lips-and-voice was enabled when this verdict was computed.
    public let enabled: Bool

    public var droppedCount: Int { totalWords - keptIndices.count }

    /// Return value for `DictationController.filterLipsVoiceWords`: `nil` means
    /// "leave the recognized text untouched", `[]` means every word was cut,
    /// and a non-empty subset lists the kept word indices in original order.
    public var keptIndicesForHook: [Int]? {
        guard enabled, applied, keptIndices.count < totalWords else { return nil }
        return keptIndices
    }

    /// Converts to `VoiceLockWordFilterResult`, guaranteeing `.passThrough`
    /// whenever the switch is off, Guard 2 is unproven, or no word was dropped.
    public var filterResult: VoiceLockWordFilterResult {
        guard enabled else { return .passThrough(.profileNotReady) }
        guard applied, keptIndices.count < totalWords else {
            return .passThrough(.speakerMatched)
        }
        if keptIndices.isEmpty {
            return .suppressAll(score: 0)
        }
        return .keepSubset(keptIndices: keptIndices)
    }

    public init(
        applied: Bool,
        keptIndices: [Int],
        wordOutcomes: [LipVoiceWordOutcome],
        totalWords: Int,
        enabled: Bool
    ) {
        self.applied = applied
        self.keptIndices = keptIndices
        self.wordOutcomes = wordOutcomes
        self.totalWords = totalWords
        self.enabled = enabled
    }
}

/// Pure Form 2 word choice with both guards (`form2.py:stay`, `LIPS.md` Job 1).
///
/// A word is dropped only when ALL of the following hold:
/// 1. The feature switch is enabled.
/// 2. Guard 2 passed: `calibrationBestFit >= 0.12` on the owner's own speech.
/// 3. A face was seen at the midpoint of the word (`faceSeen[mid] == true`).
/// 4. Mean voice+lips evidence over `[max(a - 4, 0), min(b + 5, T))` is `< -2.5`.
/// 5. Guard 1 does not rescue it: mean voice-alone evidence over the same window
///    is `< 0.0`.
public enum LipVoiceWordChoice {
    public static func choose(
        words: [LipVoiceWordTiming],
        evidence: LipVoiceEvidenceScore,
        calibrationBestFit: Double?,
        enabled: Bool = true,
        config: LipVoiceWordDecisionConfig = .default
    ) -> LipVoiceWordChoiceResult {
        let isProven = calibrationBestFit.map { $0.isFinite && $0 >= config.calibrationFitThreshold } ?? false
        return choose(
            words: words,
            evidence: evidence,
            isCalibrationProven: isProven,
            enabled: enabled,
            config: config
        )
    }

    public static func choose(
        words: [LipVoiceWordTiming],
        evidence: LipVoiceEvidenceScore,
        calibration: LipDelayCalibration,
        enabled: Bool = true,
        config: LipVoiceWordDecisionConfig = .default
    ) -> LipVoiceWordChoiceResult {
        choose(
            words: words,
            evidence: evidence,
            isCalibrationProven: calibration.isProven(
                minBestFit: config.calibrationFitThreshold,
                minFrames: config.minProvenFrames
            ),
            enabled: enabled,
            config: config
        )
    }

    public static func choose(
        words: [ASRResult.Word],
        evidence: LipVoiceEvidenceScore,
        calibration: LipDelayCalibration,
        enabled: Bool = true,
        config: LipVoiceWordDecisionConfig = .default
    ) -> LipVoiceWordChoiceResult {
        choose(
            words: words.map(LipVoiceWordTiming.init(word:)),
            evidence: evidence,
            calibration: calibration,
            enabled: enabled,
            config: config
        )
    }

    private static func choose(
        words: [LipVoiceWordTiming],
        evidence: LipVoiceEvidenceScore,
        isCalibrationProven: Bool,
        enabled: Bool,
        config: LipVoiceWordDecisionConfig
    ) -> LipVoiceWordChoiceResult {
        let allIndices = Array(words.indices)
        let stepCount = evidence.both.count

        guard enabled else {
            return LipVoiceWordChoiceResult(
                applied: false,
                keptIndices: allIndices,
                wordOutcomes: [],
                totalWords: words.count,
                enabled: false
            )
        }

        guard isCalibrationProven,
              !words.isEmpty,
              stepCount > 0,
              evidence.voice.count == stepCount,
              evidence.faceSeen.count == stepCount,
              config.stepMilliseconds > 0 else {
            return LipVoiceWordChoiceResult(
                applied: false,
                keptIndices: allIndices,
                wordOutcomes: [],
                totalWords: words.count,
                enabled: true
            )
        }

        let stepMs = config.stepMilliseconds
        let radius = max(0, config.windowRadiusSteps)
        var kept: [Int] = []
        kept.reserveCapacity(words.count)
        var outcomes: [LipVoiceWordOutcome] = []
        outcomes.reserveCapacity(words.count)

        for (index, word) in words.enumerated() {
            let rawStart = word.startMilliseconds / stepMs
            guard rawStart < stepCount else {
                kept.append(index)
                outcomes.append(.keptNoFace)
                continue
            }
            let a = max(0, rawStart)
            let b = min(max(0, word.endMilliseconds / stepMs), stepCount)
            let mid = min((a + b) / 2, stepCount - 1)

            if !evidence.faceSeen[mid] {
                kept.append(index)
                outcomes.append(.keptNoFace)
                continue
            }

            let lo = max(a - radius, 0)
            let hi = min(b + radius + 1, stepCount)
            guard lo < hi else {
                kept.append(index)
                outcomes.append(.keptByEvidence)
                continue
            }

            var bothSum = 0.0
            var voiceSum = 0.0
            for t in lo..<hi {
                bothSum += evidence.both[t]
                voiceSum += evidence.voice[t]
            }
            let invLen = 1.0 / Double(hi - lo)
            let bothMean = bothSum * invLen
            let voiceMean = voiceSum * invLen
            guard bothMean.isFinite, voiceMean.isFinite else {
                kept.append(index)
                outcomes.append(.keptNoFace)
                continue
            }

            if bothMean >= config.bothEvidenceThreshold {
                kept.append(index)
                outcomes.append(.keptByEvidence)
            } else if voiceMean >= config.voiceGuardThreshold {
                kept.append(index)
                outcomes.append(.keptByVoiceGuard)
            } else {
                outcomes.append(.dropped)
            }
        }

        return LipVoiceWordChoiceResult(
            applied: true,
            keptIndices: kept,
            wordOutcomes: outcomes,
            totalWords: words.count,
            enabled: true
        )
    }
}
