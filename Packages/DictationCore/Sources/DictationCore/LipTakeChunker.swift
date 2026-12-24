import Foundation

/// Cuts long dictation takes at pauses into contiguous, non-overlapping pieces
/// of at most `12.0 s` so each piece stays within FLARE's proven length limit
/// and can be lip-read and joined piece by piece (REVIEW-1 #7).
///
/// Short takes (`<= 12.0 s`, including 0.3 s takes) pass through uncut as one
/// piece. Longer takes (including 60 s and 90 s takes) prefer inter-word pauses
/// (`>= 150 ms` gaps with lowest 200 ms acoustic loudness), then inter-word
/// boundaries, then the quietest 200 ms `LoudnessEnvelope` frame within the
/// search window — guaranteeing every resulting piece is `<= 12.0 s` and every
/// ear word belongs to exactly one piece.
public enum LipTakeChunker {
    /// Maximum length of one lip-reading piece in seconds (REVIEW-1 #7).
    public static let maxPieceSeconds: Double = 12.0
    public static let defaultSampleRate: Int = 16_000

    private static let targetFillRatio: Double = 0.8
    private static let maxShiftSeconds: Double = 2.5
    private static let minPieceSeconds: Double = 2.0
    private static let minPauseGapSeconds: Double = 0.15
    private static let smoothHalfWindowFrames: Int = 5

    public struct Piece: Sendable, Equatable {
        public let index: Int
        public let sampleRange: Range<Int>
        public let startSeconds: Double
        public let endSeconds: Double
        /// Word timings shifted to piece-local time (`0 ..< durationSeconds`).
        public let words: [ASRResult.Word]
        /// Ear transcript for this piece.
        public let todayText: String

        public var durationSeconds: Double { endSeconds - startSeconds }

        public init(
            index: Int,
            sampleRange: Range<Int>,
            startSeconds: Double,
            endSeconds: Double,
            words: [ASRResult.Word],
            todayText: String
        ) {
            self.index = index
            self.sampleRange = sampleRange
            self.startSeconds = startSeconds
            self.endSeconds = endSeconds
            self.words = words
            self.todayText = todayText
        }
    }

    public static func chunk(
        samples: [Float],
        words: [ASRResult.Word],
        todayText: String,
        sampleRate: Int = defaultSampleRate,
        maxPieceSeconds: Double = maxPieceSeconds
    ) -> [Piece] {
        guard !samples.isEmpty, sampleRate > 0, maxPieceSeconds > 0 else { return [] }
        let total = samples.count
        let sr = Double(sampleRate)
        let maxSamples = max(1, Int((maxPieceSeconds * sr).rounded(.down)))

        if total <= maxSamples {
            return [Piece(
                index: 0,
                sampleRange: 0..<total,
                startSeconds: 0,
                endSeconds: Double(total) / sr,
                words: words,
                todayText: todayText
            )]
        }

        let (envelope, frameSize) = computeEnvelope(samples: samples, sampleRate: sampleRate)
        let ranges = planRanges(
            totalSamples: total,
            maxSamples: maxSamples,
            sampleRate: sampleRate,
            envelope: envelope,
            frameSize: frameSize,
            words: words
        )

        var pieceWords = [[ASRResult.Word]](repeating: [], count: ranges.count)
        if !words.isEmpty {
            for word in words {
                let mid = 0.5 * (word.start + word.end)
                let midSample = Int((mid * sr).rounded())
                let pieceIndex = pieceIndex(forSample: midSample, in: ranges)
                let pieceStartSec = Double(ranges[pieceIndex].lowerBound) / sr
                let pieceDurSec = Double(ranges[pieceIndex].count) / sr
                let localStart = max(0.0, min(pieceDurSec, word.start - pieceStartSec))
                let localEnd = max(localStart, min(pieceDurSec, word.end - pieceStartSec))
                pieceWords[pieceIndex].append(ASRResult.Word(
                    text: word.text,
                    start: localStart,
                    end: localEnd,
                    confidence: word.confidence
                ))
            }
        }

        let untimedFallbackTexts: [String] = words.isEmpty
            ? distributeUntimedText(todayText, across: ranges, totalSamples: total)
            : []

        return ranges.enumerated().map { idx, range in
            let text: String
            if !words.isEmpty {
                text = pieceWords[idx]
                    .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
            } else {
                text = untimedFallbackTexts[idx]
            }
            return Piece(
                index: idx,
                sampleRange: range,
                startSeconds: Double(range.lowerBound) / sr,
                endSeconds: Double(range.upperBound) / sr,
                words: pieceWords[idx],
                todayText: text
            )
        }
    }

    // MARK: - Pause-guided range planning

    private static func computeEnvelope(samples: [Float], sampleRate: Int) -> ([Float], Int) {
        if sampleRate == defaultSampleRate {
            var env = LoudnessEnvelope()
            for s in samples { env.push(s) }
            return (env.finish(), LoudnessEnvelope.frame)
        }
        let frameSize = max(1, sampleRate / 50)
        var frames: [Float] = []
        frames.reserveCapacity((samples.count + frameSize - 1) / frameSize)
        var idx = 0
        while idx < samples.count {
            let end = min(samples.count, idx + frameSize)
            var sumSq: Float = 0
            for i in idx..<end {
                let v = samples[i]
                sumSq += v * v
            }
            frames.append((sumSq / Float(end - idx)).squareRoot())
            idx = end
        }
        return (frames, frameSize)
    }

    private static func planRanges(
        totalSamples: Int,
        maxSamples: Int,
        sampleRate: Int,
        envelope: [Float],
        frameSize: Int,
        words: [ASRResult.Word]
    ) -> [Range<Int>] {
        let sr = Double(sampleRate)
        let maxShift = Int((maxShiftSeconds * sr).rounded())
        let minPiece = Int((minPieceSeconds * sr).rounded())

        func localLoudness(atSample sample: Int) -> Float {
            guard !envelope.isEmpty else { return 0 }
            let frame = max(0, min(envelope.count - 1, sample / frameSize))
            let a = max(0, frame - smoothHalfWindowFrames)
            let b = min(envelope.count, frame + smoothHalfWindowFrames + 1)
            var sum: Float = 0
            for f in a..<b { sum += envelope[f] }
            return sum / Float(max(1, b - a))
        }

        // Precompute inter-word gap candidates: (midpointSample, gapDurationSeconds).
        var wordBoundaries: [(sample: Int, gapSeconds: Double, loudness: Float)] = []
        if words.count >= 2 {
            wordBoundaries.reserveCapacity(words.count - 1)
            for i in 0..<(words.count - 1) {
                let gapStart = words[i].end
                let gapEnd = words[i + 1].start
                let gapSec = max(0.0, gapEnd - gapStart)
                let midSec = gapEnd >= gapStart ? 0.5 * (gapStart + gapEnd) : gapStart
                let midSample = max(1, min(totalSamples - 1, Int((midSec * sr).rounded())))
                wordBoundaries.append((midSample, gapSec, localLoudness(atSample: midSample)))
            }
        }

        var ranges: [Range<Int>] = []
        var start = 0
        while totalSamples - start > maxSamples {
            let remaining = totalSamples - start
            let piecesLeft = max(2, Int(ceil(Double(remaining) / (targetFillRatio * Double(maxSamples)))))
            let evenPiece = remaining / piecesLeft
            let evenTarget = start + evenPiece

            let minStep = min(minPiece, max(1, remaining / 2))
            let hi = min(start + maxSamples, min(evenTarget + maxShift, totalSamples - 1))
            let lo = min(hi, max(start + minStep, evenTarget - maxShift))

            let cutSample = chooseCutSample(
                in: lo...hi,
                evenTarget: evenTarget,
                wordBoundaries: wordBoundaries,
                envelope: envelope,
                frameSize: frameSize,
                localLoudness: localLoudness
            )
            ranges.append(start..<cutSample)
            start = cutSample
        }
        if start < totalSamples {
            ranges.append(start..<totalSamples)
        }
        return ranges
    }

    private static func chooseCutSample(
        in window: ClosedRange<Int>,
        evenTarget: Int,
        wordBoundaries: [(sample: Int, gapSeconds: Double, loudness: Float)],
        envelope: [Float],
        frameSize: Int,
        localLoudness: (Int) -> Float
    ) -> Int {
        // Priority 1: genuine inter-word pauses (>= 150 ms) in the search window.
        let inWindow = wordBoundaries.filter { window.contains($0.sample) }
        let realPauses = inWindow.filter { $0.gapSeconds >= minPauseGapSeconds }
        if let bestPause = realPauses.min(by: { lhs, rhs in
            if abs(lhs.loudness - rhs.loudness) > 1e-4 {
                return lhs.loudness < rhs.loudness
            }
            if abs(lhs.gapSeconds - rhs.gapSeconds) > 0.05 {
                return lhs.gapSeconds > rhs.gapSeconds
            }
            return abs(lhs.sample - evenTarget) < abs(rhs.sample - evenTarget)
        }) {
            return bestPause.sample
        }

        // Priority 2: any inter-word boundary in the search window (never split a word).
        if let bestWordEdge = inWindow.min(by: { lhs, rhs in
            if abs(lhs.loudness - rhs.loudness) > 1e-4 {
                return lhs.loudness < rhs.loudness
            }
            return abs(lhs.sample - evenTarget) < abs(rhs.sample - evenTarget)
        }) {
            return bestWordEdge.sample
        }

        // Priority 3: quietest 200 ms LoudnessEnvelope frame inside the window.
        guard !envelope.isEmpty else { return min(max(evenTarget, window.lowerBound), window.upperBound) }
        let firstFrame = max(0, (window.lowerBound + frameSize - 1) / frameSize)
        let lastFrame = min(envelope.count - 1, window.upperBound / frameSize)
        guard firstFrame <= lastFrame else {
            return min(max(evenTarget, window.lowerBound), window.upperBound)
        }
        var bestSample = firstFrame * frameSize
        var bestLoudness = localLoudness(bestSample)
        var bestDist = abs(bestSample - evenTarget)
        if firstFrame < lastFrame {
            for f in (firstFrame + 1)...lastFrame {
                let sample = f * frameSize
                let loud = localLoudness(sample)
                let dist = abs(sample - evenTarget)
                if loud < bestLoudness - 1e-5
                    || (abs(loud - bestLoudness) <= 1e-5 && dist < bestDist) {
                    bestSample = sample
                    bestLoudness = loud
                    bestDist = dist
                }
            }
        }
        return min(max(bestSample, window.lowerBound), window.upperBound)
    }

    private static func pieceIndex(forSample sample: Int, in ranges: [Range<Int>]) -> Int {
        for (idx, range) in ranges.enumerated() where range.contains(sample) {
            return idx
        }
        return sample < ranges[0].lowerBound ? 0 : ranges.count - 1
    }

    private static func distributeUntimedText(
        _ text: String,
        across ranges: [Range<Int>],
        totalSamples: Int
    ) -> [String] {
        let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty, totalSamples > 0 else {
            return [String](repeating: "", count: ranges.count)
        }
        var out = [String](repeating: "", count: ranges.count)
        var cursor = 0
        for (idx, range) in ranges.enumerated() {
            let targetEnd: Int
            if idx == ranges.count - 1 {
                targetEnd = tokens.count
            } else {
                let fraction = Double(range.upperBound) / Double(totalSamples)
                targetEnd = max(cursor, min(tokens.count, Int((fraction * Double(tokens.count)).rounded())))
            }
            if targetEnd > cursor {
                out[idx] = tokens[cursor..<targetEnd].joined(separator: " ")
                cursor = targetEnd
            }
        }
        return out
    }
}
