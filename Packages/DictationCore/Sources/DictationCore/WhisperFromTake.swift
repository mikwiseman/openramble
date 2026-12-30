import Foundation

/// How much a whisper, or a few short ones, says about a voice.
///
/// Somebody who taught no voice is led by their last whisper (`LastWhisper`), and only by one that
/// is long and loud enough. A dictation never takes the place of the whisper lesson.
public enum WhisperFromTake {
    /// The seconds a whisper needs. A voice known from two or three is so little like the
    /// person's later whispers that it leads nowhere.
    public static let shortest: Double = 5
    /// Shorter ones add up, from so many seconds on: less is a word or a breath.
    static let shortestPiece: Double = 1.5

    /// How long and how loud a whisper was. It counts from its beginning to its end, as a line
    /// of the lesson does.
    public static func heard(in samples: [Float]) -> VoiceLockAudioStats {
        VoiceLockGate.analyzeAudio(samples: samples).readAloud(seconds: Double(samples.count) / 16_000)
    }

    /// Whether so much of a whisper says whose it is.
    public static func isEnough(_ stats: VoiceLockAudioStats) -> Bool {
        stats.voicedSeconds.isFinite && stats.voicedSeconds >= shortest && stats.rmsDBFS.isFinite
    }

    /// Whether a whisper says enough to be kept, for itself or for the sum.
    public static func isAPiece(_ stats: VoiceLockAudioStats) -> Bool {
        stats.voicedSeconds.isFinite && stats.voicedSeconds >= shortestPiece && stats.rmsDBFS.isFinite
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
}
