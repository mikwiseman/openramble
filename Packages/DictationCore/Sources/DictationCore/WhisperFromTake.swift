import Foundation

/// One whisper as the whisper lesson.
///
/// It had waited for a click, because Ramble couldn't tell whose it was. The person put it in,
/// and then said "Learn it from this one". Nothing else teaches it: neither the click alone nor
/// time. Only the numbers of the voice are kept, in the place of the lesson, so that the
/// lesson replaces them, and what takes the lesson away takes them, too.
public enum WhisperFromTake {
    /// The seconds a whisper needs. A voice known from two or three is so little like the
    /// person's later whispers that they wait for a click as often as before.
    public static let shortest: Double = 5

    /// How long and how loud a whisper was. It counts from its beginning to its end, as a line
    /// of the lesson does.
    public static func heard(in samples: [Float]) -> VoiceLockAudioStats {
        VoiceLockGate.analyzeAudio(samples: samples).readAloud(seconds: Double(samples.count) / 16_000)
    }

    /// Whether so much of a whisper teaches anything.
    public static func isEnough(_ stats: VoiceLockAudioStats) -> Bool {
        stats.voicedSeconds.isFinite && stats.voicedSeconds >= shortest && stats.rmsDBFS.isFinite
    }

    /// - Parameters:
    ///   - embedding: the voice of the whole take, as the microphones were aimed.
    ///   - stats: how long and how loud it was (`heard`).
    /// - Returns: the voice that knows this whisper, or nil where it knows one already or the
    ///   take is no lesson.
    public static func learned(
        _ embedding: [Float], stats: VoiceLockAudioStats, by profile: VoiceLockProfile,
        gate: VoiceLockGate = VoiceLockGate(), now: Date = Date()
    ) -> VoiceLockProfile? {
        guard !profile.hasWhisperedMark, profile.isReady(requiredSeconds: gate.requiredEnrolledSeconds),
              isEnough(stats), embedding.count == VoiceLockGate.embeddingDimension,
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
