import Foundation

/// Pure face-run detection and lip-audio alignment correlation (`own.py:runs`,
/// `own.py:fit`, `decide.py:delays`, `form2.py`).
public enum LipSyncMetrics {
    /// Finds contiguous stretches where the face is seen, bridging gaps under
    /// 0.2 s (radius-2 dilation of the 25 fps boolean mask) and keeping runs of
    /// at least `minLength` pictures whose raw seen fraction strictly exceeds
    /// `minSeenFraction` (`own.py:runs`).
    public static func faceSeenRuns(
        seen: [Bool],
        minLength: Int = 40,
        minSeenFraction: Double = 0.85
    ) -> [Range<Int>] {
        let count = seen.count
        guard count > 0, minLength > 0 else { return [] }

        var dilated = [Bool](repeating: false, count: count)
        for i in 0..<count {
            let lo = max(0, i - 2)
            let hi = min(count - 1, i + 2)
            var anySeen = false
            for k in lo...hi where seen[k] {
                anySeen = true
                break
            }
            dilated[i] = anySeen
        }

        var runs: [Range<Int>] = []
        var i = 0
        while i < count {
            if !dilated[i] {
                i += 1
                continue
            }
            let start = i
            var rawSeenCount = 0
            while i < count && dilated[i] {
                if seen[i] { rawSeenCount += 1 }
                i += 1
            }
            let length = i - start
            if length >= minLength, Double(rawSeenCount) / Double(length) > minSeenFraction {
                runs.append(start..<i)
            }
        }
        return runs
    }

    /// Builds the 25 fps teaching mask (`seen && voice >= 0`): each 80 ms
    /// `voiceEvidence` step covers two 40 ms pictures (`i / 2`). Steps outside
    /// `voiceEvidence` or marked invalid in `validFDDT` never teach.
    public static func teachingMask(
        seen: [Bool],
        voiceEvidence: [Double],
        validFDDT: [Bool]? = nil,
        minVoiceEvidence: Double = 0.0
    ) -> [Bool] {
        guard !seen.isEmpty, !voiceEvidence.isEmpty else {
            return [Bool](repeating: false, count: seen.count)
        }
        var mask = [Bool](repeating: false, count: seen.count)
        for i in 0..<seen.count {
            guard seen[i] else { continue }
            let step = i / 2
            guard step < voiceEvidence.count else { continue }
            if let validFDDT, step >= validFDDT.count || !validFDDT[step] {
                continue
            }
            let ev = voiceEvidence[step]
            if ev.isFinite && ev >= minVoiceEvidence {
                mask[i] = true
            }
        }
        return mask
    }

    /// Global centered correlation of lip and ear embeddings over two equal-length
    /// frame windows (`own.py:fit`).
    public static func windowFit(
        lips: LipAudioEmbedding,
        lipRange: Range<Int>,
        ear: LipAudioEmbedding,
        earRange: Range<Int>
    ) -> Double {
        let length = lipRange.count
        let dim = min(lips.dimension, ear.dimension)
        guard length > 0,
              earRange.count == length,
              dim > 0,
              lipRange.lowerBound >= 0,
              lipRange.upperBound <= lips.frameCount,
              earRange.lowerBound >= 0,
              earRange.upperBound <= ear.frameCount else {
            return 0
        }

        let invLength = 1.0 / Double(length)
        var meanP = [Double](repeating: 0, count: dim)
        var meanQ = [Double](repeating: 0, count: dim)
        for offset in 0..<length {
            let lp = lipRange.lowerBound + offset
            let eq = earRange.lowerBound + offset
            for j in 0..<dim {
                meanP[j] += Double(lips[lp, j])
                meanQ[j] += Double(ear[eq, j])
            }
        }
        for j in 0..<dim {
            meanP[j] *= invLength
            meanQ[j] *= invLength
        }

        var xy = 0.0
        var xx = 0.0
        var yy = 0.0
        for offset in 0..<length {
            let lp = lipRange.lowerBound + offset
            let eq = earRange.lowerBound + offset
            for j in 0..<dim {
                let dp = Double(lips[lp, j]) - meanP[j]
                let dq = Double(ear[eq, j]) - meanQ[j]
                xy += dp * dq
                xx += dp * dp
                yy += dq * dq
            }
        }
        return xy / sqrt(xx * yy + 1e-6)
    }
}

/// Incremental, `Codable` lip-audio delay estimator and Form 2 Guard 2 tracker.
///
/// Accumulates run-length-weighted fit curves across one or more owner
/// dictations (`decide.py:delays`, `form2.py`, `LIPS.md` Job 1). Positive delay
/// `+k` means audio arrives `k` pictures (at 25 fps) later than the video;
/// shifting lips forward by `+k` aligns them with the audio.
///
/// Guard 2: lips join only when:
/// 1. At least 30 s (`750` pictures) of qualifying speech have been collected,
/// 2. Best fit over `delayRange` (default `-10...10`) is at least `0.12`, and
/// 3. The best delay is strictly inside the range (not `minDelay` or `maxDelay`).
///
/// Memory is capped at the last 60 s (`1,500` pictures): once `totalFrames`
/// exceeds `1,500`, sums and count are scaled down to `1,500` so changed delays
/// or broken lip fit are learned and forgotten naturally.
public struct LipDelayCalibration: Codable, Sendable, Equatable {
    public static let defaultDelayRange: ClosedRange<Int> = -10...10
    public static let defaultMinRunLength = 40
    public static let defaultMinBestFit: Double = 0.12
    /// 30 seconds at 25 pictures/second (`ANSWERS.md` point 2).
    public static let defaultMinProvenFrames = 750
    /// 60 seconds rolling memory cap at 25 pictures/second (`ANSWERS.md` point 2).
    public static let defaultMemoryFrames = 1500

    public let minDelay: Int
    public let maxDelay: Int
    public private(set) var totalFrames: Int
    public private(set) var weightedFitSums: [Double]

    public var delayRange: ClosedRange<Int> { minDelay...maxDelay }
    public var secondsCollected: Double { Double(totalFrames) / 25.0 }

    public init(delayRange: ClosedRange<Int> = defaultDelayRange) {
        self.minDelay = delayRange.lowerBound
        self.maxDelay = delayRange.upperBound
        self.totalFrames = 0
        self.weightedFitSums = [Double](repeating: 0, count: delayRange.count)
    }

    public var meanFits: [Double]? {
        guard totalFrames > 0 else { return nil }
        let invTotal = 1.0 / Double(totalFrames)
        return weightedFitSums.map { $0 * invTotal }
    }

    /// Best `(delayPictures, fit)` across `delayRange` (earliest delay wins
    /// ties, matching `np.argmax`).
    public var bestResult: (delayPictures: Int, fit: Double)? {
        guard let fits = meanFits, !fits.isEmpty else { return nil }
        var bestIdx = 0
        var bestVal = fits[0]
        for idx in 1..<fits.count where fits[idx] > bestVal {
            bestVal = fits[idx]
            bestIdx = idx
        }
        return (delayPictures: minDelay + bestIdx, fit: bestVal)
    }

    public var bestDelayPictures: Int { bestResult?.delayPictures ?? 0 }
    public var bestFit: Double { bestResult?.fit ?? 0 }

    /// Form 2 Guard 2: whether film and sound have proven to fit for this
    /// person and camera (`totalFrames >= minFrames`, `bestFit >= minBestFit`,
    /// and an interior peak when `requireInteriorPeak` is true).
    public func isProven(
        minBestFit: Double = defaultMinBestFit,
        minFrames: Int = defaultMinProvenFrames,
        requireInteriorPeak: Bool = true
    ) -> Bool {
        guard totalFrames >= minFrames,
              let best = bestResult,
              best.fit.isFinite,
              best.fit >= minBestFit else {
            return false
        }
        if requireInteriorPeak && minDelay < maxDelay {
            guard best.delayPictures > minDelay && best.delayPictures < maxDelay else {
                return false
            }
        }
        return true
    }

    /// Adds one take's embeddings and face-seen (or teaching) mask to the
    /// running calibration, capping memory at `maxMemoryFrames` (`1,500`).
    public mutating func add(
        lips: LipAudioEmbedding,
        ear: LipAudioEmbedding,
        seen: [Bool],
        minRunLength: Int = defaultMinRunLength,
        maxMemoryFrames: Int = defaultMemoryFrames
    ) {
        let runs = LipSyncMetrics.faceSeenRuns(seen: seen, minLength: minRunLength)
        let delayCount = maxDelay - minDelay + 1
        guard weightedFitSums.count == delayCount else { return }

        for run in runs {
            let start = run.lowerBound
            let end = min(run.upperBound, lips.frameCount, ear.frameCount)
            let n = end - start
            guard n >= minRunLength else { continue }

            let weight = Double(n)
            for offset in 0..<delayCount {
                let k = minDelay + offset
                let lipStart = start + max(0, -k)
                let lipEnd = start + n - max(0, k)
                let earStart = start + max(0, k)
                let earEnd = start + n - max(0, -k)
                guard lipStart < lipEnd, earStart < earEnd else { continue }
                let fit = LipSyncMetrics.windowFit(
                    lips: lips,
                    lipRange: lipStart..<lipEnd,
                    ear: ear,
                    earRange: earStart..<earEnd
                )
                weightedFitSums[offset] += weight * fit
            }
            totalFrames += n
        }
        capMemory(maxFrames: maxMemoryFrames)
    }

    /// Adds only moments where a face is seen AND voice evidence is at least
    /// `minVoiceEvidence` (each 80 ms step covering 2 pictures).
    public mutating func add(
        lips: LipAudioEmbedding,
        ear: LipAudioEmbedding,
        seen: [Bool],
        voiceEvidence: [Double],
        validFDDT: [Bool]? = nil,
        minVoiceEvidence: Double = 0.0,
        minRunLength: Int = defaultMinRunLength,
        maxMemoryFrames: Int = defaultMemoryFrames
    ) {
        let mask = LipSyncMetrics.teachingMask(
            seen: seen,
            voiceEvidence: voiceEvidence,
            validFDDT: validFDDT,
            minVoiceEvidence: minVoiceEvidence
        )
        add(
            lips: lips,
            ear: ear,
            seen: mask,
            minRunLength: minRunLength,
            maxMemoryFrames: maxMemoryFrames
        )
    }

    /// Merges another calibration over the same delay range.
    public mutating func merge(
        _ other: LipDelayCalibration,
        maxMemoryFrames: Int = defaultMemoryFrames
    ) {
        guard minDelay == other.minDelay,
              maxDelay == other.maxDelay,
              weightedFitSums.count == other.weightedFitSums.count,
              other.totalFrames > 0 else {
            return
        }
        for i in weightedFitSums.indices {
            weightedFitSums[i] += other.weightedFitSums[i]
        }
        totalFrames += other.totalFrames
        capMemory(maxFrames: maxMemoryFrames)
    }

    private mutating func capMemory(maxFrames: Int) {
        guard maxFrames > 0, totalFrames > maxFrames else { return }
        let scale = Double(maxFrames) / Double(totalFrames)
        for i in weightedFitSums.indices {
            weightedFitSums[i] *= scale
        }
        totalFrames = maxFrames
    }
}
