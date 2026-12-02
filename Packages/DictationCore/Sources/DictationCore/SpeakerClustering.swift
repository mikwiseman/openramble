import Foundation

/// One time-stamped speaker turn produced by on-device diarization.
public struct DiarizationSegment: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(speakerID)-\(Int((start * 1000).rounded()))" }
    public var start: TimeInterval
    public var end: TimeInterval
    public var speakerID: String

    public init(start: TimeInterval, end: TimeInterval, speakerID: String) {
        self.start = start
        self.end = end
        self.speakerID = speakerID
    }
}

/// Raw local turn with its 256-dim speaker embedding prior to global clustering.
public struct DiarizationTurnInput: Sendable, Equatable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var embedding: [Float]

    public init(start: TimeInterval, end: TimeInterval, embedding: [Float]) {
        self.start = start
        self.end = end
        self.embedding = embedding
    }
}

/// Output of on-device speaker diarization: ordered turns plus each speaker's
/// L2-normalized centroid embedding (for local Voiceprint matching or enrollment).
public struct DiarizationResult: Sendable, Equatable {
    public var segments: [DiarizationSegment]
    public var centroids: [String: [Float]]

    public init(segments: [DiarizationSegment] = [], centroids: [String: [Float]] = [:]) {
        self.segments = segments
        self.centroids = centroids
    }
}

/// Pure on-device speaker clustering and transcript alignment.
///
/// Uses average-linkage agglomerative hierarchical clustering over L2-normalized
/// WeSpeaker embeddings (cosine distance), deterministic first-appearance
/// numbering (`Speaker 1`, `Speaker 2`, …), and greedy one-to-one Voiceprint
/// matching. Completely pure and deterministic for unit testing without CoreML.
public enum SpeakerClustering {
    /// Default cosine distance threshold below which two speaker turns merge.
    /// `0.42` corresponds to cosine similarity `>= 0.58`, calibrated for
    /// 256-dim WeSpeaker ResNet34-LM embeddings across 10s sliding windows.
    public static let defaultDistanceThreshold: Float = 0.42

    /// Default cosine similarity required to recognize a saved local Voiceprint.
    public static let defaultVoiceprintThreshold: Float = 0.62

    public static func l2Normalize(_ vector: [Float]) -> [Float]? {
        guard !vector.isEmpty else { return nil }
        var sumSquares: Float = 0
        for value in vector {
            guard value.isFinite else { return nil }
            sumSquares += value * value
        }
        let norm = sqrt(sumSquares)
        guard norm > 1e-6 else { return nil }
        let inv = 1.0 / norm
        return vector.map { $0 * inv }
    }

    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        var normA: Float = 0
        var normB: Float = 0
        for i in 0..<a.count {
            dot += a[i] * b[i]
            normA += a[i] * a[i]
            normB += b[i] * b[i]
        }
        let denom = sqrt(normA) * sqrt(normB)
        guard denom > 1e-6 else { return 0 }
        return max(-1, min(1, dot / denom))
    }

    /// Clusters raw window-level speaker turns into globally consistent speakers.
    public static func cluster(
        turns: [DiarizationTurnInput],
        distanceThreshold: Float = defaultDistanceThreshold,
        minGapToMerge: TimeInterval = 0.6
    ) -> DiarizationResult {
        struct NormalizedTurn {
            let start: TimeInterval
            let end: TimeInterval
            let embedding: [Float]
        }

        let valid: [NormalizedTurn] = turns
            .filter { $0.end > $0.start }
            .compactMap { turn in
                guard let norm = l2Normalize(turn.embedding) else { return nil }
                return NormalizedTurn(start: turn.start, end: turn.end, embedding: norm)
            }
            .sorted { $0.start < $1.start }

        guard !valid.isEmpty else { return DiarizationResult() }

        let count = valid.count
        // Precompute pairwise cosine distances (1 - cosineSimilarity).
        var distances = [[Float]](repeating: [Float](repeating: 0, count: count), count: count)
        for i in 0..<count {
            for j in (i + 1)..<count {
                let dist = 1.0 - cosineSimilarity(valid[i].embedding, valid[j].embedding)
                distances[i][j] = dist
                distances[j][i] = dist
            }
        }

        // Agglomerative hierarchical clustering (average linkage).
        var clusters: [[Int]] = (0..<count).map { [$0] }
        while clusters.count > 1 {
            var bestI = -1
            var bestJ = -1
            var bestDist = Float.greatestFiniteMagnitude

            for i in 0..<clusters.count {
                for j in (i + 1)..<clusters.count {
                    var sum: Float = 0
                    for a in clusters[i] {
                        for b in clusters[j] {
                            sum += distances[a][b]
                        }
                    }
                    let avg = sum / Float(clusters[i].count * clusters[j].count)
                    if avg < bestDist {
                        bestDist = avg
                        bestI = i
                        bestJ = j
                    }
                }
            }

            guard bestI >= 0, bestJ > bestI, bestDist <= distanceThreshold else { break }
            clusters[bestI].append(contentsOf: clusters[bestJ])
            clusters.remove(at: bestJ)
        }

        // Order clusters deterministically by earliest speech timestamp.
        clusters.sort { lhs, rhs in
            let firstL = lhs.map { valid[$0].start }.min() ?? .greatestFiniteMagnitude
            let firstR = rhs.map { valid[$0].start }.min() ?? .greatestFiniteMagnitude
            return firstL < firstR
        }

        var rawSegments: [DiarizationSegment] = []
        var centroids: [String: [Float]] = [:]

        for (clusterIdx, memberIndices) in clusters.enumerated() {
            let speakerID = "Speaker \(clusterIdx + 1)"
            let dim = valid[memberIndices[0]].embedding.count
            var sumVec = [Float](repeating: 0, count: dim)
            for idx in memberIndices {
                let turn = valid[idx]
                rawSegments.append(DiarizationSegment(start: turn.start, end: turn.end, speakerID: speakerID))
                for d in 0..<dim {
                    sumVec[d] += turn.embedding[d]
                }
            }
            if let centroid = l2Normalize(sumVec) {
                centroids[speakerID] = centroid
            }
        }

        rawSegments.sort { $0.start < $1.start }

        // Merge consecutive turns from the same speaker separated by tiny pauses.
        var merged: [DiarizationSegment] = []
        for segment in rawSegments {
            if let last = merged.last,
               last.speakerID == segment.speakerID,
               segment.start - last.end <= minGapToMerge {
                merged[merged.count - 1].end = max(last.end, segment.end)
            } else {
                merged.append(segment)
            }
        }

        return DiarizationResult(segments: merged, centroids: centroids)
    }

    /// Assigns diarized speaker labels to transcript utterances by maximum
    /// temporal overlap. Channels outside `channelsToDiarize` keep their
    /// existing speaker label untouched (e.g. `.microphone` stays "You" in
    /// dual-channel Mac meetings while `.system` splits into distinct people).
    public static func assignSpeakers(
        to utterances: [MeetingUtterance],
        segments: [DiarizationSegment],
        channelsToDiarize: Set<MeetingChannel> = [.microphone, .system]
    ) -> [MeetingUtterance] {
        guard !segments.isEmpty else { return utterances }
        return utterances.map { utterance in
            guard channelsToDiarize.contains(utterance.channel) else { return utterance }
            var updated = utterance
            updated.speakerID = speaker(for: utterance.start..<max(utterance.start, utterance.end), in: segments)
            return updated
        }
    }

    /// Best matching speaker for an arbitrary time span, using total overlap
    /// first and falling back to the nearest turn within 1.5 seconds.
    public static func speaker(
        for span: Range<TimeInterval>,
        in segments: [DiarizationSegment]
    ) -> String? {
        guard !segments.isEmpty else { return nil }
        var overlapBySpeaker: [String: TimeInterval] = [:]
        for segment in segments {
            let overlapStart = max(span.lowerBound, segment.start)
            let overlapEnd = min(span.upperBound, segment.end)
            if overlapEnd > overlapStart {
                overlapBySpeaker[segment.speakerID, default: 0] += (overlapEnd - overlapStart)
            }
        }
        if let best = overlapBySpeaker.max(by: { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key > rhs.key
        }) {
            return best.key
        }
        let midpoint = (span.lowerBound + span.upperBound) / 2
        var nearest: (speaker: String, gap: TimeInterval)?
        for segment in segments {
            let gap: TimeInterval
            if midpoint < segment.start {
                gap = segment.start - midpoint
            } else if midpoint > segment.end {
                gap = midpoint - segment.end
            } else {
                gap = 0
            }
            if gap <= 1.5, nearest == nil || gap < nearest!.gap {
                nearest = (segment.speakerID, gap)
            }
        }
        return nearest?.speaker
    }

    /// Greedy one-to-one matching from diarized speaker centroids to saved
    /// local Voiceprints. Each saved Voiceprint matches at most one cluster per
    /// recording so two different people are never both labeled with one name.
    public static func matchVoiceprints(
        centroids: [String: [Float]],
        voiceprints: [Voiceprint],
        threshold: Float = defaultVoiceprintThreshold
    ) -> [String: String] {
        guard !centroids.isEmpty, !voiceprints.isEmpty else { return [:] }
        struct Candidate {
            let speakerID: String
            let voiceprintID: UUID
            let name: String
            let similarity: Float
        }
        var candidates: [Candidate] = []
        for (speakerID, centroid) in centroids {
            for vp in voiceprints {
                let sim = cosineSimilarity(centroid, vp.embedding)
                if sim >= threshold {
                    candidates.append(Candidate(
                        speakerID: speakerID,
                        voiceprintID: vp.id,
                        name: vp.name,
                        similarity: sim
                    ))
                }
            }
        }
        candidates.sort { $0.similarity > $1.similarity }

        var matchedSpeakers = Set<String>()
        var matchedVoiceprints = Set<UUID>()
        var assignments: [String: String] = [:]

        for candidate in candidates {
            guard !matchedSpeakers.contains(candidate.speakerID),
                  !matchedVoiceprints.contains(candidate.voiceprintID) else { continue }
            matchedSpeakers.insert(candidate.speakerID)
            matchedVoiceprints.insert(candidate.voiceprintID)
            assignments[candidate.speakerID] = candidate.name
        }
        return assignments
    }
}
