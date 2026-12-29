import Foundation

/// One whisper, or a few short ones, as the whisper lesson.
///
/// It had waited for a click, because Ramble couldn't tell whose it was. The person put it in,
/// and nobody puts somebody else's words in as their own. So that click teaches it, and nothing
/// else does: a whisper that is left alone is forgotten. Only the numbers of the voice are kept,
/// in the place of the lesson, so that the lesson replaces them, and what takes the lesson away
/// takes them, too.
public enum WhisperFromTake {
    /// The seconds a whisper needs. A voice known from two or three is so little like the
    /// person's later whispers that they wait for a click as often as before.
    public static let shortest: Double = 5
    /// Shorter ones add up, from so many seconds on: less is a word or a breath.
    static let shortestPiece: Double = 1.5

    /// How like the taught voice the whisper has to be. A whisper is little like the voice of the
    /// same person, so this only keeps away what is clearly somebody else's: a colleague's
    /// whisper that was put in by mistake.
    static let leastLikeness: Float = 0.10

    /// How long and how loud a whisper was. It counts from its beginning to its end, as a line
    /// of the lesson does.
    public static func heard(in samples: [Float]) -> VoiceLockAudioStats {
        VoiceLockGate.analyzeAudio(samples: samples).readAloud(seconds: Double(samples.count) / 16_000)
    }

    /// Whether so much of a whisper teaches anything.
    public static func isEnough(_ stats: VoiceLockAudioStats) -> Bool {
        stats.voicedSeconds.isFinite && stats.voicedSeconds >= shortest && stats.rmsDBFS.isFinite
    }

    /// Whether a whisper says enough to be kept until a click, for itself or for the sum.
    public static func isAPiece(_ stats: VoiceLockAudioStats) -> Bool {
        stats.voicedSeconds.isFinite && stats.voicedSeconds >= shortestPiece && stats.rmsDBFS.isFinite
    }

    /// Whether the whisper may be of the person with this voice (`leastLikeness`).
    public static func mayBeTheirs(_ embedding: [Float], by profile: VoiceLockProfile) -> Bool {
        guard embedding.count == VoiceLockGate.embeddingDimension, let mark = SpeakerClustering.l2Normalize(embedding),
              let voice = profile.anchorEmbedding else { return false }
        return SpeakerClustering.cosineSimilarity(mark, voice) >= leastLikeness
    }

    /// Two whispers of one person as one: each counts for its seconds. Nil where one of them
    /// has no voice in it.
    public static func joined(
        _ one: (embedding: [Float], stats: VoiceLockAudioStats), _ other: (embedding: [Float], stats: VoiceLockAudioStats)
    ) -> (embedding: [Float], stats: VoiceLockAudioStats)? {
        let seconds = one.stats.voicedSeconds + other.stats.voicedSeconds
        guard isAPiece(one.stats), isAPiece(other.stats), one.embedding.count == other.embedding.count,
              let first = SpeakerClustering.l2Normalize(one.embedding),
              let second = SpeakerClustering.l2Normalize(other.embedding) else { return nil }
        let share = one.stats.voicedSeconds / seconds
        func middle(_ a: Double, _ b: Double) -> Double { a * share + b * (1 - share) }
        guard let mark = SpeakerClustering.l2Normalize(zip(first, second).map { $0 * Float(share) + $1 * Float(1 - share) })
        else { return nil }
        return (mark, VoiceLockAudioStats(
            rmsDBFS: middle(one.stats.rmsDBFS, other.stats.rmsDBFS),
            voicingRatio: middle(one.stats.voicingRatio, other.stats.voicingRatio),
            spectralFlatness: middle(one.stats.spectralFlatness, other.stats.spectralFlatness),
            voicedSeconds: seconds
        ))
    }

    /// - Parameters:
    ///   - embedding: the voice of the whole take, as the microphones were aimed.
    ///   - stats: how long and how loud it was (`heard`).
    /// - Returns: the voice that knows this whisper, or nil where it knows one already, the take
    ///   is no lesson, or it is clearly somebody else's.
    public static func learned(
        _ embedding: [Float], stats: VoiceLockAudioStats, by profile: VoiceLockProfile,
        gate: VoiceLockGate = VoiceLockGate(), now: Date = Date()
    ) -> VoiceLockProfile? {
        guard !profile.hasWhisperedMark, profile.isReady(requiredSeconds: gate.requiredEnrolledSeconds),
              isEnough(stats), mayBeTheirs(embedding, by: profile),
              let mark = SpeakerClustering.l2Normalize(embedding) else { return nil }
        let updated = profile.withMark(
            VoiceLockPrototype(
                slot: .whispered, embedding: mark,
                voicedSeconds: stats.voicedSeconds, rmsDBFS: stats.rmsDBFS,
                immutable: false, updatedAt: now
            ),
            now: now
        )
        return updated.hasWhisperedMark ? updated : nil
    }
}
