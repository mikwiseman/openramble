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

    /// From this distance on, a few seconds of speech are somebody else's. On
    /// open meetings (research/who-said-what-2026-12) nearly every stray bit of
    /// a voice was nearer to it, and people from another meeting were further
    /// away. The seconds are those of the turns, whose windows overlap: most
    /// speech counts twice.
    static let strangerDistance: Float = 0.65
    /// Whoever speaks less than this is never counted as a person of their own,
    /// unless hardly anything is said at all.
    static let littleSpeech: TimeInterval = 5
    /// So much speech is a person, however like another's the voice is.
    static let muchSpeech = (seconds: 30.0, share: 0.05)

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

    private struct NormalizedTurn {
        let start: TimeInterval
        let end: TimeInterval
        let embedding: [Float]
    }

    /// Clusters raw window-level speaker turns into globally consistent speakers.
    public static func cluster(
        turns: [DiarizationTurnInput],
        distanceThreshold: Float = defaultDistanceThreshold,
        minGapToMerge: TimeInterval = 0.6
    ) -> DiarizationResult {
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

        // Order people deterministically by earliest speech timestamp.
        let people = people(in: clusters, of: valid, distanceThreshold: distanceThreshold).sorted { lhs, rhs in
            let firstL = lhs.members.map { valid[$0].start }.min() ?? .greatestFiniteMagnitude
            let firstR = rhs.members.map { valid[$0].start }.min() ?? .greatestFiniteMagnitude
            return firstL < firstR
        }

        var rawSegments: [DiarizationSegment] = []
        var centroids: [String: [Float]] = [:]

        for (index, person) in people.enumerated() {
            let speakerID = "Speaker \(index + 1)"
            for idx in person.members {
                rawSegments.append(DiarizationSegment(start: valid[idx].start, end: valid[idx].end, speakerID: speakerID))
            }
            centroids[speakerID] = person.voice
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

    private static func centroid(of members: [Int], in turns: [NormalizedTurn]) -> [Float]? {
        guard let first = members.first else { return nil }
        var sum = [Float](repeating: 0, count: turns[first].embedding.count)
        for member in members {
            for d in sum.indices { sum[d] += turns[member].embedding[d] }
        }
        return l2Normalize(sum)
    }

    /// Leaves one group for each person.
    ///
    /// Where people talk at once or only say "yes", a voice sounds a little
    /// unlike itself. Such bits form groups of their own, a hundred of them in an
    /// hour with four people. So the groups are asked in turn, from the one that
    /// speaks most to the one that speaks least, whether they are somebody new.
    /// The less was said, the less a difference proves; what is nobody new goes
    /// to the voice it is nearest to, and leaves the sound of that voice as it was.
    private static func people(
        in groups: [[Int]], of turns: [NormalizedTurn], distanceThreshold: Float
    ) -> [(members: [Int], voice: [Float])] {
        func seconds(_ members: [Int]) -> TimeInterval { members.reduce(0) { $0 + turns[$1].end - turns[$1].start } }
        let speech = groups.reduce(0) { $0 + seconds($1) }
        let much = min(muchSpeech.seconds, speech * muchSpeech.share)
        var people: [(members: [Int], voice: [Float])] = []
        for group in groups.map({ (members: $0, seconds: seconds($0)) }).sorted(by: {
            $0.seconds != $1.seconds ? $0.seconds > $1.seconds : $0.members[0] < $1.members[0]
        }) {
            guard let voice = centroid(of: group.members, in: turns) else { continue }
            let distances = people.map { 1 - cosineSimilarity($0.voice, voice) }
            let nearest = distances.indices.min { distances[$0] < distances[$1] }
            let isNew = nearest.map {
                group.seconds >= much && distances[$0] > distanceThreshold
                    || group.seconds >= littleSpeech && distances[$0] > strangerDistance
            }
            if let nearest, isNew == false {
                people[nearest].members += group.members
            } else {
                people.append((group.members, voice))
            }
        }
        return people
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
