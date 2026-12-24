import Foundation

/// Partitions one take (or `<= 12 s` piece) into ear-only spans (where camera
/// pictures are missing, such as when the camera starts late) and audio-visual
/// spans (where the mouth was actually seen).
///
/// Guarantees (REVIEW-1 #8):
/// - Missing pictures are marked explicitly (`faceSeen == false`, zeroed crop
///   pixels — never a frozen face).
/// - Words spoken without pictures (e.g., during the first 0.5 s or 1.0 s while
///   the camera warms up, or when the speaker looks away) are placed into
///   `.earOnly` spans and scored by the ear alone — never handed to the lip
///   reader and never dropped or penalized by missing video.
/// - Words with pictures receive trimmed audio + seen-crop slices aligned to the
///   same clock so the lip reader sees only real frames.
public enum LipVisibilityPlanner {
    /// Minimum fraction of a word's overlapping 25 Hz video slots that must have
    /// `faceSeen == true` for the word to use lip reading.
    public static let defaultMinWordFaceCoverage: Double = 0.5

    /// Maximum leading/trailing unseen frames tolerated when word timestamps are
    /// unavailable (2 frames = 80 ms). Larger gaps without word timestamps fall
    /// back to ear-only so opening words are never dropped.
    public static let maxUntimedEdgeGapFrames: Int = 2

    public enum Span: Sendable, Equatable {
        /// Words without camera pictures: kept and scored by the ear alone.
        case earOnly(text: String, words: [ASRResult.Word])
        /// Contiguous audio + seen 25 Hz crops for lip-assisted joining.
        case audioVisual(
            sampleRange: Range<Int>,
            crops: LipCropSequence,
            todayText: String,
            words: [ASRResult.Word]
        )

        public var isAudioVisual: Bool {
            if case .audioVisual = self { return true }
            return false
        }
    }

    /// Fraction of 25 Hz frames overlapping `word` where `crops.faceSeen` is `true`.
    public static func faceCoverage(
        for word: ASRResult.Word,
        in crops: LipCropSequence
    ) -> Double {
        guard crops.frameCount > 0, crops.faceSeen.count == crops.frameCount else { return 0 }
        let fps = LipCropSequence.targetFPS
        let start = max(0, Int(floor(word.start * fps)))
        let end = min(crops.frameCount, max(start + 1, Int(ceil(word.end * fps))))
        guard start < crops.frameCount, end > start else { return 0 }
        var seen = 0
        for idx in start..<end where crops.faceSeen[idx] {
            seen += 1
        }
        return Double(seen) / Double(end - start)
    }

    /// Plans ear-only and audio-visual spans for a piece whose audio is `samples`
    /// (`sampleRate` Hz), ear transcript is `todayText` (with piece-local
    /// `words`), and aligned 25 Hz crops are `crops`.
    public static func plan(
        samples: [Float],
        sampleRate: Int = 16_000,
        words: [ASRResult.Word],
        todayText: String,
        crops: LipCropSequence?,
        minWordFaceCoverage: Double = defaultMinWordFaceCoverage
    ) -> [Span] {
        guard !samples.isEmpty,
              sampleRate > 0,
              let crops,
              crops.isValid,
              let firstSeen = crops.faceSeen.firstIndex(of: true),
              let lastSeen = crops.faceSeen.lastIndex(of: true) else {
            return [.earOnly(text: todayText, words: words)]
        }

        // Without word timestamps we cannot isolate unseen opening words from
        // seen later words, so only allow lip reading when the face covers the
        // piece edges within a small tolerance; otherwise score by ear alone.
        guard !words.isEmpty else {
            let trailingGap = (crops.frameCount - 1) - lastSeen
            if firstSeen <= maxUntimedEdgeGapFrames,
               trailingGap <= maxUntimedEdgeGapFrames,
               crops.seenFraction >= minWordFaceCoverage {
                return [.audioVisual(
                    sampleRange: 0..<samples.count,
                    crops: crops,
                    todayText: todayText,
                    words: []
                )]
            }
            return [.earOnly(text: todayText, words: [])]
        }

        let wordHasPicture = words.map { faceCoverage(for: $0, in: crops) >= minWordFaceCoverage }
        guard wordHasPicture.contains(true) else {
            return [.earOnly(text: todayText, words: words)]
        }

        let fps = LipCropSequence.targetFPS
        let pieceDuration = Double(samples.count) / Double(sampleRate)

        // Fast path: every word has pictures.
        if wordHasPicture.allSatisfy({ $0 }) {
            let firstSeenSec = Double(firstSeen) / fps
            if firstSeen == 0 || firstSeenSec > words[0].start {
                return [.audioVisual(
                    sampleRange: 0..<samples.count,
                    crops: crops,
                    todayText: todayText,
                    words: words
                )]
            }
            // Trim silent leading unseen frames before word 0 starts so the lip
            // reader never encodes blank warm-up frames.
            let sampleStart = min(samples.count - 1, max(0, Int((firstSeenSec * Double(sampleRate)).rounded())))
            if let sliced = crops.slice(frameRange: firstSeen..<crops.frameCount),
               sampleStart < samples.count {
                let shiftedWords = shiftWords(words, bySeconds: -firstSeenSec)
                return [.audioVisual(
                    sampleRange: sampleStart..<samples.count,
                    crops: sliced,
                    todayText: todayText,
                    words: shiftedWords
                )]
            }
            return [.audioVisual(
                sampleRange: 0..<samples.count,
                crops: crops,
                todayText: todayText,
                words: words
            )]
        }

        // Group consecutive words with the same visual coverage flag.
        var runs: [(visual: Bool, range: Range<Int>)] = []
        var runStart = 0
        for idx in 1..<words.count {
            if wordHasPicture[idx] != wordHasPicture[runStart] {
                runs.append((wordHasPicture[runStart], runStart..<idx))
                runStart = idx
            }
        }
        runs.append((wordHasPicture[runStart], runStart..<words.count))

        var spans: [Span] = []
        spans.reserveCapacity(runs.count)

        for run in runs {
            let runWords = Array(words[run.range])
            let runText = runWords
                .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")

            guard run.visual else {
                spans.append(.earOnly(text: runText, words: runWords))
                continue
            }

            let lo = run.range.lowerBound
            let hi = run.range.upperBound
            let firstWordStart = max(0.0, runWords[0].start)
            let lastWordEnd = min(pieceDuration, max(firstWordStart, runWords[runWords.count - 1].end))

            // Choose boundaries strictly outside adjacent ear-only words.
            var startSec: Double
            if lo == 0 {
                startSec = 0.0
            } else {
                let prevEnd = max(0.0, words[lo - 1].end)
                startSec = prevEnd <= firstWordStart
                    ? 0.5 * (prevEnd + firstWordStart)
                    : firstWordStart
            }

            var endSec: Double
            if hi == words.count {
                endSec = pieceDuration
            } else {
                let nextStart = min(pieceDuration, words[hi].start)
                endSec = lastWordEnd <= nextStart
                    ? 0.5 * (lastWordEnd + nextStart)
                    : lastWordEnd
            }

            // Trim any leading unseen frames inside [startSec, firstWordStart]
            // so the visual span starts cleanly on a real seen picture.
            let rawStartFrame = max(0, min(crops.frameCount - 1, Int(floor(startSec * fps))))
            let rawEndFrame = max(rawStartFrame + 1, min(crops.frameCount, Int(ceil(endSec * fps))))
            var frameStart = rawStartFrame
            if let localFirstSeen = crops.faceSeen[rawStartFrame..<rawEndFrame].firstIndex(of: true) {
                let localFirstSeenSec = Double(localFirstSeen) / fps
                if localFirstSeenSec <= firstWordStart {
                    frameStart = localFirstSeen
                    startSec = max(startSec, localFirstSeenSec)
                }
            }
            var frameEnd = rawEndFrame
            if let localLastSeen = crops.faceSeen[frameStart..<rawEndFrame].lastIndex(of: true) {
                let localLastSeenEnd = localLastSeen + 1
                let localLastSeenEndSec = Double(localLastSeenEnd) / fps
                if localLastSeenEndSec >= lastWordEnd {
                    frameEnd = localLastSeenEnd
                    endSec = min(endSec, localLastSeenEndSec)
                }
            }

            let sampleStart = max(0, min(samples.count, Int((startSec * Double(sampleRate)).rounded())))
            let sampleEnd = max(sampleStart, min(samples.count, Int((endSec * Double(sampleRate)).rounded())))

            if sampleEnd > sampleStart,
               frameEnd > frameStart,
               let subCrops = crops.slice(frameRange: frameStart..<frameEnd) {
                spans.append(.audioVisual(
                    sampleRange: sampleStart..<sampleEnd,
                    crops: subCrops,
                    todayText: runText,
                    words: shiftWords(runWords, bySeconds: -startSec)
                ))
            } else {
                spans.append(.earOnly(text: runText, words: runWords))
            }
        }

        return spans
    }

    private static func shiftWords(_ words: [ASRResult.Word], bySeconds delta: Double) -> [ASRResult.Word] {
        words.map { word in
            let s = max(0.0, word.start + delta)
            let e = max(s, word.end + delta)
            return ASRResult.Word(text: word.text, start: s, end: e, confidence: word.confidence)
        }
    }
}
