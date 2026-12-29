import Foundation

/// One whisper as the whisper lesson.
///
/// It had waited for a click, because Ramble couldn't tell whose it was. The person put it in,
/// and then said "Learn it from this one". Nothing else teaches it: neither the click alone nor
/// time. Only the numbers of the voice are kept, in the place of the lesson, so that the
/// lesson replaces them, and what takes the lesson away takes them, too.
public enum WhisperFromTake {
    /// Less of a voice says too little of whose it is.
    public static let shortest: Double = 1.5

    /// - Parameters:
    ///   - embedding: the voice of the whole take, as the microphones were aimed.
    ///   - stats: how long and how loud it was.
    /// - Returns: the voice that knows this whisper, or nil where it knows one already or the
    ///   take is no lesson.
    public static func learned(
        _ embedding: [Float], stats: VoiceLockAudioStats, by profile: VoiceLockProfile,
        gate: VoiceLockGate = VoiceLockGate(), now: Date = Date()
    ) -> VoiceLockProfile? {
        guard !profile.hasWhisperedMark, profile.isReady(requiredSeconds: gate.requiredEnrolledSeconds),
              stats.voicedSeconds.isFinite, stats.voicedSeconds >= shortest, stats.rmsDBFS.isFinite,
              embedding.count == VoiceLockGate.embeddingDimension,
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
