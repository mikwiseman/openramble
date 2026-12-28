import Foundation
@testable import DictationCore

/// Structured delta-debugging shrinker: reduces any failing `TakeSpec` to the smallest take
/// that still violates the exact same law (and cause ID).
public enum TakeShrinker {
    public struct ShrunkFinding: Sendable {
        public let originalSeed: UInt64
        public let spec: TakeSpec
        public let result: TakeExecutionResult
        public let violation: LawViolation
        public let cause: CauseKey
        public let shrinkSteps: Int
    }

    @MainActor
    public static func shrink(
        _ initial: TakeSpec,
        targetLaw: TakeLaw,
        targetCauseID: String? = nil,
        maxEvaluations: Int = 80
    ) async -> ShrunkFinding? {
        var best = initial
        var bestRes = await TakeRunner.run(best)
        guard let initialViolation = TakeLawChecker.check(best, result: bestRes, laws: [targetLaw]).first else {
            return nil
        }
        var bestViolation = initialViolation
        var bestCause = CauseClassifier.classify(best, result: bestRes, violation: initialViolation)
        let wantedCause = targetCauseID ?? bestCause.id
        var evals = 1

        func tryCandidate(_ candidate: TakeSpec) async -> Bool {
            guard evals < maxEvaluations else { return false }
            evals += 1
            let res = await TakeRunner.run(candidate)
            let viols = TakeLawChecker.check(candidate, result: res, laws: [targetLaw])
            guard let v = viols.first else { return false }
            let c = CauseClassifier.classify(candidate, result: res, violation: v)
            if c.id == wantedCause || targetCauseID == nil {
                best = candidate
                bestRes = res
                bestViolation = v
                bestCause = c
                return true
            }
            return false
        }

        // Phase 1: Drop optional subsystems that are irrelevant to the failure.
        if best.script.camera != nil {
            var cand = best
            cand.script.camera = nil
            _ = await tryCandidate(cand)
        }
        if best.script.preliminaryFirstListen != nil {
            var cand = best
            cand.script.preliminaryFirstListen = nil
            _ = await tryCandidate(cand)
        }
        if !best.script.taughtDictionary.isEmpty {
            var cand = best
            cand.script.taughtDictionary = []
            _ = await tryCandidate(cand)
        }
        if best.script.cleaner != nil {
            var cand = best
            cand.script.cleaner = nil
            _ = await tryCandidate(cand)
        }
        if best.script.whisper != nil {
            var cand = best
            cand.script.whisper = nil
            _ = await tryCandidate(cand)
        }
        if best.script.englishPlain != nil {
            var cand = best
            cand.script.englishPlain = nil
            _ = await tryCandidate(cand)
        }
        if best.script.russianPlain != nil {
            var cand = best
            cand.script.russianPlain = nil
            _ = await tryCandidate(cand)
        }
        if best.script.englishWriter != nil {
            var cand = best
            cand.script.englishWriter = nil
            _ = await tryCandidate(cand)
        }
        if best.script.russianLeading != nil {
            var cand = best
            cand.script.russianLeading = nil
            _ = await tryCandidate(cand)
        }
        if best.script.pipelineMode != .verbatim {
            var cand = best
            cand.script.pipelineMode = .verbatim
            _ = await tryCandidate(cand)
        }
        if best.script.allowPressReturn {
            var cand = best
            cand.script.allowPressReturn = false
            _ = await tryCandidate(cand)
        }

        // Phase 2: Simplify Voice 5.1 confidences to uniform 0.95 and remove timing shifts if not needed.
        if !best.truth.isStreamed && !best.truth.isLongTake && best.script.voice51Whole.timingCoverage == .full {
            var cand = best
            cand.script.voice51Whole.words = cand.script.voice51Whole.words.map {
                ScriptWord($0.text, $0.start, $0.end, confidence: 0.95)
            }
            _ = await tryCandidate(cand)

            // Try snapping Voice 5.1 timestamps to clean 0.4s stride
            var snapped = best
            snapped.script.voice51Whole.words = snapped.script.voice51Whole.words.enumerated().map { idx, w in
                ScriptWord(w.text, Double(idx) * 0.4, Double(idx) * 0.4 + 0.3, confidence: w.confidence)
            }
            _ = await tryCandidate(snapped)
        }

        // Phase 3: Delta-debug words on non-long, non-streamed, non-mixed takes (shrink to smallest sentence!)
        // (For mixed takes, keep englishPlain aligned instead of desynchronizing it from firstWords.)
        if !best.truth.isLongTake && !best.truth.isStreamed && best.truth.language != .mixed && best.script.voice51Whole.words.count > 2 {
            var idx = best.script.voice51Whole.words.count - 1
            while idx >= 0 && best.script.voice51Whole.words.count > 2 && evals < maxEvaluations {
                let removed = best.script.voice51Whole.words[idx]
                var cand = best
                cand.script.voice51Whole.words.remove(at: idx)
                cand.script.voice51Whole.text = cand.script.voice51Whole.words.map(\.text).joined(separator: " ")

                // Remove matching truth word (by closest midpoint)
                let remMid = (removed.start + removed.end) / 2
                if let ti = cand.truth.words.indices.min(by: {
                    abs((cand.truth.words[$0].start + cand.truth.words[$0].end) / 2 - remMid)
                        < abs((cand.truth.words[$1].start + cand.truth.words[$1].end) / 2 - remMid)
                }), abs((cand.truth.words[ti].start + cand.truth.words[ti].end) / 2 - remMid) < 0.7 {
                    cand.truth.words.remove(at: ti)
                }

                // Also try removing matching token from Russian leading ear or English writer
                if var rl = cand.script.russianLeading {
                    if let ri = rl.words.firstIndex(where: {
                        LeadingEar.letters(of: $0.text) == LeadingEar.letters(of: removed.text)
                            && abs(($0.start + $0.end) / 2 - remMid) < 0.8
                    }) {
                        rl.words.remove(at: ri)
                        cand.script.russianLeading = rl
                    }
                }
                if var ew = cand.script.englishWriter, ew.pieceReplies.count == 1, let txt = ew.pieceReplies[0] {
                    var toks = txt.split(whereSeparator: \.isWhitespace).map(String.init)
                    if let ei = toks.firstIndex(where: {
                        LeadingEar.letters(of: $0) == LeadingEar.letters(of: removed.text)
                    }) {
                        toks.remove(at: ei)
                        ew.pieceReplies[0] = toks.joined(separator: " ")
                        cand.script.englishWriter = ew
                    }
                }

                // Re-compact duration to fit remaining words
                let maxEnd = max(
                    cand.script.voice51Whole.words.map(\.end).max() ?? 0,
                    cand.script.russianLeading?.words.map(\.end).max() ?? 0
                )
                cand.truth.durationSeconds = max(2.2, maxEnd + 0.5)

                _ = await tryCandidate(cand)
                idx -= 1
            }
        }

        // Phase 4: Shrink extra words in Russian leading ear if still present (non-mixed)
        if let rl = best.script.russianLeading, !best.truth.isLongTake, best.truth.language != .mixed, rl.words.count > 2 {
            var i = rl.words.count - 1
            while i >= 0 && evals < maxEvaluations {
                var cand = best
                cand.script.russianLeading?.words.remove(at: i)
                _ = await tryCandidate(cand)
                i -= 1
            }
        }

        return ShrunkFinding(
            originalSeed: initial.seed,
            spec: best,
            result: bestRes,
            violation: bestViolation,
            cause: bestCause,
            shrinkSteps: evals
        )
    }
}
