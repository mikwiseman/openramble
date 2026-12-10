import Foundation

/// Locally learned on-device voiceprint for pause-only Voice Lock.
///
/// Holds a single 256-float L2-normalized WeSpeaker embedding (~1 KB) plus
/// enrollment progress and the microphone UID it was learned on. Stored only
/// on this Mac, excluded from backups, and removable in one click.
public struct VoiceLockProfile: Codable, Sendable, Equatable {
    public var embedding: [Float]
    public var enrolledSeconds: Double
    public var sampleCount: Int
    public var enrolledDeviceUID: String?
    public var updatedAt: Date

    public init(
        embedding: [Float],
        enrolledSeconds: Double,
        sampleCount: Int,
        enrolledDeviceUID: String?,
        updatedAt: Date = Date()
    ) {
        self.embedding = embedding
        self.enrolledSeconds = enrolledSeconds
        self.sampleCount = sampleCount
        self.enrolledDeviceUID = enrolledDeviceUID
        self.updatedAt = updatedAt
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

/// Pure, deterministic policy for auto-learned pause-only Voice Lock.
///
/// Raw microphone audio is never modified before recognition. Once 12 seconds
/// of clean solo speech have been learned on the active microphone, emitted
/// takes are suppressed only when speaker similarity falls below `theta` and
/// none of the fail-open safety gates apply (short take, near-zero level,
/// whispered speech, microphone switch, or unavailable similarity).
public struct VoiceLockGate: Sendable, Equatable {
    public static let embeddingDimension = 256
    public static let defaultTheta: Float = 0.20
    public static let defaultRequiredEnrolledSeconds: Double = 12.0
    public static let defaultMinVoicedSeconds: Double = 0.45
    public static let defaultQuietFloorDBFS: Double = -78.0
    public static let defaultWhisperVoicingCeiling: Double = 0.85
    public static let defaultWhisperFlatnessFloor: Double = 0.22
    public static let defaultMinEnrollmentVoicedSeconds: Double = 1.5
    public static let defaultMinEnrollmentRMSDBFS: Double = -48.0
    public static let defaultMinEnrollmentVoicingRatio: Double = 4.0

    public let theta: Float
    public let requiredEnrolledSeconds: Double
    public let minVoicedSeconds: Double
    public let quietFloorDBFS: Double
    public let whisperVoicingCeiling: Double
    public let whisperFlatnessFloor: Double
    public let minEnrollmentVoicedSeconds: Double
    public let minEnrollmentRMSDBFS: Double
    public let minEnrollmentVoicingRatio: Double

    public init(
        theta: Float = defaultTheta,
        requiredEnrolledSeconds: Double = defaultRequiredEnrolledSeconds,
        minVoicedSeconds: Double = defaultMinVoicedSeconds,
        quietFloorDBFS: Double = defaultQuietFloorDBFS,
        whisperVoicingCeiling: Double = defaultWhisperVoicingCeiling,
        whisperFlatnessFloor: Double = defaultWhisperFlatnessFloor,
        minEnrollmentVoicedSeconds: Double = defaultMinEnrollmentVoicedSeconds,
        minEnrollmentRMSDBFS: Double = defaultMinEnrollmentRMSDBFS,
        minEnrollmentVoicingRatio: Double = defaultMinEnrollmentVoicingRatio
    ) {
        self.theta = theta
        self.requiredEnrolledSeconds = requiredEnrolledSeconds
        self.minVoicedSeconds = minVoicedSeconds
        self.quietFloorDBFS = quietFloorDBFS
        self.whisperVoicingCeiling = whisperVoicingCeiling
        self.whisperFlatnessFloor = whisperFlatnessFloor
        self.minEnrollmentVoicedSeconds = minEnrollmentVoicedSeconds
        self.minEnrollmentRMSDBFS = minEnrollmentRMSDBFS
        self.minEnrollmentVoicingRatio = minEnrollmentVoicingRatio
    }

    /// True when a take is clean, voiced, and long enough to update the
    /// rolling voiceprint without needing an explicit enrollment wizard.
    public func isCleanEnrollmentCandidate(stats: VoiceLockAudioStats) -> Bool {
        stats.voicedSeconds.isFinite
            && stats.rmsDBFS.isFinite
            && stats.voicingRatio.isFinite
            && stats.voicedSeconds >= minEnrollmentVoicedSeconds
            && stats.rmsDBFS >= minEnrollmentRMSDBFS
            && stats.voicingRatio >= minEnrollmentVoicingRatio
    }

    /// Updates or starts the rolling L2-normalized voiceprint from a clean solo
    /// take. Returns `nil` when the take is unsuitable or the embedding is
    /// malformed. Switching microphones starts clean re-adaptation on the new
    /// device while keeping gating fail-open until `requiredEnrolledSeconds`.
    public func enroll(
        profile: VoiceLockProfile?,
        embedding: [Float],
        stats: VoiceLockAudioStats,
        activeDeviceUID: String?,
        now: Date = Date()
    ) -> VoiceLockProfile? {
        guard isCleanEnrollmentCandidate(stats: stats),
              embedding.count == Self.embeddingDimension,
              let normalized = SpeakerClustering.l2Normalize(embedding) else {
            return nil
        }

        if let existing = profile,
           existing.embedding.count == Self.embeddingDimension,
           existing.embedding.allSatisfy(\.isFinite),
           existing.enrolledDeviceUID == activeDeviceUID {
            if existing.isReady(requiredSeconds: requiredEnrolledSeconds) {
                return existing
            }
            let prevWeight = Float(max(0.1, existing.enrolledSeconds))
            let newWeight = Float(max(0.1, stats.voicedSeconds))
            let totalWeight = prevWeight + newWeight
            var blended = [Float](repeating: 0, count: Self.embeddingDimension)
            for i in 0..<Self.embeddingDimension {
                blended[i] = (existing.embedding[i] * prevWeight + normalized[i] * newWeight) / totalWeight
            }
            guard let updatedEmbedding = SpeakerClustering.l2Normalize(blended) else {
                return nil
            }
            return VoiceLockProfile(
                embedding: updatedEmbedding,
                enrolledSeconds: existing.enrolledSeconds + stats.voicedSeconds,
                sampleCount: existing.sampleCount + 1,
                enrolledDeviceUID: activeDeviceUID,
                updatedAt: now
            )
        }

        return VoiceLockProfile(
            embedding: normalized,
            enrolledSeconds: stats.voicedSeconds,
            sampleCount: 1,
            enrolledDeviceUID: activeDeviceUID,
            updatedAt: now
        )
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
        if stats.voicingRatio.isFinite,
           stats.spectralFlatness.isFinite,
           stats.voicingRatio < whisperVoicingCeiling,
           stats.spectralFlatness > whisperFlatnessFloor {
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

    private static func percentile95(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let position = 0.95 * Double(sorted.count - 1)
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

/// Strictly on-device JSON persistence for the auto-learned Voice Lock profile
/// (`voice-lock-profile.json`). Excluded from cloud backup; never logged.
public struct VoiceLockProfileStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() -> VoiceLockProfile? {
        guard let data = FileManager.default.contents(atPath: fileURL.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let profile = try? decoder.decode(VoiceLockProfile.self, from: data),
              profile.embedding.count == VoiceLockGate.embeddingDimension,
              profile.embedding.allSatisfy(\.isFinite),
              profile.enrolledSeconds.isFinite else {
            return nil
        }
        return profile
    }

    public func save(_ profile: VoiceLockProfile) throws {
        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var folderURL = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folderURL.setResourceValues(values)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(profile)
        try data.write(to: fileURL, options: .atomic)
        var file = fileURL
        try? file.setResourceValues(values)
    }

    public func clear() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try FileManager.default.removeItem(at: fileURL)
    }
}
