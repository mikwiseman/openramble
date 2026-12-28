import Foundation

/// One session of optional spoken Hebrew routing. See also ramble_core::hebrew.
/// The caller keeps the recording and any Voice result, applies the usual owner
/// and insertion checks, and handles retry. No words or audio live in this type.
public struct HebrewSwitchPolicy: Sendable {
    public enum Step: Sendable, Equatable {
        case idle
        case detect(samples: Int)
        case readVoice
        /// Check the first window of 16 kHz audio. Keep the whole take for output.
        case checkVoice(maxSamples: Int)
        /// Absolute milliseconds since release. On expiry send a nil result
        /// without waiting for the worker. A direct switch has no second pass.
        case readHebrew(deadline: Double?)
        case useVoice
        case useHebrew
        /// Keep the take and offer recovery. Never insert an empty replacement.
        case retry
    }

    /// Summarize emitted tokens, not word confidences. An engine error is a
    /// nil Reading. Only successful silence has both zero tokens and no text.
    public struct Reading: Sendable {
        fileprivate let hasText: Bool
        fileprivate let hebrew: Bool
        fileprivate let scores: (mean: Double, logMean: Double)?

        public init(text: String, tokens: [Double]) {
            hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            var hebrewLetters = 0, otherLetters = 0
            for scalar in text.unicodeScalars {
                if (0x05D0...0x05EA).contains(scalar.value) {
                    hebrewLetters += 1
                } else if scalar.properties.isAlphabetic && !(0x0591...0x05C7).contains(scalar.value) {
                    // Hebrew pointing can have the Alphabetic property.
                    otherLetters += 1
                }
            }
            hebrew = hebrewLetters > 0 && hebrewLetters >= otherLetters
            guard !tokens.isEmpty else {
                scores = text.isEmpty ? (0, log(0.001)) : nil
                return
            }
            var sum = 0.0, logSum = 0.0
            for token in tokens {
                guard let value = HebrewSwitchPolicy.score(token) else {
                    scores = nil
                    return
                }
                sum += value
                logSum += log(max(0.001, value))
            }
            scores = (sum / Double(tokens.count), logSum / Double(tokens.count))
        }
    }

    public private(set) var step: Step = .idle
    private var take: UInt64?
    private var paused = false
    private var fallback: Step = .readVoice
    private var checked: (logMean: Double, elapsed: Double)?

    public init() {}

    // Match the six decimals in the detector cache and the engine's token dump.
    private static func score(_ value: Double) -> Double? {
        guard (0...1).contains(value) else { return nil }
        return (value * 1_000_000).rounded(.toNearestOrEven) / 1_000_000
    }

    /// Start at three seconds or release, whichever comes first. Use a fresh
    /// take ID each time. canRestore requires access to the original audio.
    public mutating func begin(
        take: UInt64, samples: Int, enabled: Bool, voiceReady: Bool, hebrewReady: Bool, canRestore: Bool
    ) {
        self.take = take
        fallback = .readVoice
        checked = nil
        let ready = enabled && !paused && voiceReady && hebrewReady && canRestore
        step = ready && samples >= 16_000 ? .detect(samples: min(samples, 48_000)) : .readVoice
    }

    /// Hebrew probability over all 107 labels and over Hebrew plus Voice's 25.
    public mutating func detected(take: UInt64, probabilities: (all: Double, supported: Double)?) {
        guard self.take == take, case .detect(let samples) = step else { return }
        guard let probabilities, let all = Self.score(probabilities.all),
              let supported = Self.score(probabilities.supported),
              all <= supported, all >= 0.01, supported >= 0.20 else {
            step = .readVoice
            return
        }
        if samples < 32_000 && all < 0.85 {
            step = .readVoice
        } else if samples >= 32_000 && all >= 0.85 {
            step = .readHebrew(deadline: nil)
        } else {
            step = .checkVoice(maxSamples: 28 * 16_000)
        }
    }

    /// Both times are in milliseconds. Duration is Voice alone. Elapsed time
    /// starts at release and includes any detector work left after release.
    public mutating func heardVoice(take: UInt64, reading: Reading?, duration: Double, elapsed: Double) {
        guard self.take == take else { return }
        switch step {
        case .checkVoice, .readVoice: break
        default: return
        }
        fallback = reading?.hasText == true ? .useVoice : .retry
        let deadline = 1.49 * duration
        guard case .checkVoice = step, let scores = reading?.scores,
              scores.mean < 0.95, scores.logMean <= -0.07,
              duration > 0, deadline.isFinite, elapsed >= duration, elapsed < deadline else {
            step = fallback
            return
        }
        checked = (scores.logMean, elapsed)
        step = .readHebrew(deadline: deadline)
    }

    public mutating func heardHebrew(take: UInt64, reading: Reading?, elapsed: Double, canRestore: Bool) {
        guard self.take == take, case .readHebrew(let deadline) = step else { return }
        step = fallback
        guard canRestore, elapsed.isFinite, elapsed >= 0, let reading, reading.hebrew,
              let scores = reading.scores else { return }
        if let deadline {
            guard let checked, elapsed >= checked.elapsed, elapsed <= deadline,
                  scores.mean >= 0.90, scores.logMean >= -0.20,
                  scores.logMean - checked.logMean >= 0.05 else { return }
        }
        step = .useHebrew
    }

    /// Offer Voice for this take only. The caller must confirm the insertion
    /// still belongs to the take before replacing anything the person edited.
    public mutating func undo(take: UInt64) {
        guard self.take == take, step == .useHebrew else { return }
        paused = true
        step = fallback == .useVoice ? .useVoice : .readVoice
    }

    public mutating func discard(take: UInt64) {
        guard self.take == take else { return }
        self.take = nil
        checked = nil
        step = .idle
    }
}
