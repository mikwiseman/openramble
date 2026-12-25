import Foundation

/// One 80 ms row of Voice 5.1's `SpeakerConditioning.fddt`:
/// `[shortSimilarity, longSimilarity, loudness, voiced]`.
public struct VoiceConditioningStep: Sendable, Equatable {
    public let shortSimilarity: Float
    public let longSimilarity: Float
    public let loudness: Float
    public let voiced: Float

    public var isVoiced: Bool { voiced > 0.5 }

    public init(shortSimilarity: Float, longSimilarity: Float, loudness: Float, voiced: Float) {
        self.shortSimilarity = shortSimilarity
        self.longSimilarity = longSimilarity
        self.loudness = loudness
        self.voiced = voiced
    }

    /// Converts row-major `[T * 4]` `SpeakerConditioning.fddt` into structured
    /// 80 ms steps. Trailing incomplete rows (< 4 floats) are ignored.
    public static func fromFlatFDDT(_ fddt: [Float]) -> [VoiceConditioningStep] {
        let steps = fddt.count / 4
        guard steps > 0 else { return [] }
        var out: [VoiceConditioningStep] = []
        out.reserveCapacity(steps)
        for i in 0..<steps {
            let base = i * 4
            out.append(VoiceConditioningStep(
                shortSimilarity: fddt[base],
                longSimilarity: fddt[base + 1],
                loudness: fddt[base + 2],
                voiced: fddt[base + 3]
            ))
        }
        return out
    }
}

/// Per-80 ms log-odds evidence that the owner is speaking (`voice` alone and
/// `both` voice + lips), together with face-seen indicators at each 80 ms step.
public struct LipVoiceEvidenceScore: Sendable, Equatable {
    public let voice: [Double]
    public let both: [Double]
    public let faceSeen: [Bool]

    public init(voice: [Double], both: [Double], faceSeen: [Bool]) {
        self.voice = voice
        self.both = both
        self.faceSeen = faceSeen
    }
}

/// Pure 80 ms owner-speaking evidence scorer (`evid.py:around`, `evid.py:fe`,
/// `harm.py:load_ev`).
///
/// Computes multi-scale voiced-only context means (`±3, ±6, ±12, ±25` steps =
/// `±0.25, 0.5, 1, 2 s`) so quiet-room pauses marked unvoiced by Voice Lock do
/// not pull owner evidence toward zero.
public struct LipVoiceEvidence: Sendable {
    public static let defaultContextRadii = [3, 6, 12, 25]

    public let weights: LipVoiceWeights

    public init(weights: LipVoiceWeights) {
        self.weights = weights
    }

    /// Context-averages `matrix` (`[n x d]`) over voiced steps (`voicedMask`) at
    /// `radii`, prepending nearest-voiced values (`evid.py:around`).
    ///
    /// When no step is voiced, returns `[n x (d * (1 + radii.count))]` zeros.
    public static func around(
        _ matrix: [[Double]],
        voicedMask: [Bool],
        radii: [Int] = defaultContextRadii
    ) -> [[Double]] {
        let n = matrix.count
        guard n > 0 else { return [] }
        let d = matrix[0].count
        let outCols = d * (1 + radii.count)
        guard d > 0 else { return Array(repeating: [], count: n) }

        var voicedIndices: [Int] = []
        voicedIndices.reserveCapacity(n)
        for i in 0..<n where i < voicedMask.count && voicedMask[i] {
            voicedIndices.append(i)
        }
        guard !voicedIndices.isEmpty else {
            return Array(repeating: [Double](repeating: 0, count: outCols), count: n)
        }

        // Fill each index with the nearest voiced frame (left tie-break matching evid.py:around).
        var filled: [[Double]] = []
        filled.reserveCapacity(n)
        var cursor = 0
        for i in 0..<n {
            while cursor < voicedIndices.count && voicedIndices[cursor] < i {
                cursor += 1
            }
            let nextIdx = voicedIndices[min(cursor, voicedIndices.count - 1)]
            let preIdx: Int
            if cursor < voicedIndices.count && voicedIndices[cursor] == i {
                preIdx = i
            } else {
                preIdx = voicedIndices[max(cursor - 1, 0)]
            }
            let chosen = abs(preIdx - i) <= abs(nextIdx - i) ? preIdx : nextIdx
            filled.append(matrix[chosen])
        }

        // Prefix sums over voiced moments only.
        var cumSum = [Double](repeating: 0, count: (n + 1) * d)
        var cumMask = [Int](repeating: 0, count: n + 1)
        for i in 0..<n {
            let voiced = i < voicedMask.count && voicedMask[i]
            cumMask[i + 1] = cumMask[i] + (voiced ? 1 : 0)
            let prevBase = i * d
            let nextBase = (i + 1) * d
            if voiced {
                let row = filled[i]
                for j in 0..<d {
                    cumSum[nextBase + j] = cumSum[prevBase + j] + row[j]
                }
            } else {
                for j in 0..<d {
                    cumSum[nextBase + j] = cumSum[prevBase + j]
                }
            }
        }

        var output: [[Double]] = []
        output.reserveCapacity(n)
        for i in 0..<n {
            var row: [Double] = []
            row.reserveCapacity(outCols)
            let fallback = filled[i]
            row.append(contentsOf: fallback)
            for radius in radii {
                let u = max(i - radius, 0)
                let v = min(i + radius + 1, n)
                let w = cumMask[v] - cumMask[u]
                if w > 0 {
                    let invW = 1.0 / Double(w)
                    let uBase = u * d
                    let vBase = v * d
                    for j in 0..<d {
                        row.append((cumSum[vBase + j] - cumSum[uBase + j]) * invW)
                    }
                } else {
                    row.append(contentsOf: fallback)
                }
            }
            output.append(row)
        }
        return output
    }

    /// Builds the 15-column voice-only feature matrix (`evid.py:fe(..., 'voice')`
    /// with `LOUD = False`).
    public static func voiceFeatures(fddt: [VoiceConditioningStep]) -> [[Double]] {
        guard !fddt.isEmpty else { return [] }
        let voicedMask = fddt.map(\.isVoiced)
        let base: [[Double]] = fddt.map { step in
            let s = Double(step.shortSimilarity)
            let l = Double(step.longSimilarity)
            return [s, l, max(s, l)]
        }
        return around(base, voicedMask: voicedMask)
    }

    /// Builds the 50-column voice+lips feature matrix (`evid.py:fe(..., 'both')`).
    /// Missing lip steps beyond `lipFeatures.count` default to `.zero`.
    public static func bothFeatures(
        fddt: [VoiceConditioningStep],
        lipFeatures: [LipFeatureStep]
    ) -> [[Double]] {
        guard !fddt.isEmpty else { return [] }
        let voice = voiceFeatures(fddt: fddt)
        let voicedMask = fddt.map(\.isVoiced)

        var lipBase: [[Double]] = []
        lipBase.reserveCapacity(fddt.count)
        for i in 0..<fddt.count {
            let lip = i < lipFeatures.count ? lipFeatures[i] : .zero
            let s = lip.faceSeen ? 1.0 : 0.0
            let still = (Double(lip.openingMotion) < 0.25 ? 1.0 : 0.0) * s
            lipBase.append([
                s,
                min(max(Double(lip.fit2s), -1.0), 3.0) * s,
                min(max(Double(lip.fit1s), -1.0), 3.0) * s,
                min(max(Double(lip.lipMotion1s), -1.0), 3.0) * s,
                min(max(Double(lip.openingNow), -1.0), 3.0) * s,
                min(max(Double(lip.openingMotion), -1.0), 3.0) * s,
                still,
            ])
        }

        let lipAround = around(lipBase, voicedMask: voicedMask)
        var combined: [[Double]] = []
        combined.reserveCapacity(fddt.count)
        for i in 0..<fddt.count {
            var row: [Double] = []
            row.reserveCapacity(LipVoiceWeights.bothFeatureDimension)
            row.append(contentsOf: voice[i])
            row.append(contentsOf: lipAround[i])
            combined.append(row)
        }
        return combined
    }

    /// Scores every 80 ms step with both the `voice` and `both` logistic heads.
    public func score(
        fddt: [VoiceConditioningStep],
        lipFeatures: [LipFeatureStep]
    ) -> LipVoiceEvidenceScore {
        guard !fddt.isEmpty else {
            return LipVoiceEvidenceScore(voice: [], both: [], faceSeen: [])
        }
        let voiceFeats = Self.voiceFeatures(fddt: fddt)
        let bothFeats = Self.bothFeatures(fddt: fddt, lipFeatures: lipFeatures)

        var voiceScores: [Double] = []
        voiceScores.reserveCapacity(fddt.count)
        var bothScores: [Double] = []
        bothScores.reserveCapacity(fddt.count)
        var faceSeen: [Bool] = []
        faceSeen.reserveCapacity(fddt.count)

        for i in 0..<fddt.count {
            voiceScores.append(weights.voiceHead.score(voiceFeats[i]))
            bothScores.append(weights.bothHead.score(bothFeats[i]))
            faceSeen.append(i < lipFeatures.count ? lipFeatures[i].faceSeen : false)
        }
        return LipVoiceEvidenceScore(voice: voiceScores, both: bothScores, faceSeen: faceSeen)
    }

    /// Scores optional per-step FDDT (`[VoiceConditioningStep?]`) joined across
    /// streamed pieces. Steps where `fddt[t]` is `nil` are marked unvoiced
    /// (so they never distort `around` averages) and forced to `faceSeen = false`
    /// so words centered there always stay.
    public func score(
        fddt: [VoiceConditioningStep?],
        lipFeatures: [LipFeatureStep]
    ) -> LipVoiceEvidenceScore {
        guard !fddt.isEmpty else {
            return LipVoiceEvidenceScore(voice: [], both: [], faceSeen: [])
        }
        let silentStep = VoiceConditioningStep(shortSimilarity: 0, longSimilarity: 0, loudness: 0, voiced: 0)
        var denseFDDT: [VoiceConditioningStep] = []
        denseFDDT.reserveCapacity(fddt.count)
        var maskedLips: [LipFeatureStep] = []
        maskedLips.reserveCapacity(fddt.count)
        for i in 0..<fddt.count {
            if let step = fddt[i] {
                denseFDDT.append(step)
                maskedLips.append(i < lipFeatures.count ? lipFeatures[i] : .zero)
            } else {
                denseFDDT.append(silentStep)
                maskedLips.append(.zero)
            }
        }
        return score(fddt: denseFDDT, lipFeatures: maskedLips)
    }
}

/// One piece of a streamed take's 80 ms FDDT, anchored by its first 16 kHz sample.
public struct FDDTPiece: Sendable, Equatable {
    public let startSample: Int
    public let sampleCount: Int
    public let steps: [VoiceConditioningStep?]

    public init(startSample: Int, sampleCount: Int, steps: [VoiceConditioningStep?]) {
        self.startSample = startSample
        self.sampleCount = sampleCount
        self.steps = steps
    }
}

/// Joins per-piece 80 ms FDDT steps onto a take's shared timeline by each
/// piece's first sample (`1,280` samples per 80 ms step) without recomputing
/// the speaker encoder.
public enum FDDTJoiner {
    public static let samplesPerStep = 1280

    /// Rounds to the nearest 80 ms step boundary (`±40 ms` max seam error) so
    /// non-1280-aligned cuts do not shift pieces up to −80 ms early or
    /// overwrite the previous piece's final step.
    private static func stepIndex(forSample sample: Int) -> Int {
        max(0, (sample + samplesPerStep / 2) / samplesPerStep)
    }

    /// Drops the leading context steps when a piece was re-read with preceding
    /// audio prepended.
    public static func sliceForRetry(
        _ steps: [VoiceConditioningStep?],
        contextSamples: Int
    ) -> [VoiceConditioningStep?] {
        let dropCount = stepIndex(forSample: contextSamples)
        guard dropCount < steps.count else { return [] }
        return Array(steps.dropFirst(dropCount))
    }

    /// Joins `pieces` onto the full take's 80 ms step grid. Returns `[]` if no
    /// piece carries any FDDT step; otherwise uncovered steps remain `nil`.
    public static func join(pieces: [FDDTPiece], totalSamples: Int) -> [VoiceConditioningStep?] {
        var hasAnyStep = false
        var maxStepEnd = stepIndex(forSample: totalSamples)
        for piece in pieces {
            guard !piece.steps.isEmpty else { continue }
            let base = stepIndex(forSample: piece.startSample)
            let spanLimit = piece.sampleCount > 0
                ? min(piece.steps.count, max(0, stepIndex(forSample: piece.startSample + piece.sampleCount) - base))
                : piece.steps.count
            guard spanLimit > 0 else { continue }
            if piece.steps.prefix(spanLimit).contains(where: { $0 != nil }) {
                hasAnyStep = true
            }
            maxStepEnd = max(maxStepEnd, base + spanLimit)
        }
        guard hasAnyStep, maxStepEnd > 0 else { return [] }

        var joined = [VoiceConditioningStep?](repeating: nil, count: maxStepEnd)
        for piece in pieces {
            guard !piece.steps.isEmpty else { continue }
            let base = stepIndex(forSample: piece.startSample)
            let spanLimit = piece.sampleCount > 0
                ? min(piece.steps.count, max(0, stepIndex(forSample: piece.startSample + piece.sampleCount) - base))
                : piece.steps.count
            guard spanLimit > 0 else { continue }
            for localIndex in 0..<spanLimit {
                guard let step = piece.steps[localIndex] else { continue }
                let target = base + localIndex
                if target < joined.count {
                    joined[target] = step
                }
            }
        }
        return joined
    }
}
