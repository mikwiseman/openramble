import Foundation

/// One dictation that is kept on this computer, as a voice: the start of its
/// sound, turned into numbers.
public struct OwnerVoiceTake: Sendable, Equatable {
    public let embedding: [Float]
    public let stats: VoiceLockAudioStats

    public init(embedding: [Float], stats: VoiceLockAudioStats) {
        self.embedding = embedding
        self.stats = stats
    }
}

/// Finds the voice of whoever dictates on this computer in the dictations it
/// already keeps, so that nobody has to read aloud for Voice Lock.
///
/// Somebody else may have dictated too. So a voice counts only when more than
/// half of the looked at takes, and never fewer than ten, sound like one take
/// among them, and the takes in the middle of that group teach it: at least
/// three, until together they are as long as the reading aloud would be. Where
/// two people dictate as often as each other, nobody is chosen.
/// Measured on 16 people with every fourth take from somebody else:
/// `research/know-you-2026-12/README.md`.
public enum OwnerVoice {
    /// The newest takes that are looked at.
    public static let takesLookedAt = 20
    /// So many must sound alike before anything is learned.
    public static let fewestAlike = 10
    /// The least that teach.
    public static let fewestTaught = 3
    /// So much of a take is enough to know its voice, in seconds.
    public static let secondsOfTake = 8.0

    /// The voice, or nil where the takes do not agree on one: then it is
    /// learned by reading aloud.
    public static func profile(
        from takes: [OwnerVoiceTake],
        gate: VoiceLockGate = VoiceLockGate(),
        deviceUID: String?,
        now: Date = Date()
    ) -> VoiceLockProfile? {
        let voices: [(voice: [Float], stats: VoiceLockAudioStats)] = takes.prefix(takesLookedAt).compactMap {
            guard gate.isCleanEnrollmentCandidate(stats: $0.stats),
                  $0.embedding.count == VoiceLockGate.embeddingDimension,
                  let voice = SpeakerClustering.l2Normalize($0.embedding) else { return nil }
            return (voice, $0.stats)
        }
        guard voices.count >= fewestAlike else { return nil }

        let alike = voices.map { one in
            voices.map { SpeakerClustering.cosineSimilarity(one.voice, $0.voice) }
        }
        let groups = alike.map { row in row.indices.filter { row[$0] >= gate.minEnrollmentConsistency } }
        guard let group = groups.max(by: { $0.count < $1.count }),
              group.count >= fewestAlike, group.count * 2 > voices.count else { return nil }

        // The most typical first, and of two alike the newer one.
        let nearness: [Float] = alike.map { row in
            group.reduce(Float(0)) { sum, other in sum + row[other] }
        }
        let typical = group.sorted { one, other in
            nearness[one] == nearness[other] ? one < other : nearness[one] > nearness[other]
        }

        var sum = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
        var seconds = 0.0
        var taught = 0
        var loudness = 0.0
        for take in typical where taught < fewestTaught || seconds < gate.requiredEnrolledSeconds {
            let (voice, stats) = voices[take]
            for i in sum.indices { sum[i] += voice[i] * Float(stats.voicedSeconds) }
            seconds += stats.voicedSeconds
            loudness += stats.rmsDBFS * stats.voicedSeconds
            taught += 1
        }
        guard seconds >= gate.requiredEnrolledSeconds,
              let voice = SpeakerClustering.l2Normalize(sum) else { return nil }
        return VoiceLockProfile(
            embedding: voice,
            enrolledSeconds: seconds,
            sampleCount: taught,
            enrolledDeviceUID: deviceUID,
            updatedAt: now,
            prototypes: [
                VoiceLockPrototype(
                    slot: .anchorClean,
                    embedding: voice,
                    voicedSeconds: seconds,
                    rmsDBFS: loudness / seconds,
                    snrDB: nil,
                    immutable: true,
                    updatedAt: now
                ),
            ]
        )
    }
}
