import Foundation

/// How a stored Voice Lock mark was spoken.
public enum VoiceLockPrototypeKind: String, Codable, Sendable, Equatable {
    /// Normal voiced speech (no similarity handicap).
    case spoken
    /// Whispered speech (`VoiceLockGate.defaultWhisperedHandicap` subtracted from similarity).
    case whispered
}

/// Acoustic regime slot inside a multi-prototype Voice Lock profile.
public enum VoiceLockPrototypeSlot: String, Codable, Sendable, Equatable {
    /// Slot 0: immutable clean anchor learned during onboarding.
    case anchorClean
    /// Slot 1: quiet close-mic speech (`rmsDBFS < -30.0`).
    case quietClose
    /// Slot 2: noisy / café room speech (`snrDB < 12.0`).
    case noisyRoom
    /// Slot 3: normal-level alternate speaking style or second language.
    case altStyle
    /// Whispered voice mark with a `0.15` similarity handicap.
    case whispered

    /// Default speaking kind for this slot when omitted by an older profile file.
    public var defaultKind: VoiceLockPrototypeKind {
        self == .whispered ? .whispered : .spoken
    }

    /// Default likeness handicap subtracted from short and long similarities.
    public var defaultHandicap: Float {
        self == .whispered ? VoiceLockGate.defaultWhisperedHandicap : 0.0
    }

    /// Whether pre-whisper Voice Lock readers recognize this slot name in `prototypes`.
    public var isLegacySlot: Bool {
        self != .whispered
    }
}

/// One L2-normalized 256-dim prototype inside a `version: 2` Voice Lock profile.
public struct VoiceLockPrototype: Codable, Sendable, Equatable {
    public var slot: VoiceLockPrototypeSlot
    public var kind: VoiceLockPrototypeKind
    public var handicap: Float
    public var embedding: [Float]
    public var voicedSeconds: Double
    public var rmsDBFS: Double
    /// How far the microphone's input was turned up when this was said, in dB.
    /// `nil` where the device doesn't tell, or for a voice taught before this was kept.
    public var inputDecibels: Double?
    public var snrDB: Double?
    public var immutable: Bool
    public var updatedAt: Date

    private enum CodingKeys: String, CodingKey {
        case slot
        case kind
        case handicap
        case embedding
        case voicedSeconds
        case rmsDBFS
        case inputDecibels
        case snrDB
        case immutable
        case updatedAt
    }

    public init(
        slot: VoiceLockPrototypeSlot,
        embedding: [Float],
        voicedSeconds: Double,
        rmsDBFS: Double,
        inputDecibels: Double? = nil,
        snrDB: Double? = nil,
        immutable: Bool,
        updatedAt: Date = Date(),
        kind: VoiceLockPrototypeKind? = nil,
        handicap: Float? = nil
    ) {
        self.slot = slot
        self.kind = kind ?? slot.defaultKind
        self.handicap = handicap ?? slot.defaultHandicap
        self.embedding = embedding
        self.voicedSeconds = voicedSeconds
        self.rmsDBFS = rmsDBFS
        self.inputDecibels = inputDecibels
        self.snrDB = snrDB
        self.immutable = immutable
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedSlot = try container.decode(VoiceLockPrototypeSlot.self, forKey: .slot)
        slot = decodedSlot
        kind = try container.decodeIfPresent(VoiceLockPrototypeKind.self, forKey: .kind) ?? decodedSlot.defaultKind
        handicap = try container.decodeIfPresent(Float.self, forKey: .handicap) ?? decodedSlot.defaultHandicap
        embedding = try container.decode([Float].self, forKey: .embedding)
        voicedSeconds = try container.decode(Double.self, forKey: .voicedSeconds)
        rmsDBFS = try container.decode(Double.self, forKey: .rmsDBFS)
        inputDecibels = try container.decodeIfPresent(Double.self, forKey: .inputDecibels)
        snrDB = try container.decodeIfPresent(Double.self, forKey: .snrDB)
        immutable = try container.decode(Bool.self, forKey: .immutable)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(slot, forKey: .slot)
        if !slot.isLegacySlot || kind != slot.defaultKind {
            try container.encode(kind, forKey: .kind)
        }
        if !slot.isLegacySlot || handicap != slot.defaultHandicap {
            try container.encode(handicap, forKey: .handicap)
        }
        try container.encode(embedding, forKey: .embedding)
        try container.encode(voicedSeconds, forKey: .voicedSeconds)
        try container.encode(rmsDBFS, forKey: .rmsDBFS)
        try container.encodeIfPresent(inputDecibels, forKey: .inputDecibels)
        try container.encodeIfPresent(snrDB, forKey: .snrDB)
        try container.encode(immutable, forKey: .immutable)
        try container.encode(updatedAt, forKey: .updatedAt)
    }

    public var isValid: Bool {
        embedding.count == VoiceLockGate.embeddingDimension
            && embedding.allSatisfy(\.isFinite)
            && voicedSeconds.isFinite
            && rmsDBFS.isFinite
            && handicap.isFinite
            && handicap >= 0
    }
}

/// Locally learned on-device voiceprint for Voice Lock (`version: 2` schema,
/// backward compatible with `version: 1` JSON lacking `prototypes` and
/// forward compatible with older `version: 2` readers that only recognize
/// legacy slot names inside `prototypes`).
///
/// `embedding` holds the 256-float L2-normalized spoken anchor/centroid (~1 KB,
/// used for `v1` fallback). `prototypes` holds up to `K = 4` regime marks with
/// an immutable Slot 0 (`anchorClean`). Non-legacy slots (such as `.whispered`)
/// serialize under `extraPrototypes` so older readers ignore them instead of
/// failing to decode the profile or applying a whispered mark without its
/// handicap. Stored only on this device, excluded from backups, and removable
/// in one click.
public struct VoiceLockProfile: Codable, Sendable, Equatable {
    public var embedding: [Float]
    public var enrolledSeconds: Double
    public var sampleCount: Int
    public var enrolledDeviceUID: String?
    public var updatedAt: Date
    public var prototypes: [VoiceLockPrototype]
    /// Optional median self-likeness recorded on the owner's solo Voice Lock
    /// enrollment sample. Present when the owner recorded a sample (enables
    /// `SeeingLockRule` mark-anchored filtering with or without a camera);
    /// `nil` otherwise (keeps today's words letter-for-letter untouched).
    public var enrollmentSelfLikeness: Double?
    /// The person's own ordinary speech: energy of 80 to 450 Hz against 1.5 to
    /// 6 kHz, the geometric middle of the lesson. A whisper is judged against
    /// it. `nil` for a voice taught before this was kept.
    public var spokenVoicingRatio: Double?

    private enum CodingKeys: String, CodingKey {
        case embedding
        case enrolledSeconds
        case sampleCount
        case enrolledDeviceUID
        case updatedAt
        case prototypes
        case enrollmentSelfLikeness
        case spokenVoicingRatio
        case extraPrototypes
    }

    public init(
        embedding: [Float],
        enrolledSeconds: Double,
        sampleCount: Int,
        enrolledDeviceUID: String?,
        updatedAt: Date = Date(),
        prototypes: [VoiceLockPrototype] = [],
        enrollmentSelfLikeness: Double? = nil,
        spokenVoicingRatio: Double? = nil
    ) {
        self.embedding = embedding
        self.enrolledSeconds = enrolledSeconds
        self.sampleCount = sampleCount
        self.enrolledDeviceUID = enrolledDeviceUID
        self.updatedAt = updatedAt
        self.prototypes = prototypes
        if let selfLike = enrollmentSelfLikeness, selfLike.isFinite {
            self.enrollmentSelfLikeness = selfLike
        } else {
            self.enrollmentSelfLikeness = nil
        }
        self.spokenVoicingRatio = spokenVoicingRatio.flatMap(Self.usableRatio)
    }

    private static func usableRatio(_ ratio: Double) -> Double? {
        ratio.isFinite && ratio > 0 ? ratio : nil
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        embedding = try container.decode([Float].self, forKey: .embedding)
        enrolledSeconds = try container.decode(Double.self, forKey: .enrolledSeconds)
        sampleCount = try container.decode(Int.self, forKey: .sampleCount)
        enrolledDeviceUID = try container.decodeIfPresent(String.self, forKey: .enrolledDeviceUID)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        let legacy = try container.decodeIfPresent([VoiceLockPrototype].self, forKey: .prototypes) ?? []
        let extra = try container.decodeIfPresent([VoiceLockPrototype].self, forKey: .extraPrototypes) ?? []
        prototypes = Self.mergePrototypes(legacy, extra)
        let decodedSelfLike = try container.decodeIfPresent(Double.self, forKey: .enrollmentSelfLikeness)
        enrollmentSelfLikeness = decodedSelfLike.flatMap { $0.isFinite ? $0 : nil }
        spokenVoicingRatio = try container.decodeIfPresent(Double.self, forKey: .spokenVoicingRatio)
            .flatMap(Self.usableRatio)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(embedding, forKey: .embedding)
        try container.encode(enrolledSeconds, forKey: .enrolledSeconds)
        try container.encode(sampleCount, forKey: .sampleCount)
        try container.encodeIfPresent(enrolledDeviceUID, forKey: .enrolledDeviceUID)
        try container.encode(updatedAt, forKey: .updatedAt)
        let legacy = prototypes.filter(\.slot.isLegacySlot)
        let extra = prototypes.filter { !$0.slot.isLegacySlot }
        if !legacy.isEmpty {
            try container.encode(legacy, forKey: .prototypes)
        }
        if let selfLike = enrollmentSelfLikeness, selfLike.isFinite {
            try container.encode(selfLike, forKey: .enrollmentSelfLikeness)
        }
        try container.encodeIfPresent(spokenVoicingRatio, forKey: .spokenVoicingRatio)
        if !extra.isEmpty {
            try container.encode(extra, forKey: .extraPrototypes)
        }
    }

    private static func mergePrototypes(
        _ legacy: [VoiceLockPrototype],
        _ extra: [VoiceLockPrototype]
    ) -> [VoiceLockPrototype] {
        guard !extra.isEmpty else { return legacy }
        var merged: [VoiceLockPrototype] = []
        merged.reserveCapacity(legacy.count + extra.count)
        for proto in legacy + extra {
            if let idx = merged.firstIndex(where: { $0.slot == proto.slot }) {
                if !merged[idx].immutable {
                    merged[idx] = proto
                }
            } else {
                merged.append(proto)
            }
        }
        return merged
    }

    public var isReady: Bool {
        isReady(requiredSeconds: VoiceLockGate.defaultRequiredEnrolledSeconds)
    }

    public func isReady(requiredSeconds: Double) -> Bool {
        enrolledSeconds.isFinite
            && enrolledSeconds >= requiredSeconds
            && embedding.count == VoiceLockGate.embeddingDimension
            && embedding.allSatisfy(\.isFinite)
    }

    /// Returns active normalized prototypes (up to `VoiceLockGate.maxPrototypes`),
    /// upgrading legacy `version: 1` profiles (`prototypes.isEmpty`) in memory to
    /// a single immutable `anchorClean` entry.
    public var effectivePrototypes: [VoiceLockPrototype] {
        let valid = Array(prototypes.filter(\.isValid).prefix(VoiceLockGate.maxPrototypes))
        if !valid.isEmpty {
            return valid
        }
        guard embedding.count == VoiceLockGate.embeddingDimension,
              embedding.allSatisfy(\.isFinite) else {
            return []
        }
        return [
            VoiceLockPrototype(
                slot: .anchorClean,
                embedding: embedding,
                voicedSeconds: enrolledSeconds,
                rmsDBFS: -24.0,
                snrDB: nil,
                immutable: true,
                updatedAt: updatedAt
            )
        ]
    }

    /// All active 256-dim prototype embeddings for multi-prototype FDDT/scan.
    public var prototypeEmbeddings: [[Float]] {
        effectivePrototypes.map(\.embedding)
    }

    /// Per-mark likeness handicaps aligned with `prototypeEmbeddings`.
    public var prototypeHandicaps: [Float] {
        effectivePrototypes.map(\.handicap)
    }

    /// How far the input may be turned up or down since the lesson, in dB, for what
    /// it hears now to be as loud as it was then.
    static let sameInput: Double = 3

    /// How loud the person was in their lesson, in dBFS, for a take on `microphone`
    /// whose input is turned up to `level` now. `nil` where that can't be compared: on
    /// another microphone, with its input turned up or down, or when one of it isn't
    /// known. An ordinary voice would seem as soft as a whisper there.
    /// - Parameter microphone: its name in `VoiceLockProfileStore.deviceKey`.
    public func lessonLoudness(on microphone: String?, level: Double?) -> Double? {
        guard let microphone, let level, let taughtOn = enrolledDeviceUID, taughtOn == microphone,
              let lesson = prototypes.first(where: { $0.slot == .anchorClean }), lesson.rmsDBFS.isFinite,
              let then = lesson.inputDecibels, abs(level - then) <= Self.sameInput else { return nil }
        return lesson.rmsDBFS
    }

    /// Keeps how far the input was turned up in the lesson that just ended.
    public mutating func keepInputLevel(_ level: Double?) {
        guard let lesson = prototypes.firstIndex(where: { $0.slot == .anchorClean }) else { return }
        prototypes[lesson].inputDecibels = level.flatMap { $0.isFinite ? $0 : nil }
    }

    /// True when the profile holds a whispered voice mark.
    public var hasWhisperedMark: Bool {
        effectivePrototypes.contains { $0.slot == .whispered || $0.kind == .whispered }
    }

    /// True when the profile holds a second-language / alternate spoken mark.
    public var hasOtherLanguageMark: Bool {
        effectivePrototypes.contains { $0.slot == .altStyle }
    }

    /// Returns the active mark in `slot`, if present.
    public func mark(in slot: VoiceLockPrototypeSlot) -> VoiceLockPrototype? {
        effectivePrototypes.first { $0.slot == slot }
    }

    /// Returns a copy with `mark` installed or updated in its slot while
    /// keeping Slot 0 (`anchorClean`) strictly immutable and legacy slots
    /// ordered before non-legacy slots for exact JSON round-trips.
    public func withMark(_ mark: VoiceLockPrototype, now: Date = Date()) -> VoiceLockProfile {
        guard mark.slot != .anchorClean, mark.isValid,
              let anchorRaw = anchorEmbedding,
              let normAnchor = SpeakerClustering.l2Normalize(anchorRaw) else {
            return self
        }
        var list = effectivePrototypes
        if let pos = list.firstIndex(where: { $0.slot == .anchorClean }) {
            if pos != 0 {
                let anchor = list.remove(at: pos)
                list.insert(anchor, at: 0)
            }
            list[0].immutable = true
            list[0].embedding = normAnchor
        } else {
            list.insert(
                VoiceLockPrototype(
                    slot: .anchorClean,
                    embedding: normAnchor,
                    voicedSeconds: enrolledSeconds,
                    rmsDBFS: -24.0,
                    snrDB: nil,
                    immutable: true,
                    updatedAt: updatedAt
                ),
                at: 0
            )
        }

        if let existingIdx = list.firstIndex(where: { $0.slot == mark.slot && !$0.immutable }) {
            list[existingIdx] = mark
        } else {
            while list.count >= VoiceLockGate.maxPrototypes {
                if let evictIdx = list.lastIndex(where: { !$0.immutable && ($0.slot == .noisyRoom || $0.slot == .quietClose) })
                    ?? list.lastIndex(where: { !$0.immutable }) {
                    list.remove(at: evictIdx)
                } else {
                    break
                }
            }
            list.append(mark)
        }

        // Keep legacy slots before non-legacy slots so encode -> decode preserves order.
        let ordered = list.filter(\.slot.isLegacySlot) + list.filter { !$0.slot.isLegacySlot }
        return VoiceLockProfile(
            embedding: normAnchor,
            enrolledSeconds: enrolledSeconds,
            sampleCount: sampleCount,
            enrolledDeviceUID: enrolledDeviceUID,
            updatedAt: now,
            prototypes: ordered,
            enrollmentSelfLikeness: enrollmentSelfLikeness,
            spokenVoicingRatio: spokenVoicingRatio
        )
    }

    /// Returns a copy with any non-immutable mark in `slot` removed.
    /// The immutable `anchorClean` mark cannot be removed here; delete the
    /// whole profile to forget the voice.
    public func removingMark(in slot: VoiceLockPrototypeSlot, now: Date = Date()) -> VoiceLockProfile {
        guard slot != .anchorClean else { return self }
        let current = effectivePrototypes
        let remaining = current.filter { $0.immutable || $0.slot != slot }
        guard remaining.count != current.count else { return self }
        let anchor = remaining.first(where: { $0.slot == .anchorClean })?.embedding ?? embedding
        let updatedEmbedding: [Float]
        if remaining.count == 1 {
            updatedEmbedding = anchor
        } else {
            let spoken = remaining.filter { $0.kind == .spoken && $0.handicap == 0 }
            if spoken.count == 1 {
                updatedEmbedding = spoken[0].embedding
            } else {
                updatedEmbedding = anchor
            }
        }
        return VoiceLockProfile(
            embedding: updatedEmbedding,
            enrolledSeconds: enrolledSeconds,
            sampleCount: sampleCount,
            enrolledDeviceUID: enrolledDeviceUID,
            updatedAt: now,
            prototypes: remaining,
            enrollmentSelfLikeness: enrollmentSelfLikeness,
            spokenVoicingRatio: spokenVoicingRatio
        )
    }

    /// Immutable Slot 0 (`anchorClean`) embedding, falling back to `embedding`
    /// for legacy `version: 1` profiles.
    public var anchorEmbedding: [Float]? {
        if let anchor = prototypes.first(where: { $0.slot == .anchorClean && $0.isValid }) {
            return anchor.embedding
        }
        guard embedding.count == VoiceLockGate.embeddingDimension,
              embedding.allSatisfy(\.isFinite) else {
            return nil
        }
        return embedding
    }
}

/// How an adaptive prototype candidate was triggered.
public enum VoiceLockAdaptationTrigger: String, Codable, Sendable, Equatable {
    case automatic
    case manualUserConfirmed
}

/// Pure inputs to the 5-rule Split-Half Anti-Poisoning Gate.
public struct VoiceLockAdaptationCandidate: Sendable, Equatable {
    public let embedding: [Float]
    public let firstHalfEmbedding: [Float]
    public let secondHalfEmbedding: [Float]
    public let stepSelfSimilarities: [Float]
    public let stats: VoiceLockAudioStats
    public let snrDB: Double?
    public let trigger: VoiceLockAdaptationTrigger

    public init(
        embedding: [Float],
        firstHalfEmbedding: [Float],
        secondHalfEmbedding: [Float],
        stepSelfSimilarities: [Float],
        stats: VoiceLockAudioStats,
        snrDB: Double? = nil,
        trigger: VoiceLockAdaptationTrigger = .automatic
    ) {
        self.embedding = embedding
        self.firstHalfEmbedding = firstHalfEmbedding
        self.secondHalfEmbedding = secondHalfEmbedding
        self.stepSelfSimilarities = stepSelfSimilarities
        self.stats = stats
        self.snrDB = snrDB
        self.trigger = trigger
    }
}

/// Why the 5-rule Split-Half Anti-Poisoning Gate rejected a candidate sample.
public enum VoiceLockAdaptationRejection: String, Error, Codable, Sendable, Equatable {
    case profileNotReady
    case microphoneChanged
    case tooShort
    case tooQuiet
    case tooNoisy
    case inconsistentSplitHalf
    case midClipIntrusion
    case anchorMismatch
    case redundantPrototype
}

/// Pure outcome when a candidate passes all 5 Split-Half Anti-Poisoning rules.
public struct VoiceLockAdaptationOutcome: Sendable, Equatable {
    public let profile: VoiceLockProfile
    public let slot: VoiceLockPrototypeSlot
    public let replacedExisting: Bool
    public let splitHalfSimilarity: Float
    public let stepSelfP10: Float
    public let anchorSimilarity: Float
    public let maxExistingSimilarity: Float

    public init(
        profile: VoiceLockProfile,
        slot: VoiceLockPrototypeSlot,
        replacedExisting: Bool,
        splitHalfSimilarity: Float,
        stepSelfP10: Float,
        anchorSimilarity: Float,
        maxExistingSimilarity: Float
    ) {
        self.profile = profile
        self.slot = slot
        self.replacedExisting = replacedExisting
        self.splitHalfSimilarity = splitHalfSimilarity
        self.stepSelfP10 = stepSelfP10
        self.anchorSimilarity = anchorSimilarity
        self.maxExistingSimilarity = maxExistingSimilarity
    }
}

/// Active-frame acoustic measurements used by Voice Lock's enrollment filter
/// and fail-open safety checks.
public struct VoiceLockAudioStats: Sendable, Equatable {
    public let rmsDBFS: Double
    public let voicingRatio: Double
    public let spectralFlatness: Double
    public let voicedSeconds: Double

    public init(
        rmsDBFS: Double,
        voicingRatio: Double,
        spectralFlatness: Double,
        voicedSeconds: Double
    ) {
        self.rmsDBFS = rmsDBFS
        self.voicingRatio = voicingRatio
        self.spectralFlatness = spectralFlatness
        self.voicedSeconds = voicedSeconds
    }

    /// A good piece of a lesson counts from its beginning to its end, with the
    /// breaths in it, so four lines are a whole voice. That knows a person as
    /// well as twice as much sound does: 13.0 wrong words of 100 in a cafe with
    /// a stranger beside them, with either (40 people of LibriSpeech).
    ///
    /// It never counts for more than twice the voice in it. Whoever pauses for
    /// long would otherwise be done with 3 seconds of voice, and with a voice
    /// known from so little, sentences of a long dictation go missing.
    public func readAloud(seconds: Double) -> Self {
        Self(
            rmsDBFS: rmsDBFS, voicingRatio: voicingRatio, spectralFlatness: spectralFlatness,
            voicedSeconds: max(voicedSeconds, min(seconds, 2 * voicedSeconds))
        )
    }
}

/// What tells a whisper from a voice in one piece of a lesson.
///
/// A whisper has no vocal folds in it, so the band where they are (80 to
/// 450 Hz) falls far below the person's own speech, and what is left is breath
/// (1.5 to 6 kHz). A MacBook hums in the first band, louder than a whisper is
/// there. So a band counts only in the steps where it rises over its own
/// quietest tenth.
public struct VoiceLockWhisperSigns: Sendable, Equatable {
    /// Loudness of 80 to 450 Hz over the active steps, with the room in it.
    public let voiceBandDBFS: Double
    /// Energy of 80 to 450 Hz against 1.5 to 6 kHz, each without the room.
    public let voicingRatio: Double
    /// How far 1.5 to 6 kHz rises over its quietest tenth. In a silent room
    /// with nobody whispering it stays at about 3 dB.
    public let breathRiseDB: Double
    /// How much of a pitch the piece has, 0 to 1, as `WhenToLook` measures it. A whisper
    /// has none. Nothing where nobody measured it.
    public let pitch: Double?
    /// How far the loud part stands over the room in the band of speech, measured there, too.
    public let overRoomDB: Double?
    /// How much more of a pitch the loud part has than the room behind it, measured there, too.
    /// A fan or the mains has a pitch of its own.
    public let pitchOverRoom: Double?

    public init(
        voiceBandDBFS: Double, voicingRatio: Double, breathRiseDB: Double, pitch: Double? = nil,
        overRoomDB: Double? = nil, pitchOverRoom: Double? = nil
    ) {
        self.voiceBandDBFS = voiceBandDBFS
        self.voicingRatio = voicingRatio
        self.breathRiseDB = breathRiseDB
        self.pitch = pitch
        self.overRoomDB = overRoomDB
        self.pitchOverRoom = pitchOverRoom
    }

    public func with(pitch: Double?, overRoomDB: Double? = nil, pitchOverRoom: Double? = nil) -> Self {
        Self(
            voiceBandDBFS: voiceBandDBFS, voicingRatio: voicingRatio, breathRiseDB: breathRiseDB, pitch: pitch,
            overRoomDB: overRoomDB, pitchOverRoom: pitchOverRoom
        )
    }

    /// Where only the plain statistics are known: all the sound could be voice,
    /// and the breath is taken for granted.
    public init(_ stats: VoiceLockAudioStats) {
        self.init(voiceBandDBFS: stats.rmsDBFS, voicingRatio: stats.voicingRatio, breathRiseDB: .infinity)
    }
}

/// Pure cross-platform policy deciding whether Voice Lock runs natively inside
/// a `TS-FastConformer` encoder or via post-hoc Viterbi word filtering.
public struct VoiceLockFilterMode: Sendable, Equatable {
    public let useNativeConditioning: Bool
    public let usePostFilter: Bool

    public init(hasSpeakerConditioning: Bool, voiceLockEnabled: Bool) {
        self.useNativeConditioning = voiceLockEnabled && hasSpeakerConditioning
        self.usePostFilter = voiceLockEnabled && !hasSpeakerConditioning
    }
}

/// Why Voice Lock kept a take.
public enum VoiceLockKeepReason: String, Sendable, Equatable {
    case profileNotReady
    case microphoneChanged
    case tooShort
    case tooQuiet
    case whisperProfile
    case similarityUnavailable
    case speakerMatched
}

/// Pure gating verdict for one recognized dictation take.
public enum VoiceLockDecision: Sendable, Equatable {
    case keep(VoiceLockKeepReason)
    case suppressStranger(score: Float)

    public var shouldKeep: Bool {
        if case .keep = self { return true }
        return false
    }
}

/// Pure word timing interval (in seconds from take start) for Viterbi filtering.
public struct VoiceLockTimedWord: Codable, Sendable, Equatable {
    public let startSeconds: Double
    public let endSeconds: Double

    public init(startSeconds: Double, endSeconds: Double) {
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }
}

/// Single-pass dense speaker scan result against an enrolled voiceprint
/// (whole-clip cosine similarity plus 80 ms sliding-window similarity curve).
public struct VoiceLockSpeakerScan: Sendable, Equatable {
    public let wholeSimilarity: Float
    public let stepSimilarities: [Float]

    public init(wholeSimilarity: Float, stepSimilarities: [Float]) {
        self.wholeSimilarity = wholeSimilarity
        self.stepSimilarities = stepSimilarities
    }
}

/// Configuration for single-pass dense-curve 2-state Viterbi word filtering.
public struct VoiceLockWordFilterConfig: Codable, Sendable, Equatable {
    public static let defaultStepSeconds: Double = 0.08
    public static let defaultTDTOnsetCapSeconds: Double = 0.48
    public static let defaultLoThreshold: Float = 0.35
    public static let defaultLoScale: Float = 0.48
    public static let defaultLoMin: Float = 0.22
    public static let defaultHiOwnerThreshold: Float = 0.50
    public static let defaultStrangerValleyThreshold: Float = 0.30
    public static let defaultStrangerValleyScale: Float = 0.40
    public static let defaultStrangerValleyMin: Float = 0.18
    public static let defaultSeparationMargin: Float = 0.40
    public static let defaultWholeThreshold: Float = 0.25
    public static let defaultSwitchPenalty: Float = 0.40
    public static let defaultPauseGapSeconds: Double = 0.30
    public static let defaultTDTStretchedSpanSeconds: Double = 0.85
    public static let defaultPausePenaltyScale: Float = 0.04
    public static let defaultMinWordDurationSeconds: Double = 0.15
    public static let defaultMaxWordDurationSeconds: Double = 0.50

    public let stepSeconds: Double
    public let tdtOnsetCapSeconds: Double
    public let loThreshold: Float
    public let loScale: Float
    public let loMin: Float
    public let hiOwnerThreshold: Float
    public let strangerValleyThreshold: Float
    public let strangerValleyScale: Float
    public let strangerValleyMin: Float
    public let separationMargin: Float
    public let wholeThreshold: Float
    public let switchPenalty: Float
    public let pauseGapSeconds: Double
    public let tdtStretchedSpanSeconds: Double
    public let pausePenaltyScale: Float
    public let minWordDurationSeconds: Double
    public let maxWordDurationSeconds: Double

    public init(
        stepSeconds: Double = defaultStepSeconds,
        tdtOnsetCapSeconds: Double = defaultTDTOnsetCapSeconds,
        loThreshold: Float = defaultLoThreshold,
        loScale: Float = defaultLoScale,
        loMin: Float = defaultLoMin,
        hiOwnerThreshold: Float = defaultHiOwnerThreshold,
        strangerValleyThreshold: Float = defaultStrangerValleyThreshold,
        strangerValleyScale: Float = defaultStrangerValleyScale,
        strangerValleyMin: Float = defaultStrangerValleyMin,
        separationMargin: Float = defaultSeparationMargin,
        wholeThreshold: Float = defaultWholeThreshold,
        switchPenalty: Float = defaultSwitchPenalty,
        pauseGapSeconds: Double = defaultPauseGapSeconds,
        tdtStretchedSpanSeconds: Double = defaultTDTStretchedSpanSeconds,
        pausePenaltyScale: Float = defaultPausePenaltyScale,
        minWordDurationSeconds: Double = defaultMinWordDurationSeconds,
        maxWordDurationSeconds: Double = defaultMaxWordDurationSeconds
    ) {
        self.stepSeconds = stepSeconds
        self.tdtOnsetCapSeconds = tdtOnsetCapSeconds
        self.loThreshold = loThreshold
        self.loScale = loScale
        self.loMin = loMin
        self.hiOwnerThreshold = hiOwnerThreshold
        self.strangerValleyThreshold = strangerValleyThreshold
        self.strangerValleyScale = strangerValleyScale
        self.strangerValleyMin = strangerValleyMin
        self.separationMargin = separationMargin
        self.wholeThreshold = wholeThreshold
        self.switchPenalty = switchPenalty
        self.pauseGapSeconds = pauseGapSeconds
        self.tdtStretchedSpanSeconds = tdtStretchedSpanSeconds
        self.pausePenaltyScale = pausePenaltyScale
        self.minWordDurationSeconds = minWordDurationSeconds
        self.maxWordDurationSeconds = maxWordDurationSeconds
    }
}

/// Outcome of pure per-word Voice Lock filtering.
/// `passThrough` guarantees byte-identical raw output.
public enum VoiceLockWordFilterResult: Sendable, Equatable {
    case passThrough(VoiceLockKeepReason)
    case suppressAll(score: Float)
    case keepSubset(keptIndices: [Int])
    /// The voice could not be compared at all, so nothing may be written. That
    /// is a fault and not somebody else talking, so the person is told.
    case unavailable
}

/// Why an active teaching sample was not added to a Voice Lock profile.
public enum VoiceLockEnrollmentRejection: String, Error, Codable, Sendable, Equatable {
    case tooShort
    case tooQuiet
    case tooNoisy
    case anotherVoice
    case notAWhisper
}

/// Optional extra speaking mode taught on top of the primary spoken anchor.
public enum VoiceLockExtraMark: String, Codable, Sendable, Equatable {
    /// Whispered speech (`slot: .whispered`, `kind: .whispered`, handicap `0.15`).
    case whispered
    /// A second spoken language (`slot: .altStyle`, `kind: .spoken`, handicap `0.0`).
    case otherLanguage

    public var slot: VoiceLockPrototypeSlot {
        switch self {
        case .whispered: .whispered
        case .otherLanguage: .altStyle
        }
    }

    public var kind: VoiceLockPrototypeKind {
        switch self {
        case .whispered: .whispered
        case .otherLanguage: .spoken
        }
    }

    public var handicap: Float {
        switch self {
        case .whispered: VoiceLockGate.defaultWhisperedHandicap
        case .otherLanguage: 0.0
        }
    }

    /// Required seconds for active setup of this additional mark.
    /// Measured for whispered setup: 12 s gives full gain (5 s yields only half as much).
    public var requiredSeconds: Double {
        switch self {
        case .whispered: VoiceLockGate.defaultRequiredWhisperedMarkSeconds
        case .otherLanguage: VoiceLockGate.defaultRequiredAdditionalMarkSeconds
        }
    }
}

/// In-progress accumulation of an optional extra mark (whispered or second
/// language) before it reaches `requiredSeconds` and is committed onto a
/// ready `VoiceLockProfile`.
public struct VoiceLockPendingMark: Sendable, Equatable {
    public let mode: VoiceLockExtraMark
    public var embedding: [Float]
    public var enrolledSeconds: Double
    public var weightedRMSDBFS: Double
    public var sampleCount: Int

    public init(
        mode: VoiceLockExtraMark,
        embedding: [Float],
        enrolledSeconds: Double,
        weightedRMSDBFS: Double,
        sampleCount: Int
    ) {
        self.mode = mode
        self.embedding = embedding
        self.enrolledSeconds = enrolledSeconds
        self.weightedRMSDBFS = weightedRMSDBFS
        self.sampleCount = sampleCount
    }

    public var averageRMSDBFS: Double {
        enrolledSeconds > 0 ? weightedRMSDBFS / enrolledSeconds : -36.0
    }

    public func isReady(requiredSeconds: Double = VoiceLockGate.defaultRequiredAdditionalMarkSeconds) -> Bool {
        enrolledSeconds.isFinite
            && enrolledSeconds >= requiredSeconds
            && embedding.count == VoiceLockGate.embeddingDimension
            && embedding.allSatisfy(\.isFinite)
    }
}

/// How much sound of a lesson is judged at once. A piece with too little voice
/// in it, because the person took a breath between two lines, is not thrown
/// away: it is judged again together with the next second.
public struct VoiceLockLessonPiece: Sendable, Equatable {
    /// One line to read.
    public static let line = 3.5
    private static let more = 1.0
    /// Whoever says so little in so much time has stopped reading.
    private static let longest = 10.5

    /// Judged once this much sound is there.
    public private(set) var seconds = Self.line

    public init() {}

    /// Too little voice. Whether its sound stays for the next judgement.
    public mutating func isKeptWithTooLittleVoice() -> Bool {
        guard seconds + Self.more <= Self.longest else {
            beginAnew()
            return false
        }
        seconds += Self.more
        return true
    }

    /// It was judged, or cleared.
    public mutating func beginAnew() { self = Self() }
}

/// Pure, deterministic policy for on-device Voice Lock.
///
/// Raw microphone audio is never modified before recognition. Once 12 seconds
/// of clean solo speech have been learned on the active microphone, emitted
/// takes are gated only when speaker similarity falls below threshold and
/// none of the fail-open safety gates apply (short take, near-zero level,
/// whispered speech, microphone switch, or unavailable similarity).
public struct VoiceLockGate: Sendable, Equatable {
    public static let embeddingDimension = 256
    public static let maxPrototypes = 4
    /// Likeness subtracted from both short and long similarity of a whispered
    /// mark so whispering strangers stay rejected while owner whispers pass.
    public static let defaultWhisperedHandicap: Float = 0.15
    /// Target duration (~10 s) for teaching an optional second-language mark.
    public static let defaultRequiredAdditionalMarkSeconds: Double = 10.0
    /// Measured required duration for teaching a whispered mark at setup (12 s;
    /// at 5 s the Lock gains only half as much).
    public static let defaultRequiredWhisperedMarkSeconds: Double = 12.0
    /// Minimum active RMS (dBFS) accepted during whisper teaching (14 dB below
    /// spoken enrollment, still 16 dB above the -78 dBFS digital floor).
    public static let defaultMinWhisperEnrollmentRMSDBFS: Double = -62.0
    /// Measured same-person floor comparing a whispered chunk against the spoken
    /// anchor (`Slot 0`). This is a check against a mix-up, not a lock on the
    /// door: in a quiet room it refuses 1.9% of owners and lets in 4.2% of
    /// others of the same sex; in a noisy room it refuses 17%, so setup asks
    /// the person to whisper closer and in a quiet place.
    public static let defaultMinWhisperAnchorConsistency: Float = 0.30
    /// How far under the loudness of the spoken mark the voice band of a whisper
    /// lies at least. Real whispers of 20 people lie 24 to 42 dB under it (5 to
    /// 95 of 100 pieces), those at a MacBook 29 to 31, their speech -3 to 9.
    public static let defaultWhisperUnderSpokenDB = 15.0
    /// The most voice a whisper may have, against the person's own speech.
    public static let defaultWhisperShareOfSpokenVoicing = 0.3
    /// And for everybody. Whispers in the hum of a MacBook reach 45.
    public static let defaultWhisperVoicingWall = 60.0
    /// With less than this nothing is whispered, or too far from the microphone.
    public static let defaultMinWhisperBreathRiseDB = 4.0
    /// From the second try on a piece with less of a pitch than this is a whisper, too.
    public static let defaultMostPitchOfAWhisper = WhenToLook.defaultMinVoicing
    /// High-pass cutoff (4th-order Butterworth) used before pitch detection in
    /// `isWhisperAudio(samples:sampleRate:)` so room/mains hum below 200 Hz does
    /// not masquerade as vocal-fold pitch.
    public static let defaultWhisperHighPassHz: Double = 300.0
    /// From the second try on. An empty room can come near this, but what is taken for a
    /// whisper still has to be the person's voice.
    public static let defaultMinSecondTryBreathRiseDB = 3.0
    public static let defaultMinSecondTryRMSDBFS: Double = -70.0
    /// The likeness to the spoken mark from the second try on. A soft whisper beside a fan
    /// is less like it than one in silence, a room without anybody far less.
    public static let defaultMinSecondTryAnchorConsistency: Float = 0.20
    /// Same-person floor comparing a second-language spoken chunk against the
    /// primary spoken anchor (matches explicit user-confirmed voiced floor).
    public static let defaultMinOtherLanguageAnchorConsistency: Float = defaultMinAnchorManualConsistency
    public static let defaultTheta: Float = 0.20
    public static let defaultRequiredEnrolledSeconds: Double = 12.0
    public static let defaultMinVoicedSeconds: Double = 0.45
    public static let defaultQuietFloorDBFS: Double = -78.0
    public static let defaultWhisperVoicingCeiling: Double = 0.85
    public static let defaultWhisperFlatnessFloor: Double = 0.22
    public static let defaultMinEnrollmentVoicedSeconds: Double = 1.5
    public static let defaultMinEnrollmentRMSDBFS: Double = -48.0
    public static let defaultMaxEnrollmentSpectralFlatness: Double = 0.25
    public static let defaultMinEnrollmentConsistency: Float = 0.40
    public static let defaultMinAdaptationVoicedSeconds: Double = 2.0
    public static let defaultMaxAdaptationSpectralFlatness: Double = 0.25
    public static let defaultMinAdaptationAutoRMSDBFS: Double = -44.0
    public static let defaultMinAdaptationManualRMSDBFS: Double = -52.0
    public static let defaultMinSplitHalfConsistency: Float = 0.65
    public static let defaultMinStepSelfP10: Float = 0.45
    public static let defaultMinAnchorAutoConsistency: Float = 0.48
    public static let defaultMinAnchorManualConsistency: Float = 0.35
    public static let defaultQuietSlotRMSCeilingDBFS: Double = -30.0
    public static let defaultNoisySlotSNRCeilingDB: Double = 12.0
    public static let defaultMaxRedundancySimilarity: Float = 0.85

    public let theta: Float
    public let requiredEnrolledSeconds: Double
    public let minVoicedSeconds: Double
    public let quietFloorDBFS: Double
    public let whisperVoicingCeiling: Double
    public let whisperFlatnessFloor: Double
    public let minEnrollmentVoicedSeconds: Double
    public let minEnrollmentRMSDBFS: Double
    public let maxEnrollmentSpectralFlatness: Double
    public let minEnrollmentConsistency: Float

    public init(
        theta: Float = defaultTheta,
        requiredEnrolledSeconds: Double = defaultRequiredEnrolledSeconds,
        minVoicedSeconds: Double = defaultMinVoicedSeconds,
        quietFloorDBFS: Double = defaultQuietFloorDBFS,
        whisperVoicingCeiling: Double = defaultWhisperVoicingCeiling,
        whisperFlatnessFloor: Double = defaultWhisperFlatnessFloor,
        minEnrollmentVoicedSeconds: Double = defaultMinEnrollmentVoicedSeconds,
        minEnrollmentRMSDBFS: Double = defaultMinEnrollmentRMSDBFS,
        maxEnrollmentSpectralFlatness: Double = defaultMaxEnrollmentSpectralFlatness,
        minEnrollmentConsistency: Float = defaultMinEnrollmentConsistency
    ) {
        self.theta = theta
        self.requiredEnrolledSeconds = requiredEnrolledSeconds
        self.minVoicedSeconds = minVoicedSeconds
        self.quietFloorDBFS = quietFloorDBFS
        self.whisperVoicingCeiling = whisperVoicingCeiling
        self.whisperFlatnessFloor = whisperFlatnessFloor
        self.minEnrollmentVoicedSeconds = minEnrollmentVoicedSeconds
        self.minEnrollmentRMSDBFS = minEnrollmentRMSDBFS
        self.maxEnrollmentSpectralFlatness = maxEnrollmentSpectralFlatness
        self.minEnrollmentConsistency = minEnrollmentConsistency
    }

    /// True when active-frame audio statistics match whispered speech
    /// (low periodic voicing and elevated mid/high spectral flatness).
    public func isWhisperAudio(stats: VoiceLockAudioStats) -> Bool {
        stats.voicingRatio.isFinite
            && stats.spectralFlatness.isFinite
            && stats.voicingRatio < whisperVoicingCeiling
            && stats.spectralFlatness > whisperFlatnessFloor
    }

    /// True when raw audio sounds like a whisper, even behind low-frequency room hum.
    ///
    /// Uses `whisperSigns` to require the 1.5–6 kHz breath band to rise at least
    /// `defaultMinWhisperBreathRiseDB` (4 dB) over the take's quietest tenth, then
    /// checks `WhenToLook.voicing` after a 4th-order Butterworth high-pass at
    /// `defaultWhisperHighPassHz` (300 Hz). Mirrors `VoiceLockGate::is_whisper_samples`.
    public static func isWhisperAudio(samples: [Float], sampleRate: Int = 16_000) -> Bool {
        let signs = whisperSigns(samples: samples, sampleRate: sampleRate)
        guard signs.breathRiseDB.isFinite, signs.breathRiseDB >= defaultMinWhisperBreathRiseDB else {
            return false
        }
        guard let pitch = WhenToLook.voicing(
            samples: samples, sampleRate: sampleRate, cutBelowHz: defaultWhisperHighPassHz
        ), pitch.isFinite else {
            return false
        }
        return pitch < defaultMostPitchOfAWhisper
    }

    /// Subtracts `handicap` from a raw cosine similarity and clamps to `[-1, 1]`.
    /// A zero handicap returns `rawSimilarity` bit-identically.
    public static func handicappedSimilarity(_ rawSimilarity: Float, handicap: Float) -> Float {
        if handicap == 0 { return rawSimilarity }
        return min(1.0, max(-1.0, rawSimilarity - handicap))
    }

    /// Best handicapped similarity and winning mark index across `prototypes`.
    /// Lower index breaks ties so Slot 0 (`anchorClean`) wins on equality.
    public static func bestSimilarity(
        embedding: [Float],
        against prototypes: [VoiceLockPrototype]
    ) -> (similarity: Float, bestIndex: Int)? {
        guard embedding.count == embeddingDimension,
              let normEmb = SpeakerClustering.l2Normalize(embedding),
              !prototypes.isEmpty else {
            return nil
        }
        var bestSim: Float = -.infinity
        var bestIdx: Int?
        for (idx, proto) in prototypes.enumerated() where proto.isValid {
            guard let normProto = SpeakerClustering.l2Normalize(proto.embedding) else { continue }
            let raw = SpeakerClustering.cosineSimilarity(normEmb, normProto)
            let score = handicappedSimilarity(raw, handicap: proto.handicap)
            if bestIdx == nil || score > bestSim {
                bestSim = score
                bestIdx = idx
            }
        }
        guard let bestIdx, bestSim.isFinite else { return nil }
        return (similarity: bestSim, bestIndex: bestIdx)
    }

    /// Per 80 ms step, picks the mark whose sum `simShort + simLong` (after
    /// subtracting its handicap from both) is largest, and returns BOTH numbers
    /// from that winning mark. Mirrors `ore_speaker_build_fddt_marks` bit-for-bit.
    public static func selectStepMarks(
        shortSimilarities: [Float],
        longSimilarities: [Float],
        handicaps: [Float]
    ) -> (simShort: Float, simLong: Float, bestIndex: Int)? {
        let count = shortSimilarities.count
        guard count > 0, longSimilarities.count == count, handicaps.count == count else {
            return nil
        }
        var bestShort: Float = 0
        var bestLong: Float = 0
        var bestSum: Float = -.infinity
        var bestIdx = 0
        for k in 0..<count {
            let h = handicaps[k]
            guard shortSimilarities[k].isFinite, longSimilarities[k].isFinite, h.isFinite, h >= 0 else {
                return nil
            }
            let s = handicappedSimilarity(shortSimilarities[k], handicap: h)
            let l = handicappedSimilarity(longSimilarities[k], handicap: h)
            let sum = s + l
            if k == 0 || sum > bestSum {
                bestSum = sum
                bestShort = s
                bestLong = l
                bestIdx = k
            }
        }
        return (simShort: bestShort, simLong: bestLong, bestIndex: bestIdx)
    }

    /// Selects the mark nearest (after handicap) to the loud-half embedding
    /// for the whole-take voice print.
    public static func selectWholeTakeMark(
        loudHalfEmbedding: [Float],
        against prototypes: [VoiceLockPrototype]
    ) -> Int? {
        bestSimilarity(embedding: loudHalfEmbedding, against: prototypes)?.bestIndex
    }

    /// Whether a piece of a lesson is whispered, judged against the same
    /// person's ordinary speech at the same microphone.
    ///
    /// Counted on pieces of 3.5 s: 176 of 180 real whispers of 20 people pass
    /// and all 7 at a MacBook; of their ordinary speech 0 of 148, made 12 dB
    /// softer 2 of 95, silent lips 0 of 5.
    public func isWhispered(_ signs: VoiceLockWhisperSigns, besides spoken: VoiceLockProfile) -> Bool {
        guard signs.voiceBandDBFS.isFinite, signs.voicingRatio.isFinite,
              let anchor = spoken.mark(in: .anchorClean) ?? spoken.effectivePrototypes.first,
              anchor.rmsDBFS - signs.voiceBandDBFS >= Self.defaultWhisperUnderSpokenDB else {
            return false
        }
        let own = spoken.spokenVoicingRatio.map { $0 * Self.defaultWhisperShareOfSpokenVoicing }
        return signs.voicingRatio < min(Self.defaultWhisperVoicingWall, own ?? .infinity)
    }

    /// Whether a piece has no pitch and isn't louder than the person's taught voice. The room's
    /// hum, a fan and music count as voice in the two signs of `isWhispered`, and how much voice
    /// the person has changes from day to day, as does a microphone that is turned down. Speech
    /// keeps its pitch through all of that. Being softer alone would let ordinary speech in.
    func hasNoPitch(_ signs: VoiceLockWhisperSigns, besides spoken: VoiceLockProfile) -> Bool {
        guard let pitch = signs.pitch, pitch.isFinite, signs.voiceBandDBFS.isFinite,
              let anchor = spoken.mark(in: .anchorClean) ?? spoken.effectivePrototypes.first else {
            return false
        }
        return pitch < Self.defaultMostPitchOfAWhisper && signs.voiceBandDBFS <= anchor.rmsDBFS
    }

    /// Diagnoses why a sample cannot be added to an optional extra mark
    /// (`.whispered` or `.otherLanguage`), or returns `nil` when acceptable.
    /// `signs` are needed for a whisper only: without them nothing is one.
    /// `again`: a whisper of this lesson was refused before. The person has been told how
    /// to whisper by then, so what comes is the best there is, and only a voice with a pitch,
    /// an empty room or somebody else still counts for nothing.
    public func diagnoseExtraMarkCandidate(
        mode: VoiceLockExtraMark,
        stats: VoiceLockAudioStats,
        signs: VoiceLockWhisperSigns?,
        anchorProfile: VoiceLockProfile,
        again: Bool = false
    ) -> VoiceLockEnrollmentRejection? {
        switch mode {
        case .otherLanguage:
            return diagnoseEnrollmentCandidate(stats: stats)
        case .whispered:
            guard stats.voicedSeconds.isFinite, stats.voicedSeconds >= minEnrollmentVoicedSeconds else {
                return .tooShort
            }
            guard stats.rmsDBFS.isFinite, stats.rmsDBFS >= (
                again ? Self.defaultMinSecondTryRMSDBFS : Self.defaultMinWhisperEnrollmentRMSDBFS
            ) else {
                return .tooQuiet
            }
            guard let signs else { return .notAWhisper }
            guard signs.breathRiseDB >= (
                again ? Self.defaultMinSecondTryBreathRiseDB : Self.defaultMinWhisperBreathRiseDB
            ) else {
                return .tooQuiet
            }
            if isWhispered(signs, besides: anchorProfile) { return nil }
            return again && hasNoPitch(signs, besides: anchorProfile) ? nil : .notAWhisper
        }
    }

    /// Accumulates one chunk toward an optional extra mark (`.whispered` or
    /// `.otherLanguage`) on top of an already-ready spoken `anchorProfile`.
    /// Once `requiredSeconds` (12 s for `.whispered`, 10 s for `.otherLanguage`)
    /// is reached, returns the updated profile with the new mark installed;
    /// otherwise `completedProfile` is `nil` and `anchorProfile` remains untouched.
    /// `again`: a whisper of this lesson was refused before.
    public func enrollExtraMarkChecked(
        mode: VoiceLockExtraMark,
        anchorProfile: VoiceLockProfile,
        pending: VoiceLockPendingMark?,
        embedding: [Float],
        stats: VoiceLockAudioStats,
        signs: VoiceLockWhisperSigns?,
        again: Bool = false,
        requiredSeconds: Double? = nil,
        now: Date = Date()
    ) -> Result<(pending: VoiceLockPendingMark, completedProfile: VoiceLockProfile?), VoiceLockEnrollmentRejection> {
        let targetSeconds = requiredSeconds ?? mode.requiredSeconds
        guard anchorProfile.isReady(requiredSeconds: requiredEnrolledSeconds),
              let anchorRaw = anchorProfile.anchorEmbedding,
              let normAnchor = SpeakerClustering.l2Normalize(anchorRaw) else {
            return .failure(.tooShort)
        }
        if let reason = diagnoseExtraMarkCandidate(
            mode: mode, stats: stats, signs: signs, anchorProfile: anchorProfile, again: again
        ) {
            return .failure(reason)
        }
        guard embedding.count == Self.embeddingDimension else {
            return .failure(.tooShort)
        }
        guard let normalized = SpeakerClustering.l2Normalize(embedding) else {
            return .failure(.tooQuiet)
        }

        let anchorFloor: Float = switch mode {
        case .whispered:
            again ? Self.defaultMinSecondTryAnchorConsistency : Self.defaultMinWhisperAnchorConsistency
        case .otherLanguage: Self.defaultMinOtherLanguageAnchorConsistency
        }
        let anchorSim = SpeakerClustering.cosineSimilarity(normAnchor, normalized)
        guard anchorSim.isFinite, anchorSim >= anchorFloor else {
            return .failure(.anotherVoice)
        }

        let updatedPending: VoiceLockPendingMark
        if let existing = pending,
           existing.mode == mode,
           existing.embedding.count == Self.embeddingDimension,
           existing.embedding.allSatisfy(\.isFinite) {
            let selfSim = SpeakerClustering.cosineSimilarity(existing.embedding, normalized)
            guard selfSim.isFinite, selfSim >= minEnrollmentConsistency else {
                return .failure(.anotherVoice)
            }
            let prevWeight = Float(max(0.1, existing.enrolledSeconds))
            let newWeight = Float(max(0.1, stats.voicedSeconds))
            let totalWeight = prevWeight + newWeight
            var blended = [Float](repeating: 0, count: Self.embeddingDimension)
            for i in 0..<Self.embeddingDimension {
                blended[i] = (existing.embedding[i] * prevWeight + normalized[i] * newWeight) / totalWeight
            }
            guard let updatedEmbedding = SpeakerClustering.l2Normalize(blended) else {
                return .failure(.tooQuiet)
            }
            let blendedAnchorSim = SpeakerClustering.cosineSimilarity(normAnchor, updatedEmbedding)
            guard blendedAnchorSim.isFinite, blendedAnchorSim >= anchorFloor else {
                return .failure(.anotherVoice)
            }
            updatedPending = VoiceLockPendingMark(
                mode: mode,
                embedding: updatedEmbedding,
                enrolledSeconds: existing.enrolledSeconds + stats.voicedSeconds,
                weightedRMSDBFS: existing.weightedRMSDBFS + stats.rmsDBFS * stats.voicedSeconds,
                sampleCount: existing.sampleCount + 1
            )
        } else {
            updatedPending = VoiceLockPendingMark(
                mode: mode,
                embedding: normalized,
                enrolledSeconds: stats.voicedSeconds,
                weightedRMSDBFS: stats.rmsDBFS * stats.voicedSeconds,
                sampleCount: 1
            )
        }

        guard updatedPending.isReady(requiredSeconds: targetSeconds) else {
            return .success((pending: updatedPending, completedProfile: nil))
        }

        let mark = VoiceLockPrototype(
            slot: mode.slot,
            embedding: updatedPending.embedding,
            voicedSeconds: updatedPending.enrolledSeconds,
            rmsDBFS: updatedPending.averageRMSDBFS,
            snrDB: nil,
            immutable: false,
            updatedAt: now,
            kind: mode.kind,
            handicap: mode.handicap
        )
        let updatedProfile = anchorProfile.withMark(mark, now: now)
        return .success((pending: updatedPending, completedProfile: updatedProfile))
    }

    /// Diagnoses why a sample cannot be added to a Voice Lock profile during
    /// active teaching, or returns `nil` when clean enough to embed.
    public func diagnoseEnrollmentCandidate(stats: VoiceLockAudioStats) -> VoiceLockEnrollmentRejection? {
        guard stats.voicedSeconds.isFinite, stats.voicedSeconds >= minEnrollmentVoicedSeconds else {
            return .tooShort
        }
        guard stats.rmsDBFS.isFinite, stats.rmsDBFS >= minEnrollmentRMSDBFS else {
            return .tooQuiet
        }
        guard stats.spectralFlatness.isFinite,
              stats.spectralFlatness <= maxEnrollmentSpectralFlatness,
              !isWhisperAudio(stats: stats) else {
            return .tooNoisy
        }
        return nil
    }

    /// True when a take is long enough, loud enough, and non-whisper/non-noise
    /// to contribute to enrollment (accepts bright and headset-mic voices).
    public func isCleanEnrollmentCandidate(stats: VoiceLockAudioStats) -> Bool {
        diagnoseEnrollmentCandidate(stats: stats) == nil
    }

    /// Like `diagnoseEnrollmentCandidate(stats:)`, also rejecting whispers masked by
    /// low-frequency room hum using `Self.isWhisperAudio(samples:sampleRate:)`.
    public func diagnoseEnrollmentCandidate(
        stats: VoiceLockAudioStats,
        samples: [Float],
        sampleRate: Int = 16_000
    ) -> VoiceLockEnrollmentRejection? {
        if let reason = diagnoseEnrollmentCandidate(stats: stats) {
            return reason
        }
        if Self.isWhisperAudio(samples: samples, sampleRate: sampleRate) {
            return .tooNoisy
        }
        return nil
    }

    /// Sample-aware variant of `isCleanEnrollmentCandidate(stats:)`.
    public func isCleanEnrollmentCandidate(
        stats: VoiceLockAudioStats,
        samples: [Float],
        sampleRate: Int = 16_000
    ) -> Bool {
        diagnoseEnrollmentCandidate(stats: stats, samples: samples, sampleRate: sampleRate) == nil
    }

    /// Like `enroll(...)`, returning the concrete rejection reason for active teaching.
    public func enrollChecked(
        profile: VoiceLockProfile?,
        embedding: [Float],
        stats: VoiceLockAudioStats,
        activeDeviceUID: String?,
        now: Date = Date()
    ) -> Result<VoiceLockProfile, VoiceLockEnrollmentRejection> {
        if let reason = diagnoseEnrollmentCandidate(stats: stats) {
            return .failure(reason)
        }
        guard embedding.count == Self.embeddingDimension else {
            return .failure(.tooShort)
        }
        guard let normalized = SpeakerClustering.l2Normalize(embedding) else {
            return .failure(.tooQuiet)
        }

        if let existing = profile,
           existing.embedding.count == Self.embeddingDimension,
           existing.embedding.allSatisfy(\.isFinite),
           existing.enrolledDeviceUID == activeDeviceUID {
            if existing.isReady(requiredSeconds: requiredEnrolledSeconds) {
                return .success(existing)
            }
            let consistency = SpeakerClustering.cosineSimilarity(existing.embedding, normalized)
            guard consistency.isFinite, consistency >= minEnrollmentConsistency else {
                return .failure(.anotherVoice)
            }
            let prevWeight = Float(max(0.1, existing.enrolledSeconds))
            let newWeight = Float(max(0.1, stats.voicedSeconds))
            let totalWeight = prevWeight + newWeight
            var blended = [Float](repeating: 0, count: Self.embeddingDimension)
            for i in 0..<Self.embeddingDimension {
                blended[i] = (existing.embedding[i] * prevWeight + normalized[i] * newWeight) / totalWeight
            }
            guard let updatedEmbedding = SpeakerClustering.l2Normalize(blended) else {
                return .failure(.tooQuiet)
            }
            let newEnrolledSeconds = existing.enrolledSeconds + stats.voicedSeconds
            let prototypes: [VoiceLockPrototype] = newEnrolledSeconds >= requiredEnrolledSeconds
                ? [
                    VoiceLockPrototype(
                        slot: .anchorClean,
                        embedding: updatedEmbedding,
                        voicedSeconds: newEnrolledSeconds,
                        rmsDBFS: stats.rmsDBFS,
                        snrDB: nil,
                        immutable: true,
                        updatedAt: now
                    )
                ]
                : []
            return .success(VoiceLockProfile(
                embedding: updatedEmbedding,
                enrolledSeconds: newEnrolledSeconds,
                sampleCount: existing.sampleCount + 1,
                enrolledDeviceUID: activeDeviceUID,
                updatedAt: now,
                prototypes: prototypes,
                enrollmentSelfLikeness: existing.enrollmentSelfLikeness,
                spokenVoicingRatio: Self.blendedRatio(
                    existing.spokenVoicingRatio, weight: existing.enrolledSeconds, with: stats
                )
            ))
        }

        let prototypes: [VoiceLockPrototype] = stats.voicedSeconds >= requiredEnrolledSeconds
            ? [
                VoiceLockPrototype(
                    slot: .anchorClean,
                    embedding: normalized,
                    voicedSeconds: stats.voicedSeconds,
                    rmsDBFS: stats.rmsDBFS,
                    snrDB: nil,
                    immutable: true,
                    updatedAt: now
                )
            ]
            : []
        return .success(VoiceLockProfile(
            embedding: normalized,
            enrolledSeconds: stats.voicedSeconds,
            sampleCount: 1,
            enrolledDeviceUID: activeDeviceUID,
            updatedAt: now,
            prototypes: prototypes,
            spokenVoicingRatio: stats.voicingRatio
        ))
    }

    /// The geometric middle of the lesson so far and one more piece. A lesson
    /// that began before the ratio was kept stays without one.
    private static func blendedRatio(
        _ known: Double?, weight: Double, with stats: VoiceLockAudioStats
    ) -> Double? {
        guard let known, stats.voicingRatio.isFinite, stats.voicingRatio > 0 else { return known }
        let before = max(0.1, weight)
        let new = max(0.1, stats.voicedSeconds)
        return exp((log(known) * before + log(stats.voicingRatio) * new) / (before + new))
    }

    /// Linearly interpolated percentile `q` in `[0, 1]` over finite `Float` values.
    /// Mirrors `ramble_core::voice_lock::percentile_f32` bit-for-bit.
    public static func percentile(_ values: [Float], q: Double) -> Float? {
        guard !values.isEmpty, q.isFinite, values.allSatisfy(\.isFinite) else { return nil }
        let sorted = values.sorted()
        let clampedQ = min(1.0, max(0.0, q))
        let pos = clampedQ * Double(sorted.count - 1)
        let lo = Int(floor(pos))
        let hi = min(sorted.count - 1, lo + 1)
        let frac = Float(pos - Double(lo))
        return sorted[lo] + frac * (sorted[hi] - sorted[lo])
    }

    /// Evaluates the deterministic 5-rule Split-Half Anti-Poisoning Gate and, if
    /// admitted, inserts or updates the matching non-anchor acoustic regime
    /// prototype while keeping Slot 0 (`anchorClean`) strictly immutable.
    /// Mirrors `ramble_core::voice_lock::VoiceLockGate::admit_prototype`.
    public func admitPrototype(
        profile: VoiceLockProfile?,
        candidate: VoiceLockAdaptationCandidate,
        activeDeviceUID: String?,
        now: Date = Date()
    ) -> Result<VoiceLockAdaptationOutcome, VoiceLockAdaptationRejection> {
        guard let profile, profile.isReady(requiredSeconds: requiredEnrolledSeconds) else {
            return .failure(.profileNotReady)
        }
        guard activeDeviceUID == profile.enrolledDeviceUID else {
            return .failure(.microphoneChanged)
        }
        guard let anchorRaw = profile.anchorEmbedding,
              let normAnchor = SpeakerClustering.l2Normalize(anchorRaw) else {
            return .failure(.profileNotReady)
        }

        // Rule 1: Acoustic hygiene.
        let stats = candidate.stats
        guard stats.voicedSeconds.isFinite,
              stats.voicedSeconds >= Self.defaultMinAdaptationVoicedSeconds else {
            return .failure(.tooShort)
        }
        let minRMS: Double = candidate.trigger == .manualUserConfirmed
            ? Self.defaultMinAdaptationManualRMSDBFS
            : Self.defaultMinAdaptationAutoRMSDBFS
        guard stats.rmsDBFS.isFinite, stats.rmsDBFS >= minRMS else {
            return .failure(.tooQuiet)
        }
        guard stats.spectralFlatness.isFinite,
              stats.spectralFlatness <= Self.defaultMaxAdaptationSpectralFlatness else {
            return .failure(.tooNoisy)
        }
        guard candidate.embedding.count == Self.embeddingDimension,
              candidate.firstHalfEmbedding.count == Self.embeddingDimension,
              candidate.secondHalfEmbedding.count == Self.embeddingDimension else {
            return .failure(.tooShort)
        }
        guard let normCand = SpeakerClustering.l2Normalize(candidate.embedding),
              let normFirst = SpeakerClustering.l2Normalize(candidate.firstHalfEmbedding),
              let normSecond = SpeakerClustering.l2Normalize(candidate.secondHalfEmbedding) else {
            return .failure(.tooQuiet)
        }

        // Rule 2: Split-half self-consistency (blocks owner+bystander mixed clips).
        let splitHalfSim = SpeakerClustering.cosineSimilarity(normFirst, normSecond)
        guard splitHalfSim.isFinite, splitHalfSim >= Self.defaultMinSplitHalfConsistency else {
            return .failure(.inconsistentSplitHalf)
        }

        // Rule 3: Dense 80 ms floor vs self (p10 >= 0.45 blocks mid-clip bystander bursts).
        guard let stepSelfP10 = Self.percentile(candidate.stepSelfSimilarities, q: 0.10),
              stepSelfP10.isFinite,
              stepSelfP10 >= Self.defaultMinStepSelfP10 else {
            return .failure(.midClipIntrusion)
        }

        // Rule 4: Immutable clean anchor consistency (Slot 0 never drifts).
        let anchorSim = SpeakerClustering.cosineSimilarity(normCand, normAnchor)
        let minAnchor: Float = candidate.trigger == .manualUserConfirmed
            ? Self.defaultMinAnchorManualConsistency
            : Self.defaultMinAnchorAutoConsistency
        guard anchorSim.isFinite, anchorSim >= minAnchor else {
            return .failure(.anchorMismatch)
        }

        // Rule 5: Acoustic regime slot routing + diversity admission.
        let targetSlot: VoiceLockPrototypeSlot
        if stats.rmsDBFS < Self.defaultQuietSlotRMSCeilingDBFS {
            targetSlot = .quietClose
        } else if let snr = candidate.snrDB, snr.isFinite, snr < Self.defaultNoisySlotSNRCeilingDB {
            targetSlot = .noisyRoom
        } else {
            targetSlot = .altStyle
        }

        // Preserve immutable Slot 0 (`anchorClean`) at index 0, upgrading legacy v1 cleanly.
        var protos = profile.effectivePrototypes
        if let pos = protos.firstIndex(where: { $0.slot == .anchorClean }) {
            if pos != 0 {
                let anchor = protos.remove(at: pos)
                protos.insert(anchor, at: 0)
            }
            protos[0].immutable = true
            protos[0].embedding = normAnchor
        } else {
            protos.insert(
                VoiceLockPrototype(
                    slot: .anchorClean,
                    embedding: normAnchor,
                    voicedSeconds: profile.enrolledSeconds,
                    rmsDBFS: -24.0,
                    snrDB: nil,
                    immutable: true,
                    updatedAt: profile.updatedAt
                ),
                at: 0
            )
            if protos.count > Self.maxPrototypes {
                protos = Array(protos.prefix(Self.maxPrototypes))
            }
        }

        let maxExistingSim = protos.reduce(-Float.infinity) { best, proto in
            max(best, SpeakerClustering.cosineSimilarity(normCand, proto.embedding))
        }

        let existingIdx = protos.firstIndex(where: { $0.slot == targetSlot && !$0.immutable })
        if existingIdx != nil, maxExistingSim >= Self.defaultMaxRedundancySimilarity {
            return .failure(.redundantPrototype)
        }

        let entry = VoiceLockPrototype(
            slot: targetSlot,
            embedding: normCand,
            voicedSeconds: stats.voicedSeconds,
            rmsDBFS: stats.rmsDBFS,
            snrDB: candidate.snrDB.flatMap { $0.isFinite ? $0 : nil },
            immutable: false,
            updatedAt: now
        )

        let replacedExisting: Bool
        if let idx = existingIdx {
            protos[idx] = entry
            replacedExisting = true
        } else {
            if protos.count >= Self.maxPrototypes {
                protos = Array(protos.prefix(Self.maxPrototypes - 1))
            }
            protos.append(entry)
            replacedExisting = false
        }

        // Recompute L2-normalized centroid for global FiLM and v1 fallback.
        var sum = [Float](repeating: 0, count: Self.embeddingDimension)
        for proto in protos {
            for i in 0..<Self.embeddingDimension {
                sum[i] += proto.embedding[i]
            }
        }
        let centroid = SpeakerClustering.l2Normalize(sum) ?? normAnchor

        let updatedProfile = VoiceLockProfile(
            embedding: centroid,
            enrolledSeconds: profile.enrolledSeconds,
            sampleCount: profile.sampleCount + 1,
            enrolledDeviceUID: profile.enrolledDeviceUID,
            updatedAt: now,
            prototypes: protos,
            enrollmentSelfLikeness: profile.enrollmentSelfLikeness,
            spokenVoicingRatio: profile.spokenVoicingRatio
        )

        return .success(VoiceLockAdaptationOutcome(
            profile: updatedProfile,
            slot: targetSlot,
            replacedExisting: replacedExisting,
            splitHalfSimilarity: splitHalfSim,
            stepSelfP10: stepSelfP10,
            anchorSimilarity: anchorSim,
            maxExistingSimilarity: maxExistingSim
        ))
    }

    /// Updates or starts the rolling L2-normalized voiceprint from a clean solo
    /// take. Returns `nil` when the take is unsuitable, the embedding is
    /// malformed, or the utterance fails pairwise consistency against an
    /// in-progress profile on the same microphone (`< minEnrollmentConsistency`).
    /// Switching microphones starts clean re-adaptation on the new device while
    /// keeping gating fail-open until `requiredEnrolledSeconds`.
    public func enroll(
        profile: VoiceLockProfile?,
        embedding: [Float],
        stats: VoiceLockAudioStats,
        activeDeviceUID: String?,
        now: Date = Date()
    ) -> VoiceLockProfile? {
        try? enrollChecked(
            profile: profile,
            embedding: embedding,
            stats: stats,
            activeDeviceUID: activeDeviceUID,
            now: now
        ).get()
    }

    /// Fast pre-check for fail-open safety conditions that can be decided
    /// before invoking CoreML speaker inference.
    public func precheckFailOpen(
        stats: VoiceLockAudioStats,
        activeDeviceUID: String?,
        profile: VoiceLockProfile?
    ) -> VoiceLockKeepReason? {
        guard let profile, profile.isReady(requiredSeconds: requiredEnrolledSeconds) else {
            return .profileNotReady
        }
        guard activeDeviceUID == profile.enrolledDeviceUID else {
            return .microphoneChanged
        }
        guard stats.voicedSeconds.isFinite, stats.voicedSeconds >= minVoicedSeconds else {
            return .tooShort
        }
        guard stats.rmsDBFS.isFinite, stats.rmsDBFS >= quietFloorDBFS else {
            return .tooQuiet
        }
        // Intentionally uses legacy stats-only `isWhisperAudio(stats:)` rather than
        // sample-based whisper detection: app callers treat `.passThrough(.whisperProfile)`
        // as fail-closed suppression without running speaker comparison, so widening it
        // to room-hum whispers would silently drop owners' whispers that match their anchor.
        if !profile.hasWhisperedMark, isWhisperAudio(stats: stats) {
            return .whisperProfile
        }
        return nil
    }

    /// Evaluates whether an emitted dictation take belongs to the enrolled user
    /// or should be suppressed as stranger bleed during a pause.
    public func evaluate(
        stats: VoiceLockAudioStats,
        wholeSimilarity: Float?,
        maxSubWindowSimilarity: Float?,
        activeDeviceUID: String?,
        profile: VoiceLockProfile?
    ) -> VoiceLockDecision {
        if let failOpenReason = precheckFailOpen(
            stats: stats,
            activeDeviceUID: activeDeviceUID,
            profile: profile
        ) {
            return .keep(failOpenReason)
        }

        let candidates = [wholeSimilarity, maxSubWindowSimilarity].compactMap { value -> Float? in
            guard let value, value.isFinite else { return nil }
            return value
        }
        guard let score = candidates.max() else {
            return .keep(.similarityUnavailable)
        }
        if score >= theta {
            return .keep(.speakerMatched)
        }
        return .suppressStranger(score: score)
    }

    /// Pure 2-state Viterbi per-word speaker filter over a single-pass dense
    /// speaker similarity curve (80 ms steps, 2.0 s sliding-window CMVN).
    /// Mirrors `ramble_core::voice_lock::VoiceLockGate::viterbi_filter_words`.
    public func viterbiFilterWords(
        enabled: Bool,
        stats: VoiceLockAudioStats,
        activeDeviceUID: String?,
        profile: VoiceLockProfile?,
        words: [VoiceLockTimedWord],
        wholeSimilarity: Float?,
        stepSimilarities: [Float]?,
        config: VoiceLockWordFilterConfig = VoiceLockWordFilterConfig()
    ) -> VoiceLockWordFilterResult {
        guard enabled else {
            return .passThrough(.profileNotReady)
        }
        if let reason = precheckFailOpen(stats: stats, activeDeviceUID: activeDeviceUID, profile: profile) {
            return .passThrough(reason)
        }
        guard let wholeSim = wholeSimilarity, wholeSim.isFinite,
              let curve = stepSimilarities, !curve.isEmpty, curve.allSatisfy(\.isFinite),
              !words.isEmpty,
              config.stepSeconds.isFinite, config.stepSeconds > 0,
              config.tdtOnsetCapSeconds.isFinite, config.tdtOnsetCapSeconds > 0 else {
            return .passThrough(.similarityUnavailable)
        }

        let nSteps = curve.count
        var wordScores: [Float] = []
        wordScores.reserveCapacity(words.count)
        for word in words {
            guard word.startSeconds.isFinite,
                  word.endSeconds.isFinite,
                  word.startSeconds >= 0,
                  word.endSeconds >= word.startSeconds else {
                return .passThrough(.similarityUnavailable)
            }
            let t0 = word.startSeconds
            let t1 = min(word.endSeconds, t0 + config.tdtOnsetCapSeconds)
            let lo = Int(min(Double(nSteps - 1), max(0.0, floor(t0 / config.stepSeconds))))
            let hi = Int(min(Double(nSteps), max(Double(lo + 1), ceil(t1 / config.stepSeconds))))
            var sum = 0.0
            for idx in lo..<hi { sum += Double(curve[idx]) }
            wordScores.append(Float(sum / Double(hi - lo)))
        }

        var maxW: Float = -.infinity
        var minW: Float = .infinity
        for s in wordScores {
            if s > maxW { maxW = s }
            if s < minW { minW = s }
        }
        let bestWhole = max(wholeSim, maxW)

        if bestWhole < config.wholeThreshold {
            return .suppressAll(score: bestWhole)
        }
        let effValley: Float
        if config.strangerValleyScale > 0 {
            let valleyFloor = min(config.strangerValleyMin, config.strangerValleyThreshold)
            effValley = min(config.strangerValleyThreshold, max(valleyFloor, bestWhole * config.strangerValleyScale))
        } else {
            effValley = config.strangerValleyThreshold
        }
        if bestWhole < config.hiOwnerThreshold
            || minW >= effValley
            || (bestWhole - minW) < config.separationMargin {
            return .passThrough(.speakerMatched)
        }

        let n = words.count
        var dp0 = [Double](repeating: 0.0, count: n)
        var dp1 = [Double](repeating: 0.0, count: n)
        var bt0 = [UInt8](repeating: 0, count: n)
        var bt1 = [UInt8](repeating: 1, count: n)

        let effLo: Float
        if config.loScale > 0 {
            let loFloor = min(config.loMin, config.loThreshold)
            effLo = min(config.loThreshold, max(loFloor, bestWhole * config.loScale))
        } else {
            effLo = config.loThreshold
        }
        let loTh = Double(effLo)
        let basePen = Double(config.switchPenalty)
        let pauseScale = Double(config.pausePenaltyScale)

        for i in 0..<n {
            let dur = min(
                config.maxWordDurationSeconds,
                max(config.minWordDurationSeconds, words[i].endSeconds - words[i].startSeconds)
            )
            let e1 = (Double(wordScores[i]) - loTh) * dur
            let e0 = -e1
            if i == 0 {
                dp0[0] = e0
                dp1[0] = e1
                bt0[0] = 0
                bt1[0] = 1
            } else {
                let gap = words[i].startSeconds - words[i - 1].endSeconds
                let prevSpan = words[i - 1].endSeconds - words[i - 1].startSeconds
                let hasPause = gap >= config.pauseGapSeconds || prevSpan >= config.tdtStretchedSpanSeconds
                let pen = basePen * (hasPause ? pauseScale : 1.0)

                let from0To0 = dp0[i - 1]
                let from1To0 = dp1[i - 1] - pen
                if from0To0 >= from1To0 {
                    dp0[i] = from0To0 + e0
                    bt0[i] = 0
                } else {
                    dp0[i] = from1To0 + e0
                    bt0[i] = 1
                }

                let from1To1 = dp1[i - 1]
                let from0To1 = dp0[i - 1] - pen
                if from1To1 >= from0To1 {
                    dp1[i] = from1To1 + e1
                    bt1[i] = 1
                } else {
                    dp1[i] = from0To1 + e1
                    bt1[i] = 0
                }
            }
        }

        var state = [UInt8](repeating: 0, count: n)
        state[n - 1] = dp1[n - 1] >= dp0[n - 1] ? 1 : 0
        if n >= 2 {
            for i in stride(from: n - 2, through: 0, by: -1) {
                state[i] = state[i + 1] == 1 ? bt1[i + 1] : bt0[i + 1]
            }
        }

        var kept: [Int] = []
        kept.reserveCapacity(n)
        for i in 0..<n where state[i] == 1 {
            kept.append(i)
        }
        if kept.isEmpty {
            return .suppressAll(score: bestWhole)
        }
        if kept.count == n {
            return .passThrough(.speakerMatched)
        }
        return .keepSubset(keptIndices: kept)
    }

    /// Pure Swift active-frame audio analyzer matching the verified Phase 1
    /// benchmark: 25 ms frames, 10 ms hop, 95th-percentile active-frame gate,
    /// 512-point Hann FFT voicing ratio (80–450 Hz / 1500–6000 Hz) and spectral
    /// flatness (300–6000 Hz).
    public static func analyzeAudio(samples: [Float], sampleRate: Int = 16_000) -> VoiceLockAudioStats {
        guard sampleRate > 0 else {
            return VoiceLockAudioStats(rmsDBFS: -90.0, voicingRatio: 0.0, spectralFlatness: 1.0, voicedSeconds: 0.0)
        }
        let frameLength = Int(0.025 * Double(sampleRate))
        let hopLength = max(1, Int(0.010 * Double(sampleRate)))
        guard frameLength > 0, samples.count >= frameLength else {
            return VoiceLockAudioStats(rmsDBFS: -90.0, voicingRatio: 0.0, spectralFlatness: 1.0, voicedSeconds: 0.0)
        }

        let frameCount = 1 + (samples.count - frameLength) / hopLength
        var frameMeanSq = [Double](repeating: 0, count: frameCount)
        var frameRMS = [Double](repeating: 0, count: frameCount)
        let invFrameLen = 1.0 / Double(frameLength)

        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for f in 0..<frameCount {
                let start = f * hopLength
                var sumSq = 0.0
                for i in 0..<frameLength {
                    let s = Double(base[start + i])
                    sumSq += s * s
                }
                let meanSq = sumSq * invFrameLen
                frameMeanSq[f] = meanSq
                frameRMS[f] = sqrt(meanSq + 1e-12)
            }
        }

        let peakRMS = percentile95(frameRMS)
        let activeThreshold = max(peakRMS * 0.20, 1e-4)

        var activeIndices: [Int] = []
        activeIndices.reserveCapacity(frameCount)
        for f in 0..<frameCount where frameRMS[f] >= activeThreshold {
            activeIndices.append(f)
        }

        let voicedSeconds = Double(activeIndices.count) * Double(hopLength) / Double(sampleRate)
        let analyzedIndices = activeIndices.count >= 3 ? activeIndices : Array(0..<frameCount)

        var activeSumMeanSq = 0.0
        for idx in analyzedIndices {
            activeSumMeanSq += frameMeanSq[idx]
        }
        let activeRMS = sqrt(activeSumMeanSq / Double(analyzedIndices.count) + 1e-12)
        let rmsDBFS = 20.0 * log10(max(activeRMS, 1e-6))

        // Cap FFT work on multi-minute takes while preserving full coverage.
        let maxFFTFrames = 400
        let fftIndices: [Int]
        if analyzedIndices.count <= maxFFTFrames {
            fftIndices = analyzedIndices
        } else {
            var sampled: [Int] = []
            sampled.reserveCapacity(maxFFTFrames)
            let last = Double(analyzedIndices.count - 1)
            for i in 0..<maxFFTFrames {
                let pos = Int((Double(i) * last / Double(maxFFTFrames - 1)).rounded())
                sampled.append(analyzedIndices[pos])
            }
            fftIndices = sampled
        }

        var fftSize = 512
        while fftSize < frameLength { fftSize <<= 1 }
        let halfBins = fftSize / 2
        let freqStep = Double(sampleRate) / Double(fftSize)

        var lowBins: [Int] = []
        var highBins: [Int] = []
        var flatnessBins: [Int] = []
        for k in 0...halfBins {
            let freq = Double(k) * freqStep
            if freq >= 80.0 && freq <= 450.0 { lowBins.append(k) }
            if freq >= 1500.0 && freq <= 6000.0 { highBins.append(k) }
            if freq >= 300.0 && freq <= 6000.0 { flatnessBins.append(k) }
        }

        // Hann window matching np.hanning(frameLength).
        var window = [Double](repeating: 0, count: frameLength)
        let denom = Double(max(1, frameLength - 1))
        for n in 0..<frameLength {
            window[n] = 0.5 - 0.5 * cos(2.0 * Double.pi * Double(n) / denom)
        }

        let plan = Radix2FFT(size: fftSize)
        var re = [Double](repeating: 0, count: fftSize)
        var im = [Double](repeating: 0, count: fftSize)

        var lowEnergySum = 0.0
        var highEnergySum = 0.0
        var flatnessSum = 0.0

        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for frameIndex in fftIndices {
                let start = frameIndex * hopLength
                for n in 0..<frameLength {
                    re[n] = Double(base[start + n]) * window[n]
                    im[n] = 0.0
                }
                if frameLength < fftSize {
                    for n in frameLength..<fftSize {
                        re[n] = 0.0
                        im[n] = 0.0
                    }
                }
                plan.forward(re: &re, im: &im)

                for k in lowBins {
                    lowEnergySum += re[k] * re[k] + im[k] * im[k] + 1e-12
                }
                for k in highBins {
                    highEnergySum += re[k] * re[k] + im[k] * im[k] + 1e-12
                }
                if !flatnessBins.isEmpty {
                    var logSum = 0.0
                    var arithSum = 0.0
                    for k in flatnessBins {
                        let p = re[k] * re[k] + im[k] * im[k] + 1e-12
                        logSum += log(p)
                        arithSum += p
                    }
                    let invBand = 1.0 / Double(flatnessBins.count)
                    let geomMean = exp(logSum * invBand)
                    let arithMean = arithSum * invBand
                    if arithMean > 0 {
                        flatnessSum += geomMean / arithMean
                    }
                }
            }
        }

        let analyzedCount = Double(fftIndices.count)
        let lowMean = lowBins.isEmpty ? 0.0 : lowEnergySum / (analyzedCount * Double(lowBins.count))
        let highMean = highBins.isEmpty ? 1e-12 : highEnergySum / (analyzedCount * Double(highBins.count))
        let voicingRatio = lowMean / max(highMean, 1e-12)
        let spectralFlatness = flatnessBins.isEmpty ? 1.0 : flatnessSum / analyzedCount

        return VoiceLockAudioStats(
            rmsDBFS: rmsDBFS,
            voicingRatio: voicingRatio,
            spectralFlatness: spectralFlatness,
            voicedSeconds: voicedSeconds
        )
    }

    /// The signs of a whisper in one piece of a lesson, with its pitch.
    public static func lessonSigns(samples: [Float]) -> VoiceLockWhisperSigns {
        let look = WhenToLook.measureAll(samples: samples.map(Double.init), besidesRoom: true)
        guard look.hasSignal else { return whisperSigns(samples: samples) }
        return whisperSigns(samples: samples).with(
            pitch: look.voicing, overRoomDB: look.voiceOverRoomDB, pitchOverRoom: look.voicingOverRoom
        )
    }

    /// The signs of a whisper in one piece of a lesson, of at most 8 s: a longer
    /// one is looked at in 800 steps spread over it. The steps are those of
    /// `analyzeAudio`: 25 ms, one every 10 ms.
    /// Mirrors `ramble_core::voice_lock::VoiceLockGate::whisper_signs`.
    public static func whisperSigns(samples: [Float], sampleRate: Int = 16_000) -> VoiceLockWhisperSigns {
        let none = VoiceLockWhisperSigns(voiceBandDBFS: -90, voicingRatio: 0, breathRiseDB: 0)
        let frameLength = Int(0.025 * Double(max(0, sampleRate)))
        let hopLength = max(1, Int(0.010 * Double(max(0, sampleRate))))
        guard frameLength > 1, samples.count >= frameLength else { return none }
        let frameCount = 1 + (samples.count - frameLength) / hopLength

        var loudness = [Double](repeating: 0, count: frameCount)
        for f in 0..<frameCount {
            var sum = 0.0
            for i in f * hopLength..<f * hopLength + frameLength { sum += Double(samples[i]) * Double(samples[i]) }
            loudness[f] = sqrt(sum / Double(frameLength) + 1e-12)
        }
        let activeThreshold = max(percentile95(loudness) * 0.20, 1e-4)

        let most = 800
        let steps = frameCount <= most ? Array(0..<frameCount) : (0..<most).map {
            Int((Double($0) * Double(frameCount - 1) / Double(most - 1)).rounded())
        }

        var fftSize = 512
        while fftSize < frameLength { fftSize <<= 1 }
        let window = (0..<frameLength).map {
            0.5 - 0.5 * cos(2.0 * Double.pi * Double($0) / Double(frameLength - 1))
        }
        let binHz = Double(sampleRate) / Double(fftSize)
        let voiceBins = (0...fftSize / 2).filter { (80.0...450.0).contains(Double($0) * binHz) }
        let breathBins = (0...fftSize / 2).filter { (1_500.0...6_000.0).contains(Double($0) * binHz) }
        guard !voiceBins.isEmpty, !breathBins.isEmpty else { return none }

        let plan = Radix2FFT(size: fftSize)
        var re = [Double](repeating: 0, count: fftSize)
        var im = [Double](repeating: 0, count: fftSize)
        var voice: [Double] = [], breath: [Double] = []
        for step in steps {
            for n in 0..<fftSize {
                re[n] = n < frameLength ? Double(samples[step * hopLength + n]) * window[n] : 0
                im[n] = 0
            }
            plan.forward(re: &re, im: &im)
            voice.append(voiceBins.reduce(0.0) { $0 + re[$1] * re[$1] + im[$1] * im[$1] + 1e-12 } / Double(voiceBins.count))
            breath.append(breathBins.reduce(0.0) { $0 + re[$1] * re[$1] + im[$1] * im[$1] + 1e-12 } / Double(breathBins.count))
        }

        let quietVoice = percentile(voice, at: 0.10), quietBreath = percentile(breath, at: 0.10)
        var active = steps.indices.filter { loudness[steps[$0]] >= activeThreshold }
        if active.count < 3 { active = Array(steps.indices) }
        let count = Double(active.count)
        let voiceMean = active.reduce(0.0) { $0 + voice[$1] } / count
        // The hum of a room changes by 3 dB from step to step, so a voice has to
        // stand 6 dB over it; breath is steadier in its wider band.
        let voiceAbove = active.reduce(0.0) { $0 + (voice[$1] > 4 * quietVoice ? voice[$1] : 0) } / count
        let breathAbove = active.reduce(0.0) { $0 + (breath[$1] > 2 * quietBreath ? breath[$1] : 0) } / count
        // Both halves of the spectrum, over the energy of the window.
        let scale = 2.0 / (Double(fftSize) * window.reduce(0.0) { $0 + $1 * $1 })
        return VoiceLockWhisperSigns(
            voiceBandDBFS: 10.0 * log10(voiceMean * Double(voiceBins.count) * scale + 1e-12),
            voicingRatio: voiceAbove / max(breathAbove, 1e-12),
            breathRiseDB: 10.0 * log10(percentile(breath, at: 0.90) / quietBreath)
        )
    }

    /// Check the unraised sound against the profile selected for this recording.
    public func shouldHoldStranger(fddt: [Float], samples: [Float], profile: VoiceLockProfile) -> Bool {
        guard Self.isStrangerAlone(fddt: fddt, samples: samples) else { return false }
        let stats = Self.analyzeAudio(samples: samples)
        // The ordinary precheck allows a whisper once a whispered mark is taught.
        // The hum of a room hides one from the statistics, so ask the sound too.
        return !isWhisperAudio(stats: stats) && !Self.isWhisperAudio(samples: samples) && precheckFailOpen(
            stats: stats, activeDeviceUID: profile.enrolledDeviceUID, profile: profile
        ) == nil
    }

    /// A take in which nothing resembles the owner has its nearest stretch under
    /// this likeness, in the short window and in the long one.
    public static let strangerAloneLikeness: Float = 0.22
    /// From this many decibels between loud and soft a take counts as clear
    /// sound. A crowd or music fills the gaps, and there the owner's own
    /// likeness drops.
    public static let strangerAloneClearDB = 18.0
    /// Under this share of sound above 5 kHz a take is a phone-quality call,
    /// where the owner's likeness drops too.
    public static let strangerAloneNarrowDB = -55.0

    /// Whether a whole take is somebody else's: clear sound in which no part
    /// resembles the owner. A model that knows the owner still writes such a
    /// take now and then, because nobody else is there to compare with.
    ///
    /// `fddt` are the features the recognizer already got, four a step of
    /// 80 ms: short and long likeness, log10 level against the middle level,
    /// voiced. `samples` are the same take at 16 kHz. Only for a whole take,
    /// never for single words, and only to hold it back in History, never to
    /// throw it away. Mirrors `ramble_core::voice_lock::is_stranger_alone`; the
    /// numbers were chosen and tested in `research/voice-lock-price-2026-12`.
    public static func isStrangerAlone(fddt: [Float], samples: [Float]) -> Bool {
        guard !fddt.isEmpty, fddt.count.isMultiple(of: 4), fddt.allSatisfy(\.isFinite) else { return false }
        let steps = stride(from: 0, to: fddt.count, by: 4)
        // The short window sees one word of the owner between two of a stranger.
        for window in 0..<2 {
            let nearest = steps.map { fddt[$0 + window] }.sorted(by: >).prefix(3)
            guard nearest.reduce(0, +) / Float(nearest.count) < strangerAloneLikeness else { return false }
        }
        let levels = steps.map { 20.0 * Double(fddt[$0 + 2]) }
        return percentile(levels, at: 0.95) - percentile(levels, at: 0.10) >= strangerAloneClearDB
            && shareAboveFiveKilohertz(samples) >= strangerAloneNarrowDB
    }

    /// Sound between 5 and 7.5 kHz against 300 to 3400 Hz in decibels, over the
    /// louder half of a 16 kHz take. Nothing to measure counts as narrow.
    private static func shareAboveFiveKilohertz(_ samples: [Float]) -> Double {
        let size = 512
        let starts = (0..<(samples.count / size)).map { $0 * size }
        guard !starts.isEmpty else { return -.infinity }
        let energies = starts.map { start in
            samples[start..<(start + size)].reduce(0.0) { $0 + Double($1) * Double($1) }
        }
        let middle = percentile(energies, at: 0.5)
        let window = (0..<size).map { 0.5 - 0.5 * cos(2.0 * Double.pi * Double($0) / Double(size - 1)) }
        let plan = Radix2FFT(size: size)
        var re = [Double](repeating: 0, count: size)
        var im = [Double](repeating: 0, count: size)
        var low = 0.0
        var high = 0.0
        for (start, energy) in zip(starts, energies) where energy >= middle {
            for n in 0..<size {
                re[n] = Double(samples[start + n]) * window[n]
                im[n] = 0
            }
            plan.forward(re: &re, im: &im)
            for k in 0...(size / 2) {
                let hertz = Double(k) * 16_000 / Double(size)
                let power = re[k] * re[k] + im[k] * im[k]
                if (300.0...3400.0).contains(hertz) {
                    low += power
                } else if (5000.0...7500.0).contains(hertz) {
                    high += power
                }
            }
        }
        return 10 * log10((high + 1e-12) / (low + 1e-12))
    }

    private static func percentile95(_ values: [Double]) -> Double { percentile(values, at: 0.95) }

    private static func percentile(_ values: [Double], at share: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let position = share * Double(sorted.count - 1)
        let lower = Int(floor(position))
        let upper = min(sorted.count - 1, lower + 1)
        let fraction = position - Double(lower)
        return sorted[lower] + fraction * (sorted[upper] - sorted[lower])
    }
}

/// Minimal in-place iterative radix-2 Cooley-Tukey FFT with precomputed tables.
private struct Radix2FFT {
    let size: Int
    let bitReverse: [Int]
    let cosTable: [Double]
    let sinTable: [Double]

    init(size: Int) {
        self.size = size
        let bits = Int(log2(Double(size)).rounded())
        var rev = [Int](repeating: 0, count: size)
        for i in 0..<size {
            var x = i
            var r = 0
            for _ in 0..<bits {
                r = (r << 1) | (x & 1)
                x >>= 1
            }
            rev[i] = r
        }
        bitReverse = rev

        let half = size / 2
        var cosT = [Double](repeating: 0, count: half)
        var sinT = [Double](repeating: 0, count: half)
        for k in 0..<half {
            let angle = -2.0 * Double.pi * Double(k) / Double(size)
            cosT[k] = cos(angle)
            sinT[k] = sin(angle)
        }
        cosTable = cosT
        sinTable = sinT
    }

    func forward(re: inout [Double], im: inout [Double]) {
        for i in 0..<size {
            let j = bitReverse[i]
            if i < j {
                re.swapAt(i, j)
                im.swapAt(i, j)
            }
        }
        var len = 2
        while len <= size {
            let half = len >> 1
            let step = size / len
            var i = 0
            while i < size {
                var tableIdx = 0
                for j in 0..<half {
                    let wr = cosTable[tableIdx]
                    let wi = sinTable[tableIdx]
                    tableIdx += step
                    let uIdx = i + j
                    let vIdx = uIdx + half
                    let tr = wr * re[vIdx] - wi * im[vIdx]
                    let ti = wr * im[vIdx] + wi * re[vIdx]
                    re[vIdx] = re[uIdx] - tr
                    im[vIdx] = im[uIdx] - ti
                    re[uIdx] += tr
                    im[uIdx] += ti
                }
                i += len
            }
            len <<= 1
        }
    }
}

/// Strictly on-device JSON persistence for locally learned Voice Lock profiles
/// (`voice-lock-profile.json`, keyed per microphone). Excluded from cloud backup; never logged.
public struct VoiceLockProfileStore: Sendable {
    public static let defaultDeviceKey = "__default__"

    private struct Archive: Codable, Sendable {
        var version: Int
        var profiles: [String: VoiceLockProfile]
        var lastUpdatedKey: String?
    }

    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func deviceKey(for deviceUID: String?) -> String {
        guard let uid = deviceUID, !uid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return defaultDeviceKey
        }
        return uid
    }

    private static func isValid(_ profile: VoiceLockProfile) -> Bool {
        profile.embedding.count == VoiceLockGate.embeddingDimension
            && profile.embedding.allSatisfy(\.isFinite)
            && profile.enrolledSeconds.isFinite
    }

    /// A voice is kept here and cannot be read. That is not "no voice": only
    /// the person may put another in its place, by teaching it.
    public var isUnreadable: Bool {
        FileManager.default.fileExists(atPath: fileURL.path) && loadAll().isEmpty
    }

    public func loadAll() -> [String: VoiceLockProfile] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [:] }
        LocalFile.hardenPrivateFile(at: fileURL)
        guard let data = FileManager.default.contents(atPath: fileURL.path) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let archive = try? decoder.decode(Archive.self, from: data), !archive.profiles.isEmpty {
            return archive.profiles.filter { Self.isValid($0.value) }
        }
        if let legacy = try? decoder.decode(VoiceLockProfile.self, from: data), Self.isValid(legacy) {
            return [Self.deviceKey(for: legacy.enrolledDeviceUID): legacy]
        }
        return [:]
    }

    public func load(forDeviceUID deviceUID: String?) -> VoiceLockProfile? {
        loadAll()[Self.deviceKey(for: deviceUID)]
    }

    public func load() -> VoiceLockProfile? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        LocalFile.hardenPrivateFile(at: fileURL)
        guard let data = FileManager.default.contents(atPath: fileURL.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let archive = try? decoder.decode(Archive.self, from: data), !archive.profiles.isEmpty {
            let valid = archive.profiles.filter { Self.isValid($0.value) }
            if let key = archive.lastUpdatedKey, let preferred = valid[key] {
                return preferred
            }
            return valid.values.max(by: { $0.updatedAt < $1.updatedAt })
        }
        guard let profile = try? decoder.decode(VoiceLockProfile.self, from: data),
              Self.isValid(profile) else {
            return nil
        }
        return profile
    }

    /// Beside every other voice. Refused when those cannot be read.
    public func save(_ profile: VoiceLockProfile) throws {
        var current = loadAll()
        if isUnreadable { throw CocoaError(.fileReadCorruptFile) }
        let key = Self.deviceKey(for: profile.enrolledDeviceUID)
        current[key] = profile
        try writeArchive(Archive(version: 2, profiles: current, lastUpdatedKey: key))
    }

    /// The voice as just taught. Every other one goes in the same write.
    public func replaceAll(with profile: VoiceLockProfile) throws {
        let key = Self.deviceKey(for: profile.enrolledDeviceUID)
        try writeArchive(Archive(version: 2, profiles: [key: profile], lastUpdatedKey: key))
    }

    public func clear(deviceUID: String?) throws {
        var current = loadAll()
        guard current.removeValue(forKey: Self.deviceKey(for: deviceUID)) != nil else { return }
        if current.isEmpty {
            try clear()
        } else {
            let latestKey = current.max(by: { $0.value.updatedAt < $1.value.updatedAt })?.key
            try writeArchive(Archive(version: 2, profiles: current, lastUpdatedKey: latestKey))
        }
    }

    private func writeArchive(_ archive: Archive) throws {
        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try LocalFile.writeOutOfBackup(encoder.encode(archive), to: fileURL)
    }

    public func clear() throws {
        try LocalFile.removeWithLeftovers(at: fileURL)
    }
}
