import Foundation

/// One rule deciding, when a take's final text is empty, which earlier reading
/// may stand and when empty is right (only a stranger spoke, Voice Lock could
/// not check the voice, or cleanup intentionally removed hesitations / take-backs).
///
/// Five-line rule:
/// 1. Non-empty final text always stands unchanged.
/// 2. Explicit Voice Lock rejection (`voiceLockStranger`, `russianHelperStranger`,
///    `voiceLockUnavailable`) and intentional cleanup (`cleanupEmptied`) stay empty.
/// 3. Empty whisper mode (`whisperMode`) falls back to the ordinary Voice 5.1 reading
///    iff it has spoken words and fits the owner by the same ordinary Voice Lock
///    measure (`VoiceLockGate`: `>= theta`, `.speakerMatched`, non-empty `.keepSubset`,
///    or `EyesDoor.mouthSpoke`); otherwise empty stands.
/// 4. Empty camera/Eyes reading (`eyesLips`) falls back to plain Voice 5.1 iff the
///    visible mouth proved the owner spoke (`mouthProvedOwner(true)`); otherwise empty.
/// 5. Any other late/failed/refused stage falls back to an earlier unlocked or
///    owner-fitting Voice 5.1 reading (requiring positive owner proof for collapsed
///    locked streamed tails); wherever empty stands, the take stays in History.
///
/// Stranger-only takes never weaken: fail-open Voice Lock reasons (`.tooShort`,
/// `.tooQuiet`, `.whisperProfile`, `.similarityUnavailable`, etc.) never count as
/// positive owner proof here.
public enum EmptyTakeFallback {
    /// Why the final reading ended empty.
    public enum EmptyCause: String, Sendable, Equatable, Codable, CaseIterable {
        /// Whisper mode was active, whisper-conditioned Voice 5.1 wrote nothing,
        /// and the helper gave nothing / was late / take exceeded 120 s.
        case whisperMode
        /// Post-hoc Voice Lock word filter or whole-take gate suppressed all words.
        case voiceLockStranger
        /// Voice Lock could not check voices (missing or damaged speaker model).
        case voiceLockUnavailable
        /// Camera Eyes lips reading on the mix came out empty after plain had words.
        case eyesLips
        /// Voice cleaner (without Eyes) timed out, failed, or returned nothing.
        case voiceCleaner
        /// English helper (`LeadingEnglish` / `CohereSecondEar` / `OreScribe`)
        /// returned nothing, timed out, failed, or was refused by its guard.
        case englishHelper
        /// Russian taught helper (`LeadingEar`) wrote nothing and judged the voice a stranger.
        case russianHelperStranger
        /// Russian helper or mixed-language pass failed, timed out, or returned nothing
        /// without a stranger verdict.
        case russianOrMixedHelper
        /// Legacy lip joiner timed out, failed, or collapsed.
        case legacyLips
        /// Streamed take re-decoded its last committed segment with a short tail and got empty.
        case streamedTail
        /// TextPipeline cleanup intentionally emptied hesitations or spoken take-backs.
        case cleanupEmptied
        /// Primary model failed or exceeded its deadline.
        case modelFailedOrLate
    }

    /// Which earlier or alternative reading is being evaluated.
    public enum ReadingKind: String, Sendable, Equatable, Codable {
        /// Ordinary Voice 5.1 reading (spoken mark / outside whisper mode).
        case ordinaryVoice51
        /// Earlier plain Voice 5.1 reading before cleaner, helper, or lips ran.
        case plainVoice51
        /// Earlier committed streamed Voice 5.1 segment(s) before a collapsed tail.
        case committedStreamed
        /// Second-ear / helper reading that had words while Voice 5.1 had none.
        case helper
    }

    /// How a candidate reading was measured against the owner's voice.
    public enum OwnerEvidence: Sendable, Equatable {
        /// Voice Lock is off for this take.
        case unlocked
        /// Spoken-mark cosine likeness compared against `VoiceLockGate.theta` (0.20),
        /// matching `VoiceLockGate.evaluate` (`max(whole, maxSubWindow) >= theta`).
        case spokenLikeness(whole: Float?, maxSubWindow: Float?)
        /// Result of `VoiceLockGate.evaluate`. Only `.keep(.speakerMatched)` fits.
        case voiceGate(VoiceLockDecision)
        /// Result of `VoiceLockGate.viterbiFilterWords`. Only `.passThrough(.speakerMatched)`
        /// and non-empty `.keepSubset` fit (trimming to the kept words).
        case wordFilter(VoiceLockWordFilterResult)
        /// Camera mouth-to-sound sync verdict (`EyesDoor.mouthSpoke`).
        case mouthProvedOwner(Bool)
        /// No owner measurement is available (fails closed when positive proof is required).
        case unavailable

        /// Builds ordinary spoken-voice evidence from `WhisperMode.Step` rows
        /// (using raw unhandicapped 20-step `spokenLong` over voiced 80 ms steps,
        /// plus optional utterance-level `wholeSpokenSimilarity`).
        public static func fromWhisperSteps(
            _ steps: [WhisperMode.Step],
            wholeSpokenSimilarity: Float? = nil
        ) -> OwnerEvidence {
            let maxSub = steps.lazy
                .filter { $0.isVoiced && $0.spokenLong.isFinite }
                .map(\.spokenLong)
                .max()
            let whole = wholeSpokenSimilarity.flatMap { $0.isFinite ? $0 : nil }
            guard whole != nil || maxSub != nil else { return .unavailable }
            return .spokenLikeness(whole: whole, maxSubWindow: maxSub)
        }

        /// Builds ordinary spoken-voice evidence from `[T * 4]` FDDT rows
        /// (`[sim_short, sim_long, rel_energy, voiced]`).
        public static func fromLockRows(
            _ lock: [Float],
            wholeSpokenSimilarity: Float? = nil
        ) -> OwnerEvidence {
            guard lock.count >= 4, lock.count.isMultiple(of: 4) else {
                if let whole = wholeSpokenSimilarity, whole.isFinite {
                    return .spokenLikeness(whole: whole, maxSubWindow: nil)
                }
                return .unavailable
            }
            var maxSub: Float?
            var idx = 0
            while idx < lock.count {
                let simLong = lock[idx + 1]
                let voiced = lock[idx + 3]
                if voiced.isFinite, voiced > VoiceCleaning.voicedThreshold, simLong.isFinite {
                    maxSub = maxSub.map { max($0, simLong) } ?? simLong
                }
                idx += 4
            }
            let whole = wholeSpokenSimilarity.flatMap { $0.isFinite ? $0 : nil }
            guard whole != nil || maxSub != nil else { return .unavailable }
            return .spokenLikeness(whole: whole, maxSubWindow: maxSub)
        }
    }

    /// One earlier or alternative reading that may stand when final text is empty.
    public struct Candidate: Sendable, Equatable {
        public let kind: ReadingKind
        public let text: String
        public let words: [ASRResult.Word]
        /// Whether this reading itself ran with native Voice Lock conditioning.
        public let usedSpeakerConditioning: Bool
        public let ownerEvidence: OwnerEvidence

        public init(
            kind: ReadingKind,
            text: String,
            words: [ASRResult.Word] = [],
            usedSpeakerConditioning: Bool = false,
            ownerEvidence: OwnerEvidence
        ) {
            self.kind = kind
            self.text = text
            self.words = words
            self.usedSpeakerConditioning = usedSpeakerConditioning
            self.ownerEvidence = ownerEvidence
        }
    }

    public enum Action: String, Sendable, Equatable, Codable {
        /// Final text already has spoken content; keep it unchanged.
        case keepFinal
        /// An earlier or alternative reading stands in place of the empty final text.
        case useCandidate
        /// Empty is right or cannot be safely overridden; keep the take in History.
        case stayEmpty
    }

    public enum Reason: String, Sendable, Equatable, Codable {
        case finalNonEmpty
        case whisperOrdinaryOwnerMatched
        case mouthProvedOwner
        case unlockedEarlierReading
        case lockedEarlierOwnerMatched
        case strangerSuppressed
        case lockUnavailable
        case cleanupEmptied
        case noUsableCandidate
    }

    public struct Decision: Sendable, Equatable {
        public let action: Action
        public let text: String
        public let words: [ASRResult.Word]
        public let chosenKind: ReadingKind?
        public let reason: Reason
        /// True when empty stands and History should keep the take with an
        /// explicit one-click action to write it down without the Lock.
        public let keepInHistoryForUnlock: Bool

        public init(
            action: Action,
            text: String,
            words: [ASRResult.Word] = [],
            chosenKind: ReadingKind? = nil,
            reason: Reason,
            keepInHistoryForUnlock: Bool
        ) {
            self.action = action
            self.text = text
            self.words = words
            self.chosenKind = chosenKind
            self.reason = reason
            self.keepInHistoryForUnlock = keepInHistoryForUnlock
        }
    }

    /// True when `text` contains at least one spoken word (letter or digit) or symbol,
    /// ignoring whitespace and bare punctuation ("...", "—").
    public static func hasSpokenContent(_ text: String) -> Bool {
        WhisperMode.wordCount(of: text) > 0 || text.contains(where: \.isSymbol)
    }

    /// Whether `evidence` positively proves the owner spoke by the same measure
    /// as an ordinary locked take (never failing open on short/quiet/whisper/missing).
    public static func fitsOwner(
        _ evidence: OwnerEvidence,
        gate: VoiceLockGate = VoiceLockGate()
    ) -> Bool {
        switch evidence {
        case .unlocked, .unavailable:
            return false
        case let .spokenLikeness(whole, maxSubWindow):
            let scores = [whole, maxSubWindow].compactMap { value -> Float? in
                guard let value, value.isFinite else { return nil }
                return value
            }
            guard let best = scores.max() else { return false }
            return best >= gate.theta
        case let .voiceGate(decision):
            return decision == .keep(.speakerMatched)
        case let .wordFilter(result):
            switch result {
            case .passThrough(.speakerMatched):
                return true
            case let .keepSubset(indices):
                return !indices.isEmpty
            case .passThrough, .suppressAll, .unavailable:
                return false
            }
        case let .mouthProvedOwner(proved):
            return proved
        }
    }

    /// Decides whether `finalText` stays, an earlier reading from `candidates`
    /// stands, or empty is right.
    public static func decide(
        finalText: String,
        cause: EmptyCause,
        isVoiceLockOn: Bool,
        candidates: [Candidate],
        gate: VoiceLockGate = VoiceLockGate()
    ) -> Decision {
        if hasSpokenContent(finalText) {
            return Decision(
                action: .keepFinal,
                text: finalText,
                reason: .finalNonEmpty,
                keepInHistoryForUnlock: false
            )
        }

        switch cause {
        case .cleanupEmptied:
            return Decision(
                action: .stayEmpty,
                text: "",
                reason: .cleanupEmptied,
                keepInHistoryForUnlock: false
            )

        case .voiceLockStranger, .russianHelperStranger:
            return Decision(
                action: .stayEmpty,
                text: "",
                reason: .strangerSuppressed,
                keepInHistoryForUnlock: true
            )

        case .voiceLockUnavailable:
            return Decision(
                action: .stayEmpty,
                text: "",
                reason: .lockUnavailable,
                keepInHistoryForUnlock: true
            )

        case .whisperMode:
            let eligible = candidates.filter { $0.kind == .ordinaryVoice51 || $0.kind == .plainVoice51 }
            for candidate in eligible {
                if let resolved = resolve(
                    candidate,
                    isVoiceLockOn: isVoiceLockOn,
                    allowConditionedWithoutEvidence: false,
                    requireWholeForUnconditionedLikeness: true,
                    gate: gate
                ) {
                    return Decision(
                        action: .useCandidate,
                        text: resolved.text,
                        words: resolved.words,
                        chosenKind: candidate.kind,
                        reason: isVoiceLockOn ? .whisperOrdinaryOwnerMatched : .unlockedEarlierReading,
                        keepInHistoryForUnlock: false
                    )
                }
            }
            return Decision(
                action: .stayEmpty,
                text: "",
                reason: isVoiceLockOn ? .strangerSuppressed : .noUsableCandidate,
                keepInHistoryForUnlock: isVoiceLockOn
            )

        case .eyesLips:
            let eligible = candidates.filter { $0.kind == .plainVoice51 || $0.kind == .ordinaryVoice51 }
            for candidate in eligible {
                guard hasSpokenContent(candidate.text) else { continue }
                if !isVoiceLockOn {
                    return Decision(
                        action: .useCandidate,
                        text: candidate.text,
                        words: candidate.words,
                        chosenKind: candidate.kind,
                        reason: .unlockedEarlierReading,
                        keepInHistoryForUnlock: false
                    )
                }
                if case .mouthProvedOwner(true) = candidate.ownerEvidence {
                    return Decision(
                        action: .useCandidate,
                        text: candidate.text,
                        words: candidate.words,
                        chosenKind: candidate.kind,
                        reason: .mouthProvedOwner,
                        keepInHistoryForUnlock: false
                    )
                }
            }
            return Decision(
                action: .stayEmpty,
                text: "",
                reason: isVoiceLockOn ? .strangerSuppressed : .noUsableCandidate,
                keepInHistoryForUnlock: isVoiceLockOn
            )

        case .voiceCleaner, .englishHelper, .russianOrMixedHelper, .legacyLips:
            let primary = candidates.filter { $0.kind != .helper }
            for candidate in primary {
                if let resolved = resolve(
                    candidate,
                    isVoiceLockOn: isVoiceLockOn,
                    allowConditionedWithoutEvidence: true,
                    gate: gate
                ) {
                    return Decision(
                        action: .useCandidate,
                        text: resolved.text,
                        words: resolved.words,
                        chosenKind: candidate.kind,
                        reason: isVoiceLockOn ? .lockedEarlierOwnerMatched : .unlockedEarlierReading,
                        keepInHistoryForUnlock: false
                    )
                }
            }
            // A helper reading when Voice 5.1 had nothing may only stand if unlocked
            // or positively verified against the owner.
            for candidate in candidates where candidate.kind == .helper {
                if let resolved = resolve(
                    candidate,
                    isVoiceLockOn: isVoiceLockOn,
                    allowConditionedWithoutEvidence: false,
                    gate: gate
                ) {
                    return Decision(
                        action: .useCandidate,
                        text: resolved.text,
                        words: resolved.words,
                        chosenKind: candidate.kind,
                        reason: isVoiceLockOn ? .lockedEarlierOwnerMatched : .unlockedEarlierReading,
                        keepInHistoryForUnlock: false
                    )
                }
            }
            return Decision(
                action: .stayEmpty,
                text: "",
                reason: .noUsableCandidate,
                keepInHistoryForUnlock: isVoiceLockOn
            )

        case .streamedTail, .modelFailedOrLate:
            let eligible = candidates.filter {
                $0.kind == .committedStreamed || $0.kind == .plainVoice51 || $0.kind == .ordinaryVoice51
            }
            for candidate in eligible {
                if let resolved = resolve(
                    candidate,
                    isVoiceLockOn: isVoiceLockOn,
                    allowConditionedWithoutEvidence: false,
                    gate: gate
                ) {
                    return Decision(
                        action: .useCandidate,
                        text: resolved.text,
                        words: resolved.words,
                        chosenKind: candidate.kind,
                        reason: isVoiceLockOn ? .lockedEarlierOwnerMatched : .unlockedEarlierReading,
                        keepInHistoryForUnlock: false
                    )
                }
            }
            return Decision(
                action: .stayEmpty,
                text: "",
                reason: .noUsableCandidate,
                keepInHistoryForUnlock: true
            )
        }
    }

    private static func resolve(
        _ candidate: Candidate,
        isVoiceLockOn: Bool,
        allowConditionedWithoutEvidence: Bool,
        requireWholeForUnconditionedLikeness: Bool = false,
        gate: VoiceLockGate
    ) -> (text: String, words: [ASRResult.Word])? {
        guard hasSpokenContent(candidate.text) else { return nil }
        guard isVoiceLockOn else {
            return (candidate.text, candidate.words)
        }

        switch candidate.ownerEvidence {
        case let .wordFilter(.keepSubset(indices)):
            let keptWords = indices.compactMap { idx in
                idx >= 0 && idx < candidate.words.count ? candidate.words[idx] : nil
            }
            let keptText = keptWords
                .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            guard hasSpokenContent(keptText) else { return nil }
            return (keptText, keptWords)

        case let .spokenLikeness(whole, _):
            if requireWholeForUnconditionedLikeness, !candidate.usedSpeakerConditioning {
                guard let whole, whole.isFinite, whole >= gate.theta else { return nil }
                return (candidate.text, candidate.words)
            }
            guard fitsOwner(candidate.ownerEvidence, gate: gate) else { return nil }
            return (candidate.text, candidate.words)

        case .unavailable:
            guard allowConditionedWithoutEvidence, candidate.usedSpeakerConditioning else { return nil }
            return (candidate.text, candidate.words)

        default:
            guard fitsOwner(candidate.ownerEvidence, gate: gate) else { return nil }
            return (candidate.text, candidate.words)
        }
    }
}
